# runme.R -- one entry point. Run from the repository root or from this folder:
#   Rscript 02_activity/runme.R <step|candidate|rebuild|checkin|test>
# step      01 .. 07 (or the script name, e.g. 01_corpus); 07 = 07_summary (add --light [--runs C1:vmt=<id>,...] for runs/light/)
# candidate a file name in config/candidates/ (B0, B1, B2, C1, C1la, C2, C3, C1w_sqrt, C1w_log);
#           runs 05_train.R (B0-B2: 04_baselines.R) with the options that follow, e.g. C1 --split county5 --fold 2
# rebuild   check LEADERBOARD.csv against runs/*/metrics.json
# backfill  fill empty hypothesis / knob_diff cells on the board and in runs/*/metrics.json
# checkin   regenerate STATE.md (and LEADERBOARD.md) from the board and state.yml
# test      run tests/test_core.R and tests/test_final.R

script_dir = function() {
  f = sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
  if (length(f)) dirname(normalizePath(f[1])) else "."
}
options(activity.root = script_dir())
source(file.path(getOption("activity.root"), "R", "functions.R"))

STEPS = c("01" = "01_corpus", "02" = "02_features", "02b" = "02b_density_bands", "03" = "03_splits", "04" = "04_baselines",
          "05" = "05_train", "06" = "06_evaluate", "07" = "07_summary")

args = commandArgs(trailingOnly = TRUE)
what = if (length(args)) args[1] else "help"
candidates = sub("\\.yml$", "", list.files(act_path("config", "candidates"), pattern = "\\.yml$"))

run_step = function(name) {
  f = act_path(paste0(name, ".R"))
  if (!file.exists(f)) { cat(name, ": not built yet\n"); return(invisible(NULL)) }
  source(f, chdir = FALSE)
}

if (what %in% names(STEPS)) {
  run_step(STEPS[[what]])
} else if (what %in% STEPS) {
  run_step(what)
} else if (what %in% candidates) {
  if (what %in% c("B0", "B1", "B2")) run_step("04_baselines") else run_step("05_train")
} else if (what == "rebuild") {
  if (!board_rebuild_check()) quit(status = 1)
} else if (what == "backfill") {
  board_backfill()
} else if (what == "checkin") {
  write_board_md(); checkin(); cat("Wrote STATE.md and LEADERBOARD.md\n")
} else if (what == "test") {
  source(act_path("tests", "test_core.R"))
  # the final-fit checks run in their own R process (they set their own activity.root)
  st = system2(file.path(R.home("bin"), "Rscript"), shQuote(normalizePath(act_path("tests", "test_final.R"), winslash = "/")))
  if (st != 0) stop("tests/test_final.R failed")
} else {
  cat("Usage: Rscript 02_activity/runme.R <step|candidate|rebuild|backfill|checkin|test>\n",
      "steps:", paste(names(STEPS), STEPS, collapse = ", "), "\n",
      "candidates:", paste(candidates, collapse = ", "), "\n")
}
