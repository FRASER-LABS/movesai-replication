# Speed of Strategy 1 with compiled trees: full trees (finalists.json s1_speed) and the capped variants (s1_cap_a, s1_cap_b), full sample,
# county fold 1 runs, against the live path. Run on a QUIET machine (no fit running), 4 threads, median of 7, interleaved.
# Compiled trees: each model.txt -> C (tools/lgb2c.py) -> R CMD SHLIB (OpenMP) in CAP_LIB (scratch), called with .Call; the band-row
# and NEI-correction predicts use them through agg_rate() / predict_rate() redefined in this process only (as speed_levers.R).
# Parity: every compiled variant's whole-country predictions against the same models through lightgbm (max relative difference).
# Requests: whole country one year (2025); one county one year (2025) and all its tracts (2023) for Tompkins NY 36109 and Los Angeles 06037.
# Writes runs/tract_addup/speed_cap.csv. Run from the repo root: MOVESAI_REPO_ROOT=<repo> CAP_LIB=<dir> Rscript 02_activity/results/speed_cap.R
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) })
TH = 4L; NREP = as.integer(Sys.getenv("SPEED_REPS", "7")); setDTthreads(TH); options(activity.predict_threads = TH)
LIB = Sys.getenv("CAP_LIB"); if (!nzchar(LIB)) stop("set CAP_LIB"); dir.create(LIB, showWarnings = FALSE, recursive = TRUE)
fin = jsonlite::read_json("02_activity/runs/light/finalists.json")
KEYS = c(S1_full = "s1_speed", S1_capA = "s1_cap_a", S1_capB = "s1_cap_b"); KEYS = KEYS[vapply(KEYS, function(k) !is.null(fin[[k]]$vmt[["1"]]), TRUE)]
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
gen = normalizePath("02_activity/tools/lgb2c.py")
compile = function(fit, id) {
  dll = file.path(LIB, paste0("lgb_", id, ".dll")); if (.Platform$OS.type != "windows") dll = sub("\\.dll$", ".so", dll)
  if (!file.exists(dll)) { old = setwd(LIB); on.exit(setwd(old))
    if (system2("python", c(gen, normalizePath(file.path(old, act_path("runs", id, "model.txt"))), paste0("lgb_", id, ".c"), paste0("lgb_", id), fit$trees_used)) != 0) stop("lgb2c failed ", id)
    Sys.setenv(PKG_CFLAGS = "-O2 -fopenmp", PKG_LIBS = "-fopenmp")
    if (system2(file.path(R.home("bin"), "R"), c("CMD", "SHLIB", paste0("lgb_", id, ".c")), stdout = FALSE) != 0) stop("SHLIB failed ", id) }
  fit$csym = getNativeSymbolInfo(paste0("lgb_", id), dyn.load(dll)); fit }
load_c = function(id) { r = load_run(id); r$fit$trees_used = mtrees(id); r$fit = compile(r$fit, id)
  if (!is.null(r$stage1)) { r$stage1$fit$trees_used = mtrees(r$stage1$run_id); r$stage1$fit = compile(r$stage1$fit, r$stage1$run_id) }; r }
M = lapply(KEYS, function(k) list(rv = load_c(fin[[k]]$vmt[["1"]]), rh = load_c(fin[[k]]$vehicles[["1"]])))
COMP = new.env(); COMP$on = FALSE
raw_of = function(fit, X) if (COMP$on && !is.null(fit$csym)) .Call(fit$csym, X, TH) else predict(fit$model, X, num_iteration = fit$trees_used, type = "raw", params = list(num_threads = TH))
agg_rate = function(fit, d, feats) exp(raw_of(fit, feature_matrix(d, feats)) + fit$init)
predict_rate_lgb = predict_rate
predict_rate = function(fit, d, feats) if (COMP$on && !is.null(fit$csym)) exp(.Call(fit$csym, feature_matrix(d, feats), TH)) else predict_rate_lgb(fit, d, feats)
tr = read_tracts(); cf25 = county_features(2025L); cf25 = cf25[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]
rt = served_runtime(); Sys.setenv(MOVESAI_PREDICT_NUM_THREADS = as.character(TH)); app = app_dir()
live_f = function(g) { old = setwd(app); on.exit(setwd(old)); nrow(as.data.table(predict_activity_from_pairs(data.frame(geoid = g, year = 2025L), path_app = ".", include_offnetwork = FALSE))) }
mod_p = function(m, areas, yr, cfy) c(predict_areas(m$rv, areas, yr, county_feats = cfy)$pred, predict_areas(m$rh, areas, yr, county_feats = cfy)$pred)
# parity, whole country: compiled vs lightgbm, same models
par = list(); for (sn in names(M)) { COMP$on = FALSE; a = mod_p(M[[sn]], cf25, 2025L, cf25); COMP$on = TRUE; b = mod_p(M[[sn]], cf25, 2025L, cf25)
  par[[sn]] = max(abs(b - a) / pmax(abs(a), 1e-12)); cat(sn, "compiled vs lightgbm max rel diff", par[[sn]], "\n") }
jobs = list(); add = function(req, model, comp, f) jobs[[length(jobs) + 1L]] <<- list(req = req, model = model, comp = comp, f = f)
WC = "whole country, one year"
add(WC, "live", FALSE, function() live_f(cf25$geoid))
for (sn in names(M)) local({ m = M[[sn]]; sn = sn; add(WC, paste(sn, "compiled"), TRUE, function() length(mod_p(m, cf25, 2025L, cf25)))
  if (sn != "S1_full") add(WC, paste(sn, "lightgbm"), FALSE, function() length(mod_p(m, cf25, 2025L, cf25))) })
for (g in c("36109", "06037")) local({ g = g; trg = tr[parent_geoid == g]; cf23 = county_features(2023L, trg); af = area_features(trg, 2023L, cf23)
  add(paste("one county, one year:", g), "live", FALSE, function() live_f(g))
  for (sn in names(M)) local({ m = M[[sn]]; sn = sn
    add(paste("one county, one year:", g), paste(sn, "compiled"), TRUE, function() length(mod_p(m, cf25[geoid == g], 2025L, cf25)))
    add(paste0("all tracts of one county: ", g, " (", nrow(trg), " tracts)"), paste(sn, "compiled"), TRUE, function() length(mod_p(m, af, 2023L, cf23))) }) })
R = list(); for (k in seq_len(NREP)) for (j in jobs) { COMP$on = j$comp; t0 = Sys.time(); n = j$f(); s = as.numeric(difftime(Sys.time(), t0, units = "secs"))
  R[[length(R) + 1L]] = data.table(request = j$req, model = j$model, rep = k, seconds = s, rows = n); if (j$req == WC) cat(sprintf("rep %d %s %.2f s\n", k, j$model, s)); invisible(gc()) }
r = rbindlist(R)[, .(seconds_median = round(median(seconds), 2), seconds_min = round(min(seconds), 2), seconds_max = round(max(seconds), 2), rows = rows[1]), by = .(request, model)]
r[, ratio_to_live := round(seconds_median / seconds_median[model == "live"][1], 2), by = request]
r[, parity_max_rel_diff := vapply(model, function(m) { k = sub(" (compiled|lightgbm)$", "", m); if (grepl("compiled$", m) && k %in% names(par)) par[[k]] else NA_real_ }, 0)]
r[, `:=`(threads = TH, reps = NREP)]; print(r); fwrite(r, paste0(out, "speed_cap", Sys.getenv("SPEED_TAG", ""), ".csv"))
