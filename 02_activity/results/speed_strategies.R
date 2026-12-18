# Speed, whole-country county request, one year (2025), local, every strategy and the live path at the SAME thread count, one process.
# Median of SPEED_REPS (default 3; the speed round uses 5) timed calls each (miles + vehicles), interleaved with the live path; the same county set for all (counties with a density and a band row).
# Strategies and run ids: runs/tract_addup/strategies.json (quarter-sample fold 1 runs; tree counts are those runs', so this measures
# the cost of each strategy's form at the quarter sample's tree counts, not the served full-sample models).
# Writes runs/tract_addup/speed_strategies.csv. Run from the repo root with nothing else heavy running:
#   MOVESAI_REPO_ROOT=<repo> Rscript 02_activity/results/speed_strategies.R [threads]
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) })
TH = as.integer(commandArgs(TRUE)[1]); if (is.na(TH)) TH = 4L; NREP = as.integer(Sys.getenv("SPEED_REPS", "3")); setDTthreads(TH); options(activity.predict_threads = TH)
SJ = Sys.getenv("STRATEGIES_JSON", "strategies.json"); TAG = Sys.getenv("OUT_TAG", "")   # speed round: STRATEGIES_JSON=strategies_speed.json OUT_TAG=_speed
S = jsonlite::read_json(paste0(out, SJ))$strategies
ONLY = Sys.getenv("STRATEGIES_ONLY", ""); if (nzchar(ONLY)) S = S[strsplit(ONLY, ",")[[1]]]   # rerun some strategies; rows of the others are kept from the existing CSV
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
load_s = function(id, cut = NULL, merge = NULL) { r = load_run(id); if (!is.null(merge)) { r$rc$band_merge_min_share = merge; if (!is.null(r$stage1)) r$stage1$rc$band_merge_min_share = merge }; r$fit$trees_used = mtrees(id); if (!is.null(r$stage1)) r$stage1$fit$trees_used = mtrees(r$stage1$run_id)
  if (!is.null(cut)) r = truncate_run(r, cut); r }
tm = function(f) { t0 = Sys.time(); v = f(); list(v = v, s = as.numeric(difftime(Sys.time(), t0, units = "secs"))) }
cf = county_features(2025L); cf = cf[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]
res = list(); M = list()
for (sn in names(S)) M[[sn]] = list(rv = load_s(S[[sn]]$vmt, S[[sn]]$vmt_cut, S[[sn]]$band_merge), rh = load_s(S[[sn]]$vehicles, S[[sn]]$vehicles_cut, S[[sn]]$band_merge))
rt = served_runtime(); Sys.setenv(MOVESAI_PREDICT_NUM_THREADS = as.character(TH))   # served_runtime() sets 2; same count as the models
app = app_dir(); pairs = data.frame(geoid = cf$geoid, year = 2025L)
live_f = function() { old = setwd(app); on.exit(setwd(old)); as.data.table(predict_activity_from_pairs(pairs, path_app = ".", include_offnetwork = FALSE)) }
# interleaved: repetition k times every model and the live path in turn, so drift in machine load hits all of them alike
TT = list(); P1 = list()
for (k in seq_len(NREP)) for (sn in c(names(S), "live")) {
  x = if (sn == "live") tm(live_f) else { rv = M[[sn]]$rv; rh = M[[sn]]$rh; tm(function() list(v = predict_areas(rv, cf, 2025L, county_feats = cf), h = predict_areas(rh, cf, 2025L, county_feats = cf))) }
  TT[[sn]] = c(TT[[sn]], x$s); if (k == 1L) P1[[sn]] = x$v; cat(sprintf("rep %d %s %.2f s\n", k, sn, x$s)); invisible(gc()) }
for (sn in names(S)) { rv = M[[sn]]$rv; rh = M[[sn]]$rh; p = P1[[sn]]
  res[[sn]] = data.table(what = sn, run_vmt = S[[sn]]$vmt, run_vehicles = S[[sn]]$vehicles, threads = TH, counties = nrow(cf),
    rows_out = nrow(p$v) + nrow(p$h), rows_model = round(nrow(p$v) * band_rows_per_row(rv, p$v[1:min(.N, 50000)]) + nrow(p$h) * band_rows_per_row(rh, p$h[1:min(.N, 50000)])),
    trees_vmt = rv$fit$trees_used + if (!is.null(rv$stage1)) rv$stage1$fit$trees_used else 0L, trees_vehicles = rh$fit$trees_used,
    seconds = round(median(TT[[sn]]), 2), seconds_all = paste(round(TT[[sn]], 2), collapse = " "),
    bn_miles = round(sum(p$v$pred) / 1e9, 1), m_vehicles = round(sum(p$h$pred) / 1e6, 1)) }
res$live = data.table(what = "live", threads = TH, counties = nrow(cf), rows_out = nrow(P1$live), rows_model = nrow(P1$live),
  seconds = round(median(TT$live), 2), seconds_all = paste(round(TT$live, 2), collapse = " "), bn_miles = round(sum(P1$live$vmt) / 1e9, 1))
r = rbindlist(res, fill = TRUE); if (nzchar(ONLY) && file.exists(paste0(out, paste0("speed_strategies", TAG, ".csv")))) r = rbind(fread(paste0(out, paste0("speed_strategies", TAG, ".csv")))[!what %in% r$what][, times_live := NULL], r, fill = TRUE)
r[, times_live := round(seconds / r[what == "live", seconds], 2)]
BASE = Sys.getenv("SPEED_BASE", "today_cut"); if (BASE %in% r$what) r[, times_today := round(seconds / r[what == BASE, seconds], 2)]
r[, spread_pct := round(100 * vapply(strsplit(seconds_all, " "), function(z) { z = as.numeric(z); (max(z) - min(z)) / median(z) }, 0), 1)][, reps := NREP]
print(r); fwrite(r, paste0(out, paste0("speed_strategies", TAG, ".csv")))
