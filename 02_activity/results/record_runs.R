# Writes runs/light/finalists.json[[KEY]]: the newest saved full-sample county5 run per fold of a miles candidate and a vehicles candidate,
# read from the leaderboard (no hand-entered ids). Read by finals_s1_cap.R and speed_cap.R.
# Run from the repo root: Rscript 02_activity/results/record_runs.R <key> <miles candidate> <vehicles candidate> [folds, default 1]
options(activity.root = "02_activity"); suppressPackageStartupMessages(source("02_activity/R/functions.R"))
a = commandArgs(TRUE); key = a[1]; cv = a[2]; ch = a[3]; folds = if (length(a) > 3) strsplit(a[4], ",")[[1]] else "1"
fp = "02_activity/runs/light/finalists.json"; fin = jsonlite::read_json(fp)
pick = function(cand, tg, fold) tryCatch(find_dependency_run(list(run = list(split = "county5", target = tg, fold = fold, sample = "full")), cand), error = function(e) NULL)
s = list(note = sprintf("miles %s, vehicles %s, full sample, county5; written by runs/tract_addup/record_runs.R from the board", cv, ch), vmt = list(), vehicles = list())
for (f in folds) { x = pick(cv, "vmt", f); y = pick(ch, "vehicles", f); if (!is.null(x)) s$vmt[[f]] = x; if (!is.null(y)) s$vehicles[[f]] = y }
fin[[key]] = s; jsonlite::write_json(fin, fp, auto_unbox = TRUE, pretty = TRUE); str(s)
