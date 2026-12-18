# functions.R -- shared helpers for the per-person activity model.
# Plan: docs/PLAN_ACTIVITY_PER_PERSON_2026-12-11.md. Every path is relative to the
# folder root, held in options(activity.root = ...) and set by runme.R.

library(data.table)
library(yaml)
library(digest)
library(jsonlite)

# Folder root (02_activity/). runme.R sets it; tests point it at a temp copy.
act_root = function() getOption("activity.root", ".")
act_path = function(...) file.path(act_root(), ...)

# ---- Config ---------------------------------------------------------------

# Keys a candidate file may never set (gates, selection rule, splits, seeds, corpus pin).
CANDIDATE_FORBIDDEN = c("gates", "selection", "splits", "seeds", "size_groups", "objective_version", "corpus")

#' Read base.yml, then merge a candidate's override file on top (nested keys merge;
#' a key the candidate names replaces the base value).
read_config = function(candidate = NULL) {
  cfg = yaml::read_yaml(act_path("config", "base.yml"))
  if (!is.null(candidate)) {
    f = act_path("config", "candidates", paste0(candidate, ".yml"))
    if (!file.exists(f)) stop("No candidate config: ", candidate)
    over = yaml::read_yaml(f)
    bad = intersect(names(over), CANDIDATE_FORBIDDEN)
    if (length(bad)) stop("Candidate ", candidate, " may not set: ", paste(bad, collapse = ", "),
                          " (these live in base.yml only)")
    cfg = utils::modifyList(cfg, over)
    cfg$candidate = candidate
  }
  cfg
}

# Sort list names recursively so the hash does not depend on key order.
sort_keys = function(x) {
  if (!is.list(x)) return(x)
  if (!is.null(names(x))) x = x[order(names(x))]
  lapply(x, sort_keys)
}

#' sha256 of a config, as canonical JSON with sorted keys.
config_hash = function(cfg) {
  cfg$hypothesis = NULL   # prose about the candidate, not a setting: never changes a hash
  js = jsonlite::toJSON(sort_keys(cfg), auto_unbox = TRUE, digits = NA, null = "null")
  digest::digest(as.character(js), algo = "sha256", serialize = FALSE)
}

#' sha256 over R/*.R and the numbered step scripts (NN_name.R), line endings normalised.
code_hash = function() {
  files = c(list.files(act_path("R"), pattern = "\\.R$", full.names = TRUE),
            list.files(act_root(), pattern = "^[0-9]{2}_.*\\.R$", full.names = TRUE))
  files = sort(files)
  each = vapply(files, function(f) {
    txt = gsub("\r\n", "\n", paste(readLines(f, warn = FALSE), collapse = "\n"))
    paste0(basename(f), ":", digest::digest(txt, algo = "sha256", serialize = FALSE))
  }, character(1))
  digest::digest(paste(each, collapse = "\n"), algo = "sha256", serialize = FALSE)
}

#' Run id = first 12 characters of sha256(config hash, corpus sha, split fingerprint, code hash
#' [, inputs digest]). The inputs digest (inputs_manifest()) is also inside the config's run block.
make_run_id = function(config_hash, corpus_sha, split_fp, code_hash, inputs_digest = NULL) {
  key = paste(c(config_hash, corpus_sha, split_fp, code_hash, inputs_digest), collapse = "|")
  substr(digest::digest(key, algo = "sha256", serialize = FALSE), 1, 12)
}

#' Split fingerprint: sha256 over the sorted test-row indices as little-endian int64,
#' first 16 hex characters. Port of split_fingerprint() in
#' lightGBM_demo/experiments/bench/harness.py:506-513. Pass 0-based row indices
#' to match the Python value for the same rows.
split_fingerprint = function(idx) {
  idx = sort(as.numeric(idx))
  if (any(idx < 0 | idx >= 2^53 | idx != floor(idx))) stop("indices must be whole numbers in [0, 2^53)")
  lo = idx %% 2^32
  hi = idx %/% 2^32
  to_int = function(v) as.integer(ifelse(v >= 2^31, v - 2^32, v))
  words = as.vector(rbind(to_int(lo), to_int(hi)))   # low word first = little-endian int64
  bytes = writeBin(words, raw(), size = 4, endian = "little")
  substr(digest::digest(bytes, algo = "sha256", serialize = FALSE), 1, 16)
}

#' Split fingerprint by keys (review item 8): sha256 over the sorted unique keys of the test
#' set and of the inner holdout, first 16 hex characters. Keys are geoid|year (county and
#' year-out splits; the full grid key for the row split), so row order never matters.
split_fp_keys = function(g, masks, split) {
  kc = if (identical(split, "row")) intersect(c("geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"), names(g)) else c("geoid", "year")
  key = function(m) sort(unique(do.call(paste, c(as.list(g[m, ..kc]), sep = "|"))))
  txt = paste0("test:", paste(key(masks$test), collapse = ","), "\ninner:", paste(key(masks$inner), collapse = ","))
  substr(digest::digest(txt, algo = "sha256", serialize = FALSE), 1, 16)
}

#' Reference inputs read from outside 02_activity/ (review item 7). These must be
#' copied in when this folder becomes a submodule (README lists them).
input_paths = function() {
  a = ref_dir()
  c(projections2 = file.path(a, "projections2.rds"),
    area = file.path(a, "area.rds"),
    geoids_by_urban_type = file.path(a, "geoids_by_urban_type.rds"),
    vmt_wide = file.path(a, "VMT_wide.rds"),
    vpop_wide = file.path(a, "VPOP_wide.rds"),
    tracts_2023 = Sys.getenv("ACTIVITY_TRACTS_CSV", file.path(tract_dir(), "tracts_2023.csv")),
    tract_prototype_results = file.path(tract_dir(), "results.json"),
    activity_template = file.path(a, "activity_template.csv"))
}

#' sha256 + size of each reference input (missing files recorded as missing), written to
#' runs/inputs/INPUTS.json (data/ is reserved for the corpus job). Returns list(digest, files);
#' digest = sha256 over the sorted "name:sha256:size" lines. Cached per process by path + mtime.
.inputs_cache = new.env()
inputs_manifest = function(paths = input_paths(), write = TRUE) {
  info = lapply(names(paths), function(n) {
    f = paths[[n]]
    if (!file.exists(f)) return(list(name = n, file = basename(f), sha256 = "MISSING", size = NA))
    ck = paste(f, file.mtime(f), file.size(f))
    sha = .inputs_cache[[ck]]
    if (is.null(sha)) { sha = digest::digest(f, algo = "sha256", file = TRUE); assign(ck, sha, envir = .inputs_cache) }
    list(name = n, file = basename(f), sha256 = sha, size = file.size(f))
  })
  lines = sort(vapply(info, function(x) paste(x$name, x$sha256, x$size, sep = ":"), ""))
  out = list(digest = digest::digest(paste(lines, collapse = "\n"), algo = "sha256", serialize = FALSE), files = info)
  if (write) {
    d = act_path("runs", "inputs"); dir.create(d, recursive = TRUE, showWarnings = FALSE)
    jsonlite::write_json(out, file.path(d, "INPUTS.json"), auto_unbox = TRUE, pretty = TRUE, na = "null")
  }
  out
}

# ---- Scoring ---------------------------------------------------------------

#' Total from a rate per 1,000 people: pop / 1000 * max(0, rate). Zero people gives exactly 0.
reconstruct_total = function(rate_per_1000, pop) {
  out = pop / 1000 * pmax(0, rate_per_1000)
  out[pop == 0] = 0
  out
}

#' Accuracy on totals: MAE, RMSE, RMSE as a share of the mean, R2, and sum(pred) / sum(true).
score_totals = function(pred, true) {
  err = pred - true
  rmse = sqrt(mean(err^2))
  list(MAE = mean(abs(err)), RMSE = rmse, RMSE_rel = rmse / mean(true),
       R2 = 1 - sum(err^2) / sum((true - mean(true))^2),
       totals_ratio = sum(pred) / sum(true))
}

#' Selection metric R6, on COUNTY TOTALS: a "county total" is one county's total in one year,
#' i.e. the sum over that county-year's grid rows (run_candidate passes county = "geoid year").
#' df has county, size_group, pred, true (and optionally target).
#' County totals -> |log(pred / true)| -> median per size group (and target) -> mean.
#' County totals with true <= 0 cannot be scored and are dropped (attr "n_dropped").
#' A predicted total of 0 against true > 0 is floored at eps (no Inf) and counted (attr "n_zero_pred").
sel_metric = function(df, eps = 1e-6) {
  dt = as.data.table(df)
  if (!"target" %in% names(dt)) dt[, target := "one"]
  tot = dt[, .(pred = sum(pred), true = sum(true)), by = .(target, size_group, county)]
  n_drop = tot[true <= 0, .N]
  tot = tot[true > 0]
  n_zero = tot[pred <= 0, .N]
  tot[, ale := abs(log(pmax(pred, eps) / true))]
  med = tot[, .(m = median(ale)), by = .(target, size_group)]
  out = mean(med$m)
  attr(out, "n_dropped") = n_drop
  attr(out, "n_zero_pred") = n_zero
  out
}

#' Metrics per stratum. Strata with fewer than n_floor rows are flagged below_floor, never dropped.
strata_metrics = function(df, by, n_floor = 10000) {
  dt = as.data.table(df)
  out = dt[, c(list(n = .N), score_totals(pred, true)), by = by]
  out[, below_floor := n < n_floor]
  out[]
}

# ---- Leaderboard ------------------------------------------------------------

# Header fixed by plan R14. New columns only at the END, then call board_upgrade().
BOARD_COLS = c("run_id", "timestamp_utc", "candidate", "label", "target", "split", "fold",
  "config_hash", "params_json", "corpus_sha", "manifest_name", "split_fp", "code_hash",
  "git_commit", "objective_version", "n_train", "n_test", "n_counties", "weight",
  "trees_used", "leaves_mean", "sel_metric", "MAE", "RMSE", "RMSE_rel", "R2",
  "totals_ratio", "K1", "K2", "K3", "K4", "K5", "K6", "strata_worse_n", "wall_s",
  "peak_mem_gb", "command", "card_path", "notes", "hypothesis", "knob_diff")
BOARD_KEY = c("candidate", "config_hash", "corpus_sha", "code_hash", "split", "fold", "target")
# Provenance that must agree when a key is already on the board (else board_append stops).
BOARD_PROVENANCE = c("corpus_sha", "code_hash", "split_fp")
BOARD_REQUIRED = c("run_id", "candidate", "target", "split", "fold", "config_hash",
                   "corpus_sha", "split_fp", "code_hash", "objective_version")

board_file = function() act_path("LEADERBOARD.csv")

# Read the board with every column as text (exact comparisons, no type drift).
# (read.csv, not fread: data.table 1.17 keeps doubled quotes inside quoted JSON cells, so a
# read-then-fwrite round trip would corrupt params_json / knob_diff.)
board_read = function(path = board_file()) {
  as.data.table(utils::read.csv(path, colClasses = "character", na.strings = "", check.names = FALSE,
                                comment.char = "", stringsAsFactors = FALSE))
}

# One row as a 1-row data.table in BOARD_COLS order, values as text.
board_row = function(row) {
  extra = setdiff(names(row), BOARD_COLS)
  if (length(extra)) stop("Unknown leaderboard columns: ", paste(extra, collapse = ", "))
  vals = lapply(BOARD_COLS, function(k) {
    v = row[[k]]
    if (is.null(v) || length(v) == 0 || is.na(v)) NA_character_ else as.character(v)
  })
  setnames(as.data.table(vals), BOARD_COLS)
}

#' Append one row. Refuses a row missing corpus_sha, code_hash, split_fp (or any key
#' field), or whose objective_version differs from the config's. A row whose key
#' (candidate, config_hash, corpus_sha, code_hash, split, fold, target) is already on the board
#' with identical provenance is skipped; the same key with a different corpus_sha, code_hash or
#' split_fp STOPS (a key collision). A rerun after a code or corpus change has a new key and
#' appends a new row; readers take the newest row (board_newest()).
#' Also records the row in runs/<run_id>/metrics.json, which board_rebuild_check() reads.
board_append = function(row, cfg = read_config()) {
  r = board_row(row)
  bad = BOARD_REQUIRED[vapply(BOARD_REQUIRED, function(k) is.na(r[[k]]) || r[[k]] == "" ||
                                grepl("^TO_FILL", r[[k]]), logical(1))]
  if (length(bad)) stop("Leaderboard refuses row: missing ", paste(bad, collapse = ", "))
  if (r$objective_version != as.character(cfg$objective_version))
    stop("Leaderboard refuses row: objective_version ", r$objective_version,
         " != config ", cfg$objective_version)
  if (is.na(r$timestamp_utc)) r$timestamp_utc = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  board = board_read()
  if (!identical(names(board), BOARD_COLS)) stop("Board header differs; run board_upgrade()")
  same = merge(board[, c(BOARD_KEY, "split_fp"), with = FALSE], r[, ..BOARD_KEY], by = BOARD_KEY)
  if (nrow(same)) {
    pv = c(r$corpus_sha, r$code_hash, r$split_fp)
    clash = same[!(corpus_sha == pv[1] & code_hash == pv[2] & split_fp == pv[3])]
    if (nrow(clash)) stop("Leaderboard key collision: ", paste(r[, ..BOARD_KEY], collapse = " / "),
                          " is on the board with different provenance (corpus_sha/code_hash/split_fp)")
  }
  dup = nrow(same) > 0
  if (dup) { message("Skipped duplicate: ", paste(r[, ..BOARD_KEY], collapse = " / ")); return(invisible(FALSE)) }
  fwrite(r, board_file(), append = TRUE, col.names = FALSE, na = "")
  run_metrics_add(r)
  invisible(TRUE)
}

# Add a board row to runs/<run_id>/metrics.json (field "board_rows").
run_metrics_add = function(r) {
  dir = act_path("runs", r$run_id)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  f = file.path(dir, "metrics.json")
  m = if (file.exists(f)) jsonlite::read_json(f) else list(run_id = r$run_id, board_rows = list())
  m$board_rows = c(m$board_rows, list(as.list(r)))
  jsonlite::write_json(m, f, auto_unbox = TRUE, pretty = TRUE, na = "null", null = "null", digits = NA)
}

#' Bring an older board up to BOARD_COLS: allowed only when its header is a prefix
#' of BOARD_COLS (new columns are only ever added at the end). New cells are empty.
board_upgrade = function() {
  f = board_file()
  ln = readLines(f, warn = FALSE)
  have = strsplit(ln[1], ",", fixed = TRUE)[[1]]
  if (identical(have, BOARD_COLS)) return(invisible(FALSE))
  if (!identical(have, BOARD_COLS[seq_along(have)])) stop("Board header is not a prefix of BOARD_COLS")
  pad = strrep(",", length(BOARD_COLS) - length(have))
  # text level: existing lines are kept byte for byte, new cells are empty
  writeLines(c(paste(BOARD_COLS, collapse = ","), if (length(ln) > 1) paste0(ln[-1], pad)), f)
  invisible(TRUE)
}

# Top-level config keys that never count as a knob; plus the leaf features.never.
KNOB_IGNORE = c("run", "label", "candidate", "hypothesis", "features_used", "corpus", "paths", "report", "notes")

# Leaves of a nested list as a named list: dotted path -> value. A leaf is anything not a named list.
config_leaves = function(x, prefix = NULL) {
  if (is.list(x) && length(x) && !is.null(names(x)) && all(nzchar(names(x)))) {
    out = list()
    for (k in names(x)) out = c(out, config_leaves(x[[k]], c(prefix, k)))
    out
  } else {
    setNames(list(x), paste(prefix, collapse = "."))
  }
}

#' Config leaves that differ from C1, as a JSON object (keys = dotted paths, sorted; value = this
#' config's value). Both sides are normalised with modifyList(base, cfg); C1 gives "{}".
knob_diff = function(cfg) {
  norm = function(x) {
    x = utils::modifyList(read_config(), x[setdiff(names(x), KNOB_IGNORE)])
    l = config_leaves(x[setdiff(names(x), KNOB_IGNORE)])
    l[setdiff(names(l), "features.never")]
  }
  me = norm(cfg); c1 = norm(read_config("C1"))
  j = function(v) as.character(jsonlite::toJSON(v, auto_unbox = TRUE, digits = NA, null = "null"))
  keys = sort(names(me))
  keys = keys[vapply(keys, function(k) !(k %in% names(c1)) || j(me[[k]]) != j(c1[[k]]), logical(1))]
  if (!length(keys)) return("{}")
  as.character(jsonlite::toJSON(me[keys], auto_unbox = TRUE, digits = NA, null = "null"))
}

# TRUE where two character vectors agree (NA = NA, "" = NA).
identical_na = function(a, b) { a[!is.na(a) & a == ""] = NA; b[!is.na(b) & b == ""] = NA; (is.na(a) & is.na(b)) | (!is.na(a) & !is.na(b) & a == b) }

# Start positions of the fields of one CSV line (quotes may hide commas).
csv_field_starts = function(line) {
  ch = strsplit(line, "", fixed = TRUE)[[1]]
  inq = cumsum(ch == "\"") %% 2L == 1L
  c(1L, which(ch == "," & !inq) + 1L)
}

#' Fill ONLY empty hypothesis / knob_diff cells on the board (hypothesis from the candidate's yml,
#' knob_diff from the run's own runs/<id>/config.json) and the same fields in the matching
#' board_rows of runs/<id>/metrics.json. Idempotent. Other columns are never touched.
board_backfill = function() {
  board_upgrade()
  b = board_read()
  empty = function(x) is.na(x) | x == ""
  hyp = function(cand) {
    f = act_path("config", "candidates", paste0(cand, ".yml"))
    h = if (file.exists(f)) yaml::read_yaml(f)$hypothesis else NULL
    if (is.null(h)) NA_character_ else as.character(h)
  }
  kd = function(id) {
    f = act_path("runs", id, "config.json")
    if (!file.exists(f)) return(NA_character_)
    knob_diff(jsonlite::fromJSON(f, simplifyVector = TRUE, simplifyDataFrame = FALSE, simplifyMatrix = FALSE))
  }
  n = 0L
  hc = unique(b$candidate); hv = setNames(vapply(hc, hyp, character(1)), hc)
  new_h = b$hypothesis; new_k = b$knob_diff
  for (i in which(empty(b$hypothesis) & !is.na(hv[b$candidate]))) { new_h[i] = hv[[b$candidate[i]]]; n = n + 1L }
  for (i in which(empty(b$knob_diff))) { v = kd(b$run_id[i]); if (!is.na(v)) { new_k[i] = v; n = n + 1L } }
  if (n) {
    # text level: keep the first 38 cells of every line byte for byte, rewrite only the last two
    ln = readLines(board_file(), warn = FALSE)
    if (length(ln) != nrow(b) + 1L) stop("Board has multi-line cells; backfill refuses to rewrite it")
    qt = function(x) if (is.na(x) || x == "") "" else if (grepl("[,\"\n]", x)) paste0("\"", gsub("\"", "\"\"", x, fixed = TRUE), "\"") else x
    for (i in which(!(identical_na(new_h, b$hypothesis) & identical_na(new_k, b$knob_diff)))) {
      st = csv_field_starts(ln[i + 1L])
      if (length(st) != length(BOARD_COLS)) stop("Board line ", i + 1L, " has ", length(st), " fields")
      ln[i + 1L] = paste0(substr(ln[i + 1L], 1L, st[length(BOARD_COLS) - 1L] - 1L), qt(new_h[i]), ",", qt(new_k[i]))
    }
    writeLines(ln, board_file())
    b = board_read()
  }
  # metrics.json: only the board_rows fields change (checked against git by the caller)
  for (id in unique(b$run_id)) {
    f = act_path("runs", id, "metrics.json")
    if (!file.exists(f)) next
    m = jsonlite::read_json(f)
    if (!length(m$board_rows)) next
    ch = FALSE
    for (k in seq_along(m$board_rows)) {
      r = m$board_rows[[k]]
      br = b[run_id == id & candidate == r$candidate & config_hash == r$config_hash & split == r$split &
               fold == r$fold & target == r$target & corpus_sha == r$corpus_sha & code_hash == r$code_hash]
      if (!nrow(br)) next
      for (fld in c("hypothesis", "knob_diff")) {
        cur = r[[fld]]
        if ((is.null(cur) || is.na(cur) || cur == "") && !is.na(br[[fld]][1])) { m$board_rows[[k]][[fld]] = br[[fld]][1]; ch = TRUE }
      }
    }
    if (ch) jsonlite::write_json(m, f, auto_unbox = TRUE, pretty = TRUE, na = "null", null = "null", digits = NA)
  }
  message("board_backfill: filled ", n, " cells")
  invisible(n)
}

#' Rebuild the board from runs/*/metrics.json and compare with LEADERBOARD.csv.
#' Returns TRUE when they match exactly (as text, order ignored); FALSE with a message otherwise.
board_rebuild_check = function() {
  files = Sys.glob(act_path("runs", "*", "metrics.json"))
  rows = unlist(lapply(files, function(f) jsonlite::read_json(f)$board_rows), recursive = FALSE)
  rebuilt = if (length(rows)) rbindlist(lapply(rows, board_row)) else board_row(list())[0]
  tmp = tempfile(fileext = ".csv")
  fwrite(rebuilt, tmp, na = "")
  rebuilt = board_read(tmp); unlink(tmp)
  board = board_read()
  setorderv(rebuilt, BOARD_KEY); setorderv(board, BOARD_KEY)
  ok = nrow(rebuilt) == nrow(board) && isTRUE(all.equal(as.data.frame(rebuilt), as.data.frame(board),
                                                        check.attributes = FALSE))
  message(if (ok) "Rebuild check: PASS (" else "Rebuild check: FAIL (",
          nrow(board), " board rows, ", nrow(rebuilt), " rebuilt from ", length(files), " run folders)")
  ok
}

#' Sample of a board row (stored in notes as "sample=<x>").
board_sample = function(b) sub("^sample=([^;]*).*$", "\\1", ifelse(is.na(b$notes), "", b$notes))

#' Newest row per (candidate, split, fold, target, sample), by timestamp_utc then file order.
board_newest = function(b = board_read()) {
  if (!nrow(b)) return(b)
  b = copy(b)[, .ord := .I][, sample := board_sample(.SD)]
  setorder(b, timestamp_utc, .ord)
  b = b[, .SD[.N], by = .(candidate, split, fold, target, sample)]
  b[, .ord := NULL]
  setcolorder(b, c(BOARD_COLS, "sample"))
  b[]
}

#' Write LEADERBOARD.md: newest row per (candidate, split, fold, target, sample), best selection
#' metric first. Generated; never edit by hand.
write_board_md = function() {
  b = board_newest(board_read())
  show = c("candidate", "label", "target", "split", "fold", "sel_metric", "RMSE_rel", "R2",
           "totals_ratio", "K1", "K2", "K3", "K4", "K5", "K6", "run_id", "hypothesis", "knob_diff")
  lines = c("# Leaderboard (generated from LEADERBOARD.csv by write_board_md(); do not edit)", "")
  if (nrow(b) == 0) {
    lines = c(lines, "No rows yet.")
  } else {
    b = b[order(suppressWarnings(as.numeric(sel_metric)))]
    lines = c(lines, paste0("| ", paste(show, collapse = " | "), " |"),
              paste0("|", paste(rep("---", length(show)), collapse = "|"), "|"),
              apply(b[, ..show], 1, function(x) paste0("| ", paste(gsub("|", "\\|", ifelse(is.na(x), "", x), fixed = TRUE), collapse = " | "), " |")))
  }
  writeLines(lines, act_path("LEADERBOARD.md"))
  invisible(lines)
}

#' Regenerate STATE.md from the board and state.yml (manual notes: done, in_progress
#' with next_command, blocked, decisions).
checkin = function() {
  s = yaml::read_yaml(act_path("state.yml"))
  b = board_read()
  bullets = function(x) if (length(x)) paste0("- ", unlist(x)) else "- (none)"
  prog = if (length(s$in_progress)) unlist(lapply(s$in_progress, function(p)
    c(paste0("- ", p$task), paste0("  - next: `", p$next_command, "`")))) else "- (none)"
  best = if (nrow(b)) b[which.min(suppressWarnings(as.numeric(sel_metric)))] else NULL
  lines = c("# STATE (generated by `Rscript 02_activity/runme.R checkin`; edit state.yml, not this file)", "",
            paste0("Updated: ", format(Sys.time(), "%Y-%m-%d %H:%M UTC", tz = "UTC")), "",
            "## Leaderboard", paste0("- rows: ", nrow(b), "; candidates: ", length(unique(b$candidate))),
            if (!is.null(best) && nrow(best)) paste0("- lowest sel_metric: ", best$candidate, " ", best$target,
                                                     " ", best$split, " = ", best$sel_metric) else "- no scored rows yet",
            "", "## Done", bullets(s$done), "", "## In progress", prog, "",
            "## Blocked", bullets(s$blocked), "", "## Decisions", bullets(s$decisions))
  writeLines(lines, act_path("STATE.md"))
  invisible(lines)
}

# ---- Features (S3 / S0b) ------------------------------------------------------
# Population, land area, urban flags and density for counties and for sub-county areas.
# Reference tables (read-only): <repo>/data/reference/{projections2,area,geoids_by_urban_type}.rds.
# Tract table: 02_activity/inputs/tract_prototype/tracts_2023.csv (ACS 5-year 2023 + 2023 Gazetteer).

#' Repository root: env var MOVESAI_REPO_ROOT, else the folder above 02_activity/ (this file is 02_activity/R/functions.R).
repo_root = function() {
  r = Sys.getenv("MOVESAI_REPO_ROOT", "")
  if (nzchar(r)) r else normalizePath(file.path(act_root(), ".."), winslash = "/")
}

#' Reference tables folder (data/reference/ at the repository root).
ref_dir = function() file.path(repo_root(), "data", "reference")

#' Tract prototype inputs (tracts_2023.csv, results.json): 02_activity/inputs/tract_prototype/.
tract_dir = function() file.path(repo_root(), "02_activity", "inputs", "tract_prototype")

#' Read the three county reference tables once (cached in an environment).
.ref_cache = new.env()
read_refs = function() {
  if (!is.null(.ref_cache$refs)) return(.ref_cache$refs)
  d = ref_dir()
  .ref_cache$refs = list(pop = readRDS(file.path(d, "projections2.rds")),
                         area = readRDS(file.path(d, "area.rds")),
                         urban = readRDS(file.path(d, "geoids_by_urban_type.rds")))
  .ref_cache$refs
}

#' Population-weighted mean tract density per county, from a tract table with columns
#' parent_geoid, pop, area_km2. Tracts with pop 0 or area 0 (or NA) are excluded.
#' density_pw = sum(pop_i * d_i) / sum(pop_i), d_i = pop_i / area_i. Returns parent_geoid, density_pw_ref, n_tracts.
density_pw_from_tracts = function(tracts) {
  t = as.data.table(tracts)[!is.na(pop) & !is.na(area_km2) & pop > 0 & area_km2 > 0]
  t[, d := pop / area_km2]
  t[, .(density_pw_ref = sum(pop * d) / sum(pop), n_tracts = .N, pop_ref = sum(pop)), by = parent_geoid]
}

#' Read the tract table (path: env var ACTIVITY_TRACTS_CSV, else the repo default).
read_tracts = function() {
  f = Sys.getenv("ACTIVITY_TRACTS_CSV", file.path(tract_dir(), "tracts_2023.csv"))
  fread(f, colClasses = c(tract_geoid = "character", parent_geoid = "character", state = "character"))
}

#' County features for one or more years. Mirrors prepare_activity_county_features()
#' (app/scripts/functions.R:2510): pop from projections2, land area and urban flags from the
#' boundary reference year (Connecticut before 2022 -> 2020 legacy counties, else 2022; 2022
#' as fallback), flags as 0/1 integers, state = first two digits. Adds:
#'   density_la = pop / area_land (land-area density, as the served model)
#'   density_pw = density_pw_2023 * pop(year) / pop(2023) (R2; NA where no tracts matched)
#' Attribute "no_pw" lists counties with no matched tracts.
county_features = function(year, tracts = read_tracts(), ref_year = 2023L) {
  refs = read_refs()
  pop = as.data.table(refs$pop)[, .(geoid = as.character(geoid), year = as.integer(year), pop = as.double(pop))]
  ry = as.integer(ref_year)
  pop_ref = pop[year == ry, .(geoid, pop_ref_year = pop)]
  yrs = as.integer(year)
  out = pop[year %in% yrs]
  area = as.data.table(refs$area)[, .(geoid = as.character(geoid), ref_year = as.integer(year), area_land = as.double(area_land))]
  urb = as.data.table(refs$urban)[, .(geoid = as.character(geoid), ref_year = as.integer(year),
                                      urban_c = as.integer(type_c), urban_u = as.integer(type_u), urban = 1L)]
  out[, ref_year := ifelse(substr(geoid, 1, 2) == "09" & year < 2022L, 2020L, 2022L)]
  out = merge(out, area, by = c("geoid", "ref_year"), all.x = TRUE)
  out = merge(out, area[ref_year == 2022L, .(geoid, area_fb = area_land)], by = "geoid", all.x = TRUE)
  out[is.na(area_land), area_land := area_fb]
  out = merge(out, urb, by = c("geoid", "ref_year"), all.x = TRUE)
  out = merge(out, urb[ref_year == 2022L, .(geoid, uc = urban_c, uu = urban_u, ub = urban)], by = "geoid", all.x = TRUE)
  out[is.na(urban_c), `:=`(urban_c = uc, urban_u = uu, urban = ub)]
  for (k in c("urban_c", "urban_u", "urban")) out[is.na(get(k)), (k) := 0L]
  out[, c("ref_year", "area_fb", "uc", "uu", "ub") := NULL]
  out[, state := substr(geoid, 1, 2)]
  out[, density_la := ifelse(!is.na(area_land) & area_land > 0, pop / area_land, NA_real_)]
  pw = density_pw_from_tracts(tracts)
  out = merge(out, pop_ref, by = "geoid", all.x = TRUE)
  out = merge(out, pw[, .(geoid = parent_geoid, density_pw_ref)], by = "geoid", all.x = TRUE)
  out[, density_pw := density_pw_ref * pop / pop_ref_year]
  out[, c("pop_ref_year", "density_pw_ref") := NULL]
  attr(out, "no_pw") = sort(unique(out[is.na(density_pw), geoid]))
  out[]
}

#' Features for sub-county areas (tracts) in one year (docs/METHOD_TRACT.md):
#' pop = ACS pop / sum(ACS pop in county) x county projected pop(year); density_la = density_pw
#' = pop / area_km2; urban flags and state from the parent county. Tracts with pop 0 or area 0 dropped.
area_features = function(tracts, year, cf = county_features(year, tracts)) {
  t = as.data.table(tracts)[!is.na(pop) & !is.na(area_km2) & pop > 0 & area_km2 > 0]
  t[, acs_share := pop / sum(pop), by = parent_geoid]
  yr = as.integer(year)
  p = cf[year == yr, .(parent_geoid = geoid, county_pop = pop, urban_c, urban_u, urban, state_c = state)]
  t = merge(t, p, by = "parent_geoid")
  t[, `:=`(geoid = tract_geoid, year = yr, pop = acs_share * county_pop,
           area_land = area_km2, state = state_c)]
  t[, density_la := pop / area_land][, density_pw := density_la]
  t[, .(geoid, parent_geoid, year, pop, area_land, urban_c, urban_u, urban, state, density_la, density_pw)]
}

#' Year-support table (R3): category combinations present anywhere in the corpus that year.
#' corpus needs year, sourcetype, fueltype, regclass, roadtype.
year_support = function(corpus) {
  unique(as.data.table(corpus)[, .(year, sourcetype, fueltype, regclass, roadtype)])
}

#' Zero-filled grid (R3): for every county-year in the corpus, every combination in that year's
#' support, with vmt / vehicles 0 where the corpus has no row. Rows outside support never appear.
#' grain "vmt": road types 2-5, value column vmt. grain "vehicles": one row per geoid, year,
#' sourcetype, fueltype, regclass (vehicles taken as the max over road rows, which are equal).
build_grid = function(corpus, support, grain = c("vmt", "vehicles"), road = TRUE) {
  grain = match.arg(grain)
  c0 = as.data.table(corpus); s = as.data.table(support)
  cy = unique(c0[, .(geoid, year)])
  if (grain == "vmt") {
    s = unique(s[roadtype %in% 2:5]); keys = c("sourcetype", "fueltype", "regclass", "roadtype")
    val = c0[roadtype %in% 2:5, .(vmt = sum(vmt, na.rm = TRUE)), by = c("geoid", "year", keys)]
  } else {
    s = unique(s[, .(year, sourcetype, fueltype, regclass)]); keys = c("sourcetype", "fueltype", "regclass")
    val = c0[, .(vehicles = max(vehicles, na.rm = TRUE)), by = c("geoid", "year", keys)]
    val[!is.finite(vehicles), vehicles := 0]
  }
  g = merge(cy, s, by = "year", allow.cartesian = TRUE)
  g = merge(g, val, by = c("geoid", "year", keys), all.x = TRUE)
  v = if (grain == "vmt") "vmt" else "vehicles"
  g[is.na(get(v)), (v) := 0]
  if (grain == "vmt" && !road) g = g[, .(vmt = sum(vmt)), by = c("geoid", "year", "sourcetype", "fueltype", "regclass")]   # class grain (road_split: default)
  g[]
}

#' TRUE when a config models miles per class (no road type rows) and takes road rows from the MOVES default split.
#' RULED OUT by Tim (2026-12-13: "the wrong read and violates the goal of the system"); kept only so the recorded runs C1n, P4n, P4t,
#' P6n, P6s (selection sample) can be reproduced. No recommended model uses it.
class_grain = function(cfg) identical(cfg$road_split, "default")

#' MOVES national default road split by source type (data/reference/roadtypedistribution.rds, roads 2-5):
#' sourcetype, roadtype, share. The training table follows it for 99.99% of its miles (runs/light/road_default.csv).
.road_cache = new.env()
default_road_split = function() {
  if (!is.null(.road_cache$r)) return(.road_cache$r)
  r = as.data.table(readRDS(file.path(repo_root(), "data", "reference", "roadtypedistribution.rds")))
  r = r[as.integer(roadTypeID) %in% 2:5, .(sourcetype = as.integer(sourceTypeID), roadtype = as.integer(roadTypeID), share = as.double(roadTypeVMTFraction))]
  r[, share := share / sum(share), by = sourcetype]
  .road_cache$r = r; r
}

#' Class rows (no roadtype) -> road rows 2-5: every column in `cols` times the default share of the row's source type.
split_roads = function(d, cols = "pred") {
  x = merge(as.data.table(d), default_road_split(), by = "sourcetype", allow.cartesian = TRUE, sort = FALSE)
  for (cc in cols) set(x, j = cc, value = x[[cc]] * x$share)
  x[, share := NULL][]
}

# ---- NEI rate (T2) ------------------------------------------------------------------
# The NEI tables (VMT_wide.rds, VPOP_wide.rds; read-only) hold one NEI figure per county, source type, fuel,
# regulatory class and road type. The regulatory class is NEVER in the join key: the corpus and the NEI
# disagree on class codes, so the NEI is summed over class first. The model sees only the RATE
# (nei_total / county population in 2020 * 1000), fixed per county cell, never the absolute total.

NEI_STATUSES = c("ok", "nei_zero", "no_cell", "no_county", "no_pop2020")
.nei_cache = new.env()

#' "nei_year" for the NEI's own years (2011, 2014, 2017, 2020), else "other_year".
nei_year_block = function(year) ifelse(as.integer(year) %in% c(2011L, 2014L, 2017L, 2020L), "nei_year", "other_year")

#' NEI cells for one target (cached): geoid, sourcetype, fueltype, [roadtype], nei_total (sum over regclass),
#' pop2020, nei_rate (per 1,000 people of the county's 2020 population), nei_status. Attribute "counties":
#' every county in the table. nei_status: ok (total > 0); nei_zero (a row exists but sums to 0: the table rounds,
#' so 0 means under about half a unit, and its log does not exist); no_pop2020; (no_cell / no_county come from add_nei()).
#' nei_rate is NA unless nei_status is "ok": never 0, never imputed.
#' road = FALSE sums miles over road types too. The training table's road split is the MOVES national default in every
#' county (runs/light/road_default.csv), so the NEI's own road split cannot predict it.
nei_rate = function(target = c("vmt", "vehicles"), road = TRUE) {
  target = match.arg(target)
  ck = paste(target, road, repo_root())
  if (!is.null(.nei_cache[[ck]])) return(.nei_cache[[ck]])
  d = ref_dir()
  w = as.data.table(readRDS(file.path(d, if (target == "vmt") "VMT_wide.rds" else "VPOP_wide.rds")))
  keys = c("geoid", "sourcetype", "fueltype", if (target == "vmt" && road) "roadtype")
  qty = if (target == "vmt") "vmt_mean" else "vehicles_mean"
  w[, geoid := as.character(geoid)]
  for (k in setdiff(keys, "geoid")) set(w, j = k, value = as.integer(w[[k]]))
  out = w[, .(nei_total = sum(get(qty), na.rm = TRUE)), by = keys]
  p = as.data.table(read_refs()$pop)[as.integer(year) == 2020L, .(geoid = as.character(geoid), pop2020 = as.double(pop))]
  out = merge(out, p, by = "geoid", all.x = TRUE, sort = FALSE)
  out[, nei_status := fifelse(is.na(pop2020) | pop2020 <= 0, "no_pop2020", fifelse(nei_total > 0, "ok", "nei_zero"))]
  out[, nei_rate := fifelse(nei_status == "ok", nei_total / pop2020 * 1000, NA_real_)]
  setkeyv(out, keys)
  attr(out, "counties") = unique(out$geoid)
  .nei_cache[[ck]] = out
  out
}

#' Add nei_rate, log_nei_rate and nei_status to grid rows (row count and order unchanged). key names the column
#' holding the COUNTY code (parent_geoid for tracts). Cells the table does not list get NA and no_cell (county in
#' the table) or no_county. Absolute NEI totals are never added.
add_nei = function(d, target, key = "geoid", by_ref = FALSE, road = TRUE) {
  road = road && "roadtype" %in% names(d)   # class-grain rows have no road type: match by source type x fuel
  nr = nei_rate(target, road); n0 = nrow(d)
  keys = c("geoid", "sourcetype", "fueltype", if (target == "vmt" && road) "roadtype")
  q = data.table(geoid = as.character(d[[key]]))
  for (k in keys[-1]) set(q, j = k, value = as.integer(d[[k]]))
  i = nr[q, on = keys, which = TRUE, mult = "first"]
  nst = nr$nei_status[i]
  nst[is.na(i)] = ifelse(q$geoid[is.na(i)] %in% attr(nr, "counties"), "no_cell", "no_county")
  nrt = nr$nei_rate[i]   # (names differ from the grid's own columns, e.g. rate: data.table would read the column)
  if (!by_ref) d = copy(d)   # callers keep their table; by_ref = TRUE saves a copy of the 20 M row grid
  set(d, j = "nei_rate", value = nrt); set(d, j = "log_nei_rate", value = log(nrt)); set(d, j = "nei_status", value = nst)
  if (nrow(d) != n0) stop("add_nei changed the row count")
  d[]
}

# ---- Corpus, exclusions, splits (S3: 03_splits.R) ------------------------------
# Corpus rows: geoid, year, sourcetype, fueltype, regclass, roadtype, vehicles, vmt
# (road type 1 carries its class's vehicles, vmt 0). Built by 01_corpus.R.

#' Corpus files to read: the finalized data/activity_corpus.parquet, or (for testing)
#' every <geoid>.parquet in corpus_dir. Returns a character vector of paths.
corpus_files = function(cfg, corpus_dir = NULL) {
  if (!is.null(corpus_dir)) {
    f = Sys.glob(file.path(corpus_dir, "*.parquet"))
    f = f[grepl("^[0-9]{5}\\.parquet$", basename(f))]
    if (!length(f)) stop("No <geoid>.parquet files in ", corpus_dir)
    return(sort(f))
  }
  f = act_path(cfg$paths$data_dir, "activity_corpus.parquet")
  if (!file.exists(f)) stop("No finalized corpus (", f, "); run 01_corpus.R --finalize or pass --corpus-dir")
  f
}

#' Corpus fingerprint: data/CORPUS_SHA256.txt for the finalized file; for per-county files,
#' sha256 over the sorted "name:sha256" list of the files read.
corpus_sha_of = function(files, cfg) {
  pin = act_path(cfg$paths$data_dir, "CORPUS_SHA256.txt")
  if (length(files) == 1 && basename(files) == "activity_corpus.parquet" && file.exists(pin))
    return(strsplit(readLines(pin, n = 1), " ")[[1]][1])
  each = vapply(files, function(f) paste0(basename(f), ":", digest::digest(f, algo = "sha256", file = TRUE)), "")
  digest::digest(paste(sort(each), collapse = "\n"), algo = "sha256", serialize = FALSE)
}

#' Read corpus rows through DuckDB (threads and memory from base.yml). geoids = NULL reads all.
read_corpus = function(files, cfg, geoids = NULL, cols = "*") {
  con = DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, sprintf("SET threads = %d", as.integer(cfg$machine$threads)))
  DBI::dbExecute(con, sprintf("SET memory_limit = '%dGB'", as.integer(cfg$machine$duckdb_memory_gb)))
  src = sprintf("read_parquet([%s])", paste0("'", gsub("\\\\", "/", files), "'", collapse = ","))
  where = ""
  if (!is.null(geoids)) {
    DBI::dbExecute(con, "CREATE TEMP TABLE pick (geoid VARCHAR)")
    DBI::dbAppendTable(con, "pick", data.frame(geoid = as.character(geoids)))
    where = " WHERE geoid IN (SELECT geoid FROM pick)"
  }
  d = as.data.table(DBI::dbGetQuery(con, paste0("SELECT ", cols, " FROM ", src, where)))
  for (k in intersect(c("year", "sourcetype", "fueltype", "regclass", "roadtype"), names(d))) set(d, j = k, value = as.integer(d[[k]]))
  d
}

#' Size group of a county population, from size_groups$breaks (1 = smallest).
size_group_of = function(pop, cfg) {
  b = as.numeric(cfg$size_groups$breaks)
  cut(pop, b, right = FALSE, labels = FALSE)
}

#' Exclusion list (R9) at county-year level. cy: geoid, year (county-years in the corpus);
#' manifest: data/MANIFEST.csv or NULL; cf: county_features() for those years.
#' Reasons: flagged_v3, partial_run_in_objects (v3 source_policy replaced_partial: the objects hold the partial MOVES run), status_<x>, no_population, no_area, no_density (density_pw missing).
exclusion_table = function(cy, manifest, cf) {
  e = merge(unique(as.data.table(cy)[, .(geoid, year)]), cf[, .(geoid, year, pop, area_land, density_pw)],
            by = c("geoid", "year"), all.x = TRUE)
  e[, reason := ""]
  if (!is.null(manifest)) {
    m = as.data.table(manifest)[, .(geoid = sprintf("%05s", geoid), year = as.integer(year),
                                    flag = as.character(exclude_from_training), status = as.character(status),
                                    policy = if ("source_policy" %in% names(manifest)) as.character(source_policy) else NA_character_)]
    m[, geoid := gsub(" ", "0", geoid)]
    e = merge(e, m, by = c("geoid", "year"), all.x = TRUE)
    e[flag %in% c("1", "TRUE"), reason := paste0(reason, "flagged_v3;")]
    e[!is.na(status) & status != "ok", reason := paste0(reason, "status_", status, ";")]
    e[!is.na(policy) & policy == "replaced_partial", reason := paste0(reason, "partial_run_in_objects;")]
    e[, c("flag", "status", "policy") := NULL]
  }
  e[is.na(pop) | pop <= 0, reason := paste0(reason, "no_population;")]
  e[is.na(area_land) | area_land <= 0, reason := paste0(reason, "no_area;")]
  e[is.na(density_pw), reason := paste0(reason, "no_density_pw;")]
  e[, excluded := reason != ""]
  e[]
}

#' Stratified, seeded assignment: within each stratum, shuffle counties (seeded runif), then
#' assign positions 1..k round-robin from a random start. Every stratum spreads over the folds.
assign_folds = function(units, strata, k, seed) {
  d = data.table(unit = units, s = strata); setorder(d, unit)   # input order never matters
  set.seed(seed); d[, u := runif(.N)]
  setorder(d, s, u)
  starts = d[, .(start = sample.int(k, 1)), by = s]
  d = merge(d, starts, by = "s")
  d[, fold := ((seq_len(.N) - 1L + start - 1L) %% k) + 1L, by = s]
  d[match(units, unit), fold]
}

#' Stratified seeded sample of a fraction of units (R13), same rule as pilot_density.R:
#' per stratum take round(frac * n + U - 0.5) units after a seeded shuffle.
stratified_sample = function(units, strata, frac, seed) {
  d = data.table(unit = units, s = strata); setorder(d, unit)   # input order never matters
  set.seed(seed); d[, u := runif(.N)]
  setorder(d, s, u)
  d[, take := seq_len(.N) <= round(frac * .N + runif(1) - 0.5), by = s]
  d[match(units, unit), take]
}

#' County split table (R8, R13). counties: geoid, state, pop_median (over kept years).
#' Returns one row per county: size_group, in_selection (25%), fold (1..k), inner_f<k> for each
#' county fold (TRUE = in the inner holdout drawn from that fold's TRAINING counties), and
#' inner_yearout / inner_row (inner holdouts for the other two splits). tract_test counties are
#' never trained on: fold 0 and never in an inner holdout.
make_county_splits = function(counties, cfg, tract_test = character()) {
  sp = cfg$splits; sd = cfg$seeds
  d = as.data.table(counties); setorder(d, geoid)
  d[, size_group := size_group_of(pop_median, cfg)]
  d[, stratum := paste(state, size_group)]
  d[, tract_test := geoid %in% tract_test]
  d[, in_selection := FALSE]; d[, fold := 0L]
  tr = !d$tract_test
  d[tr, in_selection := stratified_sample(geoid, stratum, sp$selection_sample$frac, sd$sample_25pct)]
  k = as.integer(sp$county_5fold$k)
  d[tr, fold := assign_folds(geoid, stratum, k, sd$folds)]
  fi = sp$county_5fold$inner_holdout_frac
  for (f in seq_len(k)) {
    col = paste0("inner_f", f); d[, (col) := FALSE]
    pool = tr & d$fold != f
    d[pool, (col) := stratified_sample(geoid, stratum, fi, sd$folds + f)]
  }
  d[, inner_yearout := FALSE][tr, inner_yearout := stratified_sample(geoid, stratum, fi, sd$folds + 100)]
  d[, inner_row := FALSE][tr, inner_row := stratified_sample(geoid, stratum, fi, sd$folds + 200)]
  d[, stratum := NULL]
  setorder(d, geoid)
  d[]
}

#' Fingerprints of the split table: one per county fold (test geoids), plus the whole table.
splits_fingerprints = function(sp) {
  idx = function(x) which(x) - 1L
  fp = list(table = digest::digest(paste(do.call(paste, c(as.list(sp), sep = ",")), collapse = "\n"), algo = "sha256", serialize = FALSE),
            selection = split_fingerprint(idx(sp$in_selection)))
  for (f in sort(unique(sp$fold[sp$fold > 0]))) fp[[paste0("county5_f", f)]] = split_fingerprint(idx(sp$fold == f))
  fp
}

# ---- Design matrix (S5/S6: 05_train.R) ------------------------------------------

#' Feature names for a candidate: always + extra, minus never (log_density stands for the
#' candidate's density kind). Stops if a needed feature is not built here (nei_prior: B0/B2).
feature_names = function(cfg) {
  # features$only (optional) wins over always + extra; never still applies
  base = if (!is.null(cfg$features$only)) unlist(cfg$features$only) else c(unlist(cfg$features$always), unlist(cfg$features$extra))
  f = setdiff(unique(base), unlist(cfg$features$never))
  if (!identical(cfg$run$target, "vmt") || class_grain(cfg)) f = setdiff(f, "roadtype")   # vehicles and class grain have no road type
  bad = setdiff(f, c("year", "state", "urban_c", "urban_u", "urban", "sourcetype", "fueltype", "regclass",
                     "roadtype", "log_density", "log_pop", "log_area_land", "log_nei_rate", "z", BAND_SHARES))
  if (length(bad)) stop("Features not built by 05_train.R: ", paste(bad, collapse = ", "))
  f
}
CAT_FEATURES = c("state", "sourcetype", "fueltype", "regclass", "roadtype")

#' Training weight (R4, R5): pop, sqrt(pop) or log(pop), normalized to mean 1 over `rows`.
#' kind "exposure": the first argument is the row's exposure (P2, P3), weight proportional to it; NA rows are ignored.
make_weight = function(pop, kind) {
  w = switch(kind, pop = pop, sqrt_pop = sqrt(pop), log_pop = log(pmax(pop, 1)), exposure = pop, stop("unknown weight ", kind))
  w / mean(w, na.rm = TRUE)
}

#' Target kind of a config: per_capita (default, also for old runs), ratio_to_nei, nei_correction, aggregate_bands (S1: a
#' per-person rate model trained on density-band rows against county totals; see the "Density bands" section).
target_kind = function(cfg) if (is.null(cfg$target_kind)) "per_capita" else cfg$target_kind

#' Grid for one target with features joined: build_grid() inside year support, plus pop,
#' features, target per 1,000 people and log features. feats: county_features() rows.
design_grid = function(corpus, support, feats, target, cfg) {
  g = build_grid(corpus, support, target, road = !class_grain(cfg))
  g = merge(g, feats[, .(geoid, year, pop, area_land, state, urban_c, urban_u, urban, density_la, density_pw)],
            by = c("geoid", "year"))
  v = if (target == "vmt") "vmt" else "vehicles"
  g[, value := get(v)]
  g[, rate := value / pop * cfg$targets$per_people]
  dens = if (identical(cfg$features$density, "land_area")) "density_la" else "density_pw"
  g[, log_density := log(get(dens))]
  g[, log_pop := log(pop)][, log_area_land := log(area_land)]
  setorderv(g, intersect(c("geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"), names(g)))
  if (any(BAND_SHARES %in% feature_names(cfg))) add_band_shares(g)   # S3
  add_nei(g, target, by_ref = TRUE, road = !identical(cfg$nei_match, "no_road"))   # for reporting; whether a candidate uses it is feature_names()'s business
}

#' Numeric matrix of features, categoricals as integer codes (R10). state "01" -> 1.
feature_matrix = function(d, feats) {
  m = sapply(feats, function(f) if (f == "state") as.integer(d$state) else as.double(d[[f]]))
  if (is.null(dim(m))) m = matrix(m, nrow = 1, dimnames = list(NULL, feats))
  storage.mode(m) = "double"; m
}

#' Row split (reported): grid rows sorted by key, seeded 80/20; returns logical "is test".
row_split_test = function(n, cfg) {
  set.seed(cfg$splits$row_80_20$seed)
  seq_len(n) %in% sample.int(n, round(cfg$splits$row_80_20$test_frac * n))
}

#' Test / train / inner masks for a split. g: design grid; sp: county split table.
split_masks = function(g, sp, split, fold, cfg) {
  if (split == "county5") {
    fk = as.integer(fold); test = g$geoid %in% sp[sp$fold == fk, geoid]
    inner = g$geoid %in% sp$geoid[sp[[paste0("inner_f", fk)]] %in% TRUE]
  } else if (split == "yearout") {
    test = g$year %in% as.integer(unlist(cfg$splits$year_out$test_years))
    inner = g$geoid %in% sp[inner_yearout == TRUE, geoid]
  } else if (split == "row") {
    test = row_split_test(nrow(g), cfg)
    inner = g$geoid %in% sp[inner_row == TRUE, geoid]
  } else stop("unknown split ", split)
  never = g$geoid %in% sp[tract_test == TRUE, geoid]
  list(test = test & !never, train = !test & !inner & !never, inner = !test & inner & !never)
}

# ---- Training ------------------------------------------------------------------

#' LightGBM callback that stops training once the wall-clock limit passes (R13 25-minute guard).
cb_wall_guard = function(limit_s) {
  t0 = Sys.time()
  cb = function(env) {
    if (as.numeric(difftime(Sys.time(), t0, units = "secs")) > limit_s) {
      env$met_early_stop = TRUE; .wall_hit$hit = TRUE
    }
  }
  attr(cb, "call_order") = 40L; attr(cb, "name") = "cb_wall_guard"; attr(cb, "is_pre_iteration") = FALSE
  cb
}
.wall_hit = new.env()

#' LightGBM parameters. deterministic + force_col_wise make a fit repeatable for a given
#' thread count (threads are in the run config hash).
lgb_params = function(cfg, threads = cfg$machine$threads) {
  mp = cfg$model
  list(objective = mp$objective, tweedie_variance_power = mp$tweedie_variance_power,
       learning_rate = mp$learning_rate, num_leaves = as.integer(mp$num_leaves),
       min_data_in_leaf = as.integer(mp$min_data_in_leaf), num_threads = as.integer(threads),
       seed = as.integer(cfg$seeds$lightgbm), deterministic = TRUE, force_col_wise = TRUE,
       verbosity = -1L, metric = "tweedie")
}

#' B1 lookup (R7): median rate per cell of `by` over TRAINING rows only; unseen cells -> 0.
b1_predict = function(g, m, by) {
  med = g[m$train, .(med = median(rate)), by = by]
  pr = merge(g[m$test, c(by, "geoid", "year"), with = FALSE][, i := .I], med, by = by, all.x = TRUE)[order(i)]
  fifelse(is.na(pr$med), 0, pr$med)
}

#' Exclusion counts per single reason (a county-year can carry several), from exclusion_table().
exclusion_counts = function(ex) {
  r = unlist(strsplit(ex[excluded == TRUE, reason], ";", fixed = TRUE))
  r = r[nzchar(r)]
  if (!length(r)) return(data.table(reason = character(), county_years = integer(), counties = integer()))
  d = rbindlist(lapply(which(ex$excluded), function(i) {
    rr = strsplit(ex$reason[i], ";", fixed = TRUE)[[1]]; data.table(geoid = ex$geoid[i], reason = rr[nzchar(rr)]) }))
  d[, .(county_years = .N, counties = uniqueN(geoid)), by = reason][order(-county_years)]
}

#' Fit one Tweedie rate model with early stopping on the inner county holdout.
#' Returns model, trees_used (best iteration), leaves_mean, wall_s, wall_guard_hit, r_heap_peak_gb.
fit_rate_model = function(g, masks, feats, cfg, threads = cfg$machine$threads, y = g$rate, expo = NULL, fixed_trees = NULL) {
  # fixed_trees (05_final.R): train exactly that many trees with no validation set and no early stopping; NULL = early stopping on masks$inner.
  # y: the response (default: rate per 1,000 people); expo: exposure per row, weight proportional to it (P2, P3).
  # Without expo the weight is cfg$weight$kind on pop, exactly as for C1.
  mp = cfg$model; t1 = Sys.time(); .wall_hit$hit = FALSE
  invisible(gc(reset = TRUE))
  w = if (is.null(expo)) make_weight(g$pop, cfg$weight$kind) else make_weight(expo, "exposure")
  sp = cfg$weight$sourcetype_power   # T (trucks): w = exposure x (source type's total exposure)^-power, so light vehicles do not dominate
  if (!is.null(expo) && !is.null(sp)) { e = expo; e[!is.finite(e)] = NA; tot = ave(ifelse(is.na(e), 0, e), g$sourcetype, FUN = sum); w = make_weight(e * tot^(-as.numeric(sp)), "exposure") }
  w_tr = w[masks$train] / mean(w[masks$train]); w_in = if (is.null(fixed_trees)) w[masks$inner] / mean(w[masks$inner])
  cats = intersect(CAT_FEATURES, feats)
  dtr = lightgbm::lgb.Dataset(feature_matrix(g[masks$train], feats), label = y[masks$train], weight = w_tr,
                              categorical_feature = cats, free_raw_data = TRUE)
  dva = if (is.null(fixed_trees)) lightgbm::lgb.Dataset.create.valid(dtr, feature_matrix(g[masks$inner], feats), label = y[masks$inner], weight = w_in)
  prm = lgb_params(cfg, threads)
  if (!is.null(cfg$model$monotone)) prm$monotone_constraints = vapply(feats, function(f) if (is.null(cfg$model$monotone[[f]])) 0L else as.integer(cfg$model$monotone[[f]]), 1L)
  m = if (is.null(fixed_trees)) lightgbm::lgb.train(
    params = prm,
    data = dtr, nrounds = as.integer(mp$max_trees), valids = list(inner = dva),
    early_stopping_rounds = as.integer(mp$early_stopping_rounds), verbose = -1L,
    callbacks = list(cb_wall_guard(60 * cfg$machine$fit_time_limit_min)))
  else lightgbm::lgb.train(params = prm, data = dtr, nrounds = as.integer(fixed_trees), verbose = -1L,
    callbacks = list(cb_wall_guard(60 * cfg$machine$fit_time_limit_min)))
  best = if (!is.null(fixed_trees)) as.integer(fixed_trees) else if (length(m$best_iter) && m$best_iter > 0) m$best_iter else m$current_iter()
  tr = lightgbm::lgb.model.dt.tree(m, num_iteration = best)
  leaves = tr[!is.na(leaf_index), .N, by = tree_index]$N
  mem = gc(); peak = sum(mem[, ncol(mem)]) / 1024
  list(model = m, trees_used = best, leaves_mean = mean(leaves), wall_s = as.numeric(difftime(Sys.time(), t1, units = "secs")),
       wall_guard_hit = isTRUE(.wall_hit$hit), r_heap_peak_gb = peak, n_train = sum(masks$train), n_inner = sum(masks$inner))
}

#' Predicted rate on the RESPONSE scale (R10), at the chosen tree count.
#' Thread count: option activity.predict_threads when set (timings compare models at one count), else LightGBM's default.
predict_rate = function(fit, d, feats) {
  th = getOption("activity.predict_threads")
  if (is.null(th)) return(predict(fit$model, feature_matrix(d, feats), num_iteration = fit$trees_used, type = "response"))
  predict(fit$model, feature_matrix(d, feats), num_iteration = fit$trees_used, type = "response", params = list(num_threads = as.integer(th)))
}

#' predict_rate() on the distinct feature rows of d only, mapped back to every row (speed lever L5: the NEI correction's inputs z, year,
#' source type, fuel, class, road type repeat across rows). Identical inputs give identical outputs, so the result equals
#' predict_rate() exactly. Off unless option activity.predict_distinct = TRUE: measured 2026-12-14 (runs/tract_addup/check_l5_l2.csv), the
#' grouping costs about what it saves on a whole-country county request.
predict_rate_distinct = function(fit, d, feats) {
  if (!isTRUE(getOption("activity.predict_distinct", FALSE)) || nrow(d) < 2L) return(predict_rate(fit, d, feats))
  k = as.data.table(lapply(setNames(feats, feats), function(f) d[[f]]))
  k[, .g := .GRP, by = feats]; first = k[, .(i = .I[1L]), by = .g]   # groups numbered by first appearance, listed in that order
  if (nrow(first) > 0.9 * nrow(d)) return(predict_rate(fit, d, feats))
  predict_rate(fit, as.data.table(d)[first$i], feats)[k$.g]
}

#' R10 check: exp(raw score) equals the response prediction on up to 100 rows (Tweedie log link).
check_response_scale = function(fit, d, feats, n = 100) {
  d = d[seq_len(min(n, nrow(d)))]
  X = feature_matrix(d, feats)
  raw = predict(fit$model, X, num_iteration = fit$trees_used, type = "raw")
  resp = predict(fit$model, X, num_iteration = fit$trees_used, type = "response")
  isTRUE(all.equal(exp(raw), resp, tolerance = 1e-8))
}

# ---- Shared predictor (T3: 06_evaluate.R and 03_emissions.R use these, no copies of the logic) -------
# Every candidate predicts total = exposure * max(0, model output). The exposure is pop / 1000 (per_capita,
# C1 and P1), pop / 1000 * nei_rate (ratio_to_nei, P2), or pop / 1000 * f(own features) with f the stage 1
# rate model (nei_correction, P3, whose model output is a county-constant NEI correction).

#' Newest board row of `cand` with the same sample, split, fold and target as cfg$run whose model.txt is on disk.
#' Returns the run id; stops when there is none (train and save that candidate first).
find_dependency_run = function(cfg, cand) {
  b = board_read()
  b = b[b$candidate == cand & b$split == cfg$run$split & b$target == cfg$run$target &
        as.character(suppressWarnings(as.integer(b$fold))) == as.character(as.integer(cfg$run$fold))]
  for (i in rev(order(b$timestamp_utc, seq_len(nrow(b))))) {
    id = b$run_id[i]; rd = act_path("runs", id)
    if (!file.exists(file.path(rd, "model.txt")) || !file.exists(file.path(rd, "config.json"))) next
    rc = jsonlite::read_json(file.path(rd, "config.json"))
    if (identical(rc$run$sample, cfg$run$sample)) return(id)
  }
  stop("No saved model for ", cand, " (", cfg$run$sample, ", ", cfg$run$split, " fold ", cfg$run$fold, ", ", cfg$run$target,
       "); run it first with --save-model")
}

#' Stop unless every run a candidate depends on (P2's fallback, P3's stage 1) was fitted on the same corpus and the same
#' held-out and inner counties. Without this a stale model could have trained on this fold's test counties.
check_dependency = function(run_ids, corpus_sha, split_fp, b = board_read()) {
  for (id in run_ids) {
    r = b[b$run_id == id]
    if (!nrow(r) || any(r$corpus_sha != corpus_sha) || any(r$split_fp != split_fp))
      stop("Dependency run ", id, " was fitted on another corpus or split; rerun it first")
  }
  invisible(TRUE)
}

#' N0, a yardstick with NO model: the county's NEI total per person (2020 population) x this year's population.
#' ct: a county_totals.csv table. Returns ct with pred replaced (NA where the county has no NEI total).
nei_yardstick = function(ct, target) {
  n = nei_rate(target)[, .(per_person = sum(nei_total) / pop2020[1]), by = geoid]
  out = copy(as.data.table(ct)); out[, pred := n$per_person[match(geoid, n$geoid)] * pop]
  out[]
}

model_sha = function(run_id) digest::digest(act_path("runs", run_id, "model.txt"), algo = "sha256", file = TRUE)

#' A run object from an in-memory config and fit (run_candidate) -- load_run() builds the same from disk.
make_run = function(rc, fit, feats, fallback = NULL, stage1 = NULL, run_id = NA_character_) {
  if (is.null(rc$features$density)) rc$features$density = "pop_weighted"
  list(run_id = run_id, rc = rc, fit = fit, feats = feats, target = rc$run$target, kind = target_kind(rc),
       fallback = fallback, stage1 = stage1)
}

#' Load a saved run (needs model.txt): list(run_id, rc, fit, feats, target, kind, fallback, stage1). rc is
#' config.json read back with simplifyVector = TRUE. Old runs without target_kind are per_capita. Fallback and
#' stage 1 runs are loaded too, and their model files are checked against the sha256 recorded in rc$run.
load_run = function(run_id) {
  rd = act_path("runs", run_id)
  rc = jsonlite::read_json(file.path(rd, "config.json"), simplifyVector = TRUE)
  mf = file.path(rd, "model.txt")
  if (!file.exists(mf)) stop("No saved model in ", rd, "; rerun 05_train.R with --save-model")
  model = lightgbm::lgb.load(mf)
  dep = function(id, sha) {
    if (is.null(id)) return(NULL)
    if (!is.null(sha) && !identical(model_sha(id), sha)) stop("model.txt of run ", id, " differs from the sha256 recorded in run ", run_id)
    load_run(id)
  }
  # lightgbm 4.6.0 (R): Booster$current_iter() can return another loaded model's count (seen 2026-12-15: a 175-tree model
  # reported 158 after a 158-tree model was loaded). The count is read from metrics.json, else from the model file's text.
  mj = file.path(rd, "metrics.json"); tu = if (file.exists(mj)) jsonlite::read_json(mj)$trees_used else NULL
  if (is.null(tu)) tu = sum(startsWith(readLines(mf), "Tree="))
  make_run(rc, list(model = model, trees_used = as.integer(tu), init = rc$run$init_score), as.character(rc$features_used),
           fallback = dep(rc$run$fallback_run_id, rc$run$fallback_model_sha256),
           stage1 = dep(rc$run$stage1_run_id, rc$run$stage1_model_sha256), run_id = run_id)
}

#' z = log(nei_rate) - log(county_expected) per row of d, in the row order of d. county_expected(cell) = sum over
#' regulatory class of stage 1's rate for the county's OWN rows (county_rows: class-level rows keyed by `geoid`
#' = the county, with features; NULL means d itself holds the county rows). NA where nei_rate is NA or the expected
#' rate is 0. For a tract, the key is its parent county, so z is constant within a county-year cell.
nei_z = function(run, d, f_own, county_rows = NULL) {
  s1 = run$stage1; key = if ("parent_geoid" %in% names(d)) "parent_geoid" else "geoid"
  road = !identical(run$rc$nei_match, "no_road") && "roadtype" %in% names(d)   # P4 / class grain: source type x fuel only
  cell = c("sourcetype", "fueltype", if (run$target == "vmt" && road) "roadtype")
  if (is.null(county_rows)) {
    if (key == "parent_geoid") stop("z for areas needs county_rows (the parent counties' class-level rows)")
    cr = d[, c("geoid", "year", cell), with = FALSE]; cr[, f := f_own]
  } else {
    cr = as.data.table(county_rows)[, c("geoid", "year", cell), with = FALSE]; cr[, f := stage1_rate(s1, county_rows)]
  }
  ce = cr[, .(ce = sum(f)), by = c("geoid", "year", cell)]
  ce = add_nei(ce, run$target, "geoid", road = road)
  ce[, z := fifelse(is.na(nei_rate) | ce <= 0, NA_real_, log(nei_rate) - log(ce))]
  q = data.table(geoid = d[[key]], year = d$year)
  for (k in cell) set(q, j = k, value = d[[k]])
  setkeyv(ce, c("geoid", "year", cell))
  ce$z[ce[q, on = c("geoid", "year", cell), which = TRUE, mult = "first"]]
}

#' Add `exposure` (and `z` for P3) to d, BY REFERENCE (d is returned; it is a new table when the NEI columns had to
#' be joined). d: rows of design_grid() or predict_areas(). county_rows: only for P3 on areas (see nei_z()).
prepare_rows = function(d, run, county_rows = NULL) {
  d = as.data.table(d)
  key = if ("parent_geoid" %in% names(d)) "parent_geoid" else "geoid"
  if (!"nei_status" %in% names(d) && (run$kind != "per_capita" || "log_nei_rate" %in% run$feats)) d = add_nei(d, run$target, key, road = !identical(run$rc$nei_match, "no_road"))
  if (run$kind %in% c("per_capita", "aggregate_bands")) d[, exposure := pop / 1000]
  else if (run$kind == "ratio_to_nei") d[, exposure := pop / 1000 * nei_rate]
  else if (run$kind == "nei_correction") {
    s1 = run$stage1
    if (!s1$kind %in% c("per_capita", "aggregate_bands")) stop("stage 1 must be a per_capita or aggregate_bands run")
    f_own = stage1_rate(s1, d)
    d[, exposure := pop / 1000 * f_own]
    d[, z := nei_z(run, d, f_own, county_rows)]
  } else stop("unknown target_kind ", run$kind)
  d
}

# Totals for rows that went through prepare_rows(). ratio_to_nei: rows without an NEI figure are scored by the
# fallback run (attribute "fallback_rows" counts them).
.predict_prepared = function(run, d) {
  if (run$kind == "per_capita") return(reconstruct_total(stage1_rate(run, d), d$pop))   # stage1_rate() = predict_rate(), adding S3 band shares when missing
  if (run$kind == "aggregate_bands") return(reconstruct_total(stage1_rate(run, d), d$pop))
  ex = d$exposure; ok = !is.na(ex); out = rep(NA_real_, nrow(d)); nfb = 0L
  sc = function(x) { r = x$exposure * pmax(0, if (run$kind == "nei_correction") predict_rate_distinct(run$fit, x, run$feats) else predict_rate(run$fit, x, run$feats)); r[x$exposure == 0] = 0; r }
  if (all(ok)) out = sc(d) else if (run$kind == "ratio_to_nei") {
    if (any(ok)) out[ok] = sc(d[ok])
    if (is.null(run$fallback)) stop("rows without an NEI figure need a fallback run")
    out[!ok] = predict_total(run$fallback, d[!ok]); nfb = sum(!ok)
  } else out[ok] = sc(d[ok])
  attr(out, "fallback_rows") = nfb
  out
}

#' Predicted totals (activity units) for rows of design_grid() (run_grid()$g) or predict_areas(). All kinds, fallback
#' included. For P3 on design_grid rows the county rows are d itself (a full county-year-cell set is present).
predict_total = function(run, d, county_rows = NULL) {
  d = prepare_rows(d, run, county_rows)
  .predict_prepared(run, d)
}

#' Class-level predictions for areas in one year. areas: rows of area_features() (has parent_geoid) or
#' county_features() (no parent_geoid: geoid is the county). sup: the year-support table (data/year_support.csv; NULL
#' reads it); the year's nearest supported year is used. county_feats: county_features(year) rows (default) -- the
#' parent counties' own features, which P3 needs for z. Adds log_density (the run's density kind), log_pop,
#' log_area_land, nei_rate / log_nei_rate / nei_status (from the PARENT county), z (P3), exposure and pred.
predict_areas = function(run, areas, year, sup = NULL, county_feats = NULL) {
  yr = as.integer(year); target = run$target
  if (is.null(county_feats)) county_feats = county_features(yr)
  if (is.null(sup)) {
    sf = act_path(read_config()$paths$year_support)
    if (!file.exists(sf)) stop("Needs ", sf, " (02_features.R)")
    sup = fread(sf)
  }
  yy = unique(sup$year); sup = sup[year == yy[which.min(abs(yy - yr))]][, year := yr]
  dens = if (identical(run$rc$features$density, "land_area")) "density_la" else "density_pw"
  expand = function(a) {
    s = if (target == "vmt" && !class_grain(run$rc)) unique(sup[roadtype %in% 2:5]) else unique(sup[roadtype %in% 2:5 | target != "vmt", .(year, sourcetype, fueltype, regclass)])
    keep = intersect(c("geoid", "parent_geoid", "year", "pop", "area_land", "state", "urban_c", "urban_u", "urban", "density_la", "density_pw"), names(a))
    d = merge(as.data.table(a)[year == yr, ..keep], s, by = "year", allow.cartesian = TRUE)
    d[, log_density := log(get(dens))]
    d[, log_pop := log(pop)][, log_area_land := log(area_land)]
    if (any(BAND_SHARES %in% run$feats)) add_band_shares(d)   # S3: a tract has share 1 in its own band
    d
  }
  d = expand(areas)
  key = if ("parent_geoid" %in% names(d)) "parent_geoid" else "geoid"
  d = add_nei(d, target, key, road = !identical(run$rc$nei_match, "no_road"))   # P7: source type x fuel on road rows
  cr = if (run$kind == "nei_correction" && key == "parent_geoid") expand(county_feats[geoid %in% unique(d$parent_geoid)]) else NULL
  d = prepare_rows(d, run, cr)
  d[, pred := as.numeric(.predict_prepared(run, d))]
  d[]
}

# ---- Density bands: S3 (band shares as inputs) and S1 (learning from aggregate outputs) -----------------------------
# Plan: docs/PLAN_TRACT_ADD_UP_STRATEGIES_2026-12-14.md, tasks 1, 2, 4. Band table: data/county_density_bands.csv (02b_density_bands.R).
# S1 (target_kind aggregate_bands): each county row (county-year x category) is fed to training as its density-band rows. Band k
# carries the band's people (share_k x county pop) and the band's density (people-weighted mean tract density in the band, scaled
# with the row's density as density_pw is). The model predicts a rate per 1,000 people per band row; the county estimate is the
# sum over its band rows, E_G = sum_k P_k exp(s_k) with P_k = pop_k / 1000 and s_k the raw score (initial score included).
# Loss: today's (Tweedie, variance power p, weight = people) applied to the GROUP rate mu_G = E_G / P_G against y_G = T_G / P_G:
#   gradient_k = mu_G^(1-p) e_k (1 - T_G / E_G)         e_k = P_k exp(s_k)
#   hessian_k  = mu_G^(-p)  e_k ((2-p) mu_G + (p-1) y_G)  (the single-row Tweedie hessian; positive; bounds the Newton step at 1/(p-1))
# With p = 1 these are exactly gradient_k = e_k (1 - T_G / E_G), hessian_k = e_k (the plan's form). Both are divided by one constant
# (mean e_k at the start) so a typical hessian is about 1, as the people weight is normalised to mean 1 today. Initial score: one
# constant, log(sum T / sum P) over training rows (LightGBM's boost-from-average for a people-weighted rate). Prediction: exp(raw +
# initial score); a tract is one row at its own density; a county is the people-weighted mean over its band rows.

BAND_SHARES = paste0("share_b", 1:4)
.band_cache = new.env()

#' data/county_density_bands.csv: geoid, band, share, dens_ref, ... plus dpw_ref (= sum share x dens_ref = the county's 2023
#' density_pw). Attribute "cuts": the three national cut points (people per km2) from the file header.
read_density_bands = function() {
  if (!is.null(.band_cache$b)) return(.band_cache$b)
  f = act_path("data", "county_density_bands.csv")
  if (!file.exists(f)) stop("Needs ", f, " (Rscript 02_activity/runme.R 02b)")
  cl = grep("^# cut points", readLines(f, n = 10), value = TRUE)
  cuts = as.numeric(regmatches(cl, gregexpr("[0-9]+\\.[0-9]+", cl))[[1]])
  if (length(cuts) != 3) stop("county_density_bands.csv: expected 3 cut points in the header")
  b = fread(f, skip = "geoid,band", colClasses = c(geoid = "character"))
  b[, dpw_ref := sum(share * fifelse(is.na(dens_ref), 0, dens_ref)), by = geoid]
  attr(b, "cuts") = cuts
  .band_cache$b = b; b
}

#' Band table with small bands merged (speed lever L2, plan docs/PLAN_STRATEGY1_SPEED_AND_FINALS_2026-12-14.md). In each county,
#' while a band holds less than min_share of the county's people and the county has more than one band, the smallest such band
#' joins the neighbouring band (next band number up or down among those left) nearer on the log-density scale; the merged band's
#' share is the sum, its dens_geo the people-weighted geometric mean, its dens_ref the people-weighted arithmetic mean (so
#' sum share x dens_ref, and with it dpw_ref, is unchanged). NULL or 0: the band table as built. Cached per threshold.
band_table = function(min_share = NULL) {
  if (is.null(min_share) || !is.finite(as.numeric(min_share)) || as.numeric(min_share) <= 0) return(read_density_bands()[share > 0])
  ms = as.numeric(min_share); key = paste0("merged_", ms); if (!is.null(.band_cache[[key]])) return(.band_cache[[key]])
  b = copy(read_density_bands()[share > 0]); setorder(b, geoid, band)
  out = b[, {
    s = share; dg = dens_geo; dr = dens_ref; bd = band
    repeat {
      if (length(s) < 2) break
      i = which(s < ms); if (!length(i)) break
      i = i[which.min(s[i])]; nb = c(i - 1L, i + 1L); nb = nb[nb >= 1L & nb <= length(s)]
      j = nb[which.min(abs(log(dg[nb]) - log(dg[i])))]; w = s[c(i, j)]
      dg[j] = exp(sum(w * log(dg[c(i, j)])) / sum(w)); dr[j] = sum(w * dr[c(i, j)]) / sum(w); s[j] = sum(w)
      s = s[-i]; dg = dg[-i]; dr = dr[-i]; bd = bd[-i]
    }
    .(band = bd, share = s, dens_geo = dg, dens_ref = dr, dpw_ref = dpw_ref[1L]) }, by = geoid]
  chk = out[, .(a = sum(share * dens_ref), b = dpw_ref[1L]), by = geoid]
  if (max(abs(chk$a / chk$b - 1)) > 1e-9) stop("band_table: merged bands change the county density")
  .band_cache[[key]] = out; out
}

#' Band (1-4) of a density (people per km2) from the national cut points.
band_of = function(density) findInterval(density, attr(read_density_bands(), "cuts"), left.open = TRUE) + 1L

#' S3 inputs share_b1..share_b4, BY REFERENCE. County rows: the county's band shares (fixed at 2023). Rows with parent_geoid
#' (tracts, sub-county areas): share 1 in the area's own band, from its density_pw.
add_band_shares = function(d) {
  if ("parent_geoid" %in% names(d)) {
    bd = band_of(d$density_pw)
    for (k in 1:4) set(d, j = BAND_SHARES[k], value = as.double(bd == k))
  } else {
    w = dcast(read_density_bands(), geoid ~ band, value.var = "share"); setnames(w, c("geoid", BAND_SHARES))
    i = match(d$geoid, w$geoid)
    if (anyNA(i)) stop("add_band_shares: ", sum(is.na(i)), " rows of counties without a band row")
    for (k in BAND_SHARES) set(d, j = k, value = w[[k]][i])
  }
  invisible(d)
}

#' County rows -> band rows (S1), bands with people only, sorted by .grp (row number in d) then band. pop = share x pop;
#' density_pw = band density x density_pw(row) / dpw_ref (so it scales with the row's density as density_pw does, and K4's
#' doubling at fixed density stays size-free); log_density from it. Adds .grp, .share, band.
expand_bands = function(d, band_density = NULL, merge_min_share = NULL) {
  # band_density "geometric": the band is represented by its people-weighted geometric mean tract density (dens_geo), closer to the
  # centre of the band on the model's log-density scale; default (NULL / "arithmetic"): the people-weighted mean (dens_ref)
  b = copy(band_table(merge_min_share))   # merge_min_share (L2): small bands merged into a neighbour; NULL = the built table
  if (identical(band_density, "geometric")) { if (!"dens_geo" %in% names(b)) stop("county_density_bands.csv has no dens_geo; rerun runme.R 02b"); b[, dens_ref := dens_geo] }
  b = b[, .(geoid, band, share, dens_ref, dpw_ref)]
  x = merge(data.table(.grp = seq_len(nrow(d)), geoid = as.character(d$geoid)), b, by = "geoid", allow.cartesian = TRUE, sort = FALSE)
  if (uniqueN(x$.grp) != nrow(d)) stop("expand_bands: ", nrow(d) - uniqueN(x$.grp), " rows of counties without a band row")
  setorder(x, .grp, band)
  out = as.data.table(d)[x$.grp]
  set(out, j = ".grp", value = x$.grp); set(out, j = ".share", value = x$share); set(out, j = "band", value = x$band)
  set(out, j = "pop", value = out$pop * x$share)
  set(out, j = "density_pw", value = x$dens_ref * out$density_pw / x$dpw_ref)
  set(out, j = "log_density", value = log(out$density_pw))
  out
}

#' Rate per 1,000 people of an aggregate_bands fit on rows of d at their own density: exp(raw score + initial score).
agg_rate = function(fit, d, feats) {
  th = getOption("activity.predict_threads"); X = feature_matrix(d, feats)
  raw = if (is.null(th)) predict(fit$model, X, num_iteration = fit$trees_used, type = "raw")
        else predict(fit$model, X, num_iteration = fit$trees_used, type = "raw", params = list(num_threads = as.integer(th)))
  exp(raw + fit$init)
}

#' Stage 1 rate per 1,000 people for the rows of d. per_capita run: predict_rate(). aggregate_bands run: rows with parent_geoid
#' (areas) at their own density; county rows expanded to their bands, rate = people-weighted mean of the band rates.
stage1_rate = function(run, d) {
  if (any(BAND_SHARES %in% run$feats) && !all(BAND_SHARES %in% names(d))) { d = copy(as.data.table(d)); add_band_shares(d) }   # S3 stage 1 under a stage 2 that does not use them
  if (!identical(run$kind, "aggregate_bands")) return(predict_rate(run$fit, d, run$feats))
  if (is.null(run$fit$init)) stop("aggregate_bands run without an initial score (config.json run$init_score)")
  if ("parent_geoid" %in% names(d)) return(agg_rate(run$fit, d, run$feats))
  x = expand_bands(d, run$rc$band_density, run$rc$band_merge_min_share)
  as.numeric(rowsum(agg_rate(run$fit, x, run$feats) * x$.share, x$.grp, reorder = FALSE))
}

#' Model rows per county row at prediction: the mean number of band rows (S1, or S1 as stage 1), else 1.
band_rows_per_row = function(run, d) {
  agg = identical(run$kind, "aggregate_bands") || (!is.null(run$stage1) && identical(run$stage1$kind, "aggregate_bands"))
  if (!agg || "parent_geoid" %in% names(d)) return(1)
  s1 = if (identical(run$kind, "aggregate_bands")) run else run$stage1
  b = band_table(s1$rc$band_merge_min_share)[, .N, by = geoid]
  mean(b$N[match(as.character(d$geoid), b$geoid)])
}

#' C++ kernels for the S1 objective (compiled once per process with Rcpp, about 20 s): rows sorted by group, group g owning rows
#' start[g] .. start[g+1]-1 (0-based). An R version took about 3 s per boosting round on 8 M rows; this takes well under 0.1 s.
.agg_cpp = new.env()
agg_kernels = function() {
  if (!is.null(.agg_cpp$obj)) return(.agg_cpp)
  Rcpp::cppFunction(env = .agg_cpp, code = '
    Rcpp::List agg_obj(Rcpp::NumericVector s, Rcpp::NumericVector P, Rcpp::IntegerVector start, Rcpp::NumericVector yG,
                       Rcpp::NumericVector PG, double p, double cc) {
      int G = yG.size(); int n = s.size(); Rcpp::NumericVector grad(n), hess(n), mu(G);
      for (int g = 0; g < G; g++) {
        double E = 0; for (int k = start[g]; k < start[g + 1]; k++) { double e = P[k] * std::exp(s[k]); grad[k] = e; E += e; }
        double m = E / PG[g]; if (m < 1e-300) m = 1e-300; mu[g] = m; double a = std::exp(-p * std::log(m)) / cc; double y = yG[g];
        for (int k = start[g]; k < start[g + 1]; k++) { double e = grad[k]; grad[k] = a * e * (m - y);
          double h = a * e * ((2 - p) * m + (p - 1) * y); hess[k] = h > 1e-16 ? h : 1e-16; }
      }
      return Rcpp::List::create(Rcpp::Named("grad") = grad, Rcpp::Named("hess") = hess, Rcpp::Named("mu") = mu);
    }')
  Rcpp::cppFunction(env = .agg_cpp, code = '
    Rcpp::NumericVector agg_mu(Rcpp::NumericVector s, Rcpp::NumericVector P, Rcpp::IntegerVector start, Rcpp::NumericVector PG) {
      int G = PG.size(); Rcpp::NumericVector mu(G);
      for (int g = 0; g < G; g++) { double E = 0; for (int k = start[g]; k < start[g + 1]; k++) E += P[k] * std::exp(s[k]); mu[g] = E / PG[g]; }
      return mu;
    }')
  .agg_cpp
}

#' The S1 objective and metric on band rows. P: people / 1000 per band row; grp: group index 1..G (rows sorted by it, every group
#' present); T: group truths (length G); p: Tweedie variance power; cc: scale constant. Returns list(obj, PG, yG, mu).
aggregate_objective = function(P, grp, T, p, cc) {
  G = length(T)
  if (is.unsorted(grp) || grp[1] != 1L || grp[length(grp)] != G || anyNA(match(seq_len(G), grp))) stop("aggregate_objective: groups must be 1..G, sorted")
  start = c(match(seq_len(G), grp) - 1L, length(grp))
  PG = as.numeric(rowsum(P, grp, reorder = FALSE)); yG = T / PG; K = agg_kernels()
  obj = function(preds, dtrain) { r = K$agg_obj(preds, P, as.integer(start), yG, PG, p, cc); list(grad = r$grad, hess = r$hess) }
  list(obj = obj, PG = PG, yG = yG, mu = function(preds) K$agg_mu(preds, P, as.integer(start), PG))
}

#' People-weighted Tweedie deviance of group rates (mean over people), y and mu per group, weights PG.
tweedie_group_dev = function(y, mu, w, p) {
  pw = function(x, k) exp(k * log(x)); mu = pmax(mu, 1e-300)
  d = 2 * (ifelse(y > 0, pw(pmax(y, 1e-300), 2 - p) / ((1 - p) * (2 - p)), 0) - y * pw(mu, 1 - p) / (1 - p) + pw(mu, 2 - p) / (2 - p))
  sum(w * d) / sum(w)
}

#' Fit S1 on county rows g (masks train / inner): each row expanded to its band rows, custom objective above, early stopping on
#' the inner counties' group deviance. Returns the fit_rate_model() fields plus init (initial score) and aggregate (row counts).
fit_aggregate_model = function(g, masks, feats, cfg, threads = cfg$machine$threads, fixed_trees = NULL) {
  # fixed_trees (05_final.R): exactly that many trees, no inner set, no early stopping; NULL = early stopping on masks$inner.
  mp = cfg$model; t1 = Sys.time(); .wall_hit$hit = FALSE; invisible(gc(reset = TRUE))
  p = if (is.null(mp$tweedie_variance_power)) 1 else as.numeric(mp$tweedie_variance_power)
  if (!(p > 1 && p < 2)) stop("aggregate_bands: tweedie_variance_power must be in (1, 2) (the group deviance used for early stopping)")
  if (!identical(cfg$features$density, "pop_weighted")) stop("aggregate_bands: band densities are population-weighted; features$density must be pop_weighted")
  mk = function(mask) { d = g[mask]; T = d$value; if (any(!is.finite(d$pop) | d$pop <= 0) || any(!is.finite(T))) stop("aggregate_bands: rows with no people or a missing truth")
    x = expand_bands(d, cfg$band_density, cfg$band_merge_min_share); rm(d)
    list(X = feature_matrix(x, feats), P = x$pop / 1000, grp = x$.grp, T = T) }
  tr = mk(masks$train); va = if (is.null(fixed_trees)) mk(masks$inner); invisible(gc())
  if (any(!is.finite(tr$X[, "log_density"]))) stop("non-finite band density in training rows")
  init = log(sum(tr$T) / sum(tr$P)); cc = mean(tr$P) * exp(init)
  ot = aggregate_objective(tr$P, tr$grp, tr$T, p, cc); ov = if (is.null(fixed_trees)) aggregate_objective(va$P, va$grp, va$T, p, cc)
  ev = if (is.null(fixed_trees)) function(preds, dtrain) list(name = "group_tweedie_dev", value = tweedie_group_dev(ov$yG, ov$mu(preds), ov$PG, p), higher_better = FALSE)
  cats = intersect(CAT_FEATURES, feats)
  dtr = lightgbm::lgb.Dataset(tr$X, label = rep(0, nrow(tr$X)), init_score = rep(init, nrow(tr$X)), categorical_feature = cats, free_raw_data = TRUE)
  dva = if (is.null(fixed_trees)) lightgbm::lgb.Dataset.create.valid(dtr, va$X, label = rep(0, nrow(va$X)), init_score = rep(init, nrow(va$X)))
  agg = list(n_train_rows = nrow(tr$X), n_train_groups = length(tr$T), n_inner_rows = if (is.null(va)) 0L else nrow(va$X), n_inner_groups = if (is.null(va)) 0L else length(va$T),
             rows_per_group_train = nrow(tr$X) / length(tr$T), init_score = init, scale = cc, variance_power = p)
  tr$X = NULL; if (!is.null(va)) va$X = NULL; invisible(gc())
  prm = lgb_params(cfg, threads); prm$objective = ot$obj; prm$metric = "None"; prm$tweedie_variance_power = NULL
  m = if (is.null(fixed_trees)) lightgbm::lgb.train(params = prm, data = dtr, nrounds = as.integer(mp$max_trees), valids = list(inner = dva), eval = ev,
    early_stopping_rounds = as.integer(mp$early_stopping_rounds), verbose = -1L, callbacks = list(cb_wall_guard(60 * cfg$machine$fit_time_limit_min)))
  else lightgbm::lgb.train(params = prm, data = dtr, nrounds = as.integer(fixed_trees), verbose = -1L, callbacks = list(cb_wall_guard(60 * cfg$machine$fit_time_limit_min)))
  best = if (!is.null(fixed_trees)) as.integer(fixed_trees) else if (length(m$best_iter) && m$best_iter > 0) m$best_iter else m$current_iter()
  trd = lightgbm::lgb.model.dt.tree(m, num_iteration = best); leaves = trd[!is.na(leaf_index), .N, by = tree_index]$N
  mem = gc(); peak = sum(mem[, ncol(mem)]) / 1024
  agg$inner_dev_best = if (is.null(fixed_trees) && length(m$best_score)) m$best_score else NA_real_
  list(model = m, trees_used = best, leaves_mean = mean(leaves), wall_s = as.numeric(difftime(Sys.time(), t1, units = "secs")),
       wall_guard_hit = isTRUE(.wall_hit$hit), r_heap_peak_gb = peak, n_train = sum(masks$train), n_inner = sum(masks$inner),
       init = init, aggregate = agg)
}

# ---- Evaluation (06_evaluate.R; also used by 05_train.R) ------------------------

#' Record-level scores on totals (pred and true in activity units).
record_scores = function(pred, true) score_totals(pred, true)

#' County totals per county-year: pred, true, size_group (for sel_metric and K1).
county_totals = function(d, sp) {
  ct = d[, .(pred = sum(pred), true = sum(true), pop = pop[1]), by = .(geoid, year)]
  merge(ct, sp[, .(geoid, state, size_group)], by = "geoid")
}

#' K1 (R6 gate): totals ratio sum(pred)/sum(true) per size group; PASS when every group is in [low, high].
gate_K1 = function(ct, cfg) {
  g = cfg$gates$K1_county_totals
  r = ct[, .(ratio = sum(pred) / sum(true), n_counties = uniqueN(geoid)), by = size_group][order(size_group)]
  list(table = r, pass = all(r$ratio >= g$low & r$ratio <= g$high))
}

#' K4 structural check (not an accuracy gate), on the run's own exposure logic (predict_total): zero people gives exactly zero; doubling people at fixed density doubles the total
#' within tolerance. d: grid rows of a few county-years. For candidates with log_pop / log_area_land
#' the doubling ratio is reported (plan) but only the zero test decides PASS.
gate_K4 = function(run, d, cfg) {
  feats = run$feats
  base = sum(predict_total(run, copy(d)))
  d2 = copy(d)[, pop := 2 * pop][, log_pop := log(pop)][, area_land := 2 * area_land][, log_area_land := log(area_land)]
  dbl = sum(predict_total(run, d2)) / base
  d0 = copy(d)[, pop := 0]; zero = sum(predict_total(run, d0))
  size_free = !any(c("log_pop", "log_area_land") %in% feats)
  tol = cfg$gates$K4_structure$doubling_tolerance
  list(doubling_ratio = dbl, zero_pop_total = zero, size_free = size_free,
       pass = zero == 0 && (!size_free || abs(dbl - 2) / 2 <= tol))
}

#' K5 inputs: strata per sourcetype, and per sourcetype x fueltype x roadtype (VMT) or
#' x regclass (vehicles), with the n floor flag. Comparison with B0 happens once B0 rows exist.
k5_strata = function(d, target, cfg) {
  fl = cfg$gates$K5_strata$n_floor
  a = strata_metrics(d, by = "sourcetype", n_floor = fl)[, level := "sourcetype"]
  by2 = intersect(if (target == "vmt") c("sourcetype", "fueltype", "roadtype") else c("sourcetype", "fueltype", "regclass"), names(d))
  if (target == "vmt" && !"roadtype" %in% names(d)) by2 = c("sourcetype", "fueltype", "regclass")
  b = strata_metrics(d, by = by2, n_floor = fl)[, level := paste(by2, collapse = "x")]
  rbindlist(list(a, b), fill = TRUE)
}

#' K6: not collapsed to stumps (trees_used > 1 and mean leaves > 1).
gate_K6 = function(fit) list(trees_used = fit$trees_used, leaves_mean = fit$leaves_mean,
                             pass = fit$trees_used > 1 && fit$leaves_mean > 1)

#' K6 pre-check (R4): typical leaf hessian sum vs the regularizers. For Tweedie with log link the
#' per-row hessian at the start (raw score = log(mean rate)) is
#'   w * (-y*(1-p)*exp((1-p)F) + (2-p)*exp((2-p)F)).
#' A leaf of min_data_in_leaf rows has hessian sum about min_data_in_leaf * median hessian;
#' compare it with min_sum_hessian_in_leaf (LightGBM default 1e-3) and lambda_l2 (default 0).
hessian_precheck = function(rate, w, cfg) {
  p = cfg$model$tweedie_variance_power; F = log(max(sum(w * rate) / sum(w), 1e-12))
  h = w * (-rate * (1 - p) * exp((1 - p) * F) + (2 - p) * exp((2 - p) * F))
  mdl = as.numeric(cfg$model$min_data_in_leaf)
  list(hessian_row_median = median(h), hessian_row_p05 = unname(quantile(h, 0.05)),
       leaf_hessian_typical = mdl * median(h), leaf_hessian_p05 = mdl * unname(quantile(h, 0.05)),
       min_sum_hessian_in_leaf = if (is.null(cfg$model$min_sum_hessian_in_leaf)) 1e-3 else cfg$model$min_sum_hessian_in_leaf,
       lambda_l2 = if (is.null(cfg$model$lambda_l2)) 0 else cfg$model$lambda_l2)
}

# ---- Command-line options and one run (05_train.R, 04_baselines.R) ---------------

#' Parse "--key value" and "--flag" pairs; bare words go to $pos.
parse_opts = function(args) {
  out = list(pos = character())
  i = 1
  while (i <= length(args)) {
    a = args[i]
    if (startsWith(a, "--")) {
      k = sub("^--", "", a)
      if (i < length(args) && !startsWith(args[i + 1], "--")) { out[[k]] = args[i + 1]; i = i + 2 } else { out[[k]] = TRUE; i = i + 1 }
    } else { out$pos = c(out$pos, a); i = i + 1 }
  }
  out
}

#' Tract test counties (the 20 prototype counties, K2/K3): never trained on.
tract_test_counties = function() {
  f = file.path(tract_dir(), "results.json")
  if (!file.exists(f)) stop("Tract test counties: ", basename(f), " not found (tract_prototype)")
  g = unique(vapply(jsonlite::read_json(f)$counties, function(x) x$geoid, ""))
  if (length(g) != 20) stop("Tract test counties: expected exactly 20, got ", length(g))
  g
}

#' Light-duty source types for K3 (passenger car, passenger truck, light commercial truck).
LDV_SOURCETYPES = c(21L, 31L, 32L)

# ---- B0: the served March activity models, scored only (R7) ------------------------------

#' The private MOVESAI app folder, used only by B0 and the live-model columns (served March models and app/scripts/functions.R,
#' which this package does not ship): env var MOVESAI_APP_DIR, else <repo>/app. Stops with a plain message when it is absent.
app_dir = function() {
  a = Sys.getenv("MOVESAI_APP_DIR", file.path(repo_root(), "app"))
  if (!dir.exists(a)) stop("B0 and the live-model columns need the private MOVESAI app code (served March models, app/scripts/functions.R), ",
                           "which this package does not ship. Set MOVESAI_APP_DIR to a copy of it, or skip these steps.")
  normalizePath(a, winslash = "/")
}

#' Load the served runtime once per process: source app/scripts/functions.R the way
#' app/scripts/tests/test_activity_area.R does, then get_activity_runtime(). Read-only on app/.
#' Takes about 2 minutes; cached in .served_cache. Returns the runtime list (refs, models, params).
.served_cache = new.env()
served_runtime = function() {
  if (!is.null(.served_cache$runtime)) return(.served_cache$runtime)
  app = app_dir()
  repair = file.path(dirname(app), "activity", "repair_lgb_model_txt.R")
  old_wd = setwd(app); on.exit(setwd(old_wd), add = TRUE)
  Sys.setenv(MOVESAI_LGB_SKIP_PROBE = "true", MOVESAI_PREDICT_NUM_THREADS = "2")
  suppressPackageStartupMessages({ library(dplyr, warn.conflicts = FALSE); library(lightgbm) })
  if (file.exists(repair)) source(repair)
  suppressWarnings(suppressMessages(source(file.path("scripts", "functions.R"))))
  .served_cache$runtime = get_activity_runtime(path_app = ".")
  .served_cache$runtime
}

#' Fuel and regulatory class swap (R7). 141 county-years in 6 counties of the corpus (54011, 51015,
#' 19117, 50027, 51021, 54005) carry fueltype and regclass in each other's columns (fueltype 10-49,
#' regclass 1-9). year_support() then holds every class twice, so the zero-filled grid gives every
#' county-year a second, swapped copy of each class (value 0 except in those county-years). The served
#' template (fueltype 1-9, regclass 10-49) has none of the swapped keys, which counted 38% of B0 grid rows as
#' class_not_in_served_template. This puts swapped rows back (fueltype < 10) and collapses the duplicate keys,
#' summing vmt / vehicles / value; other columns are per county-year and kept from the first row (rate is not
#' recomputed; B0 reads value only).
unswap_fuel_regclass = function(d) {
  d = copy(as.data.table(d))
  sw = d$fueltype >= 10L & d$regclass < 10L
  if (!any(sw)) return(d)
  f = d$fueltype[sw]; d[sw, fueltype := regclass][sw, regclass := f]
  keys = intersect(c("geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"), names(d))
  sums = intersect(c("vmt", "vehicles", "value"), names(d))
  if (length(sums)) d[, (sums) := lapply(.SD, sum), by = keys, .SDcols = sums]
  d = unique(d, by = keys)
  d[]
}

#' Predict with the served code path for the held-out grid rows `d` (design_grid rows) and join the
#' predictions back by key. Road rows only (types 2-5); vehicles are taken per class (max over road rows,
#' the served rule; the spread across road rows is reported). Returns list(d = covered rows with
#' pred_total, coverage = counts per reason). Nothing is dropped silently: every grid row is either
#' scored or counted under one reason.
served_march_predict = function(d, target) {
  rt = served_runtime()
  app = app_dir()
  d = unswap_fuel_regclass(d)[, row_id := .I]
  pairs = unique(d[, .(geoid, year)])
  old_wd = setwd(app); on.exit(setwd(old_wd), add = TRUE)
  t0 = Sys.time()
  pr = as.data.table(predict_activity_from_pairs(data.frame(geoid = pairs$geoid, year = as.integer(pairs$year)),
                                                 path_app = ".", include_offnetwork = FALSE))
  pred_s = as.numeric(difftime(Sys.time(), t0, units = "secs"))
  setwd(old_wd)
  keys = c("geoid", "year", "sourcetype", "fueltype", "regclass")
  for (k in c("sourcetype", "fueltype", "regclass", "roadtype")) pr[, (k) := as.integer(get(k))]
  pr = pr[roadtype %in% 2:5]
  spread = NA_real_
  if (target == "vmt") {
    p = pr[, .(geoid, year, sourcetype, fueltype, regclass, roadtype, pred_total = vmt)]
    jk = c(keys, "roadtype")
  } else {
    p = pr[, .(pred_total = max(vehicles), vmin = min(vehicles)), by = keys]
    spread = p[pred_total > 0, max((pred_total - vmin) / pred_total)]
    p[, vmin := NULL]
    jk = keys
  }
  # prior coverage (the served path silently uses 0 when a county has no prior row)
  vp = if (!is.null(rt$refs$vpop_wide_dt)) rt$refs$vpop_wide_dt else rt$refs$vpop_wide
  mp = if (!is.null(rt$refs$vmt_wide_dt)) rt$refs$vmt_wide_dt else rt$refs$vmt_wide
  no_prior = function(w) !pairs$geoid %in% as.character(w$geoid)
  cf = rt$refs$county_features_dt
  pairs[, has_features := paste(geoid, year) %in% paste(cf$geoid, cf$year)]
  pairs[, has_prior := !(no_prior(vp) | no_prior(mp))]
  d = merge(d, pairs, by = c("geoid", "year"), all.x = TRUE, sort = FALSE)
  d = merge(d, p, by = jk, all.x = TRUE, sort = FALSE)
  reason = fifelse(!d$has_features, "no_county_features",
           fifelse(is.na(d$pred_total), "class_not_in_served_template",
           fifelse(!is.finite(d$pred_total), "non_finite_prediction", "scored")))
  cov = list(n_grid_rows = nrow(d), by_reason = as.list(table(factor(reason,
         c("scored", "no_county_features", "class_not_in_served_template", "non_finite_prediction")))),
         n_county_years = nrow(pairs), n_county_years_no_prior_fallback_zero = sum(!pairs$has_prior),
         rows_scored_with_zero_prior = sum(reason == "scored" & !d$has_prior),
         vehicles_road_row_max_rel_spread = spread, predict_s = pred_s)
  cov$by_reason = lapply(cov$by_reason, as.integer)
  d = d[reason == "scored"][order(row_id)]
  d[, c("row_id", "has_features", "has_prior") := NULL]
  list(d = d, coverage = cov)
}

#' The grid of one run: list(g, m, sp). cfg$run holds sample, split, fold, target (and max_counties); corpus_dir / splits_dir
#' (folders, tests only) default to the finalized corpus and data/. g = design_grid() over the kept county-years of the
#' sample, m = split_masks(), sp = the county split table. test_only = TRUE (county5 on the finalized corpus) reads only the
#' test-fold counties: same rows as g[m$test], far less memory (m$train and m$inner are then empty).
run_grid = function(cfg, corpus_dir = NULL, splits_dir = NULL, test_only = FALSE) {
  r = cfg$run
  sup_f = act_path(cfg$paths$year_support)
  test_support = !is.null(corpus_dir)
  if (!test_support && !file.exists(sup_f)) stop("Needs ", cfg$paths$year_support, " (built once by 02_features.R)")
  files = corpus_files(cfg, corpus_dir)
  sdir = if (is.null(splits_dir)) act_path(cfg$paths$data_dir) else splits_dir
  sp = fread(file.path(sdir, "splits.csv"), colClasses = c(geoid = "character", state = "character"))
  ex = fread(file.path(sdir, "excluded.csv"), colClasses = c(geoid = "character"))
  use = sp[tract_test == FALSE & (r$sample == "full" | in_selection == TRUE)]
  if (!is.null(r$max_counties)) use = head(use, r$max_counties)
  if (isTRUE(test_only) && identical(r$split, "county5") && !test_support) use = use[fold == as.integer(r$fold)]
  corp = read_corpus(files, cfg, geoids = use$geoid)
  corp = merge(corp, ex[excluded == FALSE, .(geoid, year)], by = c("geoid", "year"))
  support = if (!test_support) fread(sup_f) else year_support(corp)   # test path: temp support, flagged in cfg$run
  cf = county_features(sort(unique(corp$year)))
  g = design_grid(corp, support, cf, r$target, cfg); rm(corp)
  m = split_masks(g, sp, r$split, r$fold, cfg)
  list(g = g, m = m, sp = sp)
}

#' Test rows by NEI status: n_rows, true total, rows scored by the fallback run (P2) -- metrics.json nei_status_test.
nei_status_test = function(d) {
  if (!"nei_status" %in% names(d)) return(NULL)
  fb = if ("fallback" %in% names(d)) d$fallback else rep(FALSE, nrow(d))
  t = data.table(nei_status = d$nei_status, true = d$true, fb = fb)[, .(n_rows = .N, true_total = sum(true), fallback_rows = sum(fb)), by = nei_status]
  lapply(split(t, t$nei_status), function(x) as.list(x[, !"nei_status"]))
}

#' Train (or look up) one candidate on one split, fold and target, score the held-out rows,
#' write runs/<run_id>/{config.json, metrics.json, strata.csv, county_totals.csv, card.md}
#' and append one leaderboard row. opts: candidate, sample, split, fold, target, threads,
#' corpus_dir, splits_dir, save_model, max_counties. Returns the run id.
run_candidate = function(opts) {
  t0 = Sys.time()
  cfg = read_config(opts$candidate)
  eng = if (is.null(cfg$model$engine)) "lightgbm" else cfg$model$engine
  if (!eng %in% "served_march" && "nei_prior" %in% unlist(cfg$features$extra)) stop("nei_prior (absolute NEI as a feature) is not built: B2 is superseded by P1 (log_nei_rate); see 04_baselines.R")
  threads = if (is.null(opts$threads)) cfg$machine$threads else as.integer(opts$threads)
  test_support = !is.null(opts$corpus_dir)
  inp = inputs_manifest()
  cfg$run = list(sample = opts$sample, split = opts$split, fold = as.integer(opts$fold), target = opts$target,
                 corpus_dir = if (is.null(opts$corpus_dir)) cfg$paths$corpus_dir else basename(opts$corpus_dir),
                 splits_dir = if (is.null(opts$splits_dir)) cfg$paths$data_dir else basename(opts$splits_dir),
                 threads = as.integer(threads), test_support = test_support, inputs_digest = inp$digest)
  if (!is.null(opts$max_counties)) cfg$run$max_counties = as.integer(opts$max_counties)
  kind = target_kind(cfg)
  if (kind == "ratio_to_nei") {   # rows without an NEI figure are scored by the newest saved P1-type run
    cfg$run$fallback_run_id = find_dependency_run(cfg, cfg$fallback_candidate); cfg$run$fallback_model_sha256 = model_sha(cfg$run$fallback_run_id)
  } else if (kind == "nei_correction") {   # stage 1 = the saved C1-type rate model
    cfg$run$stage1_run_id = find_dependency_run(cfg, cfg$stage1_candidate); cfg$run$stage1_model_sha256 = model_sha(cfg$run$stage1_run_id)
  }
  feats = if (eng == "served_march") character() else feature_names(cfg)
  gr = run_grid(cfg, opts$corpus_dir, opts$splits_dir)
  g = gr$g; m = gr$m; sp = gr$sp; rm(gr)
  files = corpus_files(cfg, opts$corpus_dir)
  if (!any(m$test) || !any(m$train)) stop("Empty train or test set for this split")
  fp = split_fp_keys(g, m, opts$split)
  check_dependency(c(cfg$run$fallback_run_id, cfg$run$stage1_run_id), corpus_sha_of(files, cfg), fp)
  if (eng == "lookup_median") {
    # B1: median rate per lookup cell over TRAINING rows only (inner holdout unused); unseen cells -> 0
    rate_hat = b1_predict(g, m, intersect(unlist(cfg$model$lookup_by), names(g)))
    fit = list(trees_used = NA, leaves_mean = NA, wall_s = as.numeric(difftime(Sys.time(), t0, units = "secs")),
               wall_guard_hit = FALSE, r_heap_peak_gb = NA, n_train = sum(m$train), n_inner = 0L)
    resp_ok = NA; k4 = list(pass = NA); k6 = list(pass = NA)
  } else if (eng == "served_march") {
    # B0: served models score the held-out grid rows (in-sample by design); never trained here
    sv = served_march_predict(g[m$test], opts$target)
    fit = list(trees_used = NA, leaves_mean = NA, wall_s = as.numeric(difftime(Sys.time(), t0, units = "secs")),
               wall_guard_hit = FALSE, r_heap_peak_gb = NA, n_train = NA, n_inner = 0L)
    resp_ok = NA; k4 = list(pass = NA); k6 = list(pass = NA)
  } else {
    dep = function(id) if (is.null(id)) NULL else load_run(id)
    fb = dep(cfg$run$fallback_run_id); s1 = dep(cfg$run$stage1_run_id)
    if (kind == "per_capita") {
      fit = fit_rate_model(g, m, feats, cfg, threads)
    } else if (kind == "aggregate_bands") {
      fit = fit_aggregate_model(g, m, feats, cfg, threads); cfg$run$init_score = fit$init
    } else if (kind == "ratio_to_nei") {
      expo = g$pop / 1000 * g$nei_rate                       # NA without an NEI figure: dropped from train and inner
      m$train = m$train & !is.na(expo); m$inner = m$inner & !is.na(expo)
      fit = fit_rate_model(g, m, feats, cfg, threads, y = g$value / expo, expo = expo)
    } else if (kind == "nei_correction") {
      # stage 2 trains ONLY on stage 1's inner-holdout counties (its trees never saw them), split 80/20 by county
      if (!identical(opts$split, "county5")) stop("nei_correction needs county-complete rows: use the county5 split")
      sel = m$inner | m$test; pre = g[sel]; pm = list(inner = m$inner[sel])
      pr0 = make_run(cfg, NULL, feats, stage1 = s1, fallback = NULL)
      pre = prepare_rows(pre, pr0)
      ctys = sort(unique(pre$geoid[pm$inner])); set.seed(cfg$seeds$lightgbm)
      val = sample(ctys, max(1L, round(0.2 * length(ctys))))
      ok = pm$inner & is.finite(pre$exposure) & pre$exposure > 0
      pm2 = list(train = ok & !pre$geoid %in% val, inner = ok & pre$geoid %in% val)
      fit = fit_rate_model(pre, pm2, feats, cfg, threads, y = pre$value / pre$exposure, expo = pre$exposure)
      rm(pre)
    } else stop("unknown target_kind ", kind)
    run = make_run(cfg, fit, feats, fallback = fb, stage1 = s1)
    d_test = prepare_rows(g[m$test], run)
    tot_hat = .predict_prepared(run, d_test)
    resp_ok = if (kind == "aggregate_bands") all(is.finite(tot_hat)) else check_response_scale(fit, d_test, feats)
    if (!isTRUE(resp_ok)) stop("R10: response-scale check failed")
    cys = head(unique(d_test[, .(geoid, year)]), 3)
    k4 = gate_K4(run, merge(d_test, cys, by = c("geoid", "year")), cfg)
    k6 = gate_K6(fit)
  }
  if (eng == "served_march") {
    d = sv$d; d[, pred := pred_total][, true := value]
  } else if (eng == "lookup_median") {
    d = g[m$test]
    d[, pred := reconstruct_total(rate_hat, pop)][, true := value]
  } else {
    d = d_test; d[, pred := as.numeric(tot_hat)][, true := value]
    d[, fallback := if (kind == "ratio_to_nei") is.na(exposure) else FALSE]
  }
  d = merge(d, sp[, .(geoid, size_group)], by = "geoid")
  sc = record_scores(d$pred, d$true)
  ct = county_totals(d, sp)
  sm = sel_metric(ct[, .(county = paste(geoid, year), size_group, pred, true)])
  k1 = gate_K1(ct, cfg)
  strata = k5_strata(d, opts$target, cfg)
  corpus_sha = corpus_sha_of(files, cfg)
  ch = config_hash(cfg); code = code_hash()
  run_id = make_run_id(ch, corpus_sha, fp, code, inp$digest)
  rdir = act_path(cfg$paths$runs_dir, run_id); dir.create(rdir, recursive = TRUE, showWarnings = FALSE)
  jsonlite::write_json(c(cfg, list(features_used = feats)), file.path(rdir, "config.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA, null = "null")
  fwrite(strata, file.path(rdir, "strata.csv")); fwrite(ct, file.path(rdir, "county_totals.csv"))
  if (isTRUE(opts$save_model) && eng == "lightgbm")
    lightgbm::lgb.save(fit$model, file.path(rdir, "model.txt"), num_iteration = fit$trees_used)
  mf = file.path(rdir, "metrics.json")
  old_rows = if (file.exists(mf)) jsonlite::read_json(mf)$board_rows else list()
  met = list(run_id = run_id, candidate = opts$candidate, target = opts$target, split = opts$split, fold = cfg$run$fold,
             sample = opts$sample, n_train = fit$n_train, n_inner = fit$n_inner, n_test = nrow(d),
             n_counties_test = uniqueN(d$geoid), scores = sc, sel_metric = as.numeric(sm),
             sel_metric_dropped = attr(sm, "n_dropped"), sel_metric_zero_pred = attr(sm, "n_zero_pred"), K1 = k1, K4 = k4, K6 = k6, response_scale_ok = resp_ok,
             trees_used = fit$trees_used, leaves_mean = fit$leaves_mean, wall_s = fit$wall_s,
             wall_guard_hit = fit$wall_guard_hit, r_heap_peak_gb = fit$r_heap_peak_gb,
             aggregate = fit$aggregate, rows_per_county_row_test = if (eng == "lightgbm") band_rows_per_row(run, d_test) else NULL,
             nei_status_test = nei_status_test(d),
             support_source = if (!test_support) "year_support.csv" else "test: built from the loaded corpus",
             coverage = if (eng == "served_march") sv$coverage else NULL,
             board_rows = old_rows)
  jsonlite::write_json(met, mf, auto_unbox = TRUE, pretty = TRUE, digits = NA, na = "null", null = "null")
  pf = function(x) if (is.na(x)) "" else if (isTRUE(x)) "PASS" else "FAIL"
  card = c(sprintf("# Run %s: %s (%s), target %s, split %s fold %s, sample %s", run_id, opts$candidate, cfg$label,
                   opts$target, opts$split, cfg$run$fold, opts$sample), "",
           sprintf("- Features: %s; weight %s (normalized mean 1); density %s", paste(feats, collapse = ", "), cfg$weight$kind, cfg$features$density),
           sprintf("- Rows: train %s, inner holdout %s, test %s (%s counties)", fit$n_train, fit$n_inner, nrow(d), uniqueN(d$geoid)),
           sprintf("- Trees used %s, mean leaves %s, wall %.0f s, R heap peak %s GB, wall guard hit %s", fit$trees_used,
                   format(fit$leaves_mean, digits = 3), fit$wall_s, format(fit$r_heap_peak_gb, digits = 3), fit$wall_guard_hit),
           if (eng == "served_march") sprintf("- In-sample (the served models' row split saw these counties). Test grid rows %d: scored %d; not covered: %s; zero-prior fallback rows scored: %d",
                   sv$coverage$n_grid_rows, sv$coverage$by_reason$scored,
                   paste(names(sv$coverage$by_reason)[-1], unlist(sv$coverage$by_reason)[-1], sep = " ", collapse = ", "), sv$coverage$rows_scored_with_zero_prior),
           sprintf("- sel_metric (median |log(pred/true)| of county totals, mean over size groups): %.4f", as.numeric(sm)),
           sprintf("- MAE %.4g, RMSE %.4g, RMSE_rel %.4f, R2 %.4f, totals ratio %.4f", sc$MAE, sc$RMSE, sc$RMSE_rel, sc$R2, sc$totals_ratio),
           sprintf("- K1 %s; K4 (structural check) %s; K6 %s; K2/K3 by `06_evaluate.R --tracts %s` (needs --save-model); K5 needs B0 rows", pf(k1$pass), pf(k4$pass), pf(k6$pass), run_id), "",
           "| size group | totals ratio | counties |", "|---|---|---|",
           sprintf("| %s | %.4f | %d |", k1$table$size_group, k1$table$ratio, k1$table$n_counties))
  writeLines(card, file.path(rdir, "card.md"))
  board_append(list(run_id = run_id, candidate = opts$candidate, label = cfg$label, target = opts$target,
    split = opts$split, fold = cfg$run$fold, config_hash = ch, params_json = as.character(jsonlite::toJSON(cfg$model, auto_unbox = TRUE)),
    corpus_sha = corpus_sha, manifest_name = cfg$corpus$manifest_name, split_fp = fp, code_hash = code,
    git_commit = tryCatch(suppressWarnings(system2("git", c("-C", act_root(), "rev-parse", "--short", "HEAD"), stdout = TRUE, stderr = FALSE))[1], error = function(e) NA),
    objective_version = cfg$objective_version, n_train = fit$n_train, n_test = nrow(d), n_counties = uniqueN(d$geoid),
    weight = cfg$weight$kind, trees_used = fit$trees_used, leaves_mean = fit$leaves_mean, sel_metric = as.numeric(sm),
    MAE = sc$MAE, RMSE = sc$RMSE, RMSE_rel = sc$RMSE_rel, R2 = sc$R2, totals_ratio = sc$totals_ratio,
    K1 = pf(k1$pass), K2 = "UNTESTED", K3 = "UNTESTED", K4 = pf(k4$pass), K5 = "UNTESTED", K6 = pf(k6$pass), wall_s = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1),
    peak_mem_gb = fit$r_heap_peak_gb, command = opts$command, card_path = file.path("runs", run_id, "card.md"),
    hypothesis = cfg$hypothesis, knob_diff = knob_diff(cfg),
    notes = paste0("sample=", opts$sample, if (eng == "served_march") paste0("; in-sample; rows not covered ",
      sv$coverage$n_grid_rows - sv$coverage$by_reason$scored, " of ", sv$coverage$n_grid_rows) else "")), cfg)
  run_id
}

# ---- Selection (06_evaluate.R --select) ------------------------------------------

#' K1 pooled out of fold: stack the county_totals tables of every fold (one target), then
#' sum(pred)/sum(true) per size group; PASS when every group is in [low, high]. Per-fold K1 stays on the board.
gate_K1_pooled = function(ct_list, cfg) {
  ct = rbindlist(lapply(ct_list, as.data.table), fill = TRUE)
  if (!nrow(ct)) return(list(table = data.table(), pass = NA))
  g = cfg$gates$K1_county_totals
  r = ct[, .(ratio = sum(pred) / sum(true), n_counties = uniqueN(paste(geoid))), by = size_group][order(size_group)]
  list(table = r, pass = all(r$ratio >= g$low & r$ratio <= g$high))
}

#' K5 listing: compare a candidate's strata.csv with B0's (same split, fold, sample, target) stratum by
#' stratum on RMSE. Returns the strata with n >= n_floor whose RMSE is more than worse_than_B0 above B0's.
k5_compare = function(cand, b0, cfg) {
  g = cfg$gates$K5_strata
  cand = as.data.table(cand); b0 = as.data.table(b0)
  keys = intersect(c("level", "sourcetype", "fueltype", "roadtype", "regclass"), intersect(names(cand), names(b0)))
  for (k in keys) { set(cand, j = k, value = as.character(cand[[k]])); set(b0, j = k, value = as.character(b0[[k]])) }
  m = merge(cand[, c(keys, "n", "RMSE"), with = FALSE], setnames(b0[, c(keys, "RMSE"), with = FALSE], "RMSE", "RMSE_B0"), by = keys)
  m[, worse_by := RMSE / RMSE_B0 - 1]
  m[n >= g$n_floor & is.finite(worse_by) & worse_by > g$worse_than_B0]
}

#' K2/K3 for a candidate from tracts.json in any of its run folders (06_evaluate.R --tracts).
k23_from_tracts = function(run_ids, cfg) {
  fs = file.path(act_path(cfg$paths$runs_dir, unique(run_ids)), "tracts.json")
  fs = fs[file.exists(fs)]
  js = lapply(fs, jsonlite::read_json)
  pick = function(field) {
    v = unlist(lapply(js, function(j) j[[field]]))
    if (!length(v)) "UNTESTED" else if (all(v)) "PASS" else "FAIL"
  }
  list(K2 = pick("K2_pass"), K3 = pick("K3_pass"), files = fs)
}

#' Rank candidate designs (R6). For each candidate: newest vmt and vehicles rows on the selection
#' split(s) and sample (board_newest()); mean sel_metric across folds per target, then the mean of
#' the two targets (both required). Gates for selection (thresholds from base.yml):
#'   K1 pooled over folds (county_totals.csv of the newest rows, all held-out counties, per size group),
#'      both targets must pass; per-fold K1 stays on the board (K1_per_fold column).
#'   K5 listing (never an exclusion): strata.csv vs B0's on the same split, fold, sample and target;
#'      "PASS (0 strata worse)" / "LISTED (k strata worse)"; UNTESTED when no B0 row.
#'   K2/K3 from tracts.json in any run folder of the candidate; UNTESTED makes the candidate pending.
#'   K4/K6 from the board cells as before (any FAIL: out; UNTESTED: pending).
#' Candidates not out are ranked by sel_metric; the top two are finalists; winner = best eligible.
#' Attributes: k1_pooled (ratio per candidate, target, size group) and k5_lists (per candidate).
select_winner = function(b = board_read(), cfg = read_config(), splits = "county5", sample = "selection") {
  want_sample = sample
  nall = board_newest(b)
  nall = nall[split %in% splits & sample == want_sample]
  n = nall[!candidate %in% c("B0", "B1", "B2")]
  if (!nrow(n)) return(data.table())
  b0 = nall[candidate == "B0"]
  rd = function(id) act_path(cfg$paths$runs_dir, id)
  n[, sm := as.numeric(sel_metric)]
  per_t = n[, .(sm = mean(sm), folds = uniqueN(fold)), by = .(candidate, target)]
  out = per_t[, .(sel_metric = if (all(c("vmt", "vehicles") %in% target)) mean(sm[target %in% c("vmt", "vehicles")]) else NA_real_,
                  sel_vmt = sm[target == "vmt"][1], sel_vehicles = sm[target == "vehicles"][1],
                  folds = min(folds)), by = candidate]
  board_gate = function(k) n[, .(v = { x = get(k); x[is.na(x) | x == ""] = "UNTESTED"
                     if (any(x == "FAIL")) "FAIL" else if (any(x == "UNTESTED")) "UNTESTED" else "PASS" }), by = candidate]
  out = merge(out, setnames(board_gate("K1"), "v", "K1_per_fold"), by = "candidate", all.x = TRUE)
  k1_tabs = list(); k5_lists = list(); add = list()
  for (cand in out$candidate) {
    rows = n[candidate == cand]
    # K1 pooled
    k1 = vapply(c("vmt", "vehicles"), function(tg) {
      r = rows[target == tg]; fs = file.path(rd(r$run_id), "county_totals.csv")
      if (!nrow(r) || !all(file.exists(fs))) return("UNTESTED")
      p = gate_K1_pooled(lapply(fs, fread, colClasses = list(character = "geoid")), cfg)
      k1_tabs[[length(k1_tabs) + 1]] <<- cbind(data.table(candidate = cand, target = tg, folds = nrow(r)), p$table)
      if (isTRUE(p$pass)) "PASS" else "FAIL"
    }, "")
    K1 = if (any(k1 == "FAIL")) "FAIL" else if (any(k1 == "UNTESTED")) "UNTESTED" else "PASS"
    # K5 listing
    tested = 0L; untested = 0L; lst = list()
    for (i in seq_len(nrow(rows))) {
      r = rows[i]; m = b0[target == r$target & fold == r$fold & split == r$split]
      fc = file.path(rd(r$run_id), "strata.csv"); fb = if (nrow(m)) file.path(rd(m$run_id[1]), "strata.csv") else ""
      if (!nrow(m) || !file.exists(fc) || !file.exists(fb)) { untested = untested + 1L; next }
      tested = tested + 1L
      w = k5_compare(fread(fc), fread(fb), cfg)
      if (nrow(w)) lst[[length(lst) + 1]] = cbind(data.table(target = r$target, split = r$split, fold = r$fold), w)
    }
    k5n = sum(vapply(lst, nrow, 0L))
    K5 = if (!tested) "UNTESTED" else paste0(if (k5n) sprintf("LISTED (%d strata worse)", k5n) else "PASS (0 strata worse)",
                                              if (untested) sprintf("; %d fold-targets without B0", untested) else "")
    if (tested) k5_lists[[cand]] = if (length(lst)) rbindlist(lst, fill = TRUE) else
      data.table(target = character(), split = character(), fold = character(), level = character(), n = integer(),
                 RMSE = numeric(), RMSE_B0 = numeric(), worse_by = numeric())
    k23 = k23_from_tracts(b[candidate == cand, run_id], cfg)
    add[[cand]] = data.table(candidate = cand, K1 = K1, K1_vmt = k1[["vmt"]], K1_vehicles = k1[["vehicles"]],
                             K2 = k23$K2, K3 = k23$K3, K5 = K5, K5_worse_n = if (tested) k5n else NA_integer_)
  }
  out = merge(out, rbindlist(add), by = "candidate", all.x = TRUE)
  for (k in c("K4", "K6")) out = merge(out, setnames(board_gate(k), "v", k), by = "candidate", all.x = TRUE)
  excl = c("K1", "K2", "K3", "K4", "K6")
  out[, status := "eligible"][, reason := ""]
  for (i in seq_len(nrow(out))) {
    g = unlist(out[i, ..excl])
    if (is.na(out$sel_metric[i])) { out$status[i] = "out"; out$reason[i] = "missing a target (needs vmt and vehicles)" }
    else if (any(g == "FAIL")) { out$status[i] = "out"; out$reason[i] = paste("failed", paste(excl[g == "FAIL"], collapse = ", ")) }
    else if (any(g == "UNTESTED")) { out$status[i] = "pending"; out$reason[i] = paste("untested", paste(excl[g == "UNTESTED"], collapse = ", ")) }
  }
  out[, rank := NA_integer_]
  out[status != "out", rank := frank(sel_metric, ties.method = "min", na.last = "keep")]
  setorder(out, rank, sel_metric, na.last = TRUE)
  out[, finalist := status != "out" & !is.na(rank) & seq_len(.N) <= 2L]
  out[, winner := status == "eligible" & seq_len(.N) == which(status == "eligible")[1]]
  out[is.na(winner), winner := FALSE]
  setcolorder(out, c("candidate", "sel_metric", "sel_vmt", "sel_vehicles", "folds", "K1", "K1_vmt", "K1_vehicles", "K1_per_fold",
                     "K2", "K3", "K4", "K5", "K5_worse_n", "K6", "status", "reason", "rank", "finalist", "winner"))
  attr(out, "k1_pooled") = rbindlist(k1_tabs, fill = TRUE)
  attr(out, "k5_lists") = k5_lists
  out[]
}

#' Write runs/selection/SELECTION.md, selection.json and K5_<candidate>.csv from select_winner().
write_selection = function(sel = select_winner(), dir = act_path("runs", "selection")) {
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  k1p = attr(sel, "k1_pooled"); k5 = attr(sel, "k5_lists")
  for (cand in names(k5)) fwrite(k5[[cand]], file.path(dir, paste0("K5_", cand, ".csv")))
  jsonlite::write_json(list(generated_utc = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
                            winner = if (nrow(sel) && any(sel$winner)) sel[winner == TRUE, candidate] else NULL,
                            finalists = if (nrow(sel)) sel[finalist == TRUE, candidate] else NULL,
                            table = sel, k1_pooled = k1p), file.path(dir, "selection.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA, na = "null")
  md = function(t) { t = as.data.table(t); if (!nrow(t)) return("None.")
    c(paste0("| ", paste(names(t), collapse = " | "), " |"), paste0("|", strrep("---|", ncol(t))),
      apply(t, 1, function(x) paste0("| ", paste(ifelse(is.na(x), "", trimws(x)), collapse = " | "), " |"))) }
  show = setdiff(names(sel), "winner")
  fin = if (nrow(sel)) sel[finalist == TRUE] else sel
  fin_lines = if (nrow(fin)) sprintf("- %s: rank %s, sel_metric %.4f, %s%s", fin$candidate, fin$rank, fin$sel_metric, fin$status,
                                     ifelse(fin$reason == "", "", paste0(" (", fin$reason, ")"))) else "- None: every candidate is out."
  k1w = if (!is.null(k1p) && nrow(k1p)) dcast(k1p, candidate + target + folds ~ paste0("size_group_", size_group),
                                             value.var = "ratio", fun.aggregate = function(x) round(x, 4)) else data.table()
  lines = c("# Selection (generated by select_winner(); do not edit)", "",
            "sel_metric = median |log(pred/true)| of county totals (one county's total in one year), mean over size groups,",
            "averaged over folds, then over the two targets. Gate thresholds from base.yml.", "",
            "K1 is judged on all held-out counties pooled over folds; per-fold K1 is on the leaderboard (size group 5 holds 1-3 counties per fold).",
            "K5 lists strata (n >= n_floor) more than worse_than_B0 worse than B0 on RMSE; it lists, it never excludes (K5_<candidate>.csv).",
            "K2/K3 come from tracts.json (06_evaluate.R --tracts on a saved model); UNTESTED makes a candidate pending, not out.", "",
            if (nrow(sel)) md(sel[, ..show]) else "No candidate rows yet.", "",
            "## Finalists (top two by sel_metric among candidates not out)", "", fin_lines, "",
            "## K1 pooled ratios sum(pred)/sum(true) per size group and target", "", md(k1w), "",
            if (nrow(sel) && any(sel$winner)) paste("Winner:", sel[winner == TRUE, candidate]) else "No winner yet: no candidate is eligible (all gates PASS).")
  writeLines(lines, file.path(dir, "SELECTION.md"))
  invisible(sel)
}

# ---- Tracts fitted to the county (plan A5; docs/PLAN_ACTIVITY_TO_COMPLETION_2026-12-13.md section 2) ----------------
# The county figure is the best number and is never changed. Each tract keeps its own model result; within a county x cell
# every tract is multiplied by the same factor = county cell / sum of the county's tract cells, so the tracts add up to the
# county exactly. A cell whose tracts are all 0 while the county is above 0 falls back to population shares within the cell
# (counted in column `fallback`). MEASURED COMPARISON ONLY: Tim (2026-12-13) has not accepted fitting for any served model;
# tract sums are reported as modelled.

#' t: tract rows (parent_geoid, pop, cell columns, pred); q: county rows (parent_geoid, cell columns, cty). Returns t with cty,
#' factor, fallback and fit. Counties are unchanged: q is only read.
fit_areas_to_county = function(t, q, cell) {
  key = c("parent_geoid", cell)
  x = merge(as.data.table(t), as.data.table(q)[, c(key, "cty"), with = FALSE], by = key, all.x = TRUE, sort = FALSE)
  x[is.na(cty), cty := 0]
  x[, `:=`(tsum = sum(pred), psum = sum(pop)), by = key]
  x[, fallback := tsum <= 0 & cty > 0]
  x[, factor := fifelse(tsum > 0, cty / tsum, NA_real_)]
  x[, fit := fifelse(fallback, fifelse(psum > 0, cty * pop / psum, 0), fifelse(tsum > 0, pred * factor, 0))]
  x[, c("tsum", "psum") := NULL][]
}

#' A finalist from runs/light/finalists.json: fin[[target]][[key]] loaded with load_run() and cut to fin$trees[[target]] trees when
#' that is set (tree budget by truncation, plan A4: the first N trees of a boosted model are the model trained with N trees).
load_finalist = function(fin, target, key = "new") {
  run = load_run(fin[[target]][[key]])
  b = fin$trees[[target]]
  if (identical(key, "new") && !is.null(b)) run = truncate_run(run, b)
  run
}

#' Cut a loaded run to b trees (both stages of a two-model run). Stops when b exceeds every stage's trees.
truncate_run = function(run, b) {
  b = as.integer(b); top = max(run$fit$trees_used, if (!is.null(run$stage1)) run$stage1$fit$trees_used else 0L)
  if (b > top) stop("Tree budget ", b, " exceeds the ", top, " trees of run ", run$run_id)
  run$fit$trees_used = min(b, run$fit$trees_used)
  if (!is.null(run$stage1)) run$stage1$fit$trees_used = min(b, run$stage1$fit$trees_used)   # two-model runs: both stages cut to the budget
  run
}

#' Run ids of the recommended model per county fold: named character vector fold -> run_id. Reads fin$folds[[target]] (written by
#' runs/light/fold_runs.R from the board); without it, fold 1 is fin[[target]]$new.
finalist_folds = function(fin, target) {
  f = fin$folds[[target]]
  if (is.null(f)) return(c(`1` = fin[[target]]$new))
  f = unlist(f); f[order(as.integer(names(f)))]
}

#' Year block of a county-year for the pooled tables: the four NEI years, other past years (to 2020), 2021 onward.
year_block = function(year) { y = as.integer(year); ifelse(y %in% c(2011L, 2014L, 2017L, 2020L), "nei_years", ifelse(y <= 2020L, "other_past", "2021+")) }

#' K3 floor derived from the training table (replaces the fixed 0.2, which sat above real counties: Kings County NY is 0.18).
#' x: one row per county-year with ldv (light-duty vehicles, source types 21/31/32) and pop. floor = margin x the lowest county
#' value among county-years with at least min_pop people (smaller counties hold population artifacts, e.g. 0.06 in a county of
#' 4,700). Returns list(low, min_value, min_geoid, min_year, n).
k3_floor_from = function(x, min_pop, margin) {
  x = as.data.table(x)[is.finite(pop) & pop >= min_pop & is.finite(ldv)]
  if (!nrow(x)) stop("k3_floor_from: no county-year with pop >= ", min_pop)
  x[, vpp := ldv / pop]; i = which.min(x$vpp)
  list(low = margin * x$vpp[i], min_value = x$vpp[i], min_geoid = as.character(x$geoid[i]), min_year = as.integer(x$year[i]), n = nrow(x),
       min_pop = min_pop, margin = margin)
}

#' K3 floor from the finalized corpus (vehicles repeat on every road row; road type 1 holds the class value), county populations
#' (data/county_features.csv) and the exclusion list. Rule in base.yml gates$K3_plausible$low_rule.
k3_floor = function(cfg = read_config()) {
  r = cfg$gates$K3_plausible$low_rule
  min_pop = if (identical(r$min_pop, "small_county_pop")) as.numeric(cfg$size_groups$small_county_pop) else as.numeric(r$min_pop)
  con = DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, sprintf("SET threads = %d", as.integer(cfg$machine$threads)))
  f = gsub("\\\\", "/", corpus_files(cfg))
  v = as.data.table(DBI::dbGetQuery(con, sprintf("SELECT geoid, CAST(year AS INTEGER) AS yr, SUM(vehicles) AS ldv FROM read_parquet('%s') WHERE roadtype = 1 AND sourcetype IN (%s) GROUP BY 1, 2",
                                                 f, paste(LDV_SOURCETYPES, collapse = ","))))
  setnames(v, "yr", "year")
  cf = fread(act_path(cfg$paths$data_dir, "county_features.csv"), colClasses = c(geoid = "character"))[, .(geoid, year, pop)]
  ex = fread(act_path(cfg$paths$data_dir, "excluded.csv"), colClasses = c(geoid = "character"))[excluded == FALSE, .(geoid, year)]
  k3_floor_from(merge(merge(v, cf, by = c("geoid", "year")), ex, by = c("geoid", "year")), min_pop, as.numeric(r$margin))
}
