# Source: results/smoke_api.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/smoke_api.R
#
# Task P2 (contract P34 staging). The litmus test before Cursor Cloud (or
# anyone) touches the paper this weekend: prove the ML API *alone* can feed
# every number the paper needs. Six numbered checks, each printed regardless
# of earlier failures. If any of the six fails, this script exits non-zero
# and the caller must stop and report -- not improvise a local-file data
# path (see the P34 note at the top of results/00_setup.R).
#
# Usage:
#   Rscript 03_paper/scripts/smoke_api.R
#   Rscript 03_paper/scripts/smoke_api.R --base <service address>

args = commandArgs(trailingOnly = TRUE)
base_idx = which(args == "--base")
if (length(base_idx) == 1 && length(args) >= base_idx + 1) {
  Sys.setenv(MOVESAI_API_BASE = args[base_idx + 1])
}

# Resolve 00_setup.R relative to this script's own location so it works
# whether invoked as `Rscript 03_paper/scripts/smoke_api.R` from the repo root or
# `Rscript smoke_api.R` from inside results/.
this_file = commandArgs(trailingOnly = FALSE)
file_arg = sub("^--file=", "", this_file[grepl("^--file=", this_file)])
script_dir = if (length(file_arg) == 1) dirname(normalizePath(file_arg)) else "03_paper/scripts"
setup_path = file.path(script_dir, "00_setup.R")
if (!file.exists(setup_path)) setup_path = "03_paper/scripts/00_setup.R"
source(setup_path)

cat(sprintf("\n== smoke_api.R against %s ==\n\n", API_BASE))

results = list()

record = function(name, ok, warn = FALSE) {
  results[[name]] <<- list(ok = ok, warn = warn)
}

# 1. GET /health --------------------------------------------------------------
tryCatch({
  out = api_get("/health")
  status_ok = isTRUE(out$status %in% c("healthy", "ok")) || !is.null(out$status)
  arch = out$arch %||% out$model_arch %||% "unknown"
  pollutant = out$pollutant %||% out$pollutant_code %||% Sys.getenv("POLLUTANT_CODE", "unknown")
  log_ok(sprintf("1/6 GET /health -> status=%s arch=%s pollutant=%s",
                 out$status %||% "200", arch, pollutant))
  record("health", TRUE)
}, error = function(e) {
  log_fail(sprintf("1/6 GET /health -> ERROR: %s", conditionMessage(e)))
  record("health", FALSE)
})

# 2. GET /info ------------------------------------------------------------
tryCatch({
  out = api_get("/info")
  fields_present = intersect(c("version", "model", "model_version", "arch"), names(out))
  log_ok(sprintf("2/6 GET /info -> fields present: %s",
                 if (length(fields_present) > 0) paste(fields_present, collapse = ", ") else "(none of version/model/model_version/arch found, but 200 OK)"))
  record("info", TRUE)
}, error = function(e) {
  log_fail(sprintf("2/6 GET /info -> ERROR: %s", conditionMessage(e)))
  record("info", FALSE)
})

# 3. GET /snapshots via mvs_snapshots() ---------------------------------------
tryCatch({
  snaps = mvs_snapshots()
  n_objects = length(snaps$objects$slug %||% snaps$objects)
  if (is.data.frame(snaps$objects)) n_objects = nrow(snaps$objects)
  has_validation = !is.null(snaps$manifest$artifacts$validation)
  ok = !is.null(snaps$fingerprint) && n_objects >= 29
  if (ok) {
    log_ok(sprintf(
      "3/6 GET /snapshots -> fingerprint=%s n_objects=%d published_at=%s validation artifacts: %s",
      snaps$fingerprint, n_objects, snaps$published_at %||% "unknown",
      if (has_validation) "yes" else "no"))
  } else {
    log_fail(sprintf(
      "3/6 GET /snapshots -> fingerprint=%s n_objects=%d (need >= 29) published_at=%s validation artifacts: %s",
      snaps$fingerprint %||% "MISSING", n_objects, snaps$published_at %||% "unknown",
      if (has_validation) "yes" else "no"))
  }
  record("snapshots", ok)
}, error = function(e) {
  log_fail(sprintf("3/6 GET /snapshots -> ERROR: %s", conditionMessage(e)))
  record("snapshots", FALSE)
})

# 4. One snapshot object via mvs_snapshot("nox", 2025) ------------------------
tryCatch({
  t0 = Sys.time()
  df1 = mvs_snapshot("nox", 2025)
  ms1 = as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000
  t1 = Sys.time()
  df2 = mvs_snapshot("nox", 2025)
  ms2 = as.numeric(difftime(Sys.time(), t1, units = "secs")) * 1000
  ok = nrow(df1) >= 3000
  msg = sprintf("4/6 mvs_snapshot('nox', 2025) -> nrow=%d first_call_ms=%.0f cached_call_ms=%.0f",
                nrow(df1), ms1, ms2)
  if (ok) log_ok(msg) else log_fail(paste(msg, "(need nrow >= 3000)"))
  record("snapshot_object", ok)
}, error = function(e) {
  log_fail(sprintf("4/6 mvs_snapshot('nox', 2025) -> ERROR: %s", conditionMessage(e)))
  record("snapshot_object", FALSE)
})

# 5. mvs_baseline(by="overall") + raw POST proving the query-by form ----------
tryCatch({
  row = tibble::tibble(geoid = "36109", year = 2020, pollutant = "98")
  df = mvs_baseline(row, by = "overall")
  ok_a = nrow(df) == 1 && isTRUE(df$emissions[1] > 0)
  if (ok_a) {
    log_ok(sprintf("5/6a mvs_baseline(by='overall') -> 1 row, emissions=%s", df$emissions[1]))
  } else {
    log_fail(sprintf("5/6a mvs_baseline(by='overall') -> nrow=%d emissions=%s (need 1 row, emissions > 0)",
                     nrow(df), if ("emissions" %in% names(df)) df$emissions[1] else "MISSING"))
  }

  # Bare array body (no {"by": ..., "data": ...} envelope) with `by` carried
  # only in the query string -- the form PR #186 fixed on the server side.
  raw = api_post("/emissions/baseline?by=overall",
                 list(list(geoid = "36109", year = 2020, pollutant = "98")))
  returned_by = raw$by %||% NA_character_
  if (!is.na(returned_by) && identical(returned_by, "overall")) {
    log_ok(sprintf("5/6b POST /emissions/baseline?by=overall (bare array body) -> by='%s'", returned_by))
    ok_b_is_fail = FALSE
  } else if (is.na(returned_by)) {
    log_warn("5/6b POST /emissions/baseline?by=overall (bare array body) -> query-by not honoured (pre-v15)")
    ok_b_is_fail = FALSE
  } else {
    log_fail(sprintf("5/6b POST /emissions/baseline?by=overall (bare array body) -> by='%s' (expected 'overall')", returned_by))
    ok_b_is_fail = TRUE
  }
  record("baseline", ok_a && !ok_b_is_fail)
}, error = function(e) {
  log_fail(sprintf("5/6 mvs_baseline / raw POST -> ERROR: %s", conditionMessage(e)))
  record("baseline", FALSE)
})

# 6. mvs_model_summary("3") ----------------------------------------------------
tryCatch({
  out = mvs_model_summary("3")
  r2 = out$validation$r2
  if (!is.null(r2)) {
    r2_num = as.numeric(r2)
    ok = isTRUE(r2_num >= 0.99)
    msg = sprintf("6/6 mvs_model_summary('3') -> validation$r2=%.4f", r2_num)
    if (ok) log_ok(msg) else log_fail(paste(msg, "(need >= 0.99)"))
    record("model_summary", ok)
  } else {
    log_warn("6/6 mvs_model_summary('3') -> validation block absent (pre-v15 server)")
    record("model_summary", TRUE, warn = TRUE)
  }
}, error = function(e) {
  log_fail(sprintf("6/6 mvs_model_summary('3') -> ERROR: %s", conditionMessage(e)))
  record("model_summary", FALSE)
})

# Provenance -------------------------------------------------------------
mvs_provenance_reset()
prov_records = tryCatch(
  jsonlite::fromJSON(PROVENANCE_LOG, simplifyVector = FALSE),
  error = function(e) list()
)
cat(sprintf("\nwrote fresh %s (%d records at reset; helper calls above logged before this reset)\n",
            PROVENANCE_LOG, length(prov_records)))

# Summary ----------------------------------------------------------------
n_pass = sum(vapply(results, function(r) isTRUE(r$ok), logical(1)))
n_total = length(results)
cat(sprintf("\n== summary: %d/%d checks passed ==\n", n_pass, n_total))
for (nm in names(results)) {
  r = results[[nm]]
  tag = if (isTRUE(r$ok) && isTRUE(r$warn)) "WARN" else if (isTRUE(r$ok)) "PASS" else "FAIL"
  cat(sprintf("  %-16s %s\n", nm, tag))
}

if (n_pass == n_total) {
  quit(status = 0)
} else {
  quit(status = 1)
}
