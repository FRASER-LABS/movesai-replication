# 05_train.R -- train and score one candidate from its config (heavy lifting: run_candidate() in R/functions.R).
# Run: Rscript 02_activity/runme.R 05 <candidate> [--sample selection|full] [--split county5|yearout|row]
#        [--fold k] [--target vmt|vehicles] [--save-model] [--threads n]
#      (or: runme.R <candidate> [same options])
# Defaults: --sample selection, --split county5, --fold 1, both targets one after the other, threads from base.yml.
# Testing only: --corpus-dir <dir of <geoid>.parquet>, --splits-dir <dir with splits.csv>, --max-counties n.
# Writes runs/<run_id>/{config.json, metrics.json, strata.csv, county_totals.csv, card.md} (+ model.txt with
# --save-model) and appends one leaderboard row per target through board_append().
suppressPackageStartupMessages({ library(duckdb); library(lightgbm) })
args = commandArgs(trailingOnly = TRUE)
o = parse_opts(args)
cand = setdiff(o$pos, c("05", "05_train"))[1]
if (is.na(cand)) stop("Usage: runme.R 05 <candidate> [--sample ...] [--split ...] [--fold k] [--target ...]")
split = if (is.null(o$split)) "county5" else o$split
targets = if (is.null(o$target)) c("vmt", "vehicles") else o$target
for (tg in targets) {
  id = run_candidate(list(candidate = cand, sample = if (is.null(o$sample)) "selection" else o$sample,
                          split = split, fold = if (is.null(o$fold)) (if (split == "county5") 1L else 0L) else as.integer(o$fold),
                          target = tg, threads = o$threads, corpus_dir = o$`corpus-dir`, splits_dir = o$`splits-dir`,
                          save_model = isTRUE(o$`save-model`), max_counties = o$`max-counties`,
                          command = paste("runme.R", paste(args, collapse = " "))))
  cat(cand, tg, split, "-> run", id, "\n")
}
