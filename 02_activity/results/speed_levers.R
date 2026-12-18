# Speed levers B1-B5 for Strategy 1 fit 2 (orchestrator brief 2026-12-14, Track B). Prediction only, no fit, no change to R/functions.R:
# the levers are switched on by redefining agg_rate() / predict_rate() in this process only (functions.R is sourced into the global env).
# Models: Strategy 1 fit 2 as fitted, quarter sample, county fold 1 (miles S1g e03da0f590ae with stage 1 S1ga d3c47448ddbe; vehicles
# S1gv 8758a87094eb), trees as fitted (metrics.json trees_used).
#   B1 density grid: log_density rounded to a grid (0.02, 0.05, 0.10) before the band-row (stage 1 / vehicles) predict; only the
#      distinct feature rows are predicted and joined back. The NEI correction (stage 2) is untouched.
#   B3 compiled trees: the same models as C if/else code (tools/lgb2c.py, R CMD SHLIB, OpenMP), called with .Call; raw scores are
#      checked against lightgbm's (parity column). LEVER_LIB = folder holding m1.dll (stage 1), m2.dll (vehicles), m3.dll (stage 2).
#   B4 row audit: share of whole-country rows whose (source type, fuel, class, road type) combination is zero / near zero everywhere.
# Modes (first argument):
#   accuracy  county accuracy per vehicle type on the quarter sample's fold 1 test counties, tract sums on the 20 tract test
#             counties (2023), prediction moves and distinct-row shares on the whole country (2025), B4 audit, B3 parity.
#             Writes speed_levers_accuracy.csv, speed_levers_tract.csv, speed_levers_moves.csv, speed_levers_audit.csv.
#   timing    whole-country one-year (2025) request, every variant and the live path interleaved, median of SPEED_REPS (default 7).
#             THREADS (default "4") = comma list; at 4 threads every variant is timed, at other counts live, Strategy 1 and compiled (B2).
#             VARIANTS = comma list limits the variants timed (live is always timed). Writes speed_levers_timing.csv (TIMING_TAG appended to the name when set).
# Run from the repo root: MOVESAI_REPO_ROOT=<repo> LEVER_LIB=<dir> Rscript 02_activity/results/speed_levers.R accuracy|timing
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) }); setDTthreads(4); options(activity.predict_threads = 4L)
MODE = commandArgs(TRUE)[1]; if (is.na(MODE)) MODE = "accuracy"
IDS = c(vmt = Sys.getenv("IDS_VMT", "e03da0f590ae"), vehicles = Sys.getenv("IDS_VEHICLES", "8758a87094eb"))   # env: time other runs (e.g. the full-sample fold-1 fits)
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
load_s = function(id) { r = load_run(id); r$fit$trees_used = mtrees(id); if (!is.null(r$stage1)) r$stage1$fit$trees_used = mtrees(r$stage1$run_id); r }
rv = load_s(IDS[["vmt"]]); rh = load_s(IDS[["vehicles"]])
LIB = Sys.getenv("LEVER_LIB", ""); HAVE_C = nzchar(LIB) && file.exists(file.path(LIB, "m1.dll"))
if (HAVE_C) { att = function(fit, f, sym) { dl = dyn.load(file.path(LIB, f)); fit$csym = getNativeSymbolInfo(sym, dl); fit }
  rv$stage1$fit = att(rv$stage1$fit, "m1.dll", "lgb_m1"); rh$fit = att(rh$fit, "m2.dll", "lgb_m2"); rv$fit = att(rv$fit, "m3.dll", "lgb_m3") }

# ---- lever switches (this process only) ----
LEV = new.env(); LEV$grid = 0; LEV$comp = FALSE; LEV$rows = 0; LEV$distinct = 0
th = function() as.integer(getOption("activity.predict_threads"))
raw_of = function(fit, X) if (LEV$comp && !is.null(fit$csym)) .Call(fit$csym, X, th()) else predict(fit$model, X, num_iteration = fit$trees_used, type = "raw", params = list(num_threads = th()))
agg_rate = function(fit, d, feats) {
  X = feature_matrix(d, feats); LEV$rows = LEV$rows + nrow(X)
  if (LEV$grid > 0) {
    j = which(colnames(X) == "log_density"); X[, j] = round(X[, j] / LEV$grid) * LEV$grid
    cn = colnames(X); g = as.data.table(X)[, .g := .GRP, by = cn]$.g; first = !duplicated(g)   # .GRP numbers groups in order of first appearance
    LEV$distinct = LEV$distinct + sum(first)
    return(exp(raw_of(fit, X[first, , drop = FALSE])[g] + fit$init)) }
  LEV$distinct = LEV$distinct + nrow(X)
  exp(raw_of(fit, X) + fit$init) }
predict_rate_lgb = predict_rate
predict_rate = function(fit, d, feats) if (LEV$comp && !is.null(fit$csym)) exp(.Call(fit$csym, feature_matrix(d, feats), th())) else predict_rate_lgb(fit, d, feats)   # tweedie: response = exp(raw)
VAR = list(s1 = list(grid = 0, comp = FALSE), grid_0.02 = list(grid = 0.02, comp = FALSE), grid_0.05 = list(grid = 0.05, comp = FALSE),
  grid_0.10 = list(grid = 0.10, comp = FALSE))
if (HAVE_C) VAR$compiled = list(grid = 0, comp = TRUE)
use = function(v) { LEV$grid = VAR[[v]]$grid; LEV$comp = VAR[[v]]$comp; LEV$rows = 0; LEV$distinct = 0 }
cf = county_features(2025L); cf = cf[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]
whole = function() list(v = predict_areas(rv, cf, 2025L, county_feats = cf), h = predict_areas(rh, cf, 2025L, county_feats = cf))

if (MODE == "accuracy") {
  acc = list(); trc = list(); mv = list(); P0 = NULL
  grids = list(); for (tg in c("vmt", "vehicles")) { r0 = if (tg == "vmt") rv else rh; rg = run_grid(r0$rc, test_only = TRUE); grids[[tg]] = rg$g[rg$m$test]; rm(rg) }
  YEAR = 2023L; test = tract_test_counties(); trT = read_tracts()[parent_geoid %in% test]; cf23 = county_features(YEAR, trT); af = area_features(trT, YEAR, cf23)
  for (v in names(VAR)) { use(v); cat("variant", v, "\n")
    for (tg in c("vmt", "vehicles")) { run = if (tg == "vmt") rv else rh; g = copy(grids[[tg]]); g[, pred := as.numeric(predict_total(run, copy(g)))]
      if (anyNA(g$pred)) stop(v, " ", tg, ": NA predictions")
      for (lv in c("overall", "sourcetype")) { by = if (lv == "overall") character() else "sourcetype"
        x = g[, { e = pred - value; .(n = .N, RMSE = sqrt(mean(e^2)), MAE = mean(abs(e)), range = max(value) - min(value)) }, by = by]
        ct = g[, .(p = sum(pred), t = sum(value)), by = c("geoid", "year", by)][t > 0 & p > 0, .(typical_miss = exp(median(abs(log(p / t)))) - 1, within25 = mean(abs(p / t - 1) <= 0.25)), by = by]
        x = if (length(by)) merge(x, ct, by = by) else cbind(x, ct)
        acc[[paste(v, tg, lv)]] = x[, `:=`(variant = v, target = tg, level = lv, rmse_pct_of_range = 100 * RMSE / range, mae_pct_of_range = 100 * MAE / range)] }
      if (v == "s1") grids[[paste0(tg, "_s1")]] = g$pred else acc[[paste(v, tg, "parity")]] = data.table(variant = v, target = tg, level = "max_rel_change_vs_s1_test_rows",
        RMSE = max(abs(g$pred - grids[[paste0(tg, "_s1")]]) / pmax(abs(grids[[paste0(tg, "_s1")]]), 1e-12)))
      rm(g)
      t = predict_areas(run, af, YEAR, county_feats = cf23)[, .(tsum = sum(pred)), by = .(parent_geoid, sourcetype)]
      q = predict_areas(run, cf23[geoid %in% test], YEAR, county_feats = cf23)[, .(cty = sum(pred)), by = .(parent_geoid = geoid, sourcetype)]
      s = merge(t, q, by = c("parent_geoid", "sourcetype"), all = TRUE); s[is.na(tsum), tsum := 0]; s[is.na(cty), cty := 0]
      trc[[paste(v, tg)]] = s[, `:=`(ratio = tsum / cty, variant = v, target = tg)] }
    LEV$rows = 0; LEV$distinct = 0; P = whole()
    if (v == "s1") P0 = P
    for (tg in c("vmt", "vehicles")) { k = if (tg == "vmt") "v" else "h"; a = P0[[k]]; b = P[[k]]
      if (!identical(nrow(a), nrow(b))) stop("row count differs")
      c1 = data.table(geoid = a$geoid, a = a$pred, b = b$pred)[, .(a = sum(a), b = sum(b)), by = geoid][a > 0, abs(b / a - 1)]
      c2 = data.table(geoid = a$geoid, st = a$sourcetype, a = a$pred, b = b$pred)[, .(a = sum(a), b = sum(b)), by = .(geoid, st)][a > 0]
      c2 = c2[, .(med = median(abs(b / a - 1)), mx = max(abs(b / a - 1))), by = st]
      mv[[paste(v, tg)]] = data.table(variant = v, target = tg, sourcetype = c(NA, c2$st), median_abs_pct_change = 100 * c(median(c1), c2$med), max_abs_pct_change = 100 * c(max(c1), c2$mx),
        band_rows = LEV$rows, distinct_rows = LEV$distinct) }
    mv[[paste(v, "both")]] = data.table(variant = v, target = "both band-row predicts", band_rows = LEV$rows, distinct_rows = LEV$distinct, distinct_share = LEV$distinct / LEV$rows) }
  fwrite(rbindlist(acc, fill = TRUE), paste0(out, "speed_levers_accuracy.csv")); fwrite(rbindlist(trc, fill = TRUE), paste0(out, "speed_levers_tract.csv"))
  M = rbindlist(mv, fill = TRUE); fwrite(M, paste0(out, "speed_levers_moves.csv"))
  # B4: rows of the whole-country request whose category combination is zero or near zero in every county (Strategy 1, as fitted)
  au = list(); for (tg in c("vmt", "vehicles")) { d = P0[[if (tg == "vmt") "v" else "h"]]; ky = intersect(c("sourcetype", "fueltype", "regclass", "roadtype"), names(d))
    cmb = d[, .(n = .N, mx = max(pred), tot = sum(pred)), by = ky]; T0 = sum(cmb$tot)
    au[[tg]] = data.table(target = tg, rows = nrow(d), combinations = nrow(cmb),
      rows_combo_exactly_zero_everywhere = cmb[mx == 0, sum(n)], rows_combo_max_county_below_1 = cmb[mx < 1, sum(n)],
      rows_combo_below_1e6_of_national = cmb[tot < 1e-6 * T0, sum(n)], rows_combo_below_1e4_of_national = cmb[tot < 1e-4 * T0, sum(n)],
      national_share_of_combos_below_1e4 = cmb[tot < 1e-4 * T0, sum(tot)] / T0) }
  A = rbindlist(au); for (k in grep("^rows_combo", names(A), value = TRUE)) A[, paste0("share_", k) := get(k) / rows]
  fwrite(A, paste0(out, "speed_levers_audit.csv")); print(M); print(A)
}

if (MODE == "timing") {
  if (HAVE_C) VAR$compiled_grid_0.02 = list(grid = 0.02, comp = TRUE)   # same outputs as grid_0.02 (compiled scores are bit-identical)
  NREP = as.integer(Sys.getenv("SPEED_REPS", "7")); THS = as.integer(strsplit(Sys.getenv("THREADS", "4"), ",")[[1]])
  rt = served_runtime(); app = app_dir(); pairs = data.frame(geoid = cf$geoid, year = 2025L)
  live_f = function() { old = setwd(app); on.exit(setwd(old)); as.data.table(predict_activity_from_pairs(pairs, path_app = ".", include_offnetwork = FALSE)) }
  tm = function(f) { t0 = Sys.time(); f(); as.numeric(difftime(Sys.time(), t0, units = "secs")) }
  res = list()
  for (TH in THS) { options(activity.predict_threads = TH); Sys.setenv(MOVESAI_PREDICT_NUM_THREADS = as.character(TH))   # LightGBM threads; data.table stays at 4
    vs = c(if (TH == 4L) names(VAR) else c("s1", if (HAVE_C) "compiled"), "live"); ONLYV = Sys.getenv("VARIANTS", ""); if (nzchar(ONLYV)) vs = intersect(vs, c(strsplit(ONLYV, ",")[[1]], "live")); TT = list()
    P1 = list(); for (k in seq_len(NREP)) for (v in vs) { s = if (v == "live") tm(live_f) else { use(v); t0 = Sys.time(); p = whole(); if (k == 1L) P1[[v]] = c(p$v$pred, p$h$pred); as.numeric(difftime(Sys.time(), t0, units = "secs")) }
      TT[[v]] = c(TT[[v]], s); cat(sprintf("threads %d rep %d %s %.2f s\n", TH, k, v, s)); invisible(gc()) }
    for (v in vs) res[[paste(TH, v)]] = data.table(threads = TH, variant = v, seconds = median(TT[[v]]), seconds_all = paste(round(TT[[v]], 2), collapse = " "), reps = NREP,
      ratio_to_live_same_threads = median(TT[[v]]) / median(TT$live), max_rel_diff_vs_s1 = if (v != "live" && !is.null(P1$s1)) max(abs(P1[[v]] - P1$s1) / pmax(abs(P1$s1), 1e-12)) else NA_real_,
      run_vmt = IDS[["vmt"]], run_vehicles = IDS[["vehicles"]]) }
  r = rbindlist(res); r[, live_4_threads := r[threads == 4L & variant == "live", seconds][1]][, ratio_to_live_4_threads := seconds / live_4_threads]
  print(r); fwrite(r, paste0(out, "speed_levers_timing", Sys.getenv("TIMING_TAG", ""), ".csv"))
}
