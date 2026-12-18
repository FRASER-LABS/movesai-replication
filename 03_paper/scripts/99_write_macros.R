# 03_paper/scripts/99_write_macros.R
#
# Read every 03_paper/data/<step>.json artifact and emit a single LaTeX file,
# _stats.tex, with a \newcommand for every \Stat* macro the manuscript expects
# (plus the _*_rows.tex table bodies).
#
# Copied from results/99_write_macros.R of the MOVESAI repo (commit d2b849c).
# Exception E2 of the replication plan: with MOVESAI_OFFLINE=1 (the only mode
# this package documents) nothing is fetched. The stored-results fingerprint,
# the model summaries, every served total and delta, the county map and the
# national intervals are read from the frozen files in 03_paper/data/ (see
# 00_setup.R, "Offline mode", and the OFFLINE branches below). Output goes to
# MOVESAI_OUT_DIR (default 03_paper/out), never over the frozen files.
# Without MOVESAI_OFFLINE=1 the script is the original, and needs the MOVESAI
# service (MOVESAI_API_BASE, MOVESAI_ML_API_KEY, MOVESAI_PUBLIC_SNAPSHOT_STORE).

.script_dir = local({
  a = grep("^--file=", commandArgs(FALSE), value = TRUE)
  if (length(a)) return(dirname(normalizePath(sub("^--file=", "", a[1]), winslash = "/")))
  for (d in c(file.path(getwd(), "03_paper", "scripts"), file.path(getwd(), "scripts"), getwd())) {
    if (file.exists(file.path(d, "00_setup.R"))) return(normalizePath(d, winslash = "/"))
  }
  stop("cannot find 03_paper/scripts; run with Rscript 03_paper/scripts/99_write_macros.R")
})
source(file.path(.script_dir, "00_setup.R"))

CONSUMED_JSON = new.env(parent = emptyenv())

read_json = function(name) {
  path = file.path(DATA_DIR, paste0(name, ".json"))
  if (!file.exists(path)) {
    log_warn(sprintf("missing artifact: %s", path))
    return(NULL)
  }
  obj = jsonlite::fromJSON(path, simplifyVector = TRUE)
  rel = file.path("results", "data", paste0(name, ".json"))
  fp = obj$fingerprint %||% obj$split$fingerprint %||%
    obj$meta$fingerprint %||% NA_character_
  CONSUMED_JSON[[rel]] = list(
    path = rel,
    source_url_pattern = "disk JSON consumed by 99_write_macros.R",
    image = SERVING_IMAGE,
    fingerprint = as.character(fp)[1],
    generated_at = as.character(obj$generated_at %||% obj$generated %||% NA_character_)[1],
    live_this_run = FALSE
  )
  obj
}

# Define a control sequence whose name contains digits via \csname...\endcsname.
# Required because TeX command names can only contain letters; a name like
# "StatMAE@98" can only be defined / called through \csname.
csname_def = function(name, value) {
  sprintf("\\expandafter\\def\\csname %s\\endcsname{%s}", name, value)
}

ds = read_json("data_summary")
mp = read_json("model_performance")
ls_ = read_json("listing")
case1 = read_json("case_study_1")
case2 = read_json("case_study_2")
case3 = read_json("case_study_3")

stopifnot(!is.null(ds), !is.null(mp), !is.null(ls_), !is.null(case1))

cmds = character(0)
CALIB_HI = 1.05   # upper edge of the preset totals range (MvsCalibHi)

# Reproducible ledger of every interval the paper prints.
# Raw values in US tons stay here (fields end in _tons); tables show the display string.
# RMSE / SE come from GET /model/summary performance on :v24 (P39).
paper_intervals = list(
  generated = format(Sys.time(), tz = "UTC", "%Y-%m-%dT%H:%M:%SZ"),
  unit_policy = "US tons per year, as the API serves them. Prose and tables: CO2e thousand US tons 1 dp (national million US tons 1 dp), NOx US tons 0 dp, PM2.5 US tons 1 dp, percent 1 dp; decimals rise only when rounding would make an interval that excludes zero touch it. 1 US ton = 0.90718474 metric tons.",
  source = paste("ML API image", SERVING_IMAGE, "-- POST /predict/batch se=true (h95_sum)",
                 "and POST /predict/delta (h95_delta_sum, h95_pct)"),
  method = list(
    band_method = MVS_BAND_METHOD,
    rule = paste(
      "Every interval is estimate +/- a served half-width; the paper does no",
      "interval arithmetic. Totals: served h95_sum. Changes and percent",
      "changes: served /predict/delta totals. National series: one",
      "/predict/batch call per chunk of rows over every county; chunk h95_sum",
      "values pool by root sum of squares, which is the served formula over",
      "all rows. A response with any other band_method stops the run."),
    decline_2000_2060 = "point estimate only (no served interval for a ratio of two years)"
  ),
  claims = list()
)
add_interval = function(...) {
  rec = list(...)
  paper_intervals$claims[[length(paper_intervals$claims) + 1]] <<- rec
  invisible(rec)
}

# Held-out cell RMSE and per-stratum tables from the live API (P34 / P39).
# Display CIs ignore stored ci_* in case-study / ladder
# artifacts (those used sqrt(n)).
mvs = read_json("rate_validation_all")
if (is.null(mvs)) mvs = read_json("rate_validation_3pol")

mvs_provenance_reset()
LIVE_API_OK = TRUE
tryCatch(mvs_assert_pollutant_path(), error = function(e) {
  LIVE_API_OK <<- FALSE
  log_warn(sprintf("D-033 /model/summary live path failed: %s",
                   conditionMessage(e)))
})
snaps = tryCatch(mvs_snapshots(), error = function(e) {
  LIVE_API_OK <<- FALSE
  log_warn(sprintf("GET /snapshots failed: %s", conditionMessage(e)))
  NULL
})
SNAPSHOT_FP = if (!is.null(snaps)) {
  as.character(snaps$fingerprint)[1]
} else {
  mvs_health_snapshot_fp()
}
log_ok(sprintf("snapshots fingerprint=%s image=%s live_api=%s",
               SNAPSHOT_FP, SERVING_IMAGE, LIVE_API_OK))

SERVED_SUMMARIES = new.env(parent = emptyenv())
SERVED_PERF = new.env(parent = emptyenv())
SERVED_DIR = file.path(DATA_DIR, "served")
dir.create(SERVED_DIR, recursive = TRUE, showWarnings = FALSE)

fetch_codes = unique(c(TABLE2_POLLUTANTS, "98", "3", "110", ALL_POLLUTANTS))
for (code in fetch_codes) {
  s = if (isTRUE(LIVE_API_OK)) {
    tryCatch(mvs_served_summary(code), error = function(e) NULL)
  } else {
    NULL
  }
  live_this = !is.null(s)
  if (is.null(s)) {
    disk = file.path(SERVED_DIR, paste0("summary_", code, ".json"))
    if (!file.exists(disk)) {
      stop(sprintf("STOP: no live /model/summary and no cache for %s", code))
    }
    s = jsonlite::fromJSON(disk, simplifyVector = TRUE)
    s$performance = mvs_as_perf_tbl(s$performance, code)
    log_warn(sprintf("using cached summary_%s.json (live fetch failed)", code))
    LIVE_API_OK = FALSE
  } else {
    save_json(s, file.path("served", paste0("summary_", code)))
  }
  SERVED_SUMMARIES[[code]] = s
  SERVED_PERF[[code]] = s$performance
  CONSUMED_JSON[[sprintf("results/data/served/summary_%s.json", code)]] = list(
    path = sprintf("results/data/served/summary_%s.json", code),
    source_url_pattern = "GET /model/summary?pollutant=<code>",
    image = SERVING_IMAGE,
    fingerprint = as.character(mvs_unbox(s$performance_meta$split_fingerprint))[1],
    generated_at = as.character(mvs_unbox(s$performance_meta$generated_at))[1],
    live_this_run = live_this
  )
}

paper_intervals$predict_batch_se = list()
for (code in c("98", "3", "110")) {
  ent = CONSUMED_JSON[[sprintf("results/data/served/summary_%s.json", code)]]
  if (is.null(ent) || !isTRUE(ent$live_this_run)) {
    stop(sprintf("STOP: no live /model/summary for %s -- every printed interval is served (P53)", code))
  }
}
ex_rec = if (MOVESAI_OFFLINE) {
  # OFFLINE: the served total of the five GET /predict/example rows, frozen.
  mvs_frozen_total("example rows (GET /predict/example)")
} else {
  example_rows = dplyr::bind_rows(lapply(mvs_example_rows(), as.data.frame))
  mvs_served_total(example_rows, "98", "example rows (GET /predict/example)")
}
paper_intervals$predict_batch_se = ex_rec
log_ok(sprintf("POST /predict/batch se=true (example) -> h95_sum=%s band=%s",
               ex_rec$h95_sum, ex_rec$band_method))

# Served band table identity (cache key for the national series).
BAND_TAG = as.character(mvs_unbox(
  SERVED_SUMMARIES[["98"]]$performance_meta$generated_at %||% NA_character_))[1]
for (code in c("98", "3", "110")) {
  mvs_assert_band_method(SERVED_SUMMARIES[[code]]$performance_meta$band_method,
                         sprintf("GET /model/summary?pollutant=%s", code))
}

# Tompkins (1 geoid): served h95_sum on that county's activity rows, and one
# served call per source type for the by-source table.
SERVED_TOTAL = new.env(parent = emptyenv())
tompkins_geoid = as.character(case1$geoid %||% "36109")[1]
tompkins_year = as.integer(case1$year %||% 2026L)[1]
log_step(sprintf("Tompkins %s %s -- served h95_sum", tompkins_geoid, tompkins_year))
if (MOVESAI_OFFLINE) {
  # OFFLINE: no detail rows; the frozen records carry the totals and the source
  # types they were made for. mvs_served_total() ignores the rows offline.
  tompkins_act = data.frame(
    geoid = tompkins_geoid,
    sourcetype = mvs_frozen_tompkins_sourcetypes(tompkins_geoid, "98"),
    stringsAsFactors = FALSE)
  n_geoids_nat = NA_integer_
} else {
  detail_98 = mvs_snapshot_detail_all("98", tompkins_year)
  tompkins_act = detail_98[detail_98$geoid == tompkins_geoid, , drop = FALSE]
  if (!nrow(tompkins_act)) {
    stop(sprintf("STOP: snapshot detail has no rows for %s", tompkins_geoid))
  }
  n_geoids_nat = length(unique(as.character(detail_98$geoid)))
}
for (code in c("98", "3", "110")) {
  SERVED_TOTAL[[paste0("tompkins_", code)]] = mvs_served_total(
    tompkins_act, code, sprintf("Tompkins %s %s total", tompkins_geoid, code))
  for (st in sort(unique(as.character(tompkins_act$sourcetype)))) {
    SERVED_TOTAL[[sprintf("tompkins_%s_%s", code, st)]] = mvs_served_total(
      tompkins_act[as.character(tompkins_act$sourcetype) == st, , drop = FALSE],
      code, sprintf("Tompkins %s %s sourcetype %s", tompkins_geoid, code, st))
  }
  log_ok(sprintf("Tompkins %s h95_sum=%s n=%d",
                 code, SERVED_TOTAL[[paste0("tompkins_", code)]]$h95_sum,
                 SERVED_TOTAL[[paste0("tompkins_", code)]]$n_rows))
}

served_rec = function(key) {
  rec = SERVED_TOTAL[[key]]
  if (is.null(rec) || !is.finite(rec$h95_sum)) stop(sprintf("STOP: no served interval for %s", key))
  rec
}
# est +/- the served half-width (nothing else is computed here).
served_bounds = function(est, h) {
  est = as.numeric(est)[1]; h = as.numeric(h)[1]
  list(est = est, h95 = h, ci_lo = est - h, ci_hi = est + h)
}

# Scenario changes (Texas passenger-car cut, bus electrification ladder):
# POST /predict/delta on the same rows 12_scenarios_api.R predicts
# (GET /activity/predict for the cohort, one year). The baseline side is every
# cohort row, so the served percent is against the cohort baseline 12 prints.
# Rows are sent exactly as 12 predicts them (a diesel row cut to zero activity
# stays on the scenario side); new electric rows that share a key with an
# existing electric row are added into it (one row per key, as /predict/delta
# requires).
SERVED_DELTA = new.env(parent = emptyenv())
delta_rel_gap = function(served, printed) {
  printed = as.numeric(printed)[1]
  if (!is.finite(printed) || printed == 0) return(NA_real_)
  abs(as.numeric(served)[1] - printed) / abs(printed)
}
check_delta_center = function(rec, printed, label) {
  gap = delta_rel_gap(rec$delta_total, printed)
  rec$printed_estimate = as.numeric(printed)[1]
  rec$served_vs_printed_rel = gap
  # 12's per-row predictions arrived at plumber's 4 decimal places, so its
  # printed change can sit up to 5e-5 tons per row away from the served one.
  tol_abs = max(1e-6 * abs(as.numeric(printed)[1]),
                1e-4 * (rec$n_rows_baseline + rec$n_rows_scenario))
  rec$served_vs_printed_abs = abs(rec$delta_total - as.numeric(printed)[1])
  if (is.finite(gap) && rec$served_vs_printed_abs > tol_abs) {
    stop(sprintf(paste(
      "STOP: %s: served delta_total %.10g differs from the printed change %.10g",
      "(rel %.3g) -- the delta rows are not the rows 12_scenarios_api.R predicted"),
      label, rec$delta_total, printed, gap))
  }
  rec
}
merge_keys = function(df) {
  df |>
    dplyr::group_by(.data$geoid, .data$year, .data$sourcetype, .data$fueltype,
                    .data$regclass, .data$roadtype) |>
    dplyr::summarise(vmt = sum(.data$vmt), vehicles = sum(.data$vehicles),
                     .groups = "drop")
}
# Cohort activity rows from the published snapshot detail for that year (the
# activity the snapshot totals are built from; pollutant-independent).
cohort_rows = function(geoids, year) {
  d = mvs_snapshot_detail_all("98", as.integer(year))
  out = mvs_request_rows(d[as.character(d$geoid) %in% as.character(geoids), , drop = FALSE])
  if (length(unique(out$geoid)) != length(unique(geoids))) {
    stop(sprintf("STOP: snapshot detail %s lacks some cohort geoids", year))
  }
  out
}

if (MOVESAI_OFFLINE) {
  # OFFLINE: the served deltas of the 2026-12-15 run (paper_intervals.json),
  # already checked against the printed changes when they were made.
  for (k in names(mvs_frozen_records()$by_key)) SERVED_DELTA[[k]] = mvs_frozen_records()$by_key[[k]]
}
if (!MOVESAI_OFFLINE && !is.null(case3$by_pollutant)) {
  for (p in names(case3$by_pollutant)) {
    rec = case3$by_pollutant[[p]]
    act = cohort_rows(rec$top5, rec$year)
    is_pc = act$sourcetype == "21"
    for (cut in c(5L, 10L)) {
      scen = act
      scen$vmt[is_pc] = scen$vmt[is_pc] * (1 - cut / 100)
      scen$vehicles[is_pc] = scen$vehicles[is_pc] * (1 - cut / 100)
      lab = sprintf("Texas top-5 passenger-car cut %d%% %s", cut, p)
      d = mvs_served_delta(act, scen, p, lab)
      SERVED_DELTA[[sprintf("tx_%s_%d", p, cut)]] = check_delta_center(
        d, rec[[paste0("diff", cut)]], lab)
    }
  }
}
ladder_in = read_json("rate_scenarios/perturbation_ladder")
if (!MOVESAI_OFFLINE && !is.null(ladder_in) && !is.null(ladder_in$by_pollutant)) {
  for (p in names(ladder_in$by_pollutant)) {
    lad_p = as.data.frame(ladder_in$by_pollutant[[p]])
    yr = as.integer(ladder_in$year %||% 2026L)
    snap = mvs_snapshot(p, yr)
    geoids = as.character((snap |> dplyr::arrange(dplyr::desc(.data$emissions)) |>
                             utils::head(as.integer(ladder_in$cohort$n_counties %||% 50L)))$geoid)
    act = cohort_rows(geoids, yr)
    is_db = act$sourcetype %in% c("41", "42") & act$fueltype == "2"
    for (i in seq_len(nrow(lad_p))) {
      pct = as.numeric(lad_p$pct[i])
      scen = act
      scen$vmt[is_db] = scen$vmt[is_db] * (1 - pct)
      scen$vehicles[is_db] = scen$vehicles[is_db] * (1 - pct)
      elec = act[is_db, , drop = FALSE]
      elec$fueltype = "9"
      elec$vmt = elec$vmt * pct
      elec$vehicles = elec$vehicles * pct
      scen = merge_keys(rbind(scen, elec))
      key = as.integer(round(pct * 100))
      lab = sprintf("bus ladder %d%% electric %s", key, p)
      d = mvs_served_delta(act, scen, p, lab)
      SERVED_DELTA[[sprintf("bus_%s_%d", p, key)]] = check_delta_center(
        d, lad_p$country_diff[i], lab)
    }
  }
}
served_delta = function(key) {
  rec = SERVED_DELTA[[key]]
  if (is.null(rec)) stop(sprintf("STOP: no served /predict/delta for %s", key))
  rec
}
# est +/- served half-width, tons and percent (percent bounds as fractions).
delta_bounds = function(key, est, pest) {
  d = served_delta(key)
  est = as.numeric(est)[1]; pest = as.numeric(pest)[1]
  list(est = est, h95 = d$h95_delta_sum, ci_lo = est - d$h95_delta_sum,
       ci_hi = est + d$h95_delta_sum,
       pct = list(estimate = pest, h95 = d$h95_pct,
                  ci_lo = pest - d$h95_pct, ci_hi = pest + d$h95_pct),
       served = d)
}

# The rate_v2 validation block of /model/summary carries no r2/mae/rmse; those come
# from the promoted report (mvs_rate_v2_val), which has already been checked against
# the served heldout_cell row (same MAE, same n).
served_val = function(p, field) {
  s = SERVED_SUMMARIES[[as.character(p)[1]]]
  if (is.null(s)) return(NA_real_)
  v = suppressWarnings(as.numeric(mvs_unbox(s$validation[[field]]))[1])
  if (is.finite(v)) return(v)
  blk = tryCatch(mvs_rate_v2_val(as.character(p)[1], s), error = function(e) NULL)
  if (is.null(blk) || is.null(blk[[field]])) return(NA_real_)
  suppressWarnings(as.numeric(blk[[field]])[1])
}

served_meta = function(p, field) {
  s = SERVED_SUMMARIES[[as.character(p)[1]]]
  if (is.null(s)) return(NA_character_)
  as.character(mvs_unbox(s$performance_meta[[field]]))[1]
}

heldout_rmse = function(p) {
  r = served_val(p, "rmse")
  if (is.finite(r)) return(r)
  stop(sprintf("STOP: heldout_rmse(%s) is null on /model/summary", p))
}

fmt_rmse_tons = function(x) {
  x = as.numeric(x)[1]
  if (!is.finite(x)) return("--")
  if (x == 0) return("0")
  mag = floor(log10(abs(x)))
  dp = max(2L, 3L - 1L - mag)
  dp = min(dp, 8L)
  formatC(x, format = "f", digits = dp, big.mark = "\\,")
}

STRATUM_N_FLOOR = 10000L
STRATUM_CACHE = new.env(parent = emptyenv())

parse_stratum_ids = function(key) {
  key = as.character(key)[1]
  tail = sub("^[^|]*\\|", "", key)
  if (identical(tail, key)) return(key)
  strsplit(tail, "[xX]", perl = TRUE)[[1]]
}

load_stratum_tbl = function(pollutant, grain) {
  p = as.character(pollutant)[1]
  grain = as.character(grain)[1]
  if (identical(grain, "overall")) grain = "heldout_cell"
  cache_key = paste(p, grain, sep = "/")
  if (exists(cache_key, envir = STRATUM_CACHE, inherits = FALSE)) {
    return(get(cache_key, envir = STRATUM_CACHE, inherits = FALSE))
  }
  perf = SERVED_PERF[[p]]
  if (is.null(perf) || !nrow(perf)) {
    assign(cache_key, NULL, envir = STRATUM_CACHE)
    return(NULL)
  }
  out = perf[perf$grain == grain, , drop = FALSE]
  if (!nrow(out)) {
    assign(cache_key, NULL, envir = STRATUM_CACHE)
    return(NULL)
  }
  out$strata_key = as.character(out$strata)
  assign(cache_key, out, envir = STRATUM_CACHE)
  out
}

lookup_stratum_rmse = function(pollutant, grain, ids = NULL) {
  tbl = load_stratum_tbl(pollutant, grain)
  if (is.null(tbl) || !nrow(tbl)) return(NA_real_)
  if (identical(grain, "overall") || identical(grain, "heldout_cell")) {
    return(as.numeric(tbl$rmse[1]))
  }
  ids = as.character(ids)
  needle = paste(ids, collapse = "x")
  keys = as.character(tbl$strata_key)
  tails = sub("^[^|]*\\|", "", keys)
  hit = tbl[tails == needle | keys == needle, , drop = FALSE]
  if (!nrow(hit)) return(NA_real_)
  as.numeric(hit$rmse[1])
}

overall_stratum_rmse = function(p) {
  r = lookup_stratum_rmse(p, "overall")
  if (is.finite(r)) return(r)
  heldout_rmse(p)
}

source_stratum_rmse = function(p, sourcetype) {
  r = lookup_stratum_rmse(p, "sourcetype", sourcetype)
  if (is.finite(r)) return(r)
  overall_stratum_rmse(p)
}

ftxst_stratum_rmse = function(p, fueltype, sourcetype) {
  lookup_stratum_rmse(
    p, "fueltype_x_sourcetype",
    c(as.character(fueltype)[1], as.character(sourcetype)[1]))
}


# Banner ---------------------------------------------------------------------
cmds = c(cmds,
         "% Auto-generated by movesai/results/99_write_macros.R",
         sprintf("%% Generated: %s", format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z")),
         "")

# Data section ---------------------------------------------------------------
cmds = c(cmds,
  "% --- Data section ---",
  newcmd("StatNCounties",                 fmt_int(ds$N_counties)),
  newcmd("StatNStates",                   fmt_int(ds$N_states)),
  newcmd("StatYearMin",                   fmt_year(ds$year_min)),
  newcmd("StatYearMax",                   fmt_year(ds$year_max)),
  newcmd("StatNYears",                    fmt_int(ds$N_years)),
  newcmd("StatRowsPerCountyYearPollutant", fmt_int(ds$rows_per_county_year_pollutant)),
  newcmd("StatNStrata",                   fmt_int(ds$N_strata)),
  newcmd("StatTotalCells",                fmt_int(ds$total_cells)),
  "")

# Table 2: MAE / RMSE per pollutant ----------------------------------------
# Manuscript uses `\StatMAE{98}` and `\StatRMSE{98}` — a parametrized macro
# that looks up the value via \csname StatMAE@<p>\endcsname. Define the
# dispatcher commands once, then drop one csname_def per pollutant.
cmds = c(cmds,
  "% --- Table 2: validation MAE / RMSE per pollutant ---",
  "\\newcommand{\\StatMAE}[1]{\\csname StatMAE@#1\\endcsname}",
  "\\newcommand{\\StatRMSE}[1]{\\csname StatRMSE@#1\\endcsname}")
by_p = mp$by_pollutant
for (p in TABLE2_POLLUTANTS) {
  row = by_p[by_p$pollutant == p, ]
  mae_v = served_val(p, "mae")
  rmse_v = served_val(p, "rmse")
  if (!is.finite(mae_v) || !is.finite(rmse_v)) {
    stop(sprintf("STOP: StatMAE/StatRMSE missing for pollutant %s on /model/summary", p))
  }
  mae_s  = if (abs(mae_v)  < 1) fmt_real(mae_v,  3)
            else fmt_dec(mae_v,  2)
  rmse_s = if (abs(rmse_v) < 1) fmt_real(rmse_v, 3)
            else fmt_dec(rmse_v, 2)
  cmds = c(cmds,
    csname_def(paste0("StatMAE@",  p), mae_s),
    csname_def(paste0("StatRMSE@", p), rmse_s))
}
cmds = c(cmds, "")

# Listing block --------------------------------------------------------------
cmds = c(cmds,
  "% --- Listing block (Tompkins County PM2.5) ---",
  newcmd("StatListingGeoid",      ls_$geoid),
  newcmd("StatListingYear",       fmt_year(ls_$year)),
  newcmd("StatListingEmissions",  fmt_dec(ls_$emissions_pm25, 2)),
  newcmd("StatListingVehicles",   fmt_int(ls_$vehicles)),
  newcmd("StatListingVMT",        fmt_int(ls_$vmt)),
  "")

# Table-style helpers (paper design scheme: pills, tints, no raw HTML colours) --
# Heatmap shade: a blend of the mvsBlue palette token with white, capped at 45%.
mvs_tint = function(intensity) {
  if (!is.finite(intensity) || intensity < 0) intensity = 0
  if (intensity > 1) intensity = 1
  sprintf("mvsBlue!%d", as.integer(round(intensity * 45)))
}
# Pollutant pill for the three headline pollutants (macros live in pills_macros.tex).
mvs_poll_pill = function(p) {
  switch(as.character(p),
         "98" = "\\PillCOtwoe", "3" = "\\PillNOx", "110" = "\\PillPMtwofive",
         sprintf("\\mvsPill{neutral}{%s}", as.character(p)))
}
# An interval that includes zero is flagged, decided here per row from lo/hi.
mvs_zero_flag = function(lo, hi) {
  lo = as.numeric(lo)[1]; hi = as.numeric(hi)[1]
  if (is.finite(lo) && is.finite(hi) && lo <= 0 && hi >= 0)
    "\\mvsPill{neutral}{not distinguishable from zero}" else ""
}
mvs_ci_cell = function(txt, lo, hi) {
  flag = mvs_zero_flag(lo, hi)
  if (nzchar(flag))
    sprintf("\\begin{tabular}[c]{@{}r@{}}%s\\\\%s\\end{tabular}", txt, flag) else txt
}

# Table number rule (Tim 2026-10-01: few significant digits, the scale the
# reader thinks in). Same rule as figures 6a/7 (figures/src/fig_q6c_texas.html):
#   CO2e   thousand US tons, 1 decimal   (national table: million US tons)
#   NOx    US tons, 0 decimals
#   PM2.5  US tons, 1 decimal
#   percent 1 decimal
# Estimate and interval share decimals; a pollutant's decimals go up only if
# rounding would make an interval that excludes zero touch or cross zero (or
# print as a single repeated number). Units live in the table header, not the
# cells; minus signs are true minus signs; no negative zero. Display only: the
# unrounded values feed the interval JSON and the prose macros untouched.
MVS_TBL_SPEC = list(
  "98"  = list(div = 1e3, dp = 1L),
  "3"   = list(div = 1,   dp = 0L),
  "110" = list(div = 1,   dp = 1L))
mvs_tbl_spec = function(p, div = NULL) {
  s = MVS_TBL_SPEC[[as.character(p)[1]]]
  if (is.null(s)) s = list(div = 1, dp = 1L)
  if (!is.null(div)) s$div = div
  s
}
# Fixed decimals, \, thousands separator, $-$ minus, never "-0.0".
mvs_fx = function(v, dp) {
  v = as.numeric(v)[1]
  if (!is.finite(v)) return("--")
  s = formatC(abs(v), format = "f", digits = dp, big.mark = "\\,")
  if (v < 0 && grepl("[1-9]", s)) paste0("$-$", s) else s
}
# Smallest dp >= base at which every interval (list of c(lo, hi)) that
# excludes zero still excludes it after rounding, and no interval prints the
# same number at both ends.
mvs_honest_dp = function(ivs, base) {
  ivs = Filter(function(iv) all(is.finite(iv)), ivs)
  for (dp in seq.int(base, base + 5L)) {
    ok = vapply(ivs, function(iv) {
      lo = as.numeric(sprintf("%.*f", dp, iv[1]))
      hi = as.numeric(sprintf("%.*f", dp, iv[2]))
      if (iv[1] <= 0 && iv[2] >= 0) return(TRUE)
      sign_ok = if (iv[2] < 0) hi < 0 else lo > 0
      sign_ok && (lo != hi || iv[1] == iv[2])
    }, logical(1))
    if (all(ok)) return(dp)
  }
  base + 5L
}
mvs_fx_ci = function(lo, hi, dp) {
  if (!is.finite(as.numeric(lo)[1]) || !is.finite(as.numeric(hi)[1])) return("--")
  sprintf("[%s, %s]", mvs_fx(lo, dp), mvs_fx(hi, dp))
}
# Sentence-case a MOVES source-type name, ID dropped: "Passenger Truck (31)"
# -> "Passenger truck".
mvs_sentence_name = function(nm) {
  nm = trimws(gsub("\\s*\\([0-9]+\\)\\s*$", "", as.character(nm)[1]))
  if (!nzchar(nm)) return(nm)
  nm = tolower(nm)
  paste0(toupper(substr(nm, 1, 1)), substring(nm, 2))
}
# Decimals for a pollutant across a table: `rows` is a list of
# list(lo, hi[, plo, phi]) in raw units (tons; percent bounds as fractions).
mvs_tbl_dp = function(p, rows, div = NULL) {
  sp = mvs_tbl_spec(p, div)
  mvs_honest_dp(lapply(rows, function(r) c(r$lo, r$hi) / sp$div), sp$dp)
}
mvs_pct_dp = function(rows, base = 1L) {
  mvs_honest_dp(lapply(rows, function(r) c(r$plo, r$phi) * 100), base)
}

# Prose number rule (Tim's table rule, reviewer items 8 and 11): the prose
# macros print the table's scale and decimals with the unit spelled out, true
# minus signs, and the honest-dp guard. Estimate and interval share decimals.
mvs_prose_spec = function(p, div = NULL) {
  sp = mvs_tbl_spec(p, div)
  sp$unit = if (sp$div == 1e6) "million~US~tons" else
    if (sp$div == 1e3) "thousand~US~tons" else "US~tons"
  sp
}
mvs_prose_dp = function(p, lo, hi, div = NULL) {
  sp = mvs_prose_spec(p, div)
  mvs_honest_dp(list(c(lo, hi) / sp$div), sp$dp)
}
mvs_prose_qty = function(x, p, div = NULL, dp = NULL) {
  sp = mvs_prose_spec(p, div)
  if (is.null(dp)) dp = sp$dp
  v = as.numeric(x)[1]
  if (!is.finite(v)) return("--")
  sprintf("%s~%s", mvs_fx(v / sp$div, dp), sp$unit)
}
mvs_prose_ci = function(lo, hi, p, div = NULL, dp = NULL) {
  sp = mvs_prose_spec(p, div)
  if (is.null(dp)) dp = mvs_prose_dp(p, lo, hi, div)
  rng = mvs_fx_ci(as.numeric(lo)[1] / sp$div, as.numeric(hi)[1] / sp$div, dp)
  if (identical(rng, "--")) return("--")
  sprintf("%s~%s", rng, sp$unit)
}
# Percent interval (bounds as fractions), number only; base 1 dp.
mvs_prose_pct_ci = function(lo, hi, base = 1L) {
  dp = mvs_honest_dp(list(c(lo, hi) * 100), base)
  mvs_fx_ci(as.numeric(lo)[1] * 100, as.numeric(hi)[1] * 100, dp)
}

# Case Study 1 (Tompkins) -- three headline pollutants + CIs ---------------
if (!is.null(case1$by_pollutant)) {
  cmds = c(cmds,
    "% --- Case Study 1 (Tompkins County, three pollutants + 95% CI) ---",
    newcmd("StatCaseOneGeoid", case1$geoid),
    newcmd("StatCaseOneYear",  fmt_year(case1$year)),
    "\\newcommand{\\StatCaseOneTotal}[1]{\\csname StatCaseOneTotal@#1\\endcsname}",
    "\\newcommand{\\StatCaseOneCi}[1]{\\csname StatCaseOneCi@#1\\endcsname}",
    "\\newcommand{\\StatCaseOneTop}[1]{\\csname StatCaseOneTop@#1\\endcsname}",
    "\\newcommand{\\StatCaseOneCiCell}[1]{\\csname StatCaseOneCiCell@#1\\endcsname}",
    "\\newcommand{\\StatCaseOneTotalCell}[1]{\\csname StatCaseOneTotalCell@#1\\endcsname}",
    "\\newcommand{\\StatCaseOneTopShare}[1]{\\csname StatCaseOneTopShare@#1\\endcsname}")
  moves_lbl = mvs_moves_labels()
  for (p in c("98", "3", "110")) {
    rec = case1$by_pollutant[[p]]
    if (is.null(rec)) next
    srv = served_rec(paste0("tompkins_", p))
    ci = served_bounds(rec$total, srv$h95_sum)
    c1_dp = mvs_prose_dp(p, ci$ci_lo, ci$ci_hi)
    top_code = as.character(rec$top_sourcetype %||% "")[1]
    top_nm = mvs_id_with_name("sourcetype", top_code, moves_lbl)
    if (identical(top_nm, sprintf("(%s)", top_code))) {
      fb = rec$top_sourcetype_name %||% rec$top_sourcetype
      top_nm = if (!is.null(fb) && nzchar(as.character(fb)[1])) {
        sprintf("%s (%s)", fb, top_code)
      } else top_nm
    }
    # Table cell: sentence case, no EPA id ("Passenger truck").
    top_nm = mvs_sentence_name(top_nm)
    t1_dp = mvs_tbl_dp(p, list(list(lo = ci$ci_lo, hi = ci$ci_hi)))
    t1_div = mvs_tbl_spec(p)$div
    cmds = c(cmds,
      csname_def(paste0("StatCaseOneTotal@", p), mvs_prose_qty(rec$total, p, dp = c1_dp)),
      csname_def(paste0("StatCaseOneCi@", p),
                 mvs_prose_ci(ci$ci_lo, ci$ci_hi, p, dp = c1_dp)),
      # Table cells (prose keeps StatCaseOneTotal / StatCaseOneCi above): the
      # unit is in the table header, so cells carry the number only.
      csname_def(paste0("StatCaseOneTotalCell@", p),
                 mvs_fx(as.numeric(rec$total)[1] / t1_div, t1_dp)),
      csname_def(paste0("StatCaseOneCiCell@", p),
                 mvs_ci_cell(mvs_fx_ci(ci$ci_lo / t1_div, ci$ci_hi / t1_div, t1_dp),
                             ci$ci_lo, ci$ci_hi)),
      csname_def(paste0("StatCaseOneTop@", p), top_nm),
      csname_def(paste0("StatCaseOneTopShare@", p), fmt_dec(as.numeric(rec$top_sourcetype_share) * 100, 1)))
    add_interval(
      id = paste0("tompkins_total_", p), kind = "total",
      pollutant = p, geoid = case1$geoid, year = case1$year,
      estimate_tons = as.numeric(rec$total)[1], h95_tons = srv$h95_sum,
      ci_lo_tons = ci$ci_lo, ci_hi_tons = ci$ci_hi,
      served = srv,
      display = mvs_prose_qty(rec$total, p, dp = c1_dp),
      display_ci = mvs_prose_ci(ci$ci_lo, ci$ci_hi, p, dp = c1_dp))
  }
  cmds = c(cmds, "")
}

# Case Study 2 ---------------------------------------------------------------
if (!is.null(case2)) {
  cmds = c(cmds, "% --- Case Study 2 (national bus electrification) ---",
    newcmd("StatBusStudyYear",      fmt_year(case2$year)),
    newcmd("StatBusTargetCounties", fmt_int(case2$n_top_counties)),
    "\\newcommand{\\StatBusBaseline}[1]{\\csname StatBusBaseline@#1\\endcsname}",
    "\\newcommand{\\StatBusScenario}[1]{\\csname StatBusScenario@#1\\endcsname}",
    "\\newcommand{\\StatBusDiff}[1]{\\csname StatBusDiff@#1\\endcsname}",
    "\\newcommand{\\StatBusPct}[1]{\\csname StatBusPct@#1\\endcsname}",
    "\\newcommand{\\StatBusPctCell}[1]{\\csname StatBusPctCell@#1\\endcsname}",
    "\\newcommand{\\StatBusP}[1]{\\csname StatBusP@#1\\endcsname}")
  bp = case2$by_pollutant
  # Heatmap intensity normalizer (compute over the Table 2 set so the
  # main-text Table 4 has a consistent visual scale).
  ibm_blue_tint = function(intensity) mvs_tint(intensity)
  pct_abs_t2 = abs(bp$country_pct_change[bp$pollutant %in% TABLE2_POLLUTANTS])
  max_pct_t2 = if (length(pct_abs_t2) && max(pct_abs_t2, na.rm = TRUE) > 0) {
    max(pct_abs_t2, na.rm = TRUE)
  } else 1
  for (p in TABLE2_POLLUTANTS) {
    row = bp[bp$pollutant == p, ]
    if (nrow(row) == 0) {
      log_warn(sprintf("missing case2 row for pollutant %s", p))
      next
    }
    s1   = row$country_baseline[1]
    s2   = row$country_scenario[1]
    diff = row$country_diff[1]
    pct  = row$country_pct_change[1] * 100
    pv   = row$top_p_value[1]
    tint = ibm_blue_tint(abs(row$country_pct_change[1]) / max_pct_t2)
    cmds = c(cmds,
      csname_def(paste0("StatBusBaseline@", p), fmt_int(s1)),
      csname_def(paste0("StatBusScenario@", p), fmt_int(s2)),
      csname_def(paste0("StatBusDiff@",     p), fmt_int(diff)),
      csname_def(paste0("StatBusPct@",      p), fmt_dec(pct, 3)),
      csname_def(paste0("StatBusPctCell@",  p),
                 sprintf("\\cellcolor{%s} %s", tint, fmt_dec(pct, 3))),
      csname_def(paste0("StatBusP@",        p), fmt_pvalue(pv)))
  }
  cmds = c(cmds, "")
}

# Case Study 3 ---------------------------------------------------------------
# Two shapes: the legacy 61-year local run (`scenarios$vmt5pct`) and the
# P34 API run (`by_pollutant` from 12_scenarios_api.R — top-5 TX, one year).
tx_from_api = !is.null(case3$by_pollutant)
if (!is.null(case3) && (tx_from_api || !is.null(case3$scenarios$vmt5pct))) {
  cmds = c(cmds, "% --- Case Study 3 (Texas passenger-car VMT cut) ---",
    "\\newcommand{\\StatTxVmtMeanDiff}[1]{\\csname StatTxVmtMeanDiff@#1\\endcsname}",
    "\\newcommand{\\StatTxVmtMeanDiffCell}[1]{\\csname StatTxVmtMeanDiffCell@#1\\endcsname}",
    "\\newcommand{\\StatTxVmtCumulativeDiff}[1]{\\csname StatTxVmtCumulativeDiff@#1\\endcsname}",
    "\\newcommand{\\StatTxVmtPct}[1]{\\csname StatTxVmtPct@#1\\endcsname}",
    "\\newcommand{\\StatTxVmtPctCell}[1]{\\csname StatTxVmtPctCell@#1\\endcsname}",
    "\\newcommand{\\StatTxVmtP}[1]{\\csname StatTxVmtP@#1\\endcsname}")
  if (tx_from_api) {
    bp = case3$by_pollutant
    primary = if (!is.null(bp[["98"]])) bp[["98"]] else bp[[1]]
    pct5  = if (is.finite(primary$baseline) && primary$baseline != 0)
      primary$diff5 / primary$baseline else NA_real_
    pct10 = if (is.finite(primary$baseline) && primary$baseline != 0)
      primary$diff10 / primary$baseline else NA_real_
    s5  = list(mean_diff = primary$diff5, cumulative_diff = primary$diff5,
               pct_change_mean = pct5, p_value = NA_real_)
    s10 = list(mean_diff = primary$diff10, cumulative_diff = primary$diff10,
               pct_change_mean = pct10, p_value = NA_real_)
  } else {
    s5  = case3$scenarios$vmt5pct
    s10 = case3$scenarios$vmt10pct
  }
  ibm_blue_tint_v = function(intensity) mvs_tint(intensity)
  max_abs_diff = max(abs(c(s5$mean_diff, s10$mean_diff)), na.rm = TRUE)
  if (!is.finite(max_abs_diff) || max_abs_diff == 0) max_abs_diff = 1
  max_abs_pct = max(abs(c(s5$pct_change_mean, s10$pct_change_mean)) * 100, na.rm = TRUE)
  if (!is.finite(max_abs_pct) || max_abs_pct == 0) max_abs_pct = 1
  tint5_diff  = ibm_blue_tint_v(abs(s5$mean_diff)  / max_abs_diff)
  tint10_diff = ibm_blue_tint_v(abs(s10$mean_diff) / max_abs_diff)
  tint5_pct   = ibm_blue_tint_v(abs(s5$pct_change_mean  * 100) / max_abs_pct)
  tint10_pct  = ibm_blue_tint_v(abs(s10$pct_change_mean * 100) / max_abs_pct)
  cmds = c(cmds,
    csname_def("StatTxVmtMeanDiff@5",        if (tx_from_api) mvs_prose_qty(s5$mean_diff, "98", dp = mvs_prose_dp("98", served_delta("tx_98_5")$delta_total - served_delta("tx_98_5")$h95_delta_sum, served_delta("tx_98_5")$delta_total + served_delta("tx_98_5")$h95_delta_sum)) else fmt_qty(s5$mean_diff)),
    csname_def("StatTxVmtMeanDiffCell@5",
               sprintf("\\cellcolor{%s} %s", tint5_diff, fmt_int(s5$mean_diff))),
    csname_def("StatTxVmtCumulativeDiff@5",  fmt_int(s5$cumulative_diff)),
    csname_def("StatTxVmtPct@5",             fmt_dec_abs(s5$pct_change_mean * 100, 2)),
    csname_def("StatTxVmtPctCell@5",
               sprintf("\\cellcolor{%s} %s", tint5_pct,
                       fmt_real(s5$pct_change_mean * 100, 3))),
    csname_def("StatTxVmtP@5",               fmt_pvalue(s5$p_value)),
    csname_def("StatTxVmtMeanDiff@10",       if (tx_from_api) mvs_prose_qty(s10$mean_diff, "98", dp = mvs_prose_dp("98", served_delta("tx_98_10")$delta_total - served_delta("tx_98_10")$h95_delta_sum, served_delta("tx_98_10")$delta_total + served_delta("tx_98_10")$h95_delta_sum)) else fmt_qty(s10$mean_diff)),
    csname_def("StatTxVmtMeanDiffCell@10",
               sprintf("\\cellcolor{%s} %s", tint10_diff, fmt_int(s10$mean_diff))),
    csname_def("StatTxVmtCumulativeDiff@10", fmt_int(s10$cumulative_diff)),
    csname_def("StatTxVmtPct@10",            fmt_dec_abs(s10$pct_change_mean * 100, 2)),
    csname_def("StatTxVmtPctCell@10",
               sprintf("\\cellcolor{%s} %s", tint10_pct,
                       fmt_real(s10$pct_change_mean * 100, 3))),
    csname_def("StatTxVmtP@10",              fmt_pvalue(s10$p_value)),
    "")
  if (tx_from_api) {
    cmds = c(cmds,
      newcmd("StatTxYear",      fmt_year(primary$year)),
      newcmd("StatTxNCounties", fmt_int(length(primary$top5))),
      newcmd("StatTxScope",     "five Texas counties, one year"),
      "\\newcommand{\\StatTxDiff}[2]{\\csname StatTxDiff@#1@#2\\endcsname}",
      "\\newcommand{\\StatTxDiffCi}[2]{\\csname StatTxDiffCi@#1@#2\\endcsname}",
      "\\newcommand{\\StatTxPct}[2]{\\csname StatTxPct@#1@#2\\endcsname}",
      "\\newcommand{\\StatTxPctCi}[2]{\\csname StatTxPctCi@#1@#2\\endcsname}")
    # Prose number rule; cc = delta_bounds() for the same cut sets decimals.
    fmt_tx = function(x, p, cc) mvs_prose_qty(x, p, dp = mvs_prose_dp(p, cc$ci_lo, cc$ci_hi))
    fmt_tx_ci = function(cc, p) mvs_prose_ci(cc$ci_lo, cc$ci_hi, p)
    fmt_tx_pct = function(x) {
      x = as.numeric(x)[1]
      if (!is.finite(x)) return("--")
      fmt_dec(x * 100, 2)
    }
    tx_ci = list()
    for (p in names(bp)) {
      rec = bp[[p]]
      if (is.null(rec)) next
      pct5 = as.numeric(rec$pct5)[1]
      pct10 = as.numeric(rec$pct10)[1]
      c5 = delta_bounds(sprintf("tx_%s_5", p), rec$diff5, pct5)
      c10 = delta_bounds(sprintf("tx_%s_10", p), rec$diff10, pct10)
      tx_ci[[p]] = list(c5 = c5, c10 = c10, rec = rec)
      cmds = c(cmds,
        csname_def(paste0("StatTxDiff@", p, "@5"), fmt_tx(rec$diff5, p, c5)),
        csname_def(paste0("StatTxDiffCi@", p, "@5"), fmt_tx_ci(c5, p)),
        csname_def(paste0("StatTxPct@", p, "@5"), fmt_dec_abs(pct5 * 100, 2)),
        csname_def(paste0("StatTxPctCi@", p, "@5"),
                   mvs_prose_pct_ci(c5$pct$ci_lo, c5$pct$ci_hi)),
        csname_def(paste0("StatTxDiff@", p, "@10"), fmt_tx(rec$diff10, p, c10)),
        csname_def(paste0("StatTxDiffCi@", p, "@10"), fmt_tx_ci(c10, p)),
        csname_def(paste0("StatTxPct@", p, "@10"), fmt_dec_abs(pct10 * 100, 2)),
        csname_def(paste0("StatTxPctCi@", p, "@10"),
                   mvs_prose_pct_ci(c10$pct$ci_lo, c10$pct$ci_hi)))
      add_interval(
        id = paste0("texas_pc_5_", p), kind = "delta", pollutant = p,
        cut = 0.05, estimate_tons = as.numeric(rec$diff5)[1],
        h95_tons = c5$h95, ci_lo_tons = c5$ci_lo, ci_hi_tons = c5$ci_hi,
        pct_estimate = c5$pct$estimate, h95_pct = c5$pct$h95,
        pct_ci_lo = c5$pct$ci_lo, pct_ci_hi = c5$pct$ci_hi,
        served = c5$served,
        display = fmt_tx(rec$diff5, p, c5),
        display_ci = fmt_tx_ci(c5, p),
        display_pct_ci = mvs_prose_pct_ci(c5$pct$ci_lo, c5$pct$ci_hi))
      add_interval(
        id = paste0("texas_pc_10_", p), kind = "delta", pollutant = p,
        cut = 0.10, estimate_tons = as.numeric(rec$diff10)[1],
        h95_tons = c10$h95, ci_lo_tons = c10$ci_lo, ci_hi_tons = c10$ci_hi,
        pct_estimate = c10$pct$estimate, h95_pct = c10$pct$h95,
        pct_ci_lo = c10$pct$ci_lo, pct_ci_hi = c10$pct$ci_hi,
        served = c10$served,
        display = fmt_tx(rec$diff10, p, c10),
        display_ci = fmt_tx_ci(c10, p),
        display_pct_ci = mvs_prose_pct_ci(c10$pct$ci_lo, c10$pct$ci_hi))
    }
    # Headline CO2e CIs on the original one-arg macros.
    if (!is.null(tx_ci[["98"]])) {
      rec = tx_ci[["98"]]$rec
      c5 = tx_ci[["98"]]$c5
      c10 = tx_ci[["98"]]$c10
      cmds = c(cmds,
        csname_def("StatTxVmtMeanDiffCi@5", fmt_tx_ci(c5, "98")),
        csname_def("StatTxVmtMeanDiffCi@10", fmt_tx_ci(c10, "98")),
        csname_def("StatTxVmtPctCi@5", mvs_prose_pct_ci(c5$pct$ci_lo, c5$pct$ci_hi)),
        csname_def("StatTxVmtPctCi@10", mvs_prose_pct_ci(c10$pct$ci_lo, c10$pct$ci_hi)),
        "\\newcommand{\\StatTxVmtMeanDiffCi}[1]{\\csname StatTxVmtMeanDiffCi@#1\\endcsname}",
        "\\newcommand{\\StatTxVmtPctCi}[1]{\\csname StatTxVmtPctCi@#1\\endcsname}")
    }
    cmds = c(cmds, "")
    # Main-text Texas table: split Delta and 95% CI columns.
    tx_labs = c("98" = "CO$_2$e", "3" = "NO$_x$", "110" = "PM$_{2.5}$")
    tx_order = intersect(c("98", "3", "110"), names(tx_ci))
    tx_rows = character(0)
    # Two row groups (5% cut, 10% cut) so the table is five columns wide.
    tx_group = function(label) sprintf(
      "\\multicolumn{5}{l}{\\cellcolor{mvsNeutralTint}\\textbf{%s}} \\\\", label)
    tx_cuts = list(list(lab = "Passenger-car travel cut by 5\\%", d = "diff5", q = "pct5", k = "c5"),
                   list(lab = "Passenger-car travel cut by 10\\%", d = "diff10", q = "pct10", k = "c10"))
    # Decimals per pollutant, across both cuts (number rule: see MVS_TBL_SPEC).
    tx_dp = lapply(tx_order, function(p) {
      rs = lapply(tx_cuts, function(cut) {
        cc = tx_ci[[p]][[cut$k]]
        list(lo = cc$ci_lo, hi = cc$ci_hi, plo = cc$pct$ci_lo, phi = cc$pct$ci_hi)
      })
      list(t = mvs_tbl_dp(p, rs), p = mvs_pct_dp(rs))
    })
    names(tx_dp) = tx_order
    for (cut in tx_cuts) {
      tx_rows = c(tx_rows, tx_group(cut$lab))
      for (p in tx_order) {
        rec = tx_ci[[p]]$rec
        cc = tx_ci[[p]][[cut$k]]
        pctv = as.numeric(rec[[cut$q]])[1]
        dv = mvs_tbl_spec(p)$div
        dpT = tx_dp[[p]]$t; dpP = tx_dp[[p]]$p
        # "not distinguishable from zero" once per row, on the interval in
        # tons; the percent interval is the same test and stays bare.
        tx_rows = c(tx_rows, sprintf(
          "%s & %s & %s & %s & %s \\\\",
          mvs_poll_pill(p),
          mvs_fx(rec[[cut$d]] / dv, dpT),
          mvs_ci_cell(mvs_fx_ci(cc$ci_lo / dv, cc$ci_hi / dv, dpT),
                      cc$ci_lo, cc$ci_hi),
          mvs_fx(pctv * 100, dpP),
          mvs_fx_ci(cc$pct$ci_lo * 100, cc$pct$ci_hi * 100, dpP)))
      }
    }
    txp = file.path(BLOCK_DIR, "_tx_vmt_rows.tex")
    writeLines(c("% Auto-generated by results/99_write_macros.R",
                 "% cols: pollutant pill & change (CO2e thousand US tons; NOx, PM2.5 US tons; unit in header) & 95% CI & change % & 95% CI; one row group per cut (5%, 10%)",
                 "% Ends with \\bottomrule.", tx_rows, "\\bottomrule"), txp)
    log_ok(sprintf("wrote %s (%d rows incl. group rows)", txp, length(tx_rows)))
  }
}

# --- Texas per-year appendix table ----------------------------------------
# Emit one csname_def per (year, column) plus a single dispatcher per column,
# then a sibling tex file at results/block/_tx_appendix_rows.tex that the
# manuscript \input's to render the tabular body.
traj_path = file.path(DATA_DIR, "case_study_3_trajectory.csv")
# The 61-year local CSV is not an API artifact. Skip it when case3 is the
# P34 county-scale API shape so stale 2000-2060 numbers cannot leak.
if (file.exists(traj_path) && !isTRUE(tx_from_api)) {
  traj = readr::read_csv(traj_path, show_col_types = FALSE)
  cmds = c(cmds,
    "% --- Texas per-year appendix (one row per year 2000-2060) ---",
    "\\newcommand{\\StatTxYearBase}[1]{\\csname StatTxYearBase@#1\\endcsname}",
    "\\newcommand{\\StatTxYearDiffFive}[1]{\\csname StatTxYearDiffFive@#1\\endcsname}",
    "\\newcommand{\\StatTxYearDiffTen}[1]{\\csname StatTxYearDiffTen@#1\\endcsname}",
    "\\newcommand{\\StatTxYearPctFive}[1]{\\csname StatTxYearPctFive@#1\\endcsname}",
    "\\newcommand{\\StatTxYearPctTen}[1]{\\csname StatTxYearPctTen@#1\\endcsname}")
  # IBM Carbon blue lightness ramp for the heatmap. Interpolate the cell
  # background from white (smallest |diff|) to ibmblue (largest |diff|).
  # We do it in R rather than in LaTeX so the manuscript .tex stays clean.
  ibm_blue_tint = function(intensity) mvs_tint(intensity)
  max_abs5  = max(abs(traj$diff_s5),  na.rm = TRUE)
  max_abs10 = max(abs(traj$diff_s10), na.rm = TRUE)
  row_lines = character(0)
  for (i in seq_len(nrow(traj))) {
    y = as.integer(traj$year[i])
    tint5  = ibm_blue_tint(abs(traj$diff_s5[i])  / max_abs5)
    tint10 = ibm_blue_tint(abs(traj$diff_s10[i]) / max_abs10)
    cmds = c(cmds,
      csname_def(paste0("StatTxYearBase@",     y), fmt_int(traj$state_base_all_counties[i])),
      csname_def(paste0("StatTxYearDiffFive@", y),
                 sprintf("\\cellcolor{%s} %s", tint5,  fmt_int(traj$diff_s5[i]))),
      csname_def(paste0("StatTxYearDiffTen@",  y),
                 sprintf("\\cellcolor{%s} %s", tint10, fmt_int(traj$diff_s10[i]))),
      csname_def(paste0("StatTxYearPctFive@",  y), fmt_real(traj$pct_s5[i] * 100, 3)),
      csname_def(paste0("StatTxYearPctTen@",   y), fmt_real(traj$pct_s10[i] * 100, 3)))
    row_lines = c(row_lines, sprintf(
      "%d & \\StatTxYearBase{%d} & \\StatTxYearDiffFive{%d} & \\StatTxYearDiffTen{%d} & \\StatTxYearPctFive{%d} & \\StatTxYearPctTen{%d} \\\\",
      y, y, y, y, y, y))
  }
  cmds = c(cmds, "")
  appendix_rows_path = file.path(BLOCK_DIR, "_tx_appendix_rows.tex")
  # longtable in the manuscript owns the bottomrule; we don't emit it here.
  writeLines(c(
    "% Auto-generated by results/99_write_macros.R",
    "% One row per year 2000-2060; values pulled from \\StatTxYear* macros",
    "% defined in _stats.tex. The diff columns ship a cellcolor prefix",
    "% (IBM-blue heatmap, intensity = |diff| / max(|diff|)).",
    row_lines), appendix_rows_path)
  log_ok(sprintf("wrote %s (%d rows)", appendix_rows_path, length(row_lines)))
}

# --- Appendix B: full per-pollutant validation rows ----------------------
# Generated from results/data/model_performance.json. Heatmap on R^2:
# blue tint for R^2 >= 0.99, yellow for 0.95 <= R^2 < 0.99, orange below 0.95.
if (!is.null(mp)) {
  by_p = mp$by_pollutant
  poll_label = function(code) {
    nm = pollutant_label(code)
    if (is.na(nm)) code else sprintf("%s", nm)
  }
  shade_for_r2 = function(r2) {
    if (!is.finite(r2)) return("white")
    if (r2 >= 0.99) "mvsBlueTint"
    else if (r2 >= 0.95) "mvsYellowTint"
    else "mvsOrangeTint"
  }
  val_rows = character(0)
  for (i in seq_len(nrow(by_p))) {
    p   = as.character(by_p$pollutant[i])
    mae = by_p$mae[i]
    rms = by_p$rmse[i]
    r2  = by_p$r2[i]
    mae_s = if (abs(mae) < 1) fmt_real(mae, 3) else fmt_dec(mae, 2)
    rms_s = if (abs(rms) < 1) fmt_real(rms, 3) else fmt_dec(rms, 2)
    r2_shade = shade_for_r2(r2)
    val_rows = c(val_rows, sprintf(
      "%s & %s & %s & %s & \\cellcolor{%s} %s \\\\",
      poll_label(p), p, mae_s, rms_s, r2_shade,
      formatC(round(r2, 4), digits = 4, format = "f")))
  }
  val_path = file.path(BLOCK_DIR, "_validation_full_rows.tex")
  writeLines(c(
    "% Auto-generated by results/99_write_macros.R",
    "% 11 pollutant rows; R^2 column shaded by quality band.",
    "% Ends with \\bottomrule so the manuscript can \\input{} directly",
    "% (avoiding the \\input + \\bottomrule alignment race).",
    val_rows,
    "\\bottomrule"), val_path)
  log_ok(sprintf("wrote %s (%d rows)", val_path, length(val_rows)))
}

# --- Appendix C: full per-pollutant case-2 rows --------------------------
# Generated from results/data/case_study_2.json. Heatmap on % change:
# IBM-blue tint proportional to |pct_change|.
if (!is.null(case2)) {
  bp = case2$by_pollutant
  ibm_blue_tint = function(intensity) mvs_tint(intensity)
  poll_label = function(code) {
    nm = pollutant_label(code)
    if (is.na(nm)) code else sprintf("%s", nm)
  }
  pct_abs = abs(bp$country_pct_change)
  max_pct = max(pct_abs, na.rm = TRUE)
  if (!is.finite(max_pct) || max_pct == 0) max_pct = 1
  case2_rows = character(0)
  for (i in seq_len(nrow(bp))) {
    p = as.character(bp$pollutant[i])
    base = bp$country_baseline[i]
    scen = bp$country_scenario[i]
    diff = bp$country_diff[i]
    pct  = bp$country_pct_change[i] * 100
    pv   = bp$top_p_value[i]
    tint = ibm_blue_tint(abs(bp$country_pct_change[i]) / max_pct)
    case2_rows = c(case2_rows, sprintf(
      "%s & %s & %s & %s & %s & \\cellcolor{%s} %s & %s \\\\",
      poll_label(p), p,
      fmt_int(base), fmt_int(scen), fmt_int(diff),
      tint, fmt_dec(pct, 4), fmt_pvalue(pv)))
  }
  case2_path = file.path(BLOCK_DIR, "_case2_full_rows.tex")
  writeLines(c(
    "% Auto-generated by results/99_write_macros.R",
    "% 11 pollutant rows; %-change column shaded by |pct| (IBM-blue heatmap).",
    "% Ends with \\bottomrule.",
    case2_rows,
    "\\bottomrule"), case2_path)
  log_ok(sprintf("wrote %s (%d rows)", case2_path, length(case2_rows)))
}

# --- Appendix: Tompkins by source type, with CIs --------------------------
# SE = RSS of served per-row se in that sourcetype from
# the Tompkins /predict/batch. Do not paste the
# pollutant-wide RMSE onto a source-type row.
if (!is.null(case1$by_pollutant)) {
  moves_lbl = mvs_moves_labels()
  src_name = function(code, fallback = NULL) {
    code = as.character(code)[1]
    nm = mvs_moves_label("sourcetype", code, moves_lbl)
    if (!is.na(nm)) return(mvs_id_with_name("sourcetype", code, moves_lbl))
    if (!is.null(fallback) && nzchar(as.character(fallback)[1])) {
      raw = gsub("\\s*\\([0-9]+\\)\\s*$", "", as.character(fallback)[1])
      return(sprintf("%s (%s)", raw, code))
    }
    mvs_id_with_name("sourcetype", code, moves_lbl)
  }
  for (p in c("98", "3", "110")) {
    rec = case1$by_pollutant[[p]]
    src = rec$by_sourcetype
    if (is.null(src)) next
    src = as.data.frame(src)
    src = src[order(-as.numeric(src$emissions)), ]
    src_tbl = list()
    for (i in seq_len(nrow(src))) {
      n_i = as.numeric(src$n_rows[i])[1]
      est = as.numeric(src$emissions[i])[1]
      st_i = as.character(src$sourcetype[i])[1]
      srv_i = served_rec(sprintf("tompkins_%s_%s", p, st_i))
      ci = served_bounds(est, srv_i$h95_sum)
      cellprefix = if (i <= 3) "\\cellcolor{mvsYellowTint}" else ""
      src_tbl[[length(src_tbl) + 1L]] = list(
        prefix = cellprefix, name = src_name(src$sourcetype[i], src$name[i]),
        est = est, lo = ci$ci_lo, hi = ci$ci_hi,
        share = as.numeric(src$share[i])[1] * 100)
      add_interval(
        id = sprintf("tompkins_src_%s_%s", p, src$sourcetype[i]),
        kind = "total", pollutant = p, geoid = case1$geoid,
        sourcetype = st_i,
        estimate_tons = est, h95_tons = srv_i$h95_sum,
        ci_lo_tons = ci$ci_lo, ci_hi_tons = ci$ci_hi, n = n_i,
        served = srv_i,
        display = mvs_prose_qty(est, p, dp = mvs_prose_dp(p, ci$ci_lo, ci$ci_hi)),
        display_ci = mvs_prose_ci(ci$ci_lo, ci$ci_hi, p))
    }
    # Number rule (see MVS_TBL_SPEC): the pollutant's unit scale and decimals
    # across all source types; unit in the table header; share in percent, 1 dp.
    s_div = mvs_tbl_spec(p)$div
    s_dp = mvs_tbl_dp(p, src_tbl)
    src_rows = vapply(src_tbl, function(r) sprintf(
      "%s %s & %s & %s & %s \\\\",
      r$prefix, r$name,
      mvs_fx(r$est / s_div, s_dp),
      mvs_fx_ci(r$lo / s_div, r$hi / s_div, s_dp),
      mvs_fx(r$share, 1)), character(1))
    src_path = file.path(BLOCK_DIR, sprintf("_case1_src_%s_rows.tex", p))
    writeLines(c(
      "% Auto-generated by results/99_write_macros.R",
      "% Tompkins by source type; SE = RSS of served row se. Top-3 yellow.",
      "% Total and CI in the pollutant's table unit (CO2e thousand US tons, NOx and PM2.5 US tons); share in percent; units are in the table header.",
      "% Ends with \\bottomrule.",
      src_rows,
      "\\bottomrule"), src_path)
    log_ok(sprintf("wrote %s (%d rows)", src_path, length(src_rows)))
    if (identical(p, "110")) {
      file.copy(src_path, file.path(BLOCK_DIR, "_case1_src_rows.tex"),
                overwrite = TRUE)
    }
  }
}

# Benchmark & cost macros ----------------------------------------------------
# Sources mirror the deck injector (results/slides/build_slides.R): the frozen
# 2026-07-15 AWS benchmark artifacts + the live re-measured sidecar. If a file
# is absent the macros are simply not emitted — the manuscript's
# \providecommand fallbacks then take over (compile stays green).
# Frozen copies of the 2026-07-15 benchmark artifacts and the bench_now.json
# sidecar are in data/frozen/ (copied unchanged from docs/benchmarks/ and
# results/slides/data/ of the MOVESAI repo).
bench_dir  = file.path(DATA_DIR, "frozen", "benchmarks_2026-07-15")
bench_now_path = file.path(DATA_DIR, "frozen", "bench_now.json")

if (dir.exists(bench_dir)) {
  nw   = jsonlite::fromJSON(file.path(bench_dir, "nationwide.json"), simplifyVector = TRUE)
  ar   = jsonlite::fromJSON(file.path(bench_dir, "area.json"),       simplifyVector = TRUE)
  calc = jsonlite::fromJSON(file.path(bench_dir, "calculator.json"), simplifyVector = TRUE)

  warm = nw$summary$warm_full_country_by_all_cache_bypassed
  cty  = ar$summary$county_sweep_36109_tompkins_ny
  st   = ar$summary$state_sweep_36_ny_62_counties
  c1   = calc$summary$default_scope_1_county

  cmds = c(cmds,
    "% --- Benchmarks (docs/benchmarks/2026-07-15-awsbench, deck-injector parity) ---",
    newcmd("StatBenchCountyMs",         fmt_int(cty$per_call_server_total_ms$median)),
    newcmd("StatBenchStateMs",          fmt_int(st$per_call_server_total_ms$median)),
    newcmd("StatBenchCountryWallS",     fmt_dec(warm$wall_s$median, 1)),
    newcmd("StatBenchCalcWarmMs",       fmt_int(c1$warm_detail_cache$server_total_ms$median)),
    newcmd("StatBenchCalcCleanMs",      fmt_int(c1$clean_genuine_compute$server_total_ms$median)),
    newcmd("StatBenchCountySweepS",     fmt_dec(cty$sweep_total_wall_s, 1)),
    newcmd("StatBenchStateSweepS",      fmt_dec(st$sweep_total_wall_s, 1)),
    newcmd("StatBenchCountryWireMB",    fmt_dec(warm$wire_bytes$median / 1e6, 1)),
    newcmd("StatBenchCountryDecodedMB", fmt_int(warm$decoded_bytes$median / 1e6)),
    newcmd("StatBenchCountryRows",      fmt_int(nw$meta$geoid_count * ds$rows_per_county_year_pollutant)),
    "")
  log_ok("benchmark macros emitted")
} else {
  log_warn("bench dir missing - benchmark macros skipped (manuscript falls back to \\providecommand)")
}

storage = read_json("storage_bench")
if (!is.null(storage)) {
  cmds = c(cmds,
    "% --- Snapshot storage tier (verify/snapshot_storage_* RESULTS.md via 14_speed_from_verify.R) ---",
    newcmd("StatStorageConnectMs",   fmt_int(storage$connect_cold_ms)),
    newcmd("StatStorageColdMs",      fmt_int(storage$storage_cold_ms)),
    newcmd("StatStorageWarmMs",      fmt_int(storage$storage_warm_ms)),
    newcmd("StatStorageWireMB",      fmt_dec(storage$wire_mb, 2)),
    newcmd("StatStorageDecodedMB",   fmt_dec(storage$decoded_mb, 2)),
    newcmd("StatStorageCostUSD",     fmt_int(storage$incremental_usd)),
    newcmd("StatStorageFirstViewMin", fmt_dec(storage$first_view_map_s_min, 2)),
    newcmd("StatStorageFirstViewMax", fmt_dec(storage$first_view_map_s_max, 2)),
    newcmd("StatStorageFingerprint", sprintf("\\texttt{%s}", storage$fingerprint_at_bench)),
    "")
  if (is.finite(as.numeric(storage$served_first_touch_s))) {
    cmds = c(cmds,
      newcmd("StatStorageFirstTouchS", fmt_dec(storage$served_first_touch_s, 1)))
  }
  if (is.finite(as.numeric(storage$served_warm_ms))) {
    cmds = c(cmds,
      newcmd("StatStorageServedWarmMs", fmt_int(storage$served_warm_ms)))
  }
  log_ok("StatStorage* macros emitted")
} else {
  log_warn("storage_bench.json missing - StatStorage* skipped")
}
ptr = read_json("published_pointer")
if (!is.null(ptr) && !is.null(ptr$fingerprint)) {
  cmds = c(cmds,
    newcmd("StatPublishedFingerprint", sprintf("\\texttt{%s}", ptr$fingerprint)),
    "")
  log_ok("StatPublishedFingerprint emitted")
} else {
  log_warn("published_pointer.json missing - StatPublishedFingerprint skipped")
}

if (file.exists(bench_now_path)) {
  bn = jsonlite::fromJSON(bench_now_path, simplifyVector = TRUE)
  price_real  = if (!is.null(bn$price_monthly_realistic)) bn$price_monthly_realistic else bn$price_monthly
  finite1 = function(x) length(x) == 1 && is.finite(as.numeric(x))
  inst = c(
    "% --- Instance & cost + country compute (results/slides/data/bench_now.json; v25_verify) ---",
    newcmd("StatBenchInstanceVCPU",   fmt_int(bn$instance$vcpu)),
    newcmd("StatBenchInstanceGB",     fmt_int(bn$instance$gb)))
  if (finite1(bn$country_server_s)) {
    inst = c(inst, newcmd("StatBenchCountryServerS", fmt_dec(bn$country_server_s, 1)))
  }
  if (finite1(price_real)) {
    inst = c(inst, newcmd("StatBenchPriceMonthly", fmt_int(price_real)))
  }
  if (finite1(bn$price_monthly_idle_floor)) {
    inst = c(inst, newcmd("StatBenchPriceIdleFloor", fmt_int(bn$price_monthly_idle_floor)))
  }
  if (finite1(bn$price_monthly_always_active_max)) {
    inst = c(inst, newcmd("StatBenchPriceActiveMax", fmt_int(bn$price_monthly_always_active_max)))
  }
  inst = c(inst,
    "% design budget target - author-set constant, not from an artifact",
    newcmd("StatBenchPriceTarget",    "50"),
    "")
  cmds = c(cmds, inst)
  log_ok("instance/cost macros emitted")
} else {
  log_warn("bench_now.json missing - instance/cost macros skipped")
}

# Speed-by-question table macros (Table 2) -- every MOVESAI time is the median of
# the :v26 verification run (results/data/speed_v26.json from
# verify/v26_verify/speed; county and state medians carried from :v25). MOVES desktop figures are the
# Cloud MOVES paper's measured per-county-year cost (5 to 10 min inventory mode,
# one CPU): author-set constants, scaled here by the county count, never typed.
sp = read_json("speed_v3")
if (is.null(sp)) {
  log_warn("speed_v3.json missing (D4 not run) - falling back to the older speed_v26.json")
  sp = read_json("speed_v26")
}
if (!is.null(sp)) {
  MOVES_MIN_LOW = 5; MOVES_MIN_HIGH = 10
  MOVES_RATE_MODE_MIN_LOW = 30
  n_st = as.numeric(sp$state_counties); n_us = as.numeric(sp$country_counties)
  cmds = c(cmds,
    "% --- Speed by question (verify/v25_verify via 14_speed_from_verify.R) ---",
    newcmd("StatSpeedCountyMs",    fmt_int(sp$county_ms)),
    newcmd("StatSpeedStateMs",     fmt_int(sp$state_ms)),
    newcmd("StatSpeedNationCOtwoeS", fmt_dec(sp$country_ms_by_pollutant[["98"]] / 1000, 1)),
    newcmd("StatSpeedNationNOxS",  fmt_dec(sp$country_ms_by_pollutant[["3"]] / 1000, 1)),
    newcmd("StatSpeedNationPMS",   fmt_dec(sp$country_ms_by_pollutant[["110"]] / 1000, 1)),
    newcmd("StatSpeedProbesCountyState", fmt_int(sp$county_n)),
    newcmd("StatSpeedDate",        format(as.Date(sp$measured_at), "%d %B %Y")),
    newcmd("StatSpeedStateCounties",  fmt_int(n_st)),
    newcmd("StatSpeedNationCounties", fmt_int(n_us)),
    newcmd("StatMovesCountyMinLow",   fmt_int(MOVES_MIN_LOW)),
    newcmd("StatMovesCountyMinHigh",  fmt_int(MOVES_MIN_HIGH)),
    # Cloud MOVES paper: rate mode costs at least 30 min per county-year
    # (author-set constant, same sourcing as MOVES_MIN_LOW/HIGH above).
    newcmd("StatMovesRateModeMin",    fmt_int(MOVES_RATE_MODE_MIN_LOW)),
    newcmd("StatMovesStateHoursLow",  fmt_dec(n_st * MOVES_MIN_LOW / 60, 1)),
    newcmd("StatMovesStateHoursHigh", fmt_dec(n_st * MOVES_MIN_HIGH / 60, 1)),
    newcmd("StatMovesNationDaysLow",  fmt_dec(n_us * MOVES_MIN_LOW / 60 / 24, 1)),
    newcmd("StatMovesNationDaysHigh", fmt_dec(n_us * MOVES_MIN_HIGH / 60 / 24, 1)),
    "")
  # Older prose/tab:speedcost macros now follow the same v25 medians.
  cmds[grepl("{\\StatBenchCountyMs}", cmds, fixed = TRUE)] =
    newcmd("StatBenchCountyMs", fmt_int(sp$county_ms))
  cmds[grepl("{\\StatBenchStateMs}", cmds, fixed = TRUE)] =
    newcmd("StatBenchStateMs", fmt_int(sp$state_ms))
  log_ok("StatSpeed*/StatMoves* macros emitted")
} else {
  log_warn("speed_v3.json and speed_v26.json missing - StatSpeed* skipped")
}

# Neighbourhood case study (results/16_neighborhood.R -> results/data/neighborhood.json).
# Missing json: warn and write no macros (merge_stats.py then fails, the intended stop).
source(file.path(.script_dir, "neighborhood_lib.R"))
nb = read_json("neighborhood")
if (!is.null(nb)) {
  # The role words (high/ref/low) are prose. A rank change is Tim's call: stop unless the run explicitly
  # accepts it (NBHD_ALLOW_ROLE_MISMATCH=1), and then say so loudly; the prose checklist carries the item.
  if (!isTRUE(nb$checks$roles_rank_ok)) {
    # OFFLINE: the frozen neighborhood.json records roles_rank_ok FALSE; the 2026-12-15 run accepted it
    # (NBHD_ALLOW_ROLE_MISMATCH=1) and the role sentences are in the paper's prose checklist. Offline runs
    # reproduce that run, so the stop does not apply to them.
    if (!MOVESAI_OFFLINE && !identical(Sys.getenv("NBHD_ALLOW_ROLE_MISMATCH"), "1")) stop("neighborhood.json roles_rank_ok is FALSE (role words no longer hold); set NBHD_ALLOW_ROLE_MISMATCH=1 to emit the macros anyway and flag the prose")
    log_warn("roles_rank_ok FALSE: macros emitted under NBHD_ALLOW_ROLE_MISMATCH=1; the role sentences need Tim's review")
  }
  nbm = nbhd_macros(nb)
  cmds = c(cmds,
    "% --- Neighbourhood case study (results/data/neighborhood.json) ---",
    vapply(names(nbm), function(n) newcmd(n, nbm[[n]]), character(1)),
    "")
  log_ok(sprintf("StatNbhd* macros emitted (%d)", length(nbm)))
} else {
  log_warn("neighborhood.json missing (16_neighborhood.R not run) - StatNbhd* skipped")
}

# Paper constants and sanity-check macros (contract P15: no typed numbers) ---
# StatNTrainRows: total training records. No machine-readable summary carries
# it (data_summary.json is the served-cube shape), so it is parsed from the
# single place the repo states it: docs/TRAINING_DATA.md ("expected: **N** rows").
# Frozen: data/frozen/training_rows.txt is the one line of docs/TRAINING_DATA.md
# of the MOVESAI repo that states the count.
td_path = file.path(DATA_DIR, "frozen", "training_rows.txt")
n_train = NA_real_
if (file.exists(td_path)) {
  td_txt = paste(readLines(td_path, warn = FALSE), collapse = " ")
  td_m = regmatches(td_txt, regexec("expected:[[:space:]]*[*][*]([0-9,]+)[*][*][[:space:]]*rows", td_txt))[[1]]
  if (length(td_m) == 2) n_train = as.numeric(gsub(",", "", td_m[2]))
}
pc = c("% --- Paper constants and national sanity check (P15) ---")
if (is.finite(n_train)) {
  pc = c(pc, "% source: docs/TRAINING_DATA.md (row-count line, parsed at run time)",
         newcmd("StatNTrainRows", fmt_int(n_train)))
} else {
  log_warn("StatNTrainRows: could not parse docs/TRAINING_DATA.md - skipped")
}

# StatUSTonToMetric*: definition, 1 US (short) ton = 0.90718474 metric tons
# (00_setup.R US_TON_TO_METRIC_TON; 2,000 lb exact).
pc = c(pc, "% definition: 1 US ton = 0.90718474 metric tons (00_setup.R US_TON_TO_METRIC_TON)",
       newcmd("StatUSTonToMetric",     fmt_dec(US_TON_TO_METRIC_TON, 3)),
       newcmd("StatUSTonToMetricFull", fmt_dec(US_TON_TO_METRIC_TON, 6)))

# StatMaxTreesTried: upper end of the tree-budget sweep (500 trees; Part B
# budgets 30/150/200/300/500, docs/PLAYBOOK_RATE_MODEL.md section on tree
# budgets, ~line 379). Author-set constant, guarded: no served model may
# report more trees than the sweep tried.
MAX_TREES_TRIED = 500
shipped_trees = unlist(lapply(
  Sys.glob(file.path(DATA_DIR, "model_summary_[0-9]*.json")),
  function(f) {
    o = jsonlite::fromJSON(f, simplifyVector = TRUE)
    c(o$validation$trees_partA, o$validation$trees_partB)
  }))
shipped_trees = suppressWarnings(as.numeric(shipped_trees))
if (length(shipped_trees) && max(shipped_trees, na.rm = TRUE) > MAX_TREES_TRIED) {
  stop("model_summary reports more trees than StatMaxTreesTried; update the constant")
}
pc = c(pc, "% source: docs/PLAYBOOK_RATE_MODEL.md tree-budget sweep (author-set); checked against model_summary_*.json",
       newcmd("StatMaxTreesTried", fmt_int(MAX_TREES_TRIED)))

# StatBenchNReps: genuine country-tier probes behind each :v26 median
# (results/data/speed_v26.json, from verify/v26_verify/speed/01_RESULTS.md).
if (!is.null(sp) && is.finite(as.numeric(sp$country_n)[1])) {
  pc = c(pc, "% source: results/data/speed_v26.json (country_n)",
         newcmd("StatBenchNReps", fmt_int(sp$country_n)))
} else {
  log_warn("StatBenchNReps: speed numbers file country_n missing - skipped")
}

# National sanity check (results/data/national_check.json via national_check.py):
# MOVESAI national VMT and CO2e against FHWA VM-1 and the EPA GHG Inventory.
# Percent macros are numbers only; prose writes \%.
nc = read_json("national_check")
if (!is.null(nc)) {
  fh_year = as.integer(nc$external$fhwa_vm1_2023$year)
  ep_year = as.integer(nc$external$epa_ghgi_onroad_co2_2022$year)
  ours_vmt = nc$movesai$co2e[[as.character(fh_year)]]$vmt_miles
  ours_co2 = nc$movesai$co2e[[as.character(ep_year)]]$emissions_metric_tonnes
  pc = c(pc,
    "% source: results/data/national_check.json (FHWA VM-1, EPA GHG Inventory Table 3-13)",
    newcmd("StatNatVMTShare",      fmt_dec(nc$ratios$vmt_2023_vs_vm1_2023 * 100, 0)),
    newcmd("StatNatCOTwoEShare",   fmt_dec(nc$ratios$co2e_2022_vs_epa_onroad_co2_2022 * 100, 0)),
    newcmd("StatNatVMTOurs",       fmt_dec(ours_vmt / 1e12, 2)),
    newcmd("StatNatVMTFHWA",       fmt_dec(nc$external$fhwa_vm1_2023$vmt_millions$total * 1e6 / 1e12, 2)),
    newcmd("StatNatVMTYear",       fmt_year(fh_year)),
    newcmd("StatNatCOTwoEOursMMT", fmt_int(ours_co2 / 1e6)),
    newcmd("StatNatCOTwoEEPAMMT",  fmt_int(nc$external$epa_ghgi_onroad_co2_2022$value_mmt_co2)),
    newcmd("StatNatCOTwoEYear",    fmt_year(ep_year)))
} else {
  log_warn("national_check.json missing - StatNat{VMT,COTwoE}* skipped")
}
cmds = c(cmds, pc, "")
log_ok("paper constants + national sanity macros emitted")

# County CO2e per vehicle-mile 2025 (figure numbers) from the published county
# object. Aggregate = sum(emissions) / sum(vmt); county quantiles use the
# figure's nearest-rank rule (sorted rates, element floor(n*p) 0-indexed, i.e.
# R index floor(n*p) + 1) so text == figures/tools/build_county_map_data.py.
tryCatch({
  if (MOVESAI_OFFLINE) {
    # OFFLINE: frozen copy of <store>/snapshots/<fingerprint>/co2e/2025.json
    map_fp = mvs_frozen_fingerprint()
    map_url = sprintf("data/frozen/snapshot_%s_co2e_2025.json", map_fp)
    map_obj = jsonlite::fromJSON(file.path(DATA_DIR, "frozen", basename(map_url)), simplifyVector = TRUE)
  } else {
    MAP_STORE = paste0(MVS_PUBLIC_SNAPSHOT_STORE, "/snapshots")
    map_cur = httr2::request(paste0(MAP_STORE, "/current.json")) |>
      httr2::req_timeout(60) |> httr2::req_perform() |>
      httr2::resp_body_json(simplifyVector = TRUE)
    map_url = sprintf("%s/%s/co2e/2025.json", MAP_STORE, map_cur$fingerprint)
    map_obj = httr2::request(map_url) |> httr2::req_timeout(120) |> httr2::req_perform() |>
      httr2::resp_body_json(simplifyVector = TRUE)
  }
  cty = map_obj$counties
  G_PER_US_TON = 907184.74
  geo = as.character(cty$geoid)
  em  = as.numeric(cty$emissions); vm = as.numeric(cty$vmt)
  # 3,143 served counties: 50 states + DC on data/geoids.rds, retired codes out; Puerto Rico is not supported and has no
  # numbers (Tim's ruling 2026-12-15; app/scripts/geo_support.R).
  stopifnot(length(geo) == 3143L, !any(startsWith(geo, "72")), all(is.finite(em)), all(is.finite(vm)), all(vm > 0))
  agg = function(ix) sum(em[ix]) / sum(vm[ix]) * G_PER_US_TON
  rates = sort(em / vm * G_PER_US_TON)
  nr = length(rates)
  nrank = function(p) rates[floor(nr * p) + 1L]
  cmds = c(cmds, "",
    paste0("% --- County CO2e g/vehicle-mile 2025 (", map_url, "; 1 US ton = 907,184.74 g; sum emissions / sum vmt) ---"),
    "% Digits cannot sit in a TeX macro name: P05 -> PFive, P95 -> PNinetyFive.",
    newcmd("StatMapRateUS",       fmt_dec(agg(rep(TRUE, nr)), 0)),
    newcmd("StatMapRateTompkins", fmt_dec(agg(geo == "36109"), 0)),
    newcmd("StatMapRateNYC",      fmt_dec(agg(geo %in% c("36005", "36047", "36061", "36081", "36085")), 0)),
    newcmd("StatMapRateTexas",    fmt_dec(agg(startsWith(geo, "48")), 0)),
    "% county quantiles: nearest rank over sorted county rates, figure rule (R type 7 would give 561 for the 95th)",
    newcmd("StatMapRatePFive",       fmt_dec(nrank(0.05), 0)),
    newcmd("StatMapRatePNinetyFive", fmt_dec(nrank(0.95), 0)),
    newcmd("StatMapRateMin",      fmt_dec(rates[1], 0)),
    newcmd("StatMapRateMax",      fmt_dec(rates[nr], 0)))
  log_ok("county map rate macros emitted")
}, error = function(e) log_warn(paste("StatMapRate*: skipped -", conditionMessage(e))))

# Passenger car (source type 21) share of Tompkins 2026 CO2e total, from the
# two interval claims written above.
{
  find_claim = function(id) {
    for (cl in paper_intervals$claims) if (identical(cl$id, id)) return(cl)
    NULL
  }
  cl_tot = find_claim("tompkins_total_98"); cl_car = find_claim("tompkins_src_98_21")
  if (!is.null(cl_tot) && !is.null(cl_car)) {
    cmds = c(cmds,
      "% source: tompkins_src_98_21 / tompkins_total_98 estimate_tons (results/data/paper_intervals.json), percent",
      newcmd("StatCaseOnePassCarShare",
             fmt_dec(cl_car$estimate_tons / cl_tot$estimate_tons * 100, 1)))
  } else log_warn("StatCaseOnePassCarShare: claims missing - skipped")
}

# National CO2e trajectory from published snapshot objects (13_*.R).
# Emitted only when every year in the JSON came from mvs_snapshot.
# Tim (2026-09-08): national totals only on years ending in 0 or 5.
# Intervening years (e.g. 2026) are not fully populated.
NAT_INVENTORY_YEARS = seq.int(2000L, 2060L, by = 5L)
fmt_year_list = function(ys) {
  ys = as.integer(ys)
  if (!length(ys)) return("")
  if (length(ys) == 1L) return(as.character(ys))
  if (length(ys) == 2L) return(paste(ys, collapse = " and "))
  paste0(paste(ys[-length(ys)], collapse = ", "), ", and ", ys[length(ys)])
}
co2e_tr = read_json("co2e_trajectory")
if (!is.null(co2e_tr) && !is.null(co2e_tr$trajectory)) {
  tr_all = as.data.frame(co2e_tr$trajectory)
  avail = as.integer(tr_all$year)
  tr = tr_all[avail %in% NAT_INVENTORY_YEARS, , drop = FALSE]
  if (!nrow(tr)) {
    stop("STOP: no 0/5 national years in published snapshot objects")
  }
  missing_nat = setdiff(NAT_INVENTORY_YEARS, as.integer(tr$year))
  if (length(missing_nat)) {
    log_warn(sprintf(
      "published objects missing 0/5 year(s) %s -- will not invent them",
      paste(missing_nat, collapse = ",")))
  }
  dropped = setdiff(avail, NAT_INVENTORY_YEARS)
  if (length(dropped)) {
    log_ok(sprintf(
      "national display drops non-0/5 year(s) %s (not fully populated)",
      paste(dropped, collapse = ",")))
  }
  # Letter-only names: TeX control sequences cannot contain digits.
  # \StatCo2eYear tokenizes as \StatCo + "2eYear" and aborts the preamble.
  cmds = c(cmds,
    "% --- CO2e national trajectory (snapshot objects; P34) ---",
    "% National totals: years ending in 0 or 5 only.",
    "\\newcommand{\\StatCoTwoEYear}[1]{\\csname StatCoTwoEYear@#1\\endcsname}")
  for (i in seq_len(nrow(tr))) {
    cmds = c(cmds,
      csname_def(paste0("StatCoTwoEYear@", tr$year[i]),
                 mvs_prose_qty(tr$emissions[i], "98", div = 1e6)))
  }
  cmds = c(cmds,
    newcmd("StatCoTwoENYears",  fmt_int(nrow(tr))),
    newcmd("StatCoTwoEYearMin", fmt_year(min(tr$year))),
    newcmd("StatCoTwoEYearMax", fmt_year(max(tr$year))))
  dec = co2e_tr$decline_2000_2060
  # Served national interval per printed year: /predict/batch se=true over
  # every county's activity rows for that year (the published detail RDS the
  # national total is built from), chunked; memoised per year on disk.
  NAT_SERVED = list()
  NAT_CACHE_ONLY = identical(Sys.getenv("MOVESAI_NATIONAL_CACHE_ONLY"), "1")
  BUNDLE_SHA = if (MOVESAI_OFFLINE) NA_character_ else mvs_health_bundle_sha()
  log_ok(sprintf("national band cache key: band=%s bundle=%s", BAND_TAG, BUNDLE_SHA))
  for (y in as.integer(tr$year)) {
    if (MOVESAI_OFFLINE) {
      # OFFLINE: the served national interval of that run, frozen in
      # paper_intervals.json (label "national CO2e <year>"). The stored-band
      # sidecar (helpers/national_band.R) does not exist for this fingerprint.
      NAT_SERVED[[as.character(y)]] = mvs_frozen_total(sprintf("national CO2e %d", y))
      log_ok(sprintf("national %d h95_sum=%s from the frozen record", y, NAT_SERVED[[as.character(y)]]$h95_sum))
      next
    }
    cp = mvs_served_cache_path(SNAPSHOT_FP, "98", y, BAND_TAG, BUNDLE_SHA)
    if (NAT_CACHE_ONLY && !file.exists(cp)) {
      log_warn(sprintf("MOVESAI_NATIONAL_CACHE_ONLY=1: national %d not served yet -- its interval prints as --", y))
      next
    }
    # E-4: stored band first (written at rebuild by build_pair.R --band,
    # published as snapshots/<fp>/band/co2e/<year>.json). Accepted only when
    # band_method, band_tag, API host, chunk and pred_sum all match; else warn
    # loudly and compute live as before. Design: app/scripts/gen/national_band.R.
    if (!exists("nb_check_sidecar")) source(file.path(REPO_ROOT, "app", "scripts", "gen", "national_band.R"))
    nb_url = sprintf("%s/snapshots/%s/%s", MVS_PUBLIC_SNAPSHOT_STORE, SNAPSHOT_FP,
                     gsub("\\\\", "/", nb_sidecar_rel("98", y)))
    nb = nb_check_sidecar(nb_read_sidecar(nb_url), "98", BAND_TAG, API_BASE,
                          estimate = tr$emissions[which(as.integer(tr$year) == y)[1]],
                          chunk = MVS_H95_CHUNK)
    if (isTRUE(nb$ok)) {
      NAT_SERVED[[as.character(y)]] = nb$rec
      log_ok(sprintf("national %d h95_sum=%s from stored band (no /predict/batch)", y, nb$rec$h95_sum))
      next
    }
    log_warn(sprintf("STORED BAND REFUSED for national %d (%s) -- computing live via /predict/batch", y, nb$reason))
    nat_rows = mvs_snapshot_detail_all("98", y)
    NAT_SERVED[[as.character(y)]] = mvs_served_total(
      nat_rows, "98", sprintf("national CO2e %d", y),
      cache_path = cp)
    rm(nat_rows); invisible(gc(verbose = FALSE))
    log_ok(sprintf("national %d h95_sum=%s (%d rows, %d calls)", y,
                   NAT_SERVED[[as.character(y)]]$h95_sum,
                   NAT_SERVED[[as.character(y)]]$n_rows,
                   NAT_SERVED[[as.character(y)]]$n_chunks))
  }
  nat_bounds = function(y) {
    i = which(as.integer(tr$year) == as.integer(y))[1]
    srv = NAT_SERVED[[as.character(y)]]
    served_bounds(tr$emissions[i], if (is.null(srv)) NA_real_ else srv$h95_sum)
  }
  cmds = c(cmds,
    "\\newcommand{\\StatCoTwoEYearCi}[1]{\\csname StatCoTwoEYearCi@#1\\endcsname}")
  for (i in seq_len(nrow(tr))) {
    ci = nat_bounds(tr$year[i])
    srv = NAT_SERVED[[as.character(tr$year[i])]]
    cmds = c(cmds,
      csname_def(paste0("StatCoTwoEYearCi@", tr$year[i]),
                 mvs_prose_ci(ci$ci_lo, ci$ci_hi, "98", div = 1e6)))
    add_interval(
      id = paste0("national_co2e_", tr$year[i]), kind = "total",
      pollutant = "98", year = as.integer(tr$year[i]),
      estimate_tons = as.numeric(tr$emissions[i])[1], h95_tons = srv$h95_sum %||% NA_real_,
      ci_lo_tons = ci$ci_lo, ci_hi_tons = ci$ci_hi,
      served = srv,
      display = fmt_qty(tr$emissions[i]),
      display_ci = mvs_prose_ci(ci$ci_lo, ci$ci_hi, "98", div = 1e6))
  }
  if (!is.null(dec) && identical(dec$status, "from_snapshot_objects") &&
      is.finite(as.numeric(dec$pct_decline))) {
    e0 = as.numeric(dec$from_emissions)
    e1 = as.numeric(dec$to_emissions)
    pct = as.numeric(dec$pct_decline)
    # Point estimate only: the API serves no interval on a ratio of two
    # years, and the paper computes none (StatCoTwoEDeclinePctCi removed).
    cmds = c(cmds,
      newcmd("StatCoTwoEDeclinePct", fmt_dec(pct * 100, 0)),
      "% source: results/data/co2e_trajectory.json decline_2000_2060; remain = 100 - decline percent",
      newcmd("StatCoTwoERemainPct",  fmt_dec(100 - pct * 100, 0)))
  } else {
    log_warn("CO2e 2000-2060 decline withheld -- endpoints not in the published object list")
  }
  # Main-text national table: three 0/5 years + CIs in every cell.
  show_years = intersect(c(2000L, 2025L, 2060L), as.integer(tr$year))
  if (!length(show_years)) {
    ys = as.integer(tr$year)
    show_years = unique(as.integer(ys[c(1L, ceiling(length(ys) / 2L), length(ys))]))
  }
  cmds = c(cmds,
    newcmd("StatCoTwoETableYears", fmt_year_list(show_years)),
    newcmd("StatCoTwoENearYear",
           fmt_year(if (2025L %in% show_years) 2025L else {
             mid = show_years[!show_years %in% range(show_years)]
             if (length(mid)) mid[1] else show_years[1]
           })))
  # Number rule (see MVS_TBL_SPEC): national CO2e in million US tons, 1 decimal
  # (bumped only if an interval would touch zero or collapse); unit in the header.
  nat_ci = lapply(show_years, function(y) {
    ci = nat_bounds(y)
    list(y = y, est = ci$est, lo = ci$ci_lo, hi = ci$ci_hi)
  })
  nat_dp = mvs_tbl_dp("98", nat_ci, div = 1e6)
  nat_rows = vapply(nat_ci, function(r) sprintf(
    "%s & %s & %s & %s \\\\",
    r$y, mvs_poll_pill("98"), mvs_fx(r$est / 1e6, nat_dp),
    mvs_ci_cell(mvs_fx_ci(r$lo / 1e6, r$hi / 1e6, nat_dp), r$lo, r$hi)),
    character(1))
  natp = file.path(BLOCK_DIR, "_nat_co2e_rows.tex")
  writeLines(c("% Auto-generated by results/99_write_macros.R",
               "% cols: year & pollutant pill & national CO2e (million US tons) & 95% CI (served h95_sum over every county)",
               "% National years ending in 0 or 5 only.",
               "% Ends with \\bottomrule.", nat_rows, "\\bottomrule"), natp)
  log_ok(sprintf("wrote %s (%d rows)", natp, length(nat_rows)))
  if (requireNamespace("ggplot2", quietly = TRUE)) {
    fig_dir = file.path(RESULTS_DIR, "figures")
    dir.create(fig_dir, recursive = TRUE, showWarnings = FALSE)
    # National portrait years only (end in 0 or 5); served interval per year.
    nat_df = data.frame(
      year = as.numeric(tr$year),
      emissions = as.numeric(tr$emissions),
      stringsAsFactors = FALSE)
    nat_df = nat_df[nat_df$year %% 5 == 0, , drop = FALSE]
    nat_df$t = nat_df$emissions / 1e6
    nat_df$ci_lo = vapply(nat_df$year, function(y) nat_bounds(y)$ci_lo, numeric(1)) / 1e6
    nat_df$ci_hi = vapply(nat_df$year, function(y) nat_bounds(y)$ci_hi, numeric(1)) / 1e6
    # One plot: ribbon behind the line. Do not add a second panel or a
    # 2025 inset to "show" the interval — the band is still plotted.
    p_traj = ggplot2::ggplot(nat_df, ggplot2::aes(x = year, y = t)) +
      ggplot2::geom_ribbon(ggplot2::aes(ymin = ci_lo, ymax = ci_hi),
                           fill = "#0F62FE", alpha = 0.45) +
      ggplot2::geom_line(color = "#0F62FE", linewidth = 0.95) +
      ggplot2::geom_point(color = "#0F62FE", size = 2.2) +
      ggplot2::scale_x_continuous(breaks = seq(2000, 2060, by = 10)) +
      ggplot2::scale_y_continuous(labels = function(x) {
        formatC(x, format = "f", digits = 0, big.mark = ",")
      }) +
      ggplot2::labs(
        x = "Year",
        y = "National CO2e (million US tons)",
        title = "National on-road CO2e, 2000-2060") +
      ggplot2::theme_minimal(base_size = 10) +
      ggplot2::theme(
        plot.title.position = "plot",
        panel.grid.minor = ggplot2::element_blank())
    ggplot2::ggsave(file.path(fig_dir, "co2e_national_trajectory.pdf"),
                    p_traj, width = 7.5, height = 3.6, units = "in")
    ggplot2::ggsave(file.path(fig_dir, "co2e_national_trajectory.png"),
                    p_traj, width = 7.5, height = 3.6, units = "in", dpi = 160)
    log_ok(sprintf(
      "wrote co2e_national_trajectory figure (ribbon behind line, %d 0/5 years)",
      nrow(nat_df)))
  }
  cmds = c(cmds, "")
  log_ok("StatCoTwoE* macros emitted")
} else {
  log_warn("co2e_trajectory.json missing - StatCoTwoE* skipped (smoke must pass first)")
}

# Accuracy range + pollutant count (model_performance, already loaded as mp) --
r2s = as.numeric(mp$by_pollutant$r2)
r2s = r2s[is.finite(r2s)]
cmds = c(cmds,
  "% --- Accuracy range & pollutant coverage (model_performance.json) ---",
  newcmd("StatRSqMin",       fmt_dec(min(r2s), 3)),
  newcmd("StatRSqMax",       fmt_dec(max(r2s), 3)),
  newcmd("StatNPollutants",  fmt_int(length(POLLUTANT_CODES_ALL))),
  "")

# ===========================================================================
# RATE MODEL: validation scorecard + marginal-effects scenario macros
# (results/09_rate_model_validation.R + results/10_rate_scenarios.R).
# Namespaced \StatRate* / \StatChamp* / \StatNull* so nothing collides with the
# legacy \StatBus* / \StatMAE macros. Emitted only if the artifacts exist, so a
# checkout without the round-1 scorecard still compiles (manuscript carries
# \providecommand fallbacks for these too).
# ===========================================================================
rmv = read_json("rate_model_validation")
if (!is.null(rmv)) {
  sc = rmv$scorecard
  cmds = c(cmds, "% --- Rate model: held-out validation scorecard (pollutant 98/CO2e) ---",
    newcmd("StatRateStatus",       "round-1 winner"),
    newcmd("StatValN",             fmt_int(rmv$split$n_val)),
    newcmd("StatValMeanY",         fmt_dec(rmv$split$val_mean_y, 1)),
    # champion (production per-fueltype, direct-y)
    newcmd("StatChampMAE",         fmt_dec(sc$champion$mae, 2)),
    newcmd("StatChampMAEpct",      fmt_dec(sc$champion$mae_pct_of_mean, 1)),
    newcmd("StatChampRSq",         fmt_dec(sc$champion$r2, 3)),
    newcmd("StatChampRMSE",        fmt_int(sc$champion$rmse)),
    newcmd("StatChampNNeg",        fmt_int(sc$champion$n_negative_preds)),
    newcmd("StatChampNNegPct",     fmt_dec(sc$champion$neg_pred_frac * 100, 1)),
    newcmd("StatChampMinPred",     fmt_int(sc$champion$min_pred)),
    newcmd("StatChampSumBias",     fmt_dec(sc$champion$total_bias_pct, 1)),
    newcmd("StatChampSumRatio",    fmt_dec(sc$champion$sum_ratio, 3)),
    # StatChampMono / StatRateMono come from the unpublished
    # champion scorecard. Do not print 36/36 in the paper.
    # untrained null median-rate lookup
    newcmd("StatNullMAE",          fmt_dec(sc$null_rate$mae, 2)),
    newcmd("StatNullMAEpct",       fmt_dec(sc$null_rate$mae_pct_of_mean, 1)),
    newcmd("StatNullRSq",          fmt_dec(sc$null_rate$r2, 3)),
    newcmd("StatNullRMSE",         fmt_int(sc$null_rate$rmse)),
    newcmd("StatNullSumRatio",     fmt_dec(sc$null_rate$sum_ratio, 3)),
    # two-part rate model (RA-tweedie-full)
    newcmd("StatRateMAE",          fmt_dec(sc$rate_model$mae, 2)),
    newcmd("StatRateMAEpct",       fmt_dec(sc$rate_model$mae_pct_of_mean, 2)),
    newcmd("StatRateRSq",          fmt_dec(sc$rate_model$r2, 3)),
    newcmd("StatRateRMSE",         fmt_int(sc$rate_model$rmse)),
    newcmd("StatRateNNeg",         fmt_int(sc$rate_model$n_negative_preds)),
    newcmd("StatRateSumBias",      fmt_dec(sc$rate_model$total_bias_pct, 1)),
    newcmd("StatRateSumRatio",     fmt_dec(sc$rate_model$sum_ratio, 3)),
    # StatRateMono withheld: unpublished 36/36 bake-off leftover.
    newcmd("StatRatePartAMAE",     fmt_dec(sc$rate_model$part_a_mae, 2)),
    newcmd("StatRatePartBMAE",     fmt_dec(sc$rate_model$part_b_mae, 2)),
    # improvement factors
    newcmd("StatRateMAEImprovement",     fmt_dec(rmv$improvement$mae_vs_champion, 1)),
    newcmd("StatRateMAEImprovementNull", fmt_dec(rmv$improvement$mae_vs_null, 1)),
    # generalization (probe 2c)
    newcmd("StatRateLGOtreeNull",  fmt_dec(rmv$generalization$leave_county_out$oos_tree_null, 2)),
    newcmd("StatRateLYOtreeNull",  fmt_dec(rmv$generalization$leave_year_out$oos_tree_null, 2)),
    newcmd("StatRateLYOvsNull",    fmt_dec(rmv$generalization$leave_year_out$vs_null, 1)),
    newcmd("StatRateLYOvsChamp",   fmt_dec(rmv$generalization$leave_year_out$vs_champion, 1)),
    "")

  # -- Per-subset rows: fueltype, sourcetype, roadtype (R^2 heatmap) --------
  # Official MOVES names from app/web/public/refs.json.
  moves_lbl = mvs_moves_labels()
  ft_lbl = moves_lbl$fueltype
  st_lbl = moves_lbl$sourcetype
  rt_lbl = moves_lbl$roadtype
  shade_r2 = function(r2) {
    if (!is.finite(r2)) return("white")
    if (r2 >= 0.99) "mvsBlueTint" else if (r2 >= 0.95) "mvsYellowTint" else "mvsOrangeTint"
  }
  emit_subset_rows = function(df, lbl_map, out_name, sort_desc = TRUE) {
    df = df[as.character(df$category) != "overall", , drop = FALSE]
    ord = if ("rate_mae" %in% names(df)) df$rate_mae else df$n
    df = df[order(if (sort_desc) -ord else ord), ]
    lines = character(0)
    for (i in seq_len(nrow(df))) {
      code = as.character(df$category[i])
      nm = lbl_map[code]
      nm = if (is.na(nm)) sprintf("(%s)", code) else sprintf("%s (%s)", nm, code)
      r2c = df$rate_r2[i]
      r2s = if (is.na(r2c)) "--" else formatC(round(r2c, 3), digits = 3, format = "f")
      lines = c(lines, sprintf("%s & %s & %s & %s \\\\",
        nm, fmt_int(df$n[i]),
        fmt_dec(df$rate_mae[i], 2), r2s))
    }
    p = file.path(BLOCK_DIR, out_name)
    writeLines(c("% Auto-generated by results/99_write_macros.R",
                 "% cols: label (code) & n & rate MAE & rate R^2",
                 "% Ends with \\bottomrule.", lines, "\\bottomrule"), p)
    log_ok(sprintf("wrote %s (%d rows)", p, length(lines)))
  }
  if (!is.null(rmv$per_fueltype))   emit_subset_rows(as.data.frame(rmv$per_fueltype),   ft_lbl, "_rate_fueltype_rows.tex")
  if (!is.null(rmv$per_sourcetype)) emit_subset_rows(as.data.frame(rmv$per_sourcetype), st_lbl, "_rate_sourcetype_rows.tex")
  if (!is.null(rmv$per_roadtype))   emit_subset_rows(as.data.frame(rmv$per_roadtype),   rt_lbl, "_rate_roadtype_rows.tex")
}

# -- Perturbation ladder + bus-electrification scenario (live rate API) ------
ladder = read_json("rate_scenarios/perturbation_ladder")
if (!is.null(ladder)) {
  lm = as.data.frame(ladder$by_magnitude)
  cmds = c(cmds, "% --- Rate model marginal effects: perturbation ladder (live rate API) ---",
    newcmd("StatRateLadderCounties", fmt_int(ladder$cohort$n_counties)),
    newcmd("StatRateLadderYear",     fmt_year(ladder$year)),
    newcmd("StatBusNChanged", fmt_int({
      nch = NA_real_
      if (!is.null(ladder$by_magnitude$n_changed_cells)) {
        nch = as.numeric(ladder$by_magnitude$n_changed_cells)[1]
      }
      nch
    })),
    newcmd("StatRateLadderSteps", {
      pcts = sort(unique(as.integer(round(
        as.numeric(ladder$by_magnitude$pct) * 100))))
      pcts = pcts[is.finite(pcts)]
      paste(pcts, collapse = "/")
    }),
    newcmd("StatRateLadderMono",     ifelse(isTRUE(ladder$verdicts$monotone_decreasing), "monotone", "non-monotone")),
    newcmd("StatRateLadderZeroWrong",ifelse(isTRUE(ladder$verdicts$zero_wrong_direction_counties), "0", ">0")),
    newcmd("StatRateLadderLinCV",    fmt_real(ladder$verdicts$linearity_cv, 2)),
    "\\newcommand{\\StatRateLadderDiff}[1]{\\csname StatRateLadderDiff@#1\\endcsname}",
    "\\newcommand{\\StatRateLadderPct}[1]{\\csname StatRateLadderPct@#1\\endcsname}",
    "\\newcommand{\\StatRateLadderDown}[1]{\\csname StatRateLadderDown@#1\\endcsname}",
    "\\newcommand{\\StatRateLadderUp}[1]{\\csname StatRateLadderUp@#1\\endcsname}")
  # Prose number rule; ci = delta_bounds() for the same step sets decimals.
  fmt_lad = function(x, p, ci) mvs_prose_qty(x, p, dp = mvs_prose_dp(p, ci$ci_lo, ci$ci_hi))
  fmt_lad_ci = function(ci, p) mvs_prose_ci(ci$ci_lo, ci$ci_hi, p)
  ladder_rows = character(0)
  for (i in seq_len(nrow(lm))) {
    key = as.integer(round(lm$pct[i] * 100))
    p_lad = as.character(lm$pollutant[i] %||% "98")
    ci = delta_bounds(sprintf("bus_%s_%d", p_lad, key), lm$country_diff[i], lm$pct_change[i])
    cmds = c(cmds,
      csname_def(paste0("StatRateLadderDiff@", key), fmt_lad(lm$country_diff[i], p_lad, ci)),
      csname_def(paste0("StatRateLadderPct@",  key), fmt_dec(lm$pct_change[i] * 100, 3)),
      csname_def(paste0("StatRateLadderDiffCi@", key), fmt_lad_ci(ci, p_lad)),
      csname_def(paste0("StatRateLadderPctCi@", key),
                 mvs_prose_pct_ci(ci$pct$ci_lo, ci$pct$ci_hi)),
      csname_def(paste0("StatRateLadderDown@", key), fmt_int(lm$n_counties_down[i])),
      csname_def(paste0("StatRateLadderUp@",   key), fmt_int(lm$n_counties_up[i])))
    ladder_rows = c(ladder_rows, sprintf(
      "%d\\%% & %s & %s & %s & %s & %s \\\\",
      key, fmt_lad(lm$country_diff[i], p_lad, ci),
      fmt_lad_ci(ci, p_lad),
      fmt_dec(lm$pct_change[i] * 100, 3),
      fmt_int(lm$n_counties_down[i]), fmt_int(lm$n_counties_up[i])))
  }
  # Multi-pollutant ladder body (CO2e / NOx / PM2.5) with CIs.
  # Group by diversion step so each planning cut shows all three
  # pollutants and both intervals in one block.
  bp_lad = ladder$by_pollutant
  if (!is.null(bp_lad) && length(bp_lad)) {
    poll_order = intersect(c("98", "3", "110"), names(bp_lad))
    mp_tbl = list()
    recs = lapply(poll_order, function(p) as.data.frame(bp_lad[[p]]))
    names(recs) = poll_order
    labs = c("98" = "CO$_2$e", "3" = "NO$_x$", "110" = "PM$_{2.5}$")
    pcts = sort(unique(unlist(lapply(recs, function(r) as.numeric(r$pct)))))
    for (pct_i in pcts) {
      for (p in poll_order) {
        rec = recs[[p]]
        hit = rec[abs(as.numeric(rec$pct) - pct_i) < 1e-9, ]
        if (!nrow(hit)) next
        key = as.integer(round(pct_i * 100))
        ci = delta_bounds(sprintf("bus_%s_%d", p, key), hit$country_diff[1],
                          hit$pct_change[1])
        mp_tbl[[length(mp_tbl) + 1L]] = list(
          key = key, p = p, est = as.numeric(hit$country_diff[1])[1],
          lo = ci$ci_lo, hi = ci$ci_hi,
          pest = as.numeric(hit$pct_change[1])[1],
          plo = ci$pct$ci_lo, phi = ci$pct$ci_hi)
        add_interval(
          id = sprintf("ladder_%s_%d", p, key), kind = "delta",
          pollutant = p, cut = pct_i,
          estimate_tons = as.numeric(hit$country_diff[1])[1],
          h95_tons = ci$h95, ci_lo_tons = ci$ci_lo, ci_hi_tons = ci$ci_hi,
          pct_estimate = ci$pct$estimate, h95_pct = ci$pct$h95,
          pct_ci_lo = ci$pct$ci_lo, pct_ci_hi = ci$pct$ci_hi,
          served = ci$served,
          display = fmt_lad(hit$country_diff[1], p, ci),
          display_ci = fmt_lad_ci(ci, p),
          display_pct_ci = mvs_prose_pct_ci(ci$pct$ci_lo, ci$pct$ci_hi))
      }
    }
    # Number rule (see MVS_TBL_SPEC): decimals per pollutant across every
    # diversion step; the zero-interval pill sits once per row, on the tons
    # interval (the percent interval is the same test and stays bare).
    mp_dp = lapply(poll_order, function(p) {
      rs = Filter(function(r) identical(r$p, p), mp_tbl)
      list(t = mvs_tbl_dp(p, rs), p = mvs_pct_dp(rs))
    })
    names(mp_dp) = poll_order
    mp_rows = vapply(mp_tbl, function(r) {
      dv = mvs_tbl_spec(r$p)$div
      dpT = mp_dp[[r$p]]$t; dpP = mp_dp[[r$p]]$p
      sprintf("%d\\%% & %s & %s & %s & %s & %s \\\\",
              r$key, mvs_poll_pill(r$p),
              mvs_fx(r$est / dv, dpT),
              mvs_ci_cell(mvs_fx_ci(r$lo / dv, r$hi / dv, dpT), r$lo, r$hi),
              mvs_fx(r$pest * 100, dpP),
              mvs_fx_ci(r$plo * 100, r$phi * 100, dpP))
    }, character(1))
    mp_path = file.path(BLOCK_DIR, "_rate_ladder_rows_3pol.tex")
    writeLines(c("% Auto-generated by results/99_write_macros.R",
                 "% cols: diverted & pollutant pill & Delta (CO2e thousand US tons; NOx, PM2.5 US tons; unit in header) & 95% CI & Delta (%) & 95% CI",
                 "% Ends with \\bottomrule.", mp_rows, "\\bottomrule"), mp_path)
    log_ok(sprintf("wrote %s (%d rows)", mp_path, length(mp_rows)))
    cmds = c(cmds,
      "\\newcommand{\\StatRateBusPolDiff}[1]{\\csname StatRateBusPolDiff@#1\\endcsname}",
      "\\newcommand{\\StatRateBusPolDiffCi}[1]{\\csname StatRateBusPolDiffCi@#1\\endcsname}",
      "\\newcommand{\\StatRateBusPolPct}[1]{\\csname StatRateBusPolPct@#1\\endcsname}",
      "\\newcommand{\\StatRateBusPolPctCi}[1]{\\csname StatRateBusPolPctCi@#1\\endcsname}")
    for (p in poll_order) {
      rec = as.data.frame(bp_lad[[p]])
      h = rec[abs(as.numeric(rec$pct) - 0.10) < 1e-9, ]
      if (!nrow(h)) next
      ci = delta_bounds(sprintf("bus_%s_10", p), h$country_diff[1], h$pct_change[1])
      cmds = c(cmds,
        csname_def(paste0("StatRateBusPolDiff@", p), fmt_lad(h$country_diff[1], p, ci)),
        csname_def(paste0("StatRateBusPolDiffCi@", p), fmt_lad_ci(ci, p)),
        csname_def(paste0("StatRateBusPolPct@", p),
                   fmt_dec_abs(h$pct_change[1] * 100, 3)),
        csname_def(paste0("StatRateBusPolPctCi@", p),
                   sprintf("%s\\%%", mvs_prose_pct_ci(ci$pct$ci_lo, ci$pct$ci_hi))))
    }
  }
  cmds = c(cmds, "")
  lp = file.path(BLOCK_DIR, "_rate_ladder_rows.tex")
  writeLines(c("% Auto-generated by results/99_write_macros.R",
               "% cols: magnitude & CO2e diff (g) & 95% CI & diff% & counties reduced & counties increased",
               "% Ends with \\bottomrule.", ladder_rows, "\\bottomrule"), lp)
  log_ok(sprintf("wrote %s (%d rows)", lp, length(ladder_rows)))
}

bus = read_json("rate_scenarios/bus_electrification")
if (!is.null(bus)) {
  cmds = c(cmds, "% --- Rate model bus-electrification headline (live rate API) ---",
    newcmd("StatRateBusYear",      fmt_year(bus$year)),
    newcmd("StatRateBusCounties",  fmt_int(bus$n_top_counties)),
    newcmd("StatRateBusPctDivert", fmt_int(bus$divert_fraction * 100)),
    newcmd("StatRateBusBaseline",  fmt_qty(bus$country_baseline)),
    newcmd("StatRateBusScenario",  fmt_qty(bus$country_scenario)),
    newcmd("StatRateBusDiff",      {
      p_bus = as.character(bus$pollutant %||% "98")
      ci = delta_bounds(sprintf("bus_%s_%d", p_bus, as.integer(round(bus$divert_fraction * 100))),
                        bus$country_diff, bus$pct_change)
      mvs_prose_qty(bus$country_diff, p_bus, dp = mvs_prose_dp(p_bus, ci$ci_lo, ci$ci_hi))
    }),
    newcmd("StatRateBusDiffCi",    {
      p_bus = as.character(bus$pollutant %||% "98")
      ci = delta_bounds(sprintf("bus_%s_%d", p_bus, as.integer(round(bus$divert_fraction * 100))),
                        bus$country_diff, bus$pct_change)
      mvs_prose_ci(ci$ci_lo, ci$ci_hi, p_bus)
    }),
    newcmd("StatRateBusPct",       fmt_dec_abs(bus$pct_change * 100, 3)),
    "% source: results/data/rate_scenarios/perturbation_ladder.json by_magnitude, pollutant 98, pct == 1 (100% step): -pct_change * 100",
    newcmd("StatRateBusSharePct", {
      lm100 = lm[as.character(lm$pollutant) == "98" & abs(as.numeric(lm$pct) - 1) < 1e-9, , drop = FALSE]
      if (nrow(lm100) != 1L) stop("StatRateBusSharePct: expected exactly one pollutant-98 100% ladder row")
      fmt_dec(-as.numeric(lm100$pct_change) * 100, 2)
    }),
    newcmd("StatRateBusPctCi",     {
      p_bus = as.character(bus$pollutant %||% "98")
      ci = delta_bounds(sprintf("bus_%s_%d", p_bus, as.integer(round(bus$divert_fraction * 100))),
                        bus$country_diff, bus$pct_change)
      sprintf("%s\\%%", mvs_prose_pct_ci(ci$pct$ci_lo, ci$pct$ci_hi))
    }),
    newcmd("StatRateBusDown",      fmt_int(bus$n_counties_down)),
    newcmd("StatRateBusUp",        fmt_int(bus$n_counties_up)),
    newcmd("StatRateBusDir",       bus$direction),
    "")
}

# ===========================================================================
# METHODS + VALIDATION (eleven pollutants)
# results/11_rate_validation_all.R -> results/data/rate_validation_all.json
# (falls back to rate_validation_3pol.json if the all-11 run has not landed)
# ===========================================================================
if (!is.null(mvs)) {

  # Magnitude-aware significant-figure formatter. Keeps 4 significant digits
  # but never renders scientific notation (LaTeX tables read badly with it).
  fmt_sig = function(x, sig = 4) {
    x = as.numeric(x)
    if (length(x) == 0 || !is.finite(x[[1]])) return("--")
    x = x[[1]]
    if (x == 0) return("0")
    mag = floor(log10(abs(x)))
    dp  = max(0, sig - 1 - mag)
    dp  = min(dp, 8)
    formatC(x, format = "f", digits = dp, big.mark = "\\,")
  }
  # Table 2 MAE/RMSE: smallest served MAE is ~0.0005 (three leading
  # zeros). One more decimal = 4 d.p. for every value in the column.
  fmt_err = function(x) {
    x = as.numeric(x)
    if (length(x) == 0 || !is.finite(x[[1]])) return("--")
    formatC(x[[1]], format = "f", digits = 4, big.mark = "\\,")
  }
  # Signed percentage with an explicit sign (calibration error reads as a
  # direction: negative = under-reports the national total).
  fmt_signed = function(x, digits = 1) {
    x = as.numeric(x)
    if (length(x) == 0 || !is.finite(x[[1]])) return("--")
    x = x[[1]]
    sprintf("%s%s", if (x > 0) "+" else if (x < 0) "$-$" else "",
            formatC(abs(x), format = "f", digits = digits, big.mark = "\\,"))
  }
  # Fixed-decimal formatter that typesets a real minus sign rather than the
  # hyphen formatC emits. Legacy champion R^2 is negative for NOx and PM2.5,
  # and "-0.0115" with a hyphen is a typographic error in a results table.
  fmt_dec_m = function(x, digits = 2) {
    x = as.numeric(x)
    if (length(x) == 0 || !is.finite(x[[1]])) return("--")
    x = x[[1]]
    s = formatC(abs(x), format = "f", digits = digits, big.mark = "\\,")
    if (x < 0) paste0("$-$", s) else s
  }
  # Subset category codes: normalize the two crossed-grouping spellings
  # ("3|42" for 98, "3x62" for 3/110) onto one typeset form.
  fmt_cat = function(s) {
    s = as.character(s)
    gsub("[|x]", "$\\\\times$", s)
  }

  # Planner importance, not EPA code: climate, NAAQS health, other
  # criteria, exhaust PM10, then brake/tire wear. Codes missing from
  # the served set are dropped; any unexpected served code is appended.
  PLANNER_ORDER = c("98", "110", "3", "33", "2", "31", "100",
                    "116", "117", "106", "107")
  scope_codes = if (!is.null(mvs$scope$pollutants)) {
    as.character(mvs$scope$pollutants)
  } else {
    c("98", "110", "3")
  }
  MVS_POLLUTANTS = c(intersect(PLANNER_ORDER, scope_codes),
                     setdiff(scope_codes, PLANNER_ORDER))

  cmds = c(cmds,
    "% =====================================================================",
    "% Methods + validation, eleven-pollutant RT-W (\\Mvs* namespace)",
    "% Source: live GET /model/summary overlay; disk JSON only for fields the API does not serve",
    "% =====================================================================",
    "% --- Fixed validation contract ---",
    newcmd("MvsValN",             {
      nv = as.numeric(served_meta("98", "n_val_total"))
      if (is.finite(nv)) fmt_int(nv) else fmt_int(mvs$split$n_val)
    }),
    newcmd("MvsValSeed",          fmt_int(mvs$split$seed)),
    newcmd("MvsValFingerprint",   {
      fp = served_meta("98", "split_fingerprint")
      if (nzchar(fp) && !identical(fp, "NA")) {
        sprintf("\\texttt{%s}", fp)
      } else {
        sprintf("\\texttt{%s}", mvs$split$fingerprint)
      }
    }),
    newcmd("MvsValTrainPct",      fmt_int(mvs$split$ratio * 100)),
    newcmd("MvsValHoldoutPct",    fmt_int((1 - mvs$split$ratio) * 100)),
    newcmd("MvsValNReproductions", fmt_int(mvs$split$n_reproductions %||% 1)),
    newcmd("MvsValNPollutants",   fmt_int(length(MVS_POLLUTANTS))),
    "")

  # -- Per-pollutant dispatchers -------------------------------------------
  dispatchers = c(
    "MvsValName", "MvsValLabel", "MvsValTrees", "MvsValMeanY",
    "MvsChampMae", "MvsChampMaePct", "MvsChampRSq", "MvsChampRmse",
    "MvsChampRmsePct", "MvsChampNeg", "MvsChampCalib", "MvsChampCalibErr",
    "MvsChampBTwo",
    "MvsRateMae", "MvsRateMaePct", "MvsRateMaePctRange", "MvsRateRSq",
    "MvsRateRmse",
    "MvsRateRmsePct", "MvsRateNeg", "MvsRateCalib", "MvsRateCalibErr",
    "StatCalibAbsPct",
    "MvsRateBTwo",
    "MvsImpMaeFactor", "MvsImpMaePct", "MvsImpRmseFactor", "MvsImpRSqGain",
    "MvsImpNegFixed", "MvsImpBTwoFixed", "MvsImpCalibFactor",
    "MvsSubTotal", "MvsSubComparable", "MvsSubRemoved", "MvsSubBetter",
    "MvsSubPctBetter", "MvsSubRegressed", "MvsSubMedianRatio",
    "MvsSubWeightedRatio", "MvsSubWorstRatio", "MvsSubWorstCat",
    "MvsSubBestRatio", "MvsSubRateWMae", "MvsSubChampWMae",
    "MvsPartAMib", "MvsPartBMib", "MvsZeroInfl", "MvsFtNine")

  cmds = c(cmds, "% --- Per-pollutant dispatchers (\\MvsChampMae{98} etc.) ---",
    "% StatCalibAbsPct{p} = |MvsRateCalibErr@p| (percent, number only, 2 dp); source: results/data/rate_validation_all.json rate$calib_error_pct. Digits cannot sit in a TeX macro name, so call \\StatCalibAbsPct{98}, {110}, {3}, {2}.")
  for (d in dispatchers) {
    cmds = c(cmds, sprintf("\\newcommand{\\%s}[1]{\\csname %s@#1\\endcsname}", d, d))
  }

  empty_m = list(mae = NA_real_, rmse = NA_real_, r2 = NA_real_,
                 n_negative_preds = NA_integer_, sum_ratio = NA_real_,
                 mae_pct_of_mean = NA_real_, rmse_pct_of_mean = NA_real_,
                 calib_error_pct = NA_real_, b2_cells = NA_integer_)
  empty_im = list(mae_factor = NA_real_, mae_pct = NA_real_, rmse_factor = NA_real_,
                  r2_abs_gain = NA_real_, neg_eliminated = NA_integer_,
                  b2_fixed = NA_integer_, calib_abs_improvement = NA_real_)
  empty_ss = list(n_subsets_total = NA_integer_, n_comparable = NA_integer_,
                  n_removed_by_floor = NA_integer_, n_better = NA_integer_,
                  pct_better = NA_real_, n_regressed_gt5pct = NA_integer_,
                  median_ratio = NA_real_, mean_ratio_nval_weighted = NA_real_,
                  worst_ratio = NA_real_, worst_category = "--",
                  best_ratio = NA_real_, rate_weighted_mae = NA_real_,
                  champ_weighted_mae = NA_real_)

  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) { log_warn(sprintf("missing pollutant %s in rate_validation_all", p)); next }
    ch = e$champion; if (is.null(ch) || length(ch) == 0) ch = empty_m
    rt = e$rate; if (is.null(rt) || length(rt) == 0) rt = empty_m
    # Overlay live /model/summary validation when the API serves it.
    for (fld in c("mae", "rmse", "r2", "mae_pct_of_mean")) {
      live = served_val(p, fld)
      if (is.finite(live)) rt[[fld]] = live
    }
    live_mean = served_val(p, "val_mean")
    if (is.finite(live_mean)) e$val_mean_y = live_mean
    live_range = served_val(p, "mae_pct_of_range")
    e$rate = rt
    mvs$pollutants[[p]]$rate = rt
    if (is.finite(live_mean)) mvs$pollutants[[p]]$val_mean_y = live_mean
    im = e$improvement; if (is.null(im)) im = empty_im
    ss = e$subsets_summary; if (is.null(ss)) ss = empty_ss
    zi = if (!is.null(mvs$zero_inflation)) mvs$zero_inflation[[p]] else NULL
    cmds = c(cmds,
      sprintf("%% -- pollutant %s (%s) --", p, e$name),
      csname_def(paste0("MvsValName@",  p), e$name),
      csname_def(paste0("MvsValLabel@", p), e$label),
      csname_def(paste0("MvsValTrees@", p), fmt_int(e$trees)),
      csname_def(paste0("MvsValMeanY@", p), fmt_sig(e$val_mean_y)),
      # champion
      csname_def(paste0("MvsChampMae@",      p), fmt_sig(ch$mae)),
      csname_def(paste0("MvsChampMaePct@",   p), fmt_dec(ch$mae_pct_of_mean, 1)),
      csname_def(paste0("MvsChampRSq@",      p), fmt_dec_m(ch$r2, 4)),
      csname_def(paste0("MvsChampRmse@",     p), fmt_sig(ch$rmse)),
      csname_def(paste0("MvsChampRmsePct@",  p), fmt_int(ch$rmse_pct_of_mean)),
      csname_def(paste0("MvsChampNeg@",      p), fmt_int(ch$n_negative_preds)),
      csname_def(paste0("MvsChampCalib@",    p), fmt_dec(ch$sum_ratio, 4)),
      csname_def(paste0("MvsChampCalibErr@", p), fmt_signed(ch$calib_error_pct, 1)),
      csname_def(paste0("MvsChampBTwo@",     p), fmt_int(ch$b2_cells)),
      # rate model
      csname_def(paste0("MvsRateMae@",      p), fmt_err(rt$mae)),
      csname_def(paste0("MvsRateMaePct@",   p), {
        mpct = as.numeric(rt$mae_pct_of_mean)
        if (!length(mpct) || !is.finite(mpct[[1]])) {
          stop(sprintf("P36: MvsRateMaePct is blank for pollutant %s", p))
        }
        fmt_dec(mpct[[1]], 1)
      }),
      csname_def(paste0("MvsRateRSq@",      p), fmt_dec_m(rt$r2, 4)),
      csname_def(paste0("MvsRateRmse@",     p), fmt_err(rt$rmse)),
      csname_def(paste0("MvsRateRmsePct@",  p), fmt_int(rt$rmse_pct_of_mean)),
      csname_def(paste0("MvsRateMaePctRange@", p), {
        if (is.finite(live_range)) fmt_dec(live_range, 6) else "--"
      }),
      csname_def(paste0("MvsRateNeg@",      p), fmt_int(rt$n_negative_preds)),
      csname_def(paste0("MvsRateCalib@",    p), fmt_dec(rt$sum_ratio, 4)),
      csname_def(paste0("MvsRateCalibErr@", p), fmt_signed(rt$calib_error_pct, 2)),
      csname_def(paste0("StatCalibAbsPct@",  p), fmt_dec(abs(as.numeric(rt$calib_error_pct)[1]), 2)),
      csname_def(paste0("MvsRateBTwo@",     p), fmt_int(rt$b2_cells)),
      # improvement
      csname_def(paste0("MvsImpMaeFactor@",   p), fmt_dec(im$mae_factor, 1)),
      csname_def(paste0("MvsImpMaePct@",      p), fmt_dec(abs(im$mae_pct), 1)),
      csname_def(paste0("MvsImpRmseFactor@",  p), fmt_dec(im$rmse_factor, 1)),
      csname_def(paste0("MvsImpRSqGain@",     p), fmt_dec(im$r2_abs_gain, 3)),
      csname_def(paste0("MvsImpNegFixed@",    p), fmt_int(im$neg_eliminated)),
      csname_def(paste0("MvsImpBTwoFixed@",   p), fmt_int(im$b2_fixed)),
      csname_def(paste0("MvsImpCalibFactor@", p), fmt_dec(im$calib_abs_improvement, 1)),
      # per-subset summary (magnitude-floor filtered)
      csname_def(paste0("MvsSubTotal@",         p), fmt_int(ss$n_subsets_total)),
      csname_def(paste0("MvsSubComparable@",    p), fmt_int(ss$n_comparable)),
      csname_def(paste0("MvsSubRemoved@",       p), fmt_int(ss$n_removed_by_floor)),
      csname_def(paste0("MvsSubBetter@",        p), fmt_int(ss$n_better)),
      csname_def(paste0("MvsSubPctBetter@",     p), fmt_dec(ss$pct_better, 1)),
      csname_def(paste0("MvsSubRegressed@",     p), fmt_int(ss$n_regressed_gt5pct)),
      csname_def(paste0("MvsSubMedianRatio@",   p), fmt_dec(ss$median_ratio, 3)),
      csname_def(paste0("MvsSubWeightedRatio@", p), fmt_dec(ss$mean_ratio_nval_weighted, 3)),
      csname_def(paste0("MvsSubWorstRatio@",    p), fmt_dec(ss$worst_ratio, 3)),
      csname_def(paste0("MvsSubWorstCat@",      p), fmt_cat(ss$worst_category)),
      csname_def(paste0("MvsSubBestRatio@",     p), fmt_dec(ss$best_ratio, 3)),
      csname_def(paste0("MvsSubRateWMae@",      p), fmt_sig(ss$rate_weighted_mae)),
      csname_def(paste0("MvsSubChampWMae@",     p), fmt_sig(ss$champ_weighted_mae)),
      # model footprint + regime
      csname_def(paste0("MvsPartAMib@", p), fmt_dec(e$partA_mib, 2)),
      csname_def(paste0("MvsPartBMib@", p), fmt_dec(e$partB_mib, 2)),
      csname_def(paste0("MvsZeroInfl@", p),
                 if (is.null(zi)) "--" else fmt_dec(as.numeric(zi) * 100, 1)),
      csname_def(paste0("MvsFtNine@",   p),
                 if (isTRUE(e$ft9_hardcoded)) "yes" else "no"))
  }
  cmds = c(cmds, "")

  # -- Method constants (from the API-sourced JSON; no params/ read) ------
  mm = mvs$method
  cmds = c(cmds, "% --- Method constants (RT-W recipe, from /model/summary) ---",
    newcmd("MvsMethObjective",   mm$objective %||% "tweedie"),
    newcmd("MvsMethVarPower",    fmt_dec(mm$variance_power %||% 1.1, 1)),
    newcmd("MvsMethNFeatures",   fmt_int(mm$n_features %||% 6)),
    newcmd("MvsMethPartBTrees",  fmt_int(mm$part_b_trees %||% 500)),
    newcmd("MvsMethVersion",     sprintf("\\texttt{%s}", mm$version %||% "rate_v1")),
    newcmd("MvsMethVariant",     sprintf("\\texttt{%s}", mm$variant %||% "RT-W")),
    newcmd("MvsMethWeighting",   "VMT-weighted Part A"),
    newcmd("MvsMethCatSmooth",   "1.0"),
    newcmd("MvsMethRecipe",      mm$recipe %||% "RT-W"),
    "")

  # -- Part B rationale (only when the JSON carries it) ---------------------
  pb = mvs$part_b_rationale
  if (!is.null(pb) && is.finite(as.numeric(pb$frac_vmt_zero_val))) {
    cmds = c(cmds, "% --- Part B rationale (off-network vmt=0 segment) ---",
      newcmd("MvsPartBVmtZeroPct",   fmt_dec(pb$frac_vmt_zero_val * 100, 1)),
      newcmd("MvsPartBNonzeroPct",   fmt_dec(pb$frac_nonzero_y_given_vmt0_val * 100, 1)),
      newcmd("MvsPartBOffNetPct",    fmt_dec(pb$frac_offnetwork_of_vmt0 * 100, 1)),
      newcmd("MvsPartBOffNetMean",   fmt_int(pb$offnetwork_mean_g)),
      "")
  }

  # -- CO2e Part A / Part B decomposition (recorded at 500 trees only) -------
  pd = mvs$pollutants[["98"]]$part_decomposition
  if (!is.null(pd) && is.finite(as.numeric(pd$part_a_mae))) {
    cmds = c(cmds, "% --- CO2e Part A / Part B decomposition (500-tree round-1 model) ---",
      newcmd("MvsPartAMaeCOTwoE",   fmt_dec(pd$part_a_mae, 2)),
      newcmd("MvsPartBMaeCOTwoE",   fmt_dec(pd$part_b_mae, 2)),
      newcmd("MvsPartDecompTrees",  fmt_int(pd$trees)),
      newcmd("MvsPartDecompNVmtPos", fmt_int(pd$n_vmt_gt0)),
      newcmd("MvsPartDecompNVmtZero", fmt_int(pd$n_vmt_eq0)),
      "")
  }

  # -- Fueltype-9 hard-code (measured on NOx) -------------------------------
  f9 = mvs$pollutants[["3"]][["ft9"]]
  if (is.list(f9) && !is.null(f9$val_rows)) {
    cmds = c(cmds, "% --- Fueltype 9 (electric) hard-code, measured on NOx ---",
      newcmd("MvsFtNineRows",       fmt_int(f9$val_rows)),
      newcmd("MvsFtNineFrac",       fmt_dec(f9$val_frac * 100, 1)),
      newcmd("MvsFtNineLeakBefore", fmt_sig(f9$leak_before)),
      "")
  }

  # -- CO (pollutant 2): the one honest miss (R2 < 0.99; other gates pass) --
  co = mvs$co_robustness
  if (!is.null(co) && !is.null(co$rate)) {
    for (fld in c("mae", "rmse", "r2", "mae_pct_of_mean")) {
      live = served_val("2", fld)
      if (is.finite(live)) co$rate[[fld]] = live
    }
    cmds = c(cmds, "% --- CO (pollutant 2): honest miss; calibration/direction pass ---",
      newcmd("MvsCoTrees",       fmt_int(co$trees %||% co$rate$trees)),
      newcmd("MvsCoRateMae",     fmt_sig(co$rate$mae)),
      newcmd("MvsCoRateRSq",     fmt_dec(co$rate$r2, 4)),
      newcmd("MvsCoRateCalib",   fmt_dec(co$rate$sum_ratio, 4)),
      newcmd("MvsCoRateNeg",     fmt_int(co$rate$n_negative_preds)),
      newcmd("MvsCoRateBTwo",    fmt_int(co$rate$b2_cells)),
      newcmd("MvsCoGates",       fmt_int(co$gates_passed %||% 3)),
      newcmd("MvsCoCalibStatus", if (is.finite(co$rate$sum_ratio) &&
                                     co$rate$sum_ratio >= 0.95 &&
                                     co$rate$sum_ratio <= 1.05) "MET" else "UNMET"),
      "")
  }

  # -- Main scorecard table body (one RT-W row per pollutant) --------------
  # Keep Neg. preds as printed. Do not invent 0 for a JSON null.
  # Tree budget is "N trees", not "Nt" (that reads as tonnes).
  paper_pol_label = function(p, e) {
    if (identical(as.character(p), "110")) return("Primary exhaust PM$_{2.5}$")
    if (identical(as.character(p), "100")) return("Primary exhaust PM$_{10}$")
    e$label
  }
  scf_rows = character(0)
  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) next
    scf_rows = c(scf_rows, sprintf(
      "%s (%s) & RT-W, %s trees & %s & %s & %s & %s & %s & %s \\\\",
      paper_pol_label(p, e), p,
      fmt_int(e$trees),
      fmt_err(e$rate$mae),
      {
        mpct = as.numeric(e$rate$mae_pct_of_mean)
        if (!length(mpct) || !is.finite(mpct[[1]])) {
          stop(sprintf("P36: scorecard MAE%% is blank for pollutant %s", p))
        }
        fmt_dec(mpct[[1]], 1)
      },
      fmt_dec_m(e$rate$r2, 4), fmt_err(e$rate$rmse),
      fmt_int(e$rate$n_negative_preds),
      fmt_dec(e$rate$sum_ratio, 4)))
  }
  scf_path = file.path(BLOCK_DIR, "_mvs_scorecard_full_rows.tex")
  writeLines(c("% Auto-generated by results/99_write_macros.R",
               "% cols: pollutant & model & MAE & MAE%mean & R2 & RMSE & neg & sum-ratio",
               "% Order: planner importance (CO2e, PM2.5, NOx, ...), not EPA code.",
               "% Ends with \\bottomrule.", scf_rows, "\\bottomrule"), scf_path)
  log_ok(sprintf("wrote %s (%d rows)", scf_path, length(scf_rows)))


  # Main-text scorecard (paper design scheme): plain name, muted code, group
  # pill, total vs MOVES (ratio), typical error (% of mean), R^2, verdict pill.
  # Groups and the verdict are decided here, never typed per row.
  MVS_PLAIN = c("98" = "Carbon dioxide equivalent",
                "110" = "Exhaust fine particles (PM$_{2.5}$)",
                "3" = "Nitrogen oxides (NO$_x$)",
                "33" = "Nitrogen dioxide (NO$_2$)",
                "2" = "Carbon monoxide",
                "31" = "Sulfur dioxide (SO$_2$)",
                "100" = "Exhaust coarse particles (PM$_{10}$)",
                "116" = "Brake-wear fine particles (PM$_{2.5}$)",
                "117" = "Tire-wear fine particles (PM$_{2.5}$)",
                "106" = "Brake-wear coarse particles (PM$_{10}$)",
                "107" = "Tire-wear coarse particles (PM$_{10}$)")
  mvs_plain_name = function(p, e) {
    nm = MVS_PLAIN[as.character(p)]
    if (is.na(nm)) paper_pol_label(p, e) else unname(nm)
  }
  # Group pill: Climate (blue), Health (pink), Other (neutral), Wear (purple).
  MVS_GROUP = c("98" = "Climate", "110" = "Health", "3" = "Health", "33" = "Health",
                "2" = "Other", "31" = "Other", "100" = "Other",
                "116" = "Wear", "117" = "Wear", "106" = "Wear", "107" = "Wear")
  MVS_GROUP_COL = c(Climate = "blue", Health = "pink", Other = "neutral", Wear = "purple")
  MVS_HEADLINE = c("98", "110", "3")
  MVS_RSQ_GATE = 0.99; MVS_CAL_LO = 0.95; MVS_CAL_HI = 1.05; MVS_TIGHT = 0.01
  mvs_group_pill = function(p) {
    g = MVS_GROUP[as.character(p)]
    if (is.na(g)) g = "Other"
    sprintf("\\mvsPill{%s}{%s}", MVS_GROUP_COL[[g]], g)
  }
  mvs_verdict_pill = function(r2, ratio) {
    r2 = as.numeric(r2)[1]; ratio = as.numeric(ratio)[1]
    ok_r2 = is.finite(r2) && r2 >= MVS_RSQ_GATE
    ok_cal = is.finite(ratio) && ratio >= MVS_CAL_LO && ratio <= MVS_CAL_HI
    if (ok_r2 && ok_cal && abs(ratio - 1) <= MVS_TIGHT) "\\mvsPill{blue}{Within 1\\%}"
    else if (ok_r2 && ok_cal) "\\mvsPill{yellow}{Within 5\\%}"
    else "\\mvsPill{orange}{Weaker fit}"
  }
  sc_group_row = function(label) sprintf(
    "\\multicolumn{8}{l}{\\cellcolor{mvsNeutralTint}\\textbf{%s}} \\\\", label)
  # Signed difference from MOVES (percent) + in-cell bar; one shared bar scale
  # (largest |difference| over the served pollutants), same values as the retired totals-check table.
  sc_abs = vapply(MVS_POLLUTANTS, function(p) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) NA_real_ else abs(as.numeric(e$rate$calib_error_pct)[1])
  }, numeric(1))
  sc_bar_max = if (any(is.finite(sc_abs))) max(sc_abs, na.rm = TRUE) else 0
  sc_rows = character(0)
  head_done = FALSE; rest_done = FALSE
  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) next
    if (p %in% MVS_HEADLINE && !head_done) {
      sc_rows = c(sc_rows, sc_group_row("Headline pollutants")); head_done = TRUE
    }
    if (!(p %in% MVS_HEADLINE) && !rest_done) {
      sc_rows = c(sc_rows, sc_group_row("Other pollutants")); rest_done = TRUE
    }
    mpct = as.numeric(e$rate$mae_pct_of_mean)
    if (!length(mpct) || !is.finite(mpct[[1]])) {
      stop(sprintf("P36: scorecard MAE%% is blank for pollutant %s", p))
    }
    sc_rows = c(sc_rows, sprintf(
      "%s & %s & %s & %s & \\makebox[1.3cm][r]{%s\\%%}\\hspace{6pt}\\mvsBar{%s}{%s} & %s & %s & %s \\\\",
      mvs_plain_name(p, e), p, mvs_group_pill(p),
      fmt_dec(e$rate$sum_ratio, 4),
      fmt_signed(e$rate$calib_error_pct, 2),
      formatC(as.numeric(e$rate$calib_error_pct)[1], format = "f", digits = 2),
      formatC(sc_bar_max, format = "f", digits = 4),
      fmt_dec(mpct[[1]], 1),
      fmt_dec_m(e$rate$r2, 4),
      mvs_verdict_pill(e$rate$r2, e$rate$sum_ratio)))
  }
  # Off-network records (MOVES road type 1; the per-vehicle part, rate_v2). Same
  # columns as above. Totals ratio, from the promoted report (held-out road type 1
  # rows with vehicles > 0, full-precision targets); typical error and R^2 from the
  # served roadtype|1 row of GET /model/summary (all held-out road type 1 rows).
  # Wear codes have no off-network part (constant zero) and are not listed.
  sc_off_rows = character(0)
  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e) || is.null(e$offnet) || isTRUE(e$offnet$constant_zero)) next
    perf = SERVED_PERF[[p]]
    rt1 = perf[perf$strata == "roadtype|1", , drop = FALSE]
    if (nrow(rt1) != 1L) stop(sprintf("served roadtype|1 row missing for %s", p))
    rt1_mpct = 100 * as.numeric(rt1$mae) / as.numeric(rt1$val_mean)
    off_cal = 100 * (as.numeric(e$offnet$totals_ratio) - 1)
    sc_off_rows = c(sc_off_rows, sprintf(
      "%s & %s & %s & %s & \\makebox[1.3cm][r]{%s\\%%}\\hspace{6pt}\\mvsBar{%s}{%s} & %s & %s & %s \\\\",
      mvs_plain_name(p, e), p, mvs_group_pill(p),
      fmt_dec(e$offnet$totals_ratio, 4),
      fmt_signed(off_cal, 2),
      formatC(off_cal, format = "f", digits = 2),
      formatC(max(sc_bar_max, abs(off_cal)), format = "f", digits = 4),
      fmt_dec(rt1_mpct, 1),
      fmt_dec_m(as.numeric(rt1$r2), 4),
      mvs_verdict_pill(as.numeric(rt1$r2), e$offnet$totals_ratio)))
  }
  if (length(sc_off_rows)) {
    sc_rows = c(sc_rows, sc_group_row("Off-network records (road type 1)"), sc_off_rows)
  }
  sc_path = file.path(BLOCK_DIR, "_mvs_scorecard_rows.tex")
  writeLines(c("% Auto-generated by results/99_write_macros.R",
               "% cols: pollutant & code (muted) & group pill & total vs MOVES (ratio) & signed difference from MOVES (%) with in-cell bar & typical error (% of mean) & R2 & verdict pill",
               "% Verdict: Within 1% = R2 >= 0.99, ratio in [0.95,1.05] and |ratio-1| <= 0.01; Within 5% = both gates pass; Weaker fit = a gate fails.",
               "% Order: planner importance; headline three first on a tinted group row.",
               "% Ends with \\bottomrule.", sc_rows, "\\bottomrule"), sc_path)
  log_ok(sprintf("wrote %s (%d rows incl. group rows)", sc_path, length(sc_rows)))

  n_served = length(MVS_POLLUTANTS)
  n_pass_rsq = 0L
  n_pass_calib = 0L
  n_pass_both = 0L
  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e) || is.null(e$rate)) next
    r2 = as.numeric(e$rate$r2)[1]
    cal = as.numeric(e$rate$sum_ratio)[1]
    ok_r2 = is.finite(r2) && r2 >= 0.99
    ok_cal = is.finite(cal) && cal >= 0.95 && cal <= 1.05
    if (ok_r2) n_pass_rsq = n_pass_rsq + 1L
    if (ok_cal) n_pass_calib = n_pass_calib + 1L
    if (ok_r2 && ok_cal) n_pass_both = n_pass_both + 1L
  }
  cmds = c(cmds,
    newcmd("StatPerfNRows", {
      nperf = if (!is.null(SERVED_PERF[["98"]])) nrow(SERVED_PERF[["98"]]) else 310L
      fmt_int(nperf)
    }),
    newcmd("MvsNServed", fmt_int(n_served)),
    newcmd("MvsNPassRsq", fmt_int(n_pass_rsq)),
    newcmd("MvsNPassCalib", fmt_int(n_pass_calib)),
    newcmd("MvsNPassGates", fmt_int(n_pass_both)),
    newcmd("MvsRsqGate", "0.99"),
    newcmd("MvsCalibLo", "0.95"),
    newcmd("MvsCalibHi", fmt_dec(CALIB_HI, 2)),
    "% source: (MvsCalibHi - 1) x 100 = half-width of the preset totals range, percent (number only)",
    newcmd("StatCalibBandPct", fmt_dec((CALIB_HI - 1) * 100, 0)),
    newcmd("MvsBTwoN", "36"),
    newcmd("MvsNGates", "4"),
    "")

  # -- Calibration table body ----------------------------------------------
  cal_abs = vapply(MVS_POLLUTANTS, function(p) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) NA_real_ else abs(as.numeric(e$rate$calib_error_pct)[1])
  }, numeric(1))
  cal_bar_max = if (any(is.finite(cal_abs))) max(cal_abs, na.rm = TRUE) else 0
  cal_rows = character(0)
  for (p in MVS_POLLUTANTS) {
    e = mvs$pollutants[[p]]
    if (is.null(e)) next
    cal_rows = c(cal_rows, sprintf(
      "%s & %s & \\makebox[1.3cm][r]{%s\\%%}\\hspace{6pt}\\mvsBar{%s}{%s} \\\\",
      mvs_plain_name(p, e),
      fmt_dec(e$rate$sum_ratio, 4),
      fmt_signed(e$rate$calib_error_pct, 2),
      formatC(as.numeric(e$rate$calib_error_pct)[1], format = "f", digits = 2),
      formatC(cal_bar_max, format = "f", digits = 4)))
  }
  cal_path = file.path(BLOCK_DIR, "_mvs_calibration_rows.tex")
  writeLines(c("% Auto-generated by results/99_write_macros.R",
               "% cols: pollutant & RT-W sum-ratio & signed err% with in-cell bar centred on zero (max = largest |err%|)",
               "% Ends with \\bottomrule.", cal_rows, "\\bottomrule"), cal_path)
  log_ok(sprintf("wrote %s (%d rows)", cal_path, length(cal_rows)))

  # -- Per-subset appendix tables (served model only) ----------------------
  # Fuel / source / road / fuel x source. No champion, no
  # ratio, no MAE CI, no regclass. Fuel x source uses
  # official MOVES names from refs.json, sorted by source
  # type then fuel. Tim asked to keep these tables; only
  # the opaque 2x53 IDs were the problem.
  # Appendix subset MAE / R2 from GET /model/summary performance
  # (not results/data/rate_validation_3pol_subsets.csv).
  {
    moves_lbl = mvs_moves_labels()
    parse_ftxst = function(cat) {
      tail = sub("^[^|]*\\|", "", as.character(cat)[1])
      parts = strsplit(tail, "[xX]", perl = TRUE)[[1]]
      if (length(parts) < 2) {
        return(list(fuel = NA_character_, source = NA_character_))
      }
      list(fuel = parts[[1]], source = parts[[2]])
    }
    lbl_for = function(grouping, code) {
      code = as.character(code)[1]
      if (identical(grouping, "fueltype_x_sourcetype")) {
        ids = parse_ftxst(code)
        st = mvs_moves_label("sourcetype", ids$source, moves_lbl)
        ft = mvs_moves_label("fueltype", ids$fuel, moves_lbl)
        if (is.na(st) || is.na(ft)) return("")
        return(sprintf(
          "%s --- %s",
          mvs_id_with_name("sourcetype", ids$source, moves_lbl),
          mvs_id_with_name("fueltype", ids$fuel, moves_lbl)))
      }
      kind = switch(grouping,
                    fueltype = "fueltype",
                    sourcetype = "sourcetype",
                    roadtype = "roadtype",
                    NULL)
      if (is.null(kind)) return("")
      id = sub("^[^|]*\\|", "", code)
      v = mvs_moves_label(kind, id, moves_lbl)
      if (is.na(v)) "" else mvs_id_with_name(kind, id, moves_lbl)
    }
    sort_subset = function(d, grouping) {
      if (identical(grouping, "fueltype_x_sourcetype")) {
        ids = lapply(d$strata_key, parse_ftxst)
        st = vapply(ids, function(x) x$source, character(1))
        ft = vapply(ids, function(x) x$fuel, character(1))
        st_rank = match(st, moves_lbl$st_order)
        ft_rank = match(ft, moves_lbl$ft_order)
        st_rank[is.na(st_rank)] = 999L
        ft_rank[is.na(ft_rank)] = 999L
        return(d[order(st_rank, ft_rank, st, ft), ])
      }
      d[order(-as.numeric(d$n)), ]
    }
    n_files = 0
    keep_groupings = c("fueltype", "sourcetype", "roadtype",
                       "fueltype_x_sourcetype")
    for (p in c("98", "3", "110")) {
      perf = SERVED_PERF[[as.character(p)[1]]]
      if (is.null(perf) || !nrow(perf)) next
      for (grouping in keep_groupings) {
        d = perf[as.character(perf$grain) == grouping, , drop = FALSE]
        if (!nrow(d)) next
        d$strata_key = as.character(d$strata)
        d = sort_subset(d, grouping)
        lines = character(0)
        for (i in seq_len(nrow(d))) {
          nm = lbl_for(grouping, d$strata_key[i])
          label = if (nzchar(nm)) nm else fmt_cat(d$strata_key[i])
          r2_s = if (is.finite(as.numeric(d$r2[i])[1])) {
            fmt_dec(d$r2[i], 3)
          } else "--"
          lines = c(lines, sprintf(
            "%s & %s & %s & %s \\\\",
            label, fmt_int(d$n[i]),
            fmt_sig(d$mae[i]), r2_s))
        }
        fp = file.path(BLOCK_DIR,
                       sprintf("_mvs_subset_%s_%s_rows.tex", p, grouping))
        writeLines(c("% Auto-generated by results/99_write_macros.R",
                     "% cols: category & n & rate MAE & rate R2",
                     "% Served model only. No champion, ratio, or MAE CI.",
                     "% Fuel x source labels: {source} (id) --- {fuel} (id).",
                     "% Ends with \\bottomrule.", lines, "\\bottomrule"), fp)
        n_files = n_files + 1
      }
    }
    log_ok(sprintf("wrote %d per-subset appendix row files", n_files))
  }
}

# -- Ladder figure from the live API artifact (no re-query) -----------------
# 12_scenarios_api.R writes the JSON but historically skipped the plot.
# Rebuild from that object so the manuscript figure matches Table~\ref{tab:ladder}.
ladder_json = file.path(DATA_DIR, "rate_scenarios", "perturbation_ladder.json")
if (file.exists(ladder_json) && requireNamespace("ggplot2", quietly = TRUE)) {
  fig_dir = file.path(RESULTS_DIR, "figures")
  dir.create(fig_dir, recursive = TRUE, showWarnings = FALSE)
  lj = jsonlite::fromJSON(ladder_json, simplifyVector = TRUE)
  bm = lj$by_magnitude
  bp = lj$by_pollutant
  plot_rows = list()
  if (!is.null(bp) && length(bp)) {
    for (p in names(bp)) {
      rec = as.data.frame(bp[[p]])
      lab = switch(p, "98" = "CO2e", "3" = "NOx", "110" = "PM2.5", as.character(p))
      ci_lo = numeric(nrow(rec))
      ci_hi = numeric(nrow(rec))
      for (i in seq_len(nrow(rec))) {
        ci = delta_bounds(sprintf("bus_%s_%d", p, as.integer(round(rec$pct[i] * 100))),
                          rec$country_diff[i], rec$pct_change[i])
        ci_lo[i] = ci$pct$ci_lo * 100
        ci_hi[i] = ci$pct$ci_hi * 100
      }
      plot_rows[[p]] = data.frame(
        label = lab,
        pct_pct = as.numeric(rec$pct) * 100,
        pct_change_pct = as.numeric(rec$pct_change) * 100,
        ci_lo = ci_lo,
        ci_hi = ci_hi,
        stringsAsFactors = FALSE
      )
    }
  } else if (!is.null(bm) && NROW(bm) > 0) {
    ci_lo = numeric(NROW(bm))
    ci_hi = numeric(NROW(bm))
    for (i in seq_len(NROW(bm))) {
      ci = delta_bounds(sprintf("bus_98_%d", as.integer(round(bm$pct[i] * 100))),
                        bm$country_diff[i], bm$pct_change[i])
      ci_lo[i] = ci$pct$ci_lo * 100
      ci_hi[i] = ci$pct$ci_hi * 100
    }
    plot_rows[["98"]] = data.frame(
      label = "CO2e",
      pct_pct = as.numeric(bm$pct) * 100,
      pct_change_pct = as.numeric(bm$pct_change) * 100,
      ci_lo = ci_lo,
      ci_hi = ci_hi,
      stringsAsFactors = FALSE
    )
  }
  plot_df = dplyr::bind_rows(plot_rows)
  if (!is.null(plot_df) && NROW(plot_df) > 0) {
    plot_df$label = factor(plot_df$label, levels = c("CO2e", "NOx", "PM2.5"))
    n_c = if (!is.null(lj$cohort$n_counties)) lj$cohort$n_counties else ""
    yr = lj$year %||% ""
    g = ggplot2::ggplot(plot_df, ggplot2::aes(x = pct_pct, y = pct_change_pct,
                                              color = label, fill = label)) +
      ggplot2::geom_hline(yintercept = 0, color = "#DA1E28",
                          linewidth = 0.4, linetype = "dashed") +
      ggplot2::geom_ribbon(ggplot2::aes(ymin = ci_lo, ymax = ci_hi),
                           alpha = 0.40, color = NA) +
      ggplot2::geom_line(linewidth = 0.9) +
      ggplot2::geom_errorbar(ggplot2::aes(ymin = ci_lo, ymax = ci_hi),
                             width = 1.6, linewidth = 0.45) +
      ggplot2::geom_point(size = 2.2) +
      ggplot2::facet_wrap(~label, ncol = 1, scales = "free_y") +
      ggplot2::scale_color_manual(values = c(CO2e = "#0F62FE", NOx = "#785EF0",
                                            `PM2.5` = "#007D79"), guide = "none") +
      ggplot2::scale_fill_manual(values = c(CO2e = "#0F62FE", NOx = "#785EF0",
                                           `PM2.5` = "#007D79"), guide = "none") +
      ggplot2::scale_x_continuous(
        breaks = sort(unique(plot_df$pct_pct)),
        labels = function(x) sprintf("%g%%", x)) +
      ggplot2::labs(
        x = "Diesel-bus activity diverted to electric",
        y = "Cohort change vs. baseline (%)",
        title = "Bus electrification with 95% prediction intervals",
        subtitle = sprintf(
          "%s highest-emitting counties, %s. Ribbon: served 95%% interval on the change.",
          n_c, yr)) +
      ggplot2::theme_minimal(base_size = 10) +
      ggplot2::theme(plot.title.position = "plot",
                     panel.grid.minor = ggplot2::element_blank(),
                     strip.text = ggplot2::element_text(hjust = 0, face = "bold"))
    ggplot2::ggsave(file.path(fig_dir, "rate_perturbation_ladder.pdf"),
                    g, width = 7.5, height = 6.2, units = "in")
    ggplot2::ggsave(file.path(fig_dir, "rate_perturbation_ladder.png"),
                    g, width = 7.5, height = 6.2, units = "in", dpi = 150)
    log_ok("wrote rate_perturbation_ladder figure from live JSON (ribbon)")
  }
}

# --- Appendix RMSE tables + planner range-of-error macros ---------------
# Grain: all six served grains, including the three-way.
# RMSE%, range, and n come from GET /model/summary performance.
# Electric rows stay (RMSE 0) so planners see they are exact.
# below_floor rows stay; n is marked with * when n < n_floor.
{
  moves_lbl = mvs_moves_labels()
  paper_rmse_pols = c("98", "3", "110")
  id_with_name = function(kind, code) {
    mvs_id_with_name(kind, code, moves_lbl)
  }
  sort_ftxst = function(d) {
    ids = lapply(d$strata_key, parse_stratum_ids)
    st = vapply(ids, function(x) if (length(x) >= 2) x[[2]] else "", character(1))
    ft = vapply(ids, function(x) if (length(x) >= 1) x[[1]] else "", character(1))
    st_rank = match(st, moves_lbl$st_order)
    ft_rank = match(ft, moves_lbl$ft_order)
    st_rank[is.na(st_rank)] = 999L
    ft_rank[is.na(ft_rank)] = 999L
    d[order(st_rank, ft_rank, st, ft), ]
  }
  sort_road = function(d) {
    ids = vapply(d$strata_key, function(k) {
      x = parse_stratum_ids(k)
      if (length(x)) x[[1]] else ""
    }, character(1))
    rk = match(ids, moves_lbl$rt_order)
    rk[is.na(rk)] = 999L
    d[order(rk, ids), ]
  }
  fmt_rmse_pct = function(x) {
    x = as.numeric(x)[1]
    if (!is.finite(x)) return("--")
    fmt_dec(x, 1)
  }
  fmt_y_range = function(lo, hi) {
    lo = as.numeric(lo)[1]
    hi = as.numeric(hi)[1]
    if (!is.finite(lo) || !is.finite(hi)) return("--")
    sprintf("%s--%s", fmt_rmse_tons(lo), fmt_rmse_tons(hi))
  }
  fmt_n_flag = function(n, below) {
    n_s = fmt_int(n)
    if (isTRUE(as.integer(below)[1] == 1L) ||
        (is.finite(as.numeric(n)[1]) && as.numeric(n)[1] < STRATUM_N_FLOOR)) {
      return(sprintf("%s$^{*}$", n_s))
    }
    n_s
  }
  write_rmse_ftxst = function(p) {
    d = load_stratum_tbl(p, "fueltype_x_sourcetype")
    if (is.null(d) || !nrow(d)) return(invisible(NULL))
    d = sort_ftxst(d)
    lines = character(0)
    for (i in seq_len(nrow(d))) {
      ids = parse_stratum_ids(d$strata_key[i])
      ft = if (length(ids) >= 1) ids[[1]] else ""
      st = if (length(ids) >= 2) ids[[2]] else ""
      lines = c(lines, sprintf(
        "%s & %s & %s & %s & %s & %s \\\\",
        id_with_name("sourcetype", st),
        id_with_name("fueltype", ft),
        fmt_rmse_tons(d$rmse[i]),
        fmt_rmse_pct(d$rmse_pct_of_mean[i]),
        fmt_n_flag(d$n[i], d$below_floor[i]),
        fmt_y_range(d$y_min[i], d$y_max[i])))
    }
    fp = file.path(BLOCK_DIR, sprintf("_stratum_rmse_%s_ftxst_rows.tex", p))
    writeLines(c(
      "% Auto-generated by results/99_write_macros.R",
      "% cols: vehicle & fuel & RMSE (US tons) & RMSE% & n & range",
      "% Source: GET /model/summary performance (image :v24).",
      "% Ends with \\bottomrule.",
      lines, "\\bottomrule"), fp)
    log_ok(sprintf("wrote %s (%d rows)", fp, length(lines)))
    d
  }
  write_rmse_road = function(p) {
    d = load_stratum_tbl(p, "roadtype")
    if (is.null(d) || !nrow(d)) return(invisible(NULL))
    d = sort_road(d)
    lines = character(0)
    for (i in seq_len(nrow(d))) {
      ids = parse_stratum_ids(d$strata_key[i])
      rt = if (length(ids)) ids[[1]] else ""
      lines = c(lines, sprintf(
        "%s & %s & %s & %s & %s \\\\",
        id_with_name("roadtype", rt),
        fmt_rmse_tons(d$rmse[i]),
        fmt_rmse_pct(d$rmse_pct_of_mean[i]),
        fmt_n_flag(d$n[i], d$below_floor[i]),
        fmt_y_range(d$y_min[i], d$y_max[i])))
    }
    fp = file.path(BLOCK_DIR, sprintf("_stratum_rmse_%s_roadtype_rows.tex", p))
    writeLines(c(
      "% Auto-generated by results/99_write_macros.R",
      "% cols: road & RMSE (US tons) & RMSE% & n & range",
      "% Source: GET /model/summary performance (image :v24).",
      "% Ends with \\bottomrule.",
      lines, "\\bottomrule"), fp)
    log_ok(sprintf("wrote %s (%d rows)", fp, length(lines)))
    d
  }
  sort_threeway = function(d) {
    ids = lapply(d$strata_key, parse_stratum_ids)
    st = vapply(ids, function(x) if (length(x) >= 2) x[[2]] else "", character(1))
    ft = vapply(ids, function(x) if (length(x) >= 1) x[[1]] else "", character(1))
    rt = vapply(ids, function(x) if (length(x) >= 3) x[[3]] else "", character(1))
    st_rank = match(st, moves_lbl$st_order)
    ft_rank = match(ft, moves_lbl$ft_order)
    rt_rank = match(rt, moves_lbl$rt_order)
    st_rank[is.na(st_rank)] = 999L
    ft_rank[is.na(ft_rank)] = 999L
    rt_rank[is.na(rt_rank)] = 999L
    d[order(st_rank, ft_rank, rt_rank, st, ft, rt), ]
  }
  write_rmse_threeway = function(p) {
    d = load_stratum_tbl(p, "fueltype_x_sourcetype_x_roadtype")
    if (is.null(d) || !nrow(d)) return(invisible(NULL))
    d = sort_threeway(d)
    lines = character(0)
    for (i in seq_len(nrow(d))) {
      ids = parse_stratum_ids(d$strata_key[i])
      ft = if (length(ids) >= 1) ids[[1]] else ""
      st = if (length(ids) >= 2) ids[[2]] else ""
      rt = if (length(ids) >= 3) ids[[3]] else ""
      lines = c(lines, sprintf(
        "%s & %s & %s & %s & %s & %s & %s \\\\",
        id_with_name("sourcetype", st),
        id_with_name("fueltype", ft),
        id_with_name("roadtype", rt),
        fmt_rmse_tons(d$rmse[i]),
        fmt_rmse_pct(d$rmse_pct_of_mean[i]),
        fmt_n_flag(d$n[i], d$below_floor[i]),
        fmt_y_range(d$y_min[i], d$y_max[i])))
    }
    fp = file.path(BLOCK_DIR, sprintf("_stratum_rmse_%s_ftxstxrt_rows.tex", p))
    writeLines(c(
      "% Auto-generated by results/99_write_macros.R",
      "% cols: vehicle & fuel & road & RMSE (US tons) & RMSE% & n & range",
      "% Source: GET /model/summary performance grain=fueltype_x_sourcetype_x_roadtype.",
      "% Ends with \\bottomrule.",
      lines, "\\bottomrule"), fp)
    log_ok(sprintf("wrote %s (%d rows)", fp, length(lines)))
    d
  }
  pick_extremes = function(d) {
    if (is.null(d) || !nrow(d)) {
      return(list(best = NULL, worst = NULL))
    }
    ids = lapply(d$strata_key, parse_stratum_ids)
    d$ft = vapply(ids, function(x) if (length(x) >= 1) x[[1]] else "", character(1))
    d$st = vapply(ids, function(x) if (length(x) >= 2) x[[2]] else "", character(1))
    d$n = as.numeric(d$n)
    d$rmse = as.numeric(d$rmse)
    keep = is.finite(d$n) & d$n >= STRATUM_N_FLOOR &
      is.finite(d$rmse) & d$ft != "9"
    d2 = d[keep, , drop = FALSE]
    if (!nrow(d2)) return(list(best = NULL, worst = NULL))
    best = d2[which.min(d2$rmse), ][1, ]
    worst = d2[which.max(d2$rmse), ][1, ]
    label_row = function(row) {
      sprintf("%s --- %s",
              id_with_name("sourcetype", row$st),
              id_with_name("fueltype", row$ft))
    }
    list(
      best = list(label = label_row(best), rmse = best$rmse, n = best$n,
                  st = best$st, ft = best$ft),
      worst = list(label = label_row(worst), rmse = worst$rmse, n = worst$n,
                   st = worst$st, ft = worst$ft)
    )
  }
  cmds = c(cmds,
    "% --- Stratum RMSE dispatchers (appendix + range-of-error) ---",
    "\\newcommand{\\StatStratumBestName}[1]{\\csname StatStratumBestName@#1\\endcsname}",
    "\\newcommand{\\StatStratumBestRmse}[1]{\\csname StatStratumBestRmse@#1\\endcsname}",
    "\\newcommand{\\StatStratumWorstName}[1]{\\csname StatStratumWorstName@#1\\endcsname}",
    "\\newcommand{\\StatStratumWorstRmse}[1]{\\csname StatStratumWorstRmse@#1\\endcsname}",
    "\\newcommand{\\StatOverallRmse}[1]{\\csname StatOverallRmse@#1\\endcsname}",
    "\\newcommand{\\StatTxPcSeSum}[1]{\\csname StatTxPcSeSum@#1\\endcsname}")
  for (p in paper_rmse_pols) {
    d_ft = write_rmse_ftxst(p)
    write_rmse_road(p)
    write_rmse_threeway(p)
    ex = pick_extremes(d_ft)
    if (!is.null(ex$best)) {
      cmds = c(cmds,
        csname_def(paste0("StatStratumBestName@", p), ex$best$label),
        csname_def(paste0("StatStratumBestRmse@", p), fmt_rmse_tons(ex$best$rmse)))
    }
    if (!is.null(ex$worst)) {
      cmds = c(cmds,
        csname_def(paste0("StatStratumWorstName@", p), ex$worst$label),
        csname_def(paste0("StatStratumWorstRmse@", p), fmt_rmse_tons(ex$worst$rmse)))
    }
    cmds = c(cmds,
      csname_def(paste0("StatOverallRmse@", p),
                 fmt_rmse_tons(overall_stratum_rmse(p))),
      csname_def(paste0("StatGeneratedAt@", p),
                 served_meta(p, "generated_at")))
  }
  cmds = c(cmds,
    "% --- Served-API provenance (no run ids, fingerprints or image tags: the paper must not show them) ---",
    # Appendix wording for the RMSE unit; the card-207 cleanup dropped it while the text still uses it.
    newcmd("StatErrorScale", "emissions-scale RMSE"),
    newcmd("StatNFloor", fmt_int(STRATUM_N_FLOOR)),
    newcmd("StatNValTotal",
           fmt_int(as.numeric(served_meta("98", "n_val_total")))),
    newcmd("StatPerfSource", "performance.csv v3"),
    "\\newcommand{\\StatGeneratedAt}[1]{\\csname StatGeneratedAt@#1\\endcsname}",
    "")
}

# Coverage of the served R2 bands on the promoted rate_v2 bundles, road type 1 rows
# included (cards 201, 228, 234; results/data/interval_design_r2_v4.json, written by
# results/interval_design.py --r2 --bundle rate_v2 on the cloud-run bundles). Read, not recomputed.
cov = read_json("interval_design_r2_v4")
if (is.null(cov)) stop("STOP: results/data/interval_design_r2_v4.json is missing (coverage macros)")
cmds = c(cmds,
  "% --- R2 band coverage (results/data/interval_design_r2_v4.json) ---",
  "\\newcommand{\\StatCovTotal}[1]{\\csname StatCovTotal@#1\\endcsname}",
  "\\newcommand{\\StatCovRowOOS}[1]{\\csname StatCovRowOOS@#1\\endcsname}",
  "\\newcommand{\\StatCovLargeRow}[1]{\\csname StatCovLargeRow@#1\\endcsname}")
for (p in c("98", "3", "110")) {
  ct = as.numeric(cov$c_totals[[p]]$coverage)
  # Two-fold out of sample: the lower of the two directions (A->B, B->A).
  oos = min(as.numeric(cov$b_twofold[[p]]$A_to_B$coverage),
            as.numeric(cov$b_twofold[[p]]$B_to_A$coverage))
  lg = as.numeric(cov$a_rows[[p]]$largest_decile_coverage)
  if (!all(is.finite(c(ct, oos, lg)))) {
    stop(sprintf("STOP: interval_design_r2_v4.json is missing a coverage field for %s", p))
  }
  cmds = c(cmds,
    csname_def(paste0("StatCovTotal@", p), fmt_dec(ct * 100, 1)),
    csname_def(paste0("StatCovRowOOS@", p), fmt_dec(oos * 100, 1)),
    csname_def(paste0("StatCovLargeRow@", p), fmt_dec(lg * 100, 0)))
}
cmds = c(cmds,
  newcmd("StatNCovCountyYears",
         fmt_int(as.numeric(cov$c_totals[["98"]]$n_totals))),
  newcmd("StatBandFloor",
         fmt_int(as.numeric(cov$method$floor))),
  newcmd("StatBandQuantile", "95"),
  "")

paper_intervals$image = SERVING_IMAGE
paper_intervals$snapshot_fingerprint = SNAPSHOT_FP
paper_intervals$split_fingerprint = served_meta("98", "split_fingerprint")
paper_intervals$n_floor = STRATUM_N_FLOOR
paper_intervals$n_val_total = as.numeric(served_meta("98", "n_val_total"))
paper_intervals$live_api_ok = LIVE_API_OK
paper_intervals$api_base_is_local = grepl("127\\.0\\.0\\.1|localhost", API_BASE)
paper_intervals$band_table_generated_at = BAND_TAG
paper_intervals$served_deltas = as.list(SERVED_DELTA)
dir.create(.write_dir(), recursive = TRUE, showWarnings = FALSE)
int_path = file.path(.write_dir(), "paper_intervals.json")
jsonlite::write_json(paper_intervals, int_path, auto_unbox = TRUE,
                     pretty = TRUE, digits = NA, na = "null")
log_ok(sprintf("wrote %s (%d claims)", int_path, length(paper_intervals$claims)))
CONSUMED_JSON[["results/data/paper_intervals.json"]] = list(
  path = "results/data/paper_intervals.json",
  source_url_pattern = "GET /model/summary + POST /predict/batch (se in body)",
  image = SERVING_IMAGE,
  fingerprint = served_meta("98", "split_fingerprint"),
  generated_at = paper_intervals$generated,
  live_this_run = TRUE
)

# Write the file -------------------------------------------------------------
out_path = file.path(BLOCK_DIR, "_stats.tex")
writeLines(cmds, out_path)
log_ok(sprintf("wrote %s (%d \\newcommand lines)",
               out_path,
               sum(grepl("^\\\\newcommand", cmds))))

# Also dump the macro inventory for quick inspection.
inventory = grep("^\\\\newcommand", cmds, value = TRUE) |>
  sub("^\\\\newcommand\\{\\\\([^}]+)\\}\\{(.*)\\}$", "\\1\t\\2", x = _)
writeLines(inventory, file.path(BLOCK_DIR, "_stats_inventory.tsv"))

# Structured provenance: every JSON 99 consumed, plus live API reads.
reads = tryCatch(
  jsonlite::fromJSON(PROVENANCE_LOG, simplifyVector = FALSE),
  error = function(e) list()
)
if (is.list(reads) && !is.null(reads$reads)) reads = reads$reads
consumed = lapply(ls(CONSUMED_JSON), function(nm) CONSUMED_JSON[[nm]])
prov = list(
  generated_at = format(Sys.time(), tz = "UTC", "%Y-%m-%dT%H:%M:%SZ"),
  image = SERVING_IMAGE,
  snapshot_fingerprint = SNAPSHOT_FP,
  split_fingerprint = served_meta("98", "split_fingerprint"),
  n_floor = STRATUM_N_FLOOR,
  n_val_total = as.numeric(served_meta("98", "n_val_total")),
  error_statistic = "emissions-scale rmse / se / se_sum",
  source_url_pattern = list(
    summary = "GET /model/summary?pollutant=<code>",
    batch = "POST /predict/batch (se in JSON body)",
    snapshots = "GET /snapshots or /health fingerprint + public detail RDS",
    example = "GET /predict/example",
    se_sum = "ladder RSS on snapshot detail (= /predict/batch se_sum)"
  ),
  reads = reads,
  consumed_json = consumed
)
writeLines(jsonlite::toJSON(prov, auto_unbox = TRUE, pretty = TRUE, na = "null"),
           PROVENANCE_LOG)
# _provenance.json is gitignored; keep a committed copy for P34.
paper_prov = file.path(.write_dir(), "paper_provenance.json")
writeLines(jsonlite::toJSON(prov, auto_unbox = TRUE, pretty = TRUE, na = "null"),
           paper_prov)
log_ok(sprintf("wrote structured %s and %s (%d reads, %d consumed JSON)",
               PROVENANCE_LOG, paper_prov, length(reads), length(consumed)))
log_ok("99_write_macros.R done")
