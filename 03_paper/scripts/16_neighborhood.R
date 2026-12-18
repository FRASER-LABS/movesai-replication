# Source: results/16_neighborhood.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/16_neighborhood.R
#
# Neighbourhood case study (Tompkins County, NY) through the paper pipeline.
# Contract: docs/NEIGHBORHOOD_PIPELINE.md, schema "neighborhood/1". Writes
# results/data/neighborhood.json; results/99_write_macros.R turns it into the
# \StatNbhd* macros. Method (Tim, 2026-12-11): tract activity comes from the
# activity model on the tract's own population and land area (POST /activity/areas,
# docs/METHOD_TRACT.md), then MOVESAI emissions. Never county x population share.
#
# Every number written is a served or stored number, or a sum, difference, ratio or
# percent of them. Interval half-widths are served (h95_sum from /predict/batch,
# h95_delta_sum from /predict/delta); this script never combines them, except the
# root-sum-of-squares identity used as a CHECK on the served h95_sum.
#
# Needs a server running the density-band ("bands") activity model: stops otherwise.
# Run from the repo root: Rscript 03_paper/scripts/16_neighborhood.R
# (MOVESAI_API_BASE and MOVESAI_ML_API_KEY as for the other numbered scripts.)

.detect_root = function() {
  r = Sys.getenv("MOVESAI_REPO_ROOT", unset = "")
  if (nzchar(r) && file.exists(file.path(r, "03_paper", "scripts", "00_setup.R"))) return(r)
  if (file.exists(file.path(getwd(), "03_paper", "scripts", "00_setup.R"))) return(getwd())
  if (basename(getwd()) == "scripts" && file.exists("00_setup.R")) {
    return(normalizePath("../.."))
  }
  stop("cannot find movesai repo root; set MOVESAI_REPO_ROOT")
}
Sys.setenv(MOVESAI_REPO_ROOT = .detect_root())
source(file.path(Sys.getenv("MOVESAI_REPO_ROOT"), "03_paper", "scripts", "00_setup.R"))
source(file.path(REPO_ROOT, "03_paper", "scripts", "neighborhood_lib.R"))

mvs_provenance_reset()
log_step("16_neighborhood.R -- neighbourhood case study (tract route + served intervals)")

# Config ----------------------------------------------------------------------
COUNTY = "36109"
YEAR = 2024L
TREND_YEARS = 2020L:2024L
POP_YEAR = 2023L
POLLUTANTS = c("98", "3", "110")        # CO2e, NOx, exhaust PM2.5
VMT_CUT_PCT = 10
SCEN_POLLUTANT = "98"
# Neighbourhood names: as Tim wrote them in the figure caption (paper results/figenv/fig_neighborhood.tex,
# 2026-12-09): "~West Hill", "2 - Downtown/South Side", "Cayuga Heights/Cornell neighborhoods". The prose
# introduces each tract by ID and name once, then uses the name (Tim, 2026-12-15).
ROLES = tibble::tribble(
  ~role,  ~tract_geoid,   ~label, ~word,     ~name,
  "ref",  "36109001600",  "16",   "Sixteen", "West Hill",
  "high", "36109001000",  "10",   "Ten",     "Downtown/South Side",
  "low",  "36109002000",  "20",   "Twenty",  "Cayuga Heights/Cornell")
COMPARISONS = list(c("16", "10"), c("16", "20"), c("10", "20"))   # (a = baseline, b = scenario)
INPUT_REL = file.path("results", "inputs", "tompkins_tracts_2023.csv")
INPUT_PATH = file.path(REPO_ROOT, INPUT_REL)
RSS_TOL = 1e-9
ADD_TOL = 1e-9

num1 = function(x) as.numeric(mvs_unbox(x %||% NA_real_))[1]

# Gate 1: the server must serve the bands activity model --------------------------
health = api_get("/health")
act_arch = as.character(mvs_unbox(health$activity$arch %||% NA_character_))[1]
if (!identical(act_arch, "bands")) {
  stop(sprintf(paste(
    "STOP: /health reports activity arch '%s' (need 'bands').",
    "The neighbourhood case study needs the density-band activity model:",
    "start the API with MOVESAI_ACTIVITY_ARCH=bands (the tract route answers 409 otherwise)."),
    ifelse(is.na(act_arch), "legacy (no activity block)", act_arch)))
}
base_is_local = grepl("^https?://(127\\.0\\.0\\.1|localhost|\\[::1\\])(:|/|$)", API_BASE)
log_ok(sprintf("activity arch = bands; base_is_local = %s", base_is_local))

# Gate 2: committed tract inputs, hash-checked ------------------------------------
sha_file = paste0(INPUT_PATH, ".sha256")
if (!file.exists(INPUT_PATH) || !file.exists(sha_file)) {
  stop(sprintf("STOP: %s (or its .sha256) is missing. Run results/inputs/make_tompkins_tracts.R.", INPUT_REL))
}
sha_now = digest::digest(file = INPUT_PATH, algo = "sha256")
sha_want = strsplit(readLines(sha_file, n = 1L), "\\s+")[[1]][1]
if (!identical(sha_now, sha_want)) {
  stop(sprintf("STOP: %s does not match its recorded sha256 (have %s, recorded %s).",
               INPUT_REL, sha_now, sha_want))
}
inputs = readr::read_csv(INPUT_PATH, col_types = readr::cols(
  .default = readr::col_character(), pop = readr::col_double(), area_km2 = readr::col_double()),
  progress = FALSE)
stopifnot(nrow(inputs) == 26L, all(ROLES$tract_geoid %in% inputs$tract_geoid),
          all(inputs$parent_geoid == COUNTY))
tract_label = stats::setNames(nb_tract_label(inputs$tract_geoid), inputs$tract_geoid)
stopifnot(identical(unname(tract_label[ROLES$tract_geoid]), ROLES$label))
log_ok(sprintf("tract inputs: %d tracts, sha256 verified", nrow(inputs)))

# Part 1: tract activity per year (POST /activity/areas) -----------------------------
area_tracts = nb_area_tracts(inputs)
route = list()    # year -> list(rows, summary, meta)
for (yr in TREND_YEARS) {
  ret = if (yr == YEAR) inputs$tract_geoid else ROLES$tract_geoid
  log_step(sprintf("POST /activity/areas year %d, return %d tracts", yr, length(ret)))
  out = mvs_post_full("/activity/areas", list(
    county = COUNTY, year = yr, pop_year = POP_YEAR,
    tracts = area_tracts, return_tracts = as.list(ret)))
  if (!is.data.frame(out$tracts) || !nrow(out$tracts) || is.null(out$summary)) {
    stop(sprintf("STOP: /activity/areas year %d returned no tract rows or summary", yr))
  }
  route[[as.character(yr)]] = list(rows = out$tracts, summary = out$summary, meta = out$meta)
  mvs_log_provenance("16_neighborhood", "/activity/areas", year = yr, n_rows = nrow(out$tracts),
                     source_url_pattern = "POST /activity/areas")
}

activity = lapply(TREND_YEARS, function(yr) {
  r = route[[as.character(yr)]]; s = r$summary
  pt = as.data.frame(s$tracts)[, c("tract_geoid", "pop", "vmt", "vehicles")]
  pt$tract_geoid = as.character(pt$tract_geoid)
  list(year = yr,
       vmt_county = num1(s$vmt_county), vehicles_county = num1(s$vehicles_county),
       vmt_tract_sum_fitted = sum(pt$vmt), vehicles_tract_sum_fitted = sum(pt$vehicles),
       overall_factor_vmt = num1(s$overall_factor_vmt),
       overall_factor_vehicles = num1(s$overall_factor_vehicles),
       factor_min_vmt = num1(s$factor_min_vmt), factor_max_vmt = num1(s$factor_max_vmt),
       fallback_cells_vmt = num1(s$fallback_cells_vmt),
       fallback_cells_vehicles = num1(s$fallback_cells_vehicles),
       n_excluded = num1(r$meta$n_excluded),
       offnetwork_rows = sum(as.character(r$rows$roadtype) == "1"),
       tracts = pt)
})
adds_up_vmt = all(vapply(activity, function(a) nb_rel_diff(a$vmt_tract_sum_fitted, a$vmt_county) <= ADD_TOL, logical(1)))
adds_up_vehicles = all(vapply(activity, function(a) nb_rel_diff(a$vehicles_tract_sum_fitted, a$vehicles_county) <= ADD_TOL, logical(1)))
offnetwork_included = all(vapply(route, function(r) nb_offnetwork_present(r$rows), logical(1)))
log_ok(sprintf("activity adds up: vmt=%s vehicles=%s; off-network rows included=%s",
               adds_up_vmt, adds_up_vehicles, offnetwork_included))
if (!offnetwork_included) log_warn("tract rows lack road-type-1 rows: tract emissions miss starts and evaporation (plan row N2)")

# Part 2: served emissions per tract x pollutant x year (POST /predict/batch, se) ---
st_names = mvs_moves_labels()$sourcetype
tract_request_rows = function(tract_geoid, year) {
  rows = route[[as.character(year)]]$rows
  nb_route_to_request(rows[as.character(rows$tract_geoid) == tract_geoid, , drop = FALSE], COUNTY)
}
jobs = dplyr::bind_rows(
  tidyr::expand_grid(tract_geoid = inputs$tract_geoid, pollutant = SCEN_POLLUTANT, year = YEAR),
  tidyr::expand_grid(tract_geoid = ROLES$tract_geoid, pollutant = POLLUTANTS, year = TREND_YEARS)) |>
  dplyr::distinct() |>
  dplyr::arrange(pollutant, year, tract_geoid)
log_step(sprintf("POST /predict/batch (se) x %d tract-pollutant-years", nrow(jobs)))

emissions = vector("list", nrow(jobs))
rss_ok = logical(nrow(jobs))
base_rows = list()   # "tract|pollutant|year" -> request rows, kept for the delta calls
for (i in seq_len(nrow(jobs))) {
  j = jobs[i, ]
  rows = tract_request_rows(j$tract_geoid, j$year)
  out = mvs_post_full("/predict/batch", list(pollutant = j$pollutant, se = TRUE, data = rows))
  mvs_assert_band_method(out$band_method, sprintf("tract %s pollutant %s year %d", j$tract_geoid, j$pollutant, j$year))
  pred = as.numeric(unlist(out$predictions)); h95 = as.numeric(unlist(out$h95))
  if (length(pred) != nrow(rows) || length(h95) != nrow(rows) || anyNA(pred) || anyNA(h95)) {
    stop(sprintf("STOP: tract %s pollutant %s year %d: served %d predictions / %d h95 for %d rows (or null values)",
                 j$tract_geoid, j$pollutant, j$year, length(pred), length(h95), nrow(rows)))
  }
  h95_sum = num1(out$h95_sum)
  rss_ok[i] = nb_rss_matches(h95, h95_sum, RSS_TOL)
  emissions[[i]] = list(
    tract_geoid = j$tract_geoid, label = unname(tract_label[j$tract_geoid]),
    pollutant = j$pollutant, year = j$year,
    total = sum(pred), h95_sum = h95_sum, n_rows = nrow(rows),
    by_sourcetype = nb_by_sourcetype(data.frame(sourcetype = rows$sourcetype, pred = pred, h95 = h95), st_names))
  base_rows[[paste(j$tract_geoid, j$pollutant, j$year, sep = "|")]] = rows
  mvs_log_provenance("16_neighborhood", "/predict/batch", pollutant = j$pollutant, year = j$year,
                     n_rows = nrow(rows), source_url_pattern = "POST /predict/batch se=true")
}
h95_rss_matches = all(rss_ok)
log_ok(sprintf("emissions: %d records; sqrt(sum row h95^2) == served h95_sum: %s", length(emissions), h95_rss_matches))

em = dplyr::bind_rows(lapply(emissions, function(e) tibble::tibble(
  tract_geoid = e$tract_geoid, label = e$label, pollutant = e$pollutant, year = e$year, total = e$total)))
total_of = function(label, pollutant, year) {
  v = em$total[em$label == label & em$pollutant == pollutant & em$year == year]
  stopifnot(length(v) == 1L)
  v
}

# County totals: stored snapshot object where it exists, else live ---------------------
county = list()
for (p in POLLUTANTS) for (yr in TREND_YEARS) {
  rec = tryCatch({
    snap = mvs_snapshot(p, yr)
    v = snap$emissions[as.character(snap$geoid) %in% c(COUNTY, as.integer(COUNTY))]
    if (length(v) != 1L || !is.finite(v)) stop("county row not in snapshot")
    list(total = as.numeric(v), source = "stored")
  }, error = function(e) {
    b = mvs_baseline(tibble::tibble(geoid = COUNTY, year = yr, pollutant = p), by = "overall")
    list(total = as.numeric(b$emissions[1]), source = "live")
  })
  ts_all = em[em$pollutant == p & em$year == yr, ]
  tract_sum = if (nrow(ts_all) == nrow(inputs)) sum(ts_all$total) else NA_real_   # all 26 tracts only where fetched
  county[[length(county) + 1L]] = list(
    pollutant = p, year = yr, total = rec$total, source = rec$source,
    tract_sum = tract_sum, ratio_tract_sum_to_county = tract_sum / rec$total)
}
log_ok(sprintf("county totals: %d (stored %d, live %d)", length(county),
               sum(vapply(county, function(c) c$source == "stored", logical(1))),
               sum(vapply(county, function(c) c$source == "live", logical(1)))))

# Part 3: scenario and comparisons (POST /predict/delta) -------------------------------
scenario = lapply(seq_len(nrow(ROLES)), function(k) {
  r = ROLES[k, ]
  b = base_rows[[paste(r$tract_geoid, SCEN_POLLUTANT, YEAR, sep = "|")]]
  s = nb_scale_vmt(b, VMT_CUT_PCT)
  d = mvs_served_delta(b, s, SCEN_POLLUTANT, sprintf("tract %s -%g%% VMT", r$label, VMT_CUT_PCT))
  list(tract_geoid = r$tract_geoid, label = r$label, pollutant = SCEN_POLLUTANT, year = YEAR,
       vmt_before = sum(b$vmt), vmt_after = sum(s$vmt),
       base_total = d$base_total, scen_total = d$scen_total, delta_total = d$delta_total,
       h95_delta_sum = d$h95_delta_sum, pct_change = d$pct_change)
})
scenario_base_matches = all(vapply(scenario, function(s)
  nb_rel_diff(s$base_total, total_of(s$label, SCEN_POLLUTANT, YEAR)) <= 1e-6, logical(1)))

role_id = stats::setNames(ROLES$tract_geoid, ROLES$label)
comparisons = lapply(COMPARISONS, function(ab) {
  a = base_rows[[paste(role_id[[ab[1]]], SCEN_POLLUTANT, YEAR, sep = "|")]]
  b = base_rows[[paste(role_id[[ab[2]]], SCEN_POLLUTANT, YEAR, sep = "|")]]
  d = mvs_served_delta(a, b, SCEN_POLLUTANT, sprintf("tract %s vs tract %s", ab[1], ab[2]))
  list(a = ab[1], b = ab[2], pollutant = SCEN_POLLUTANT, year = YEAR,
       delta_total = d$delta_total, h95_delta_sum = d$h95_delta_sum,
       ratio = nb_ratio(d$delta_total, d$h95_delta_sum))
})
log_ok(sprintf("scenario %d tracts, comparisons %d; scenario base matches batch total: %s",
               length(scenario), length(comparisons), scenario_base_matches))

# Derived values and checks ---------------------------------------------------------------
co2e_now = stats::setNames(vapply(ROLES$label, function(l) total_of(l, SCEN_POLLUTANT, YEAR), numeric(1)), ROLES$label)
ref_l = ROLES$label[ROLES$role == "ref"]; high_l = ROLES$label[ROLES$role == "high"]; low_l = ROLES$label[ROLES$role == "low"]
roles_rank_ok = nb_roles_rank_ok(co2e_now, high_l, ref_l, low_l)
if (!roles_rank_ok) log_warn("roles are not ordered high > ref > low in CO2e: the paper's role words no longer hold")
trend_pct = lapply(stats::setNames(POLLUTANTS, POLLUTANTS), function(p)
  lapply(stats::setNames(ROLES$label, ROLES$label), function(l)
    nb_trend_pct(total_of(l, p, YEAR), total_of(l, p, min(TREND_YEARS)))))
derived = list(
  pct_vs_ref = nb_pct_vs_ref(co2e_now, ref_l, c(high_l, low_l)),
  trend_pct = trend_pct,
  rank_co2e = nb_rank_labels(co2e_now))

checks = list(
  adds_up_vmt = adds_up_vmt, adds_up_vehicles = adds_up_vehicles,
  h95_rss_matches = h95_rss_matches, roles_rank_ok = roles_rank_ok,
  offnetwork_included = offnetwork_included, scenario_base_matches_batch = scenario_base_matches,
  tract_sum_vs_county = lapply(Filter(function(c) is.finite(c$tract_sum), county), function(c)
    list(pollutant = c$pollutant, year = c$year, ratio = c$ratio_tract_sum_to_county)))   # reported, never adjusted

# Uncertainty budget and robustness (module v10 method; docs/NEIGHBORHOOD_PIPELINE.md) ----------
# Model validation RMSE = sqrt(sum (row VMT x rmse_rate)^2) from /model/summary; ACS term =
# estimate x population-share relative SE (delta method); structural 20 %, shared 5 %, rho 0.5.
perf98 = mvs_served_summary(SCEN_POLLUTANT)$performance
rate_lookup = nb_rate_rmse_lookup(perf98)
acs_rel = stats::setNames(nb_acs_share_rel_se(inputs$pop, as.numeric(inputs$pop_moe)), inputs$tract_geoid)
budgets = lapply(seq_len(nrow(ROLES)), function(k) {
  r = ROLES[k, ]
  rows = base_rows[[paste(r$tract_geoid, SCEN_POLLUTANT, YEAR, sep = "|")]]
  pr = nb_propagated_rmse(rows, rate_lookup)
  if (is.null(pr)) stop(sprintf("STOP: no rate RMSE for some rows of tract %s", r$label))
  est = total_of(r$label, SCEN_POLLUTANT, YEAR)
  b = nb_budget(est, pr$rmse, est * acs_rel[[r$tract_geoid]])
  served = Filter(function(e) e$label == r$label && e$pollutant == SCEN_POLLUTANT && e$year == YEAR, emissions)[[1]]
  c(list(label = r$label, tract_geoid = r$tract_geoid, model_rmse = pr$rmse,
         served_h95_sum = served$h95_sum, acs_share_rel_se = acs_rel[[r$tract_geoid]],
         rows = pr$rows, fallback_rows = pr$fallback_rows, variance_shares = pr$variance_shares),
    b[c("estimate", "acs", "data", "structural", "shared", "total")])
})
names(budgets) = ROLES$label
robustness = lapply(COMPARISONS, function(ab)
  list(a = ab[1], b = ab[2], delta_total = budgets[[ab[1]]]$estimate - budgets[[ab[2]]]$estimate,
       ratio = nb_robust_ratio(budgets[[ab[1]]], budgets[[ab[2]]])))
# Check of the ACS share formula under the tract route: move tract 16's population by one SE,
# rerun /activity/areas, compare the change in its VMT with the first-order share change.
ref_id = ROLES$tract_geoid[ROLES$role == "ref"]
ix = which(area_tracts$tract_geoid == ref_id)
se16 = as.numeric(inputs$pop_moe[ix]) / NB_ACS_MOE90_Z
bumped = area_tracts; bumped$pop[ix] = bumped$pop[ix] + se16
out_b = mvs_post_full("/activity/areas", list(county = COUNTY, year = YEAR, pop_year = POP_YEAR,
                                               tracts = bumped, return_tracts = list(ref_id)))
vmt_of = function(s) { t = as.data.frame(s$tracts); sum(t$vmt[as.character(t$tract_geoid) == ref_id]) }
vmt0 = vmt_of(route[[as.character(YEAR)]]$summary); vmt1 = vmt_of(out_b$summary)
D = sum(area_tracts$pop)
acs_check = list(tract = ROLES$label[ROLES$role == "ref"], pop = area_tracts$pop[ix], pop_se = se16,
                 vmt_base = vmt0, vmt_bumped = vmt1, rel_change_route = vmt1 / vmt0 - 1,
                 rel_change_share_formula = (D - area_tracts$pop[ix]) / D * se16 / area_tracts$pop[ix])
acs_check$route_over_formula = acs_check$rel_change_route / acs_check$rel_change_share_formula
log_ok(sprintf("uncertainty: tract %s model RMSE %.2f, combined %.2f; ACS check route/formula = %.2f",
               ROLES$label[1], budgets[[1]]$model_rmse, budgets[[1]]$total, acs_check$route_over_formula))
uncertainty = list(
  method = "module_v10: model rate-RMSE x VMT (RSS) + ACS share delta method + structural/shared sensitivity CVs",
  assumptions = list(allocation_cv_pct = NB_ALLOCATION_CV, shared_cv_pct = NB_SHARED_CV,
                     spatial_rho = NB_SPATIAL_RHO, acs_moe_z = NB_ACS_MOE90_Z),
  pollutant = SCEN_POLLUTANT, year = YEAR,
  tracts = unname(budgets), robustness = robustness, acs_check = acs_check)

# Write --------------------------------------------------------------------------------------
meta_cfg = route[[as.character(YEAR)]]$meta
save_json(list(
  schema = "neighborhood/1",
  generated_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  generator = "results/16_neighborhood.R",
  api = list(base_is_local = base_is_local, health_activity_arch = act_arch,
             route_method = as.character(mvs_unbox(meta_cfg$method %||% NA_character_))[1],
             live_api_ok = TRUE),
  config = list(
    county = COUNTY, year = YEAR, trend_years = TREND_YEARS, pollutants = POLLUTANTS,
    vmt_cut_pct = VMT_CUT_PCT,
    tract_inputs = list(path = INPUT_REL, sha256 = sha_now,
                        acs_vintage = unique(inputs$acs_vintage), gazetteer_vintage = unique(inputs$gazetteer_vintage),
                        pop_year = POP_YEAR, n_tracts = nrow(inputs)),
    roles = ROLES),
  activity = activity,
  emissions = emissions,
  county = county,
  scenario = scenario,
  comparisons = comparisons,
  uncertainty = uncertainty,
  derived = derived,
  checks = checks), "neighborhood")

if (!all(unlist(checks[c("adds_up_vmt", "adds_up_vehicles", "h95_rss_matches", "roles_rank_ok", "offnetwork_included")]))) {
  log_warn("one or more checks are FALSE: see results/data/neighborhood.json $checks (99_write_macros.R stops on roles_rank_ok)")
}
log_ok("16_neighborhood.R done")
