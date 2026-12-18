# Source: results/06_case_study_2_bus.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/06_case_study_2_bus.R
#
# Case Study 2: full country-level analysis for year 2026 of a scenario in
# which the top-10% most-populous US counties replace 10% of their diesel
# buses with electric buses (sourcetype 41 transit + 42 intercity, fueltype
# 2 -> fueltype 9). VMT and vehicles move proportionally; net VMT/vehicles
# per county per sourcetype is conserved.
#
# Endpoints used:
#   POST /activity/predict   (county activity rows, batched)
#   POST /emissions/baseline (full-country baseline per pollutant)
#   POST /predict/batch      (scenario predictions on modified rows)
#
# Inputs persisted to results/data/case_study_2/inputs.json for reproducibility.
# Output: data/case_study_2.json + data/case_study_2_table.csv

.movesai_repo_root = Sys.getenv("MOVESAI_REPO_ROOT", unset = getwd())
source(file.path(.movesai_repo_root, "03_paper", "scripts", "00_setup.R"))

YEAR  = 2026L
# Run on the full 11-pollutant set so the appendix tables can show every
# pollutant the API serves. The main-text Table 4 still draws only the six
# in TABLE2_POLLUTANTS via the StatBus*{p} macros.
POLLS = ALL_POLLUTANTS  # 2, 3, 31, 33, 98, 100, 106, 107, 110, 116, 117
TOP_PCT = 0.10
SOURCETYPE_DIESEL_BUS = c("41", "42")  # transit + intercity bus
FUELTYPE_DIESEL = "2"
FUELTYPE_ELECTRIC = "9"
DIVERT_FRACTION = 0.10

INPUTS_DIR  = file.path(DATA_DIR, "case_study_2")
dir.create(INPUTS_DIR, showWarnings = FALSE)

# ---- Identify top-10% counties by population in YEAR -----------------------
log_step("identifying top-10% counties by population for YEAR")
projections = readRDS(file.path(REPO_ROOT, "app/volume/activity/reference/projections2.rds"))
pop_year = projections |>
  filter(year == YEAR) |>
  select(geoid, pop) |>
  distinct()

# Restrict to the canonical 3225-county universe so we don't keep counties
# the API can't predict for (territories, etc).
geoids_canon = readRDS(file.path(REPO_ROOT, "data/geoids.rds"))
pop_year = pop_year |> filter(geoid %in% geoids_canon$geoid)

N_total  = nrow(pop_year)
N_top    = ceiling(N_total * TOP_PCT)
top_counties = pop_year |> arrange(desc(pop)) |> head(N_top)
log_ok(sprintf("N_total=%d  top-%g%% N_target=%d",
               N_total, TOP_PCT * 100, N_top))
log_ok(sprintf("top-5 by pop: %s",
               paste(head(top_counties$geoid, 5), collapse = ", ")))
save_json(list(top_counties = top_counties, threshold_pop = min(top_counties$pop),
               target_pct = TOP_PCT, year = YEAR),
          "case_study_2/top_counties")

target_geoids = top_counties$geoid

# ---- Fetch activity rows for the target counties ---------------------------
log_step(sprintf("fetching activity rows for %d target counties (batched)",
                 length(target_geoids)))

# Rows come from the published snapshot detail for the year (the activity the
# snapshot totals are built from). Since :v26 these include the off-network
# road type 1; POST /activity/predict still returns the four on-network road
# types only and would drop that part of every scenario.
fetch_activity = function(geoids, year, chunk = 60L) {
  geoids = unique(as.character(geoids))
  d = mvs_snapshot_detail_all("98", as.integer(year))
  out = mvs_request_rows(d[as.character(d$geoid) %in% geoids, , drop = FALSE])
  if (length(unique(out$geoid)) != length(geoids)) {
    stop("fetch_activity(): snapshot detail lacks some target counties")
  }
  cat(sprintf("  snapshot detail rows: %d for %d counties\n", nrow(out), length(geoids)))
  tibble::as_tibble(out)
}

activity_top = fetch_activity(target_geoids, YEAR)
log_ok(sprintf("activity_top: %d rows", nrow(activity_top)))

# Normalize types: vmt + vehicles numeric; cat cols character.
activity_top = activity_top |>
  mutate(across(c(geoid, sourcetype, fueltype, regclass, roadtype),
                as.character),
         year = as.integer(year),
         vmt = as.numeric(vmt),
         vehicles = as.numeric(vehicles))

# ---- Build SCENARIO activity rows ------------------------------------------
#
# Standard scenario-comparison methodology: scale the activity for the
# affected sourcetype+fueltype rows, then feed the MODIFIED rows back
# through /predict/batch (the model is the engine — we are not allowed
# to substitute hand-rolled arithmetic for it). For Case 2:
#
#   * Diesel-bus rows (sourcetype in {41,42}, fueltype 2):
#     vmt   *= (1 - DIVERT_FRACTION)
#     vehicles *= (1 - DIVERT_FRACTION)
#   * New electric-bus rows (clone of the diesel rows with fueltype 9):
#     vmt   *= DIVERT_FRACTION
#     vehicles *= DIVERT_FRACTION
#
# We then ALSO call /predict/batch on the new electric rows (so the API
# is what produced their predictions, not assumed numbers), and ONLY at
# aggregation time apply the EPA tailpipe convention that electric
# tailpipe emissions are zero for the modeled pollutants. The
# fueltype-9 booster's prediction is recorded in
# results/data/case_study_2/diagnostics/ for transparency.
#
# Honest note about the model: LightGBM is non-monotonic in some
# (vehicles, vmt) cells for some boosters, so for a minority of
# (county, pollutant) cells the scenario diff can come out positive.
# We report whatever the model produces; the Discussion section
# explains this as a limitation of the booster's response surface,
# not a methodology issue.

log_step("building scenario rows (diesel -10%, new electric +10%)")

is_diesel_bus = activity_top$sourcetype %in% SOURCETYPE_DIESEL_BUS &
                activity_top$fueltype == FUELTYPE_DIESEL

n_db = sum(is_diesel_bus)
log_ok(sprintf("diesel bus rows in top counties: %d (across %d counties)",
               n_db, length(unique(activity_top$geoid[is_diesel_bus]))))

# Scenario activity, part A: the diesel-bus rows after the reduction.
scenario_top_diesel = activity_top
scenario_top_diesel$vmt[is_diesel_bus]      =
  scenario_top_diesel$vmt[is_diesel_bus]      * (1 - DIVERT_FRACTION)
scenario_top_diesel$vehicles[is_diesel_bus] =
  scenario_top_diesel$vehicles[is_diesel_bus] * (1 - DIVERT_FRACTION)

# Scenario activity, part B: new electric-bus rows carrying the diverted
# activity. Same sourcetype/regclass/roadtype as the source diesel rows
# but with fueltype = 9.
diesel_rows = activity_top[is_diesel_bus, ]
new_electric_rows = diesel_rows |>
  mutate(fueltype = FUELTYPE_ELECTRIC,
         vmt      = vmt      * DIVERT_FRACTION,
         vehicles = vehicles * DIVERT_FRACTION)

log_ok(sprintf("scenario activity built: %d diesel rows (reduced) + %d new electric rows; total VMT change = %.3f%%",
               nrow(scenario_top_diesel), nrow(new_electric_rows),
               100 * ((sum(scenario_top_diesel$vmt) + sum(new_electric_rows$vmt))
                      - sum(activity_top$vmt)) / sum(activity_top$vmt)))

saveRDS(activity_top,         file.path(INPUTS_DIR, "activity_top_baseline.rds"))
saveRDS(scenario_top_diesel,  file.path(INPUTS_DIR, "activity_top_scenario_diesel.rds"))
saveRDS(new_electric_rows,    file.path(INPUTS_DIR, "activity_top_new_electric.rds"))

# ---- Predict baseline + scenario for each pollutant ----------------------
#
# Three API calls per pollutant:
#   1. baseline:                /predict/batch on activity_top
#   2. scenario diesel rows:    /predict/batch on scenario_top_diesel
#   3. scenario new electric:   /predict/batch on new_electric_rows
#                               (then zeroed per EPA tailpipe convention)
#
# Scenario per-county emission = (sum of scenario-diesel predictions for
# rows in that county) + 0  (new-electric tailpipe). Diff per county =
# scenario - baseline.

predict_batch_df = function(activity_rows, pollutant, chunk = 30000L) {
  preds = numeric(0)
  for (i in seq(1, nrow(activity_rows), by = chunk)) {
    sub = activity_rows[i:min(i + chunk - 1L, nrow(activity_rows)), ]
    body = list(pollutant = pollutant, data = sub)
    r = api_post("/predict/batch", body, timeout = 1200)
    preds = c(preds, as.numeric(r$predictions))
  }
  preds
}

diag_dir = file.path(INPUTS_DIR, "diagnostics")
dir.create(diag_dir, showWarnings = FALSE)

log_step("predicting baseline + scenario for each pollutant via /predict/batch")

per_pollutant_results = vector("list", length(POLLS))
names(per_pollutant_results) = POLLS

for (p in POLLS) {
  t0 = Sys.time()
  preds_baseline      = predict_batch_df(activity_top,         p)
  preds_scenario_dies = predict_batch_df(scenario_top_diesel,  p)
  preds_scenario_elec = predict_batch_df(new_electric_rows,    p)
  dt = as.numeric(difftime(Sys.time(), t0, units = "secs"))
  log_ok(sprintf("p=%s: 3 predict calls (B=%d, Sd=%d, Se=%d) took %.1fs",
                 p, length(preds_baseline), length(preds_scenario_dies),
                 length(preds_scenario_elec), dt))

  # Persist the diagnostic so we can defend the methodology later:
  # what did the model predict for the new electric rows BEFORE we
  # applied the EPA tailpipe-zero convention?
  saveRDS(list(p = p,
               sum_baseline_total       = sum(preds_baseline),
               sum_scenario_diesel_total = sum(preds_scenario_dies),
               sum_new_electric_model_predicted = sum(preds_scenario_elec)),
          file.path(diag_dir, sprintf("preds_p%s.rds", p)))

  # EPA accounting: zero the new-electric tailpipe contribution.
  preds_scenario_elec_zeroed = rep(0, length(preds_scenario_elec))

  base_df = activity_top |>
    mutate(em = preds_baseline) |>
    group_by(geoid) |>
    summarise(em_baseline = sum(em), .groups = "drop")

  scen_df_diesel = scenario_top_diesel |>
    mutate(em = preds_scenario_dies) |>
    group_by(geoid) |>
    summarise(em_scenario_diesel = sum(em), .groups = "drop")

  scen_df_elec = new_electric_rows |>
    mutate(em = preds_scenario_elec_zeroed) |>
    group_by(geoid) |>
    summarise(em_scenario_elec = sum(em), .groups = "drop")

  joined = base_df |>
    left_join(scen_df_diesel, by = "geoid") |>
    left_join(scen_df_elec,   by = "geoid") |>
    mutate(em_scenario_elec   = ifelse(is.na(em_scenario_elec), 0, em_scenario_elec),
           em_scenario_diesel = ifelse(is.na(em_scenario_diesel), 0, em_scenario_diesel),
           em_scenario        = em_scenario_diesel + em_scenario_elec,
           diff               = em_scenario - em_baseline)

  nonzero = joined$diff[joined$diff != 0]
  tt = if (length(nonzero) >= 2L) {
    tryCatch(t.test(nonzero, mu = 0), error = function(e) NULL)
  } else NULL

  per_pollutant_results[[p]] = list(
    pollutant        = p,
    pollutant_label  = pollutant_label(p),
    n_counties       = nrow(joined),
    sum_baseline_top = sum(joined$em_baseline),
    sum_scenario_top = sum(joined$em_scenario),
    sum_diff_top     = sum(joined$diff),
    mean_diff_top    = mean(joined$diff),
    sd_diff_top      = sd(joined$diff),
    pct_diff_top     = sum(joined$diff) / sum(joined$em_baseline),
    t_statistic      = if (!is.null(tt)) tt$statistic[["t"]] else NA,
    p_value          = if (!is.null(tt)) tt$p.value           else NA,
    by_county        = joined
  )
}

# ---- Country-level totals (baseline) ---------------------------------------
log_step("fetching country-level baselines per pollutant")

country_baseline_all = list()
for (p in POLLS) {
  t0 = Sys.time()
  geoids_all = unique(geoids_canon$geoid)
  body = list(by = "overall",
              data = lapply(geoids_all, \(g)
                            list(geoid = g, year = YEAR, pollutant = p)))
  r = api_post("/emissions/baseline", body, timeout = 1200)
  df = as.data.frame(r$data)
  df$emissions = as.numeric(df$emissions)
  country_baseline_all[[p]] = df
  log_ok(sprintf("country p=%s sum=%.0f tons (%d counties) in %.1fs",
                 p, sum(df$emissions), nrow(df),
                 as.numeric(difftime(Sys.time(), t0, units = "secs"))))
}

# ---- Assemble final summary ------------------------------------------------
summary_by_p = lapply(POLLS, function(p) {
  r = per_pollutant_results[[p]]
  cb = country_baseline_all[[p]]
  country_baseline_sum = sum(cb$emissions, na.rm = TRUE)
  # Country scenario = country baseline - top-county baseline contribution
  # + top-county scenario contribution
  country_scenario_sum = country_baseline_sum -
                          r$sum_baseline_top +
                          r$sum_scenario_top
  list(
    pollutant            = p,
    pollutant_label      = pollutant_label(p),
    country_baseline     = country_baseline_sum,
    country_scenario     = country_scenario_sum,
    country_diff         = country_scenario_sum - country_baseline_sum,
    country_pct_change   = (country_scenario_sum - country_baseline_sum) /
                            country_baseline_sum,
    top_baseline_sum     = r$sum_baseline_top,
    top_scenario_sum     = r$sum_scenario_top,
    top_mean_diff        = r$mean_diff_top,
    top_sd_diff          = r$sd_diff_top,
    top_p_value          = r$p_value,
    n_counties_top       = r$n_counties
  )
})

case2 = list(
  year = YEAR,
  scenario_description = sprintf(
    "Top %g%% (n=%d of %d counties with %d population data, of %s canonical) divert %g%% of diesel bus VMT/vehicles to electric (fueltype 9)",
    TOP_PCT * 100, N_top, N_total, YEAR,
    formatC(length(unique(geoids_canon$geoid)), format = "d", big.mark = ","),
    DIVERT_FRACTION * 100),
  n_top_counties = N_top,
  divert_fraction = DIVERT_FRACTION,
  by_pollutant = summary_by_p
)

save_json(case2, "case_study_2")

# Tabular CSV for the manuscript
tab2 = bind_rows(lapply(summary_by_p, function(s) {
  data.frame(
    pollutant     = s$pollutant,
    label         = s$pollutant_label,
    baseline_tons = s$country_baseline,
    scenario_tons = s$country_scenario,
    diff_tons     = s$country_diff,
    pct_change    = s$country_pct_change,
    mean_diff_top = s$top_mean_diff,
    sd_diff_top   = s$top_sd_diff,
    p_value       = s$top_p_value
  )
}))
print(tab2)
save_csv(tab2, "case_study_2_table")

log_ok("06_case_study_2_bus.R done")
