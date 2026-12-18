# Writes runs/light/finalists.json "s1_speed": the newest saved full-sample county5 run per fold of Strategy 1 fit 2 as fitted
# (miles S1g, whose stage 1 is S1ga; vehicles S1gv), read from the leaderboard. Read by finals_s1.R. No hand-entered ids.
# Run from the repo root: Rscript 02_activity/results/record_s1_full.R
options(activity.root = "02_activity"); suppressPackageStartupMessages(source("02_activity/R/functions.R"))
fp = "02_activity/runs/light/finalists.json"; fin = jsonlite::read_json(fp)
pick = function(cand, tg, fold) tryCatch(find_dependency_run(list(run = list(split = "county5", target = tg, fold = fold, sample = "full")), cand), error = function(e) NULL)
s = list(note = "Strategy 1 fit 2 as fitted (S1g miles with stage 1 S1ga; S1gv vehicles), full sample, county5; written by runs/tract_addup/record_s1_full.R from the board", vmt = list(), vehicles = list())
for (f in as.character(1:5)) { a = pick("S1g", "vmt", f); b = pick("S1gv", "vehicles", f); if (!is.null(a)) s$vmt[[f]] = a; if (!is.null(b)) s$vehicles[[f]] = b }
fin$s1_speed = s; jsonlite::write_json(fin, fp, auto_unbox = TRUE, pretty = TRUE); str(s)
