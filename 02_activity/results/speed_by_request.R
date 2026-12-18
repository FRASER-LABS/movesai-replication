# Seconds per kind of request (miles + vehicles), local, 4 threads, median of 7: whole country, one county, one county's tracts.
# Models: live, today's new model as served (cut to 100/75 trees), Strategy 1 fit 2 (quarter-sample fold 1 runs; see strategies_speed.json).
# Counties timed: Tompkins NY 36109 (26 tracts) and Los Angeles CA 06037. Tracts are 2023; county requests are 2025.
# Writes runs/tract_addup/speed_by_request.csv. Run from the repo root: Rscript 02_activity/results/speed_by_request.R
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) })
TH = 4L; NREP = 7L; setDTthreads(TH); options(activity.predict_threads = TH)
S = jsonlite::read_json(paste0(out, "strategies_speed.json"))$strategies[c("today_cut", "S1g")]
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
load_s = function(id, cut = NULL) { r = load_run(id); r$fit$trees_used = mtrees(id); if (!is.null(r$stage1)) r$stage1$fit$trees_used = mtrees(r$stage1$run_id); if (!is.null(cut)) r = truncate_run(r, cut); r }
M = lapply(S, function(s) list(rv = load_s(s$vmt, s$vmt_cut), rh = load_s(s$vehicles, s$vehicles_cut)))
tr = read_tracts(); cf25 = county_features(2025L); cf25 = cf25[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]
rt = served_runtime(); Sys.setenv(MOVESAI_PREDICT_NUM_THREADS = as.character(TH)); app = app_dir()
live_f = function(g) { old = setwd(app); on.exit(setwd(old)); nrow(as.data.table(predict_activity_from_pairs(data.frame(geoid = g, year = 2025L), path_app = ".", include_offnetwork = FALSE))) }
mod_f = function(m, areas, yr, cfy) nrow(predict_areas(m$rv, areas, yr, county_feats = cfy)) + nrow(predict_areas(m$rh, areas, yr, county_feats = cfy))
tm = function(f) { t0 = Sys.time(); n = f(); c(as.numeric(difftime(Sys.time(), t0, units = "secs")), n) }
jobs = list(); add = function(req, model, f) jobs[[length(jobs) + 1L]] <<- list(req = req, model = model, f = f)
add("whole country, one year", "live", function() live_f(cf25$geoid))
for (sn in names(M)) local({ m = M[[sn]]; add("whole country, one year", sn, function() mod_f(m, cf25, 2025L, cf25)) })
for (g in c("36109", "06037")) local({ g = g; trg = tr[parent_geoid == g]; cf23 = county_features(2023L, trg); af = area_features(trg, 2023L, cf23)
  add(paste("one county, one year:", g), "live", function() live_f(g))
  for (sn in names(M)) local({ m = M[[sn]]
    add(paste("one county, one year:", g), sn, function() mod_f(m, cf25[geoid == g], 2025L, cf25))
    add(paste0("all tracts of one county: ", g, " (", nrow(trg), " tracts)"), sn, function() mod_f(m, af, 2023L, cf23)) }) })
R = list(); for (k in seq_len(NREP)) for (j in jobs) { x = tm(j$f); R[[length(R) + 1L]] = data.table(request = j$req, model = j$model, rep = k, seconds = x[1], rows = x[2]) }
r = rbindlist(R)[, .(seconds_median = round(median(seconds), 2), seconds_min = round(min(seconds), 2), seconds_max = round(max(seconds), 2), rows = rows[1]), by = .(request, model)]
print(r); fwrite(r, paste0(out, "speed_by_request.csv"))
