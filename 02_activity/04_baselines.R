# 04_baselines.R -- baselines B0, B1, B2 (plan R7, R8). B0 and B1 run; B2 is specified, not built.
# Run: Rscript 02_activity/runme.R 04 [--sample selection|full] [--split county5|yearout|row] [--fold k]
#
# B1 (built): lookup median rate per 1,000 people per cell of config/candidates/B1.yml lookup_by
#   (state, sourcetype, fueltype, regclass, roadtype; roadtype dropped for vehicles), computed from the
#   TRAINING rows of each split only (never the test fold; the inner holdout is left unused), times
#   population. Unseen cells predict 0. Same grid, splits, scoring and board row as 05_train.R.
#
# B0 (built): run_candidate() engine served_march -> served_march_predict() in R/functions.R. The served March 23 activity models (read-only from app/volume/activity/; never
#   modified), scored on the SAME year-support grid and county-years as the candidates. Needs:
#   (1) the served feature builder (prepare_activity_county_features, app/scripts/functions.R) incl. the
#   NEI prior per county-year, with prior coverage checked and missing priors counted; (2) the fuel and
#   regulatory class swap applied before joining (probe: no swap in the objects, check the served side);
#   (3) predictions back-transformed exactly as the API does (exp(raw) - 1, log(y+1) target); (4) every
#   board row labelled "in-sample" (its row split saw these counties); (5) K5 compares candidates to B0
#   per stratum, so B0 strata.csv must use k5_strata().
#
# B0 notes: predictions come from the repo's own predict_activity_from_pairs() (road rows 2-5, back-transformed
#   by the API code). Grid rows not covered (no county features; class absent from the served template) are counted
#   per reason in metrics.json$coverage and the board notes, never dropped silently. No fuel/class swap is
#   applied: the corpus objects have none (probe_36109). Label: served March 2026 (in-sample).
#   Run: Rscript 02_activity/runme.R B0 --split county5 --fold 1 --sample selection
#
# B2 (superseded by P1, not runnable): the round-1 winner's config plus the absolute NEI prior as a feature.
#   The NEI now enters only as the rate feature log_nei_rate (P1; absolute totals are never features, config
#   features.never nei_absolute), so run_candidate() stops on nei_prior on purpose and B2.yml is kept for the record.
o = parse_opts(commandArgs(trailingOnly = TRUE))
suppressPackageStartupMessages({ library(duckdb); library(lightgbm) })
cand = setdiff(o$pos, c("04", "04_baselines"))
cand = if (length(cand)) intersect(cand, c("B0", "B1")) else c("B1", "B0")   # bare "04" runs B1 then B0
split = if (is.null(o$split)) "county5" else o$split
for (cd in cand) for (tg in c("vmt", "vehicles")) {
  id = run_candidate(list(candidate = cd, sample = if (is.null(o$sample)) "selection" else o$sample, split = split,
                          fold = if (is.null(o$fold)) (if (split == "county5") 1L else 0L) else as.integer(o$fold),
                          target = tg, corpus_dir = o$`corpus-dir`, splits_dir = o$`splits-dir`, max_counties = o$`max-counties`,
                          command = paste("runme.R", paste(commandArgs(trailingOnly = TRUE), collapse = " "))))
  cat(cd, tg, split, "-> run", id, "
")
}
cat("B2: not built yet (see the header of 04_baselines.R)
")
