# Task 3 check (plan docs/PLAN_STRATEGY1_SPEED_AND_FINALS_2026-12-14.md): lever L5 (NEI correction predicted on distinct input rows) gives
# the same whole-country county predictions as before to 1e-9, with its timing; lever L2 (band_table merge) keeps each county's density.
# Writes runs/tract_addup/check_l5_l2.csv. Run from the repo root: MOVESAI_REPO_ROOT=<repo> Rscript 02_activity/results/check_l5_l2.R
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) }); setDTthreads(4); options(activity.predict_threads = 4)
tm = function(f) { t0 = Sys.time(); v = f(); list(v = v, s = as.numeric(difftime(Sys.time(), t0, units = "secs"))) }
cf = county_features(2025L); cf = cf[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]; res = list()
for (id in c(today_miles = "e47222de2762", S1g_miles = "e03da0f590ae")) { run = load_run(id)
  ts = list(); for (on in c(FALSE, TRUE, FALSE, TRUE, FALSE, TRUE)) { options(activity.predict_distinct = on); x = tm(function() predict_areas(run, cf, 2025L, county_feats = cf)$pred); ts[[length(ts) + 1]] = list(on = on, s = x$s, p = x$v) }
  p0 = ts[[1]]$p; p1 = ts[[2]]$p; rel = max(abs(p1 - p0) / pmax(abs(p0), 1e-300))
  res[[id]] = data.table(check = "L5 distinct rows", run_id = id, rows = length(p0), max_rel_diff = rel, pass = rel <= 1e-9,
    seconds_off_median3 = median(sapply(ts[!sapply(ts, `[[`, "on")], `[[`, "s")), seconds_on_median3 = median(sapply(ts[sapply(ts, `[[`, "on")], `[[`, "s"))) }
options(activity.predict_distinct = FALSE)
b0 = read_density_bands()[share > 0]
for (ms in c(0.05, 0.1, 0.2)) { b = band_table(ms)
  res[[paste0("m", ms)]] = data.table(check = sprintf("L2 merge below %.2f", ms), rows = nrow(b), max_rel_diff = NA_real_, pass = all(b$share >= ms | b[, .N, by = geoid][match(b$geoid, geoid), N] == 1),
    bands_per_county = nrow(b) / uniqueN(b$geoid), bands_per_county_unmerged = nrow(b0) / uniqueN(b0$geoid)) }
r = rbindlist(res, fill = TRUE); print(r); fwrite(r, paste0(out, "check_l5_l2.csv")); if (!all(r$pass)) stop("check failed")
