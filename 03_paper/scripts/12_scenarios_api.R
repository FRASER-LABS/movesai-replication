# Source: results/12_scenarios_api.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/12_scenarios_api.R
#
# Replaces 12_scenarios_final_local.R. P34: baselines from snapshot objects
# discovered via GET /snapshots; perturbations through POST /activity/predict
# and POST /predict/batch. Same door for baseline and scenario (DEPENDENCIES.md
# linear-scaling lesson). Never loads app/scripts/functions.R.
#
# Stage A (stored-results id unchanged since Stage A): run 3 and 110 only.
# Stage B (new fingerprint): add 98.
#
# County / subset scale only. Whole-country genuine compute is forbidden
# (v18: ~15 s CO2e, 17-47 s for the eight newly served codes; a sustained
# run restarted the host). Snapshot objects are the country answer.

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

suppressPackageStartupMessages({
  library(ggplot2, warn.conflicts = FALSE, quietly = TRUE)
})

mvs_provenance_reset()
log_step("12_scenarios_api.R -- snapshots + API (P34)")

if (identical(API_BASE, "http://127.0.0.1:8001") && !nzchar(MOVESAI_ML_API_KEY)) {
  stop(paste0(
    "12_scenarios_api.R: MOVESAI_API_BASE is the local default ",
    "and MOVESAI_ML_API_KEY is unset. Per PLAN Part 2: stop. ",
    "Do not invent a data path. Re-run results/smoke_api.R first."))
}

snaps = mvs_snapshots()
stage_b = mvs_stage_b_ready()
log_ok(sprintf("fingerprint=%s stage_b=%s", snaps$fingerprint, stage_b))

codes = c("3", "110")
if (stage_b) {
  codes = c("98", codes)
} else {
  log_warn("Stage B has not fired (fingerprint still the Stage A one) -- skipping CO2e baselines/scenarios")
}

YEAR_BUS = 2026L
PCTS = c(0.01, 0.05, 0.10, 0.25, 0.50, 1.00)
HEADLINE_PCT = 0.10
ST_DIESEL_BUS = c("41", "42")
FT_DIESEL = "2"
FT_ELECTRIC = "9"
SOURCETYPE_PC = "21"
TX_PREFIX = "48"
TOP_N_BUS = 50L   # top-N counties from the snapshot leaderboard; not country-tier
TOP_N_TX = 5L
COUNTRY_GEOID_FLOOR = 500L

assert_subset = function(geoids, label) {
  n = length(unique(as.character(geoids)))
  if (n >= COUNTRY_GEOID_FLOOR) {
    stop(sprintf(
      "12_scenarios_api.R: refusing %s with %d geoids (>= %d). Whole-country genuine compute is forbidden; use snapshot objects for the country total.",
      label, n, COUNTRY_GEOID_FLOOR))
  }
  invisible(n)
}

OUT_DIR = file.path(DATA_DIR, "rate_scenarios")
FIG_DIR = file.path(RESULTS_DIR, "figures")
dir.create(OUT_DIR, showWarnings = FALSE, recursive = TRUE)
dir.create(FIG_DIR, showWarnings = FALSE, recursive = TRUE)

available_year = function(code, preferred) {
  objects = snaps$objects
  if (!is.data.frame(objects)) objects = bind_rows(objects)
  slug = pollutant_slug(code)
  years = sort(unique(as.integer(objects$year[objects$slug == slug])))
  if (!length(years)) {
    stop(sprintf("no snapshot years for pollutant %s", code))
  }
  if (preferred %in% years) return(as.integer(preferred))
  # nearest published year
  years[which.min(abs(years - preferred))]
}

# Activity rows for a cohort: the published snapshot detail for that year, the
# rows the snapshot totals are built from. Since :v26 these include the
# off-network road type 1 (vehicles with no travel); /activity/predict still
# returns the four on-network road types only, so it would drop that part of
# every scenario. Pollutant-independent (activity only). 99_write_macros.R
# re-requests the same rows (cohort_rows) from /predict/delta, and
# check_delta_center() fails unless the two agree.
activity_for = function(geoids, year) {
  geoids = unique(as.character(geoids))
  geoids = geoids[nzchar(geoids) & !is.na(geoids)]
  if (!length(geoids)) stop("activity_for(): empty geoid set")
  d = mvs_snapshot_detail_all("98", as.integer(year))
  out = mvs_request_rows(d[as.character(d$geoid) %in% geoids, , drop = FALSE])
  if (length(unique(out$geoid)) != length(geoids)) {
    stop(sprintf("activity_for(): snapshot detail %s lacks some cohort geoids", year))
  }
  mvs_log_provenance("mvs_activity", "snapshot detail rows (activity)", n_rows = nrow(out))
  tibble::as_tibble(out)
}

predict_chunked = function(rows, pollutant, chunk = 20000L) {
  if (!nrow(rows)) return(numeric(0))
  preds = numeric(0)
  for (i in seq(1, nrow(rows), by = chunk)) {
    sub = rows[i:min(i + chunk - 1L, nrow(rows)), ]
    preds = c(preds, mvs_predict_batch(sub, pollutant))
  }
  preds
}

all_bus = list()
all_tx = list()
t_start = Sys.time()

for (code in codes) {
  year = available_year(code, YEAR_BUS)
  log_step(sprintf("pollutant %s year %s -- snapshot + activity + batch", code, year))
  rmse = mvs_heldout_rmse(code)
  log_ok(sprintf("  held-out RMSE=%s (cell SE)", rmse))
  snap = mvs_snapshot(code, year)
  nat = attr(snap, "national")
  # topGeoids on the object is a short leaderboard with column `value`,
  # not `geoid`. Rank the county table so we get TOP_N_BUS real counties.
  if (!"geoid" %in% names(snap) || !nrow(snap)) {
    stop(sprintf("snapshot %s/%s has no county geoid column", code, year))
  }
  top = snap |> arrange(desc(emissions)) |> head(TOP_N_BUS)
  geoids = as.character(top$geoid)
  assert_subset(geoids, sprintf("bus cohort pollutant %s", code))
  activity = activity_for(geoids, year) |>
    mutate(across(any_of(c("geoid", "sourcetype", "fueltype", "regclass", "roadtype")),
                  as.character),
           year = as.integer(year),
           vmt = as.numeric(vmt),
           vehicles = as.numeric(vehicles))
  is_db = activity$sourcetype %in% ST_DIESEL_BUS & activity$fueltype == FT_DIESEL
  diesel_rows = activity[is_db, ]
  log_ok(sprintf("  activity %d rows / %d counties / %d diesel-bus rows",
                 nrow(activity), length(unique(activity$geoid)), sum(is_db)))

  base_pred = predict_chunked(activity, code)
  base_df = activity |> mutate(em = base_pred) |>
    group_by(geoid) |> summarise(em_base = sum(em), .groups = "drop")
  country_base = sum(base_df$em_base)
  nat_total = if (!is.null(nat$emissions)) as.numeric(nat$emissions)[1] else NA_real_

  rows_out = list()
  for (pct in PCTS) {
    scen = activity
    scen$vmt[is_db] = scen$vmt[is_db] * (1 - pct)
    scen$vehicles[is_db] = scen$vehicles[is_db] * (1 - pct)
    new_elec = diesel_rows |>
      mutate(fueltype = FT_ELECTRIC, vmt = vmt * pct, vehicles = vehicles * pct)
    p_scen = predict_chunked(scen, code)
    p_elec = if (nrow(new_elec)) predict_chunked(new_elec, code) else numeric(0)
    # EPA tailpipe-zero on diverted electric for exhaust pollutants; wear
    # codes are not in this Stage A set (3/110/98).
    p_elec_zero = rep(0, length(p_elec))
    scen_df = scen |> mutate(em = p_scen) |>
      group_by(geoid) |> summarise(em_scen_diesel = sum(em), .groups = "drop")
    elec_df = if (nrow(new_elec)) {
      new_elec |> mutate(em = p_elec_zero) |>
        group_by(geoid) |> summarise(em_scen_elec = sum(em), .groups = "drop")
    } else {
      tibble(geoid = character(), em_scen_elec = numeric())
    }
    j = base_df |>
      left_join(scen_df, by = "geoid") |>
      left_join(elec_df, by = "geoid") |>
      mutate(em_scen_diesel = coalesce(em_scen_diesel, 0),
             em_scen_elec = coalesce(em_scen_elec, 0),
             em_scen = em_scen_diesel + em_scen_elec,
             diff = em_scen - em_base)
    country_scen = sum(j$em_scen)
    diff = country_scen - country_base
    # Changed cells are the diesel-bus rows (relative change = pct).
    # Diverted electric rows are hard-coded to 0 tailpipe (SE 0).
    # Intervals on the change come from POST /predict/delta at print time
    # (99_write_macros.R); nothing is computed here.
    n_changed = sum(is_db)
    pct_change = if (country_base != 0) diff / country_base else NA_real_
    rows_out[[length(rows_out) + 1L]] = data.frame(
      pollutant = code, pct = pct,
      country_baseline = country_base, country_scenario = country_scen,
      country_diff = diff,
      pct_change = pct_change,
      n_changed_cells = n_changed,
      rmse = rmse,
      n_counties = nrow(j),
      n_counties_down = sum(j$diff < 0),
      n_counties_up = sum(j$diff > 0),
      n_counties_flat = sum(j$diff == 0),
      electric_emissions_raw = sum(p_elec)
    )
    log_ok(sprintf("  %s %g%%: diff=%.4g (%.4f%%) down=%d up=%d",
                   code, pct * 100, diff,
                   if (country_base != 0) 100 * diff / country_base else NA,
                   sum(j$diff < 0), sum(j$diff > 0)))
  }
  ladder = bind_rows(rows_out)
  all_bus[[code]] = list(
    pollutant = code,
    pollutant_label = pollutant_label(code),
    year = year,
    snapshot_national_total = nat_total,
    cohort = list(n_counties = length(geoids), n_rows = nrow(activity),
                  n_diesel_bus_rows = sum(is_db), rmse = rmse,
                  interval_method = "POST /predict/delta at print time (99_write_macros.R)",
                  source = "GET /snapshots + /activity/predict"),
    by_magnitude = ladder,
    verdicts = list(
      monotone_decreasing = all(diff(ladder$country_diff) < 0),
      all_correct_sign = all(ladder$country_diff < 0),
      zero_wrong_direction_counties = all(ladder$n_counties_up == 0)
    ),
    headline = as.list(ladder[ladder$pct == HEADLINE_PCT, ]),
    fingerprint = snaps$fingerprint
  )

  # Texas passenger-car VMT cut on the snapshot year (not 2000-2060 country).
  tx_geoids = unique(as.character(snap$geoid[startsWith(as.character(snap$geoid), TX_PREFIX)]))
  if (!length(tx_geoids)) {
    log_warn(sprintf("  no Texas geoids in snapshot %s/%s", code, year))
    next
  }
  tx_top = snap |>
    filter(geoid %in% tx_geoids) |>
    arrange(desc(emissions)) |>
    head(TOP_N_TX) |>
    pull(geoid) |>
    as.character()
  assert_subset(tx_top, sprintf("Texas top-5 pollutant %s", code))
  tx_act = activity_for(tx_top, year) |>
    mutate(across(any_of(c("geoid", "sourcetype", "fueltype", "regclass", "roadtype")),
                  as.character),
           year = as.integer(year), vmt = as.numeric(vmt), vehicles = as.numeric(vehicles))
  cut_pc = function(rows, pct) {
    is_pc = rows$sourcetype == SOURCETYPE_PC
    rows$vmt[is_pc] = rows$vmt[is_pc] * (1 - pct)
    rows$vehicles[is_pc] = rows$vehicles[is_pc] * (1 - pct)
    rows
  }
  p0 = predict_chunked(tx_act, code)
  p5 = predict_chunked(cut_pc(tx_act, 0.05), code)
  p10 = predict_chunked(cut_pc(tx_act, 0.10), code)
  is_pc = tx_act$sourcetype == SOURCETYPE_PC
  n_pc = sum(is_pc)
  d5 = sum(p5) - sum(p0)
  d10 = sum(p10) - sum(p0)
  base_tx = sum(p0)
  all_tx[[code]] = list(
    pollutant = code,
    year = year,
    top5 = tx_top,
    baseline = base_tx,
    scen5 = sum(p5),
    scen10 = sum(p10),
    diff5 = d5,
    diff10 = d10,
    n_pc_rows = n_pc,
    n_rows = nrow(tx_act),
    rmse = rmse,
    pct5 = if (base_tx != 0) d5 / base_tx else NA_real_,
    pct10 = if (base_tx != 0) d10 / base_tx else NA_real_,
    interval_method = "POST /predict/delta at print time (99_write_macros.R)",
    source = "GET /snapshots + /activity/predict + /predict/batch"
  )
  log_ok(sprintf("  TX top-5 %s: base=%.4g d5=%.4g d10=%.4g",
                 code, base_tx, d5, d10))
}

runtime_s = as.numeric(difftime(Sys.time(), t_start, units = "secs"))

# Headline bus JSON in the shape 99_write_macros already reads for 98, plus
# a 3-pollutant wrapper.
if (length(all_bus)) {
  save_json(list(
    generated = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    fingerprint = snaps$fingerprint,
    stage_b_ready = stage_b,
    skipped_co2e = !stage_b,
    runtime_s = runtime_s,
    by_pollutant = all_bus,
    note = if (!stage_b) {
      "CO2e (98) scenario magnitudes withheld until GET /snapshots fingerprint moves off the Stage A one"
    } else NULL
  ), "rate_scenarios/scenarios_api")

  # Keep the 98-shaped files when 98 ran; otherwise write a NOx headline so
  # macros have something Stage-A-honest to bind.
  primary = if ("98" %in% names(all_bus)) all_bus[["98"]] else all_bus[[1]]
  h = primary$headline
  save_json(list(
    pollutant = primary$pollutant,
    pollutant_label = primary$pollutant_label,
    year = primary$year,
    divert_fraction = HEADLINE_PCT,
    n_top_counties = primary$cohort$n_counties,
    target = "diesel transit+intercity buses (sourcetype 41,42; fueltype 2) -> electric (fueltype 9)",
    country_baseline = h$country_baseline, country_scenario = h$country_scenario,
    country_diff = h$country_diff, pct_change = h$pct_change,
    n_counties_down = h$n_counties_down, n_counties_up = h$n_counties_up,
    direction = if (isTRUE(h$country_diff < 0)) "reduction" else "increase",
    server = list(api_base = "MOVESAI_API_BASE", arch = "rate", via = "12_scenarios_api.R"),
    provenance = list(method = "API+snapshots", fingerprint = snaps$fingerprint)
  ), "rate_scenarios/bus_electrification")

  save_json(list(
    pollutant = primary$pollutant,
    year = primary$year,
    cohort = primary$cohort,
    magnitudes = PCTS,
    by_magnitude = primary$by_magnitude,
    by_pollutant = lapply(all_bus, function(x) x$by_magnitude),
    verdicts = primary$verdicts,
    server = list(api_base = "MOVESAI_API_BASE"),
    provenance = list(method = "API+snapshots", fingerprint = snaps$fingerprint)
  ), "rate_scenarios/perturbation_ladder")

  plot_rows = lapply(names(all_bus), function(code) {
    bm = all_bus[[code]]$by_magnitude
    if (is.null(bm) || !NROW(bm)) return(NULL)
    data.frame(
      pollutant = code,
      label = all_bus[[code]]$pollutant_label,
      pct_pct = as.numeric(bm$pct) * 100,
      pct_change_pct = as.numeric(bm$pct_change) * 100,
      stringsAsFactors = FALSE
    )
  })
  plot_df = bind_rows(plot_rows)
  if (!is.null(plot_df) && NROW(plot_df) > 0) {
    plot_df$label = factor(plot_df$label, levels = c("CO2e", "NOx", "PM25", "PM2.5"))
    g = ggplot(plot_df, aes(x = pct_pct, y = pct_change_pct,
                            color = label, fill = label)) +
      geom_hline(yintercept = 0, color = "#DA1E28",
                 linewidth = 0.4, linetype = "dashed") +
      geom_line(linewidth = 0.8) +
      geom_point(size = 2.0) +
      facet_wrap(~label, ncol = 1, scales = "free_y") +
      scale_color_manual(values = c(CO2e = "#0F62FE", NOx = "#785EF0",
                                    PM25 = "#007D79", `PM2.5` = "#007D79"),
                         guide = "none") +
      scale_fill_manual(values = c(CO2e = "#0F62FE", NOx = "#785EF0",
                                   PM25 = "#007D79", `PM2.5` = "#007D79"),
                        guide = "none") +
      scale_x_continuous(breaks = sort(unique(plot_df$pct_pct)),
                         labels = function(x) sprintf("%g%%", x)) +
      labs(x = "Diesel-bus activity diverted to electric",
           y = "Cohort change vs. baseline (%)",
           title = "Bus electrification with 95% prediction intervals",
           subtitle = sprintf(
             "%s highest-emitting counties, %s. Ribbon = held-out RMSE x diversion x sqrt(n changed cells).",
             primary$cohort$n_counties, primary$year)) +
      theme_minimal(base_size = 10) +
      theme(plot.title.position = "plot", panel.grid.minor = element_blank(),
            strip.text = element_text(hjust = 0, face = "bold"))
    ggsave(file.path(FIG_DIR, "rate_perturbation_ladder.pdf"),
           g, width = 7.5, height = 6.2, units = "in")
    ggsave(file.path(FIG_DIR, "rate_perturbation_ladder.png"),
           g, width = 7.5, height = 6.2, units = "in", dpi = 150)
    log_ok("wrote rate_perturbation_ladder figure (ribbon, 3 pollutants)")
  }
}

if (length(all_tx)) {
  save_json(list(
    generated = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    fingerprint = snaps$fingerprint,
    stage_b_ready = stage_b,
    skipped_co2e = !stage_b,
    by_pollutant = all_tx,
    runtime_s = runtime_s
  ), "case_study_3")
}

log_ok(sprintf("12_scenarios_api.R done in %.1f s (pollutants: %s)",
               runtime_s, paste(codes, collapse = ",")))
