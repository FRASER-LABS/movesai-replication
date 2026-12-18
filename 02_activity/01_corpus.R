#!/usr/bin/env Rscript
# 01_corpus.R -- fetch and probe the MOVES county objects (Supabase Storage, private bucket `granddata`).
#
# Usage (no absolute paths live in this file; everything comes from arguments or env vars):
#   Rscript 01_corpus.R --probe <geoid> --env-file <path to .env> --scratch <dir>
#                       [--v3-parquet <data1_v3.parquet>] [--v3-manifest <data1_v3_manifest.csv>]
#                       [--template <activity_template.csv>] [--out <run dir>]
#   Rscript 01_corpus.R --build|--finalize ...   (see the notes above build_corpus)
#   Rscript 01_corpus.R --from-archive <activity_corpus.parquet>
#                                                (public route: check the deposited corpus file, no download and no key; see from_archive)
#   Rscript 01_corpus.R --apply-rules            (re-apply corpus rules to data/activity_corpus.parquet; see apply_rules)
#
# The env file is read with readRenviron() and never printed. The key is sent only as
# `Authorization: Bearer` + `apikey` headers on HTTPS GET requests to the storage host. GET only.
# Error messages carry the URL and status code, never headers.
#
# Reads follow catdashboard platform/shared/r/db_duckdb.R: LATEST?t=<ms> -> MANIFEST-<sha8>.tsv ->
# detail/<geoid>.parquet, all on the /storage/v1/object/authenticated/ endpoint.

suppressPackageStartupMessages({ library(curl); library(jsonlite); library(digest); library(DBI); library(duckdb) })

# ---- arguments ---------------------------------------------------------------------------
parse_args = function(a) {
  out = list(); i = 1
  while (i <= length(a)) {
    if (startsWith(a[i], "--")) {
      k = sub("^--", "", a[i])
      if (i < length(a) && !startsWith(a[i + 1], "--")) { out[[k]] = a[i + 1]; i = i + 2 } else { out[[k]] = TRUE; i = i + 1 }
    } else i = i + 1
  }
  out
}

# ---- storage access ----------------------------------------------------------------------
# Key lookup order matches the platform: CATPLATFORM_STORAGE_KEY, CAT_SUPABASE_KEY, CAT_SUPABASE_SERVICE_ROLE_KEY.
storage_key = function() {
  for (n in c("CATPLATFORM_STORAGE_KEY", "CAT_SUPABASE_KEY", "CAT_SUPABASE_SERVICE_ROLE_KEY")) {
    v = Sys.getenv(n, ""); if (nzchar(v)) return(v)
  }
  ""
}

# Base URL ending in `/granddata/` on the authenticated endpoint.
storage_base = function() {
  b = Sys.getenv("CATPLATFORM_STORAGE_BASE", "")
  if (!nzchar(b)) {
    m = Sys.getenv("CATPLATFORM_MANIFEST", "")
    if (nzchar(m)) b = sub("/[^/]*$", "/", sub("/storage/v1/object/public/", "/storage/v1/object/authenticated/", m, fixed = TRUE))
  }
  if (!nzchar(b)) {
    u = Sys.getenv("CAT_SUPABASE_URL", "")
    if (nzchar(u)) b = paste0(sub("/+$", "", u), "/storage/v1/object/authenticated/granddata/")
  }
  if (!nzchar(b)) stop("no storage base URL found in the env file (checked three variable names)")
  b = sub("/storage/v1/object/public/", "/storage/v1/object/authenticated/", b, fixed = TRUE)
  if (!grepl("/$", b)) b = paste0(b, "/")
  b
}

new_handle_auth = function(key) {
  h = new_handle(httpget = TRUE)   # GET only
  handle_setheaders(h, Authorization = paste("Bearer", key), apikey = key)
  h
}

# GET a small text object into memory.
fetch_text = function(url, key) {
  r = curl_fetch_memory(url, handle = new_handle_auth(key))
  if (r$status_code >= 400L) stop(sprintf("HTTP %d reading %s", r$status_code, sub("\\?.*$", "", url)))
  rawToChar(r$content)
}

# GET an object to disk (streamed).
fetch_file = function(url, dest, key) {
  r = curl_fetch_disk(url, dest, handle = new_handle_auth(key))
  if (r$status_code >= 400L) { unlink(dest); stop(sprintf("HTTP %d reading %s", r$status_code, sub("\\?.*$", "", url))) }
  invisible(dest)
}

# ---- build mode (stub) -------------------------------------------------------------------
# STUB, S2: build the county-year corpus from the pinned manifest (name + sha256 written into
# config/base.yml, LATEST never followed again), one detail/<geoid>.parquet per county in the fixed
# county-year list, applying the rules recorded in runs/probe_36109/card.md. Not implemented here.
#
# --build  : per-county pull. One GET per detail object (curl pool, a few downloads ahead), sha256 checked
#            against the pinned manifest, read locally with DuckDB, written to data/corpus/<geoid>.parquet,
#            download deleted at once. Resumable: geoids marked "ok" in data/corpus/_progress.csv are skipped.
#            Needs --env-file <.env> (never printed), --scratch <dir>, MOVESAI_V3_MANIFEST (county-year list),
#            and the pinned manifest copy (--manifest-file, default <scratch>/<manifest_name>).
#            Options: --timeout-min 90, --limit N (test), --ahead 4, --pace 0.2.
# --finalize: combine data/corpus/*.parquet -> data/activity_corpus.parquet, data/MANIFEST.csv,
#            data/CORPUS_SHA256.txt, runs/corpus_build/{card.md,compare_v3.csv} (needs MOVESAI_V3_PARQUET).
root_dir = function() {
  f = sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
  if (length(f)) dirname(normalizePath(f[1], winslash = "/")) else "."
}
read_pin = function(root) {
  y = readLines(file.path(root, "config", "base.yml"), warn = FALSE)
  g = function(k) trimws(sub("#.*$", "", sub(paste0("^\\s*", k, ":\\s*"), "", grep(paste0("^\\s*", k, ":"), y, value = TRUE)[1])))
  list(name = g("manifest_name"), sha = g("manifest_sha256"), prefix = g("object_prefix"))
}
pad5 = function(x) formatC(as.integer(x), width = 5, flag = "0")
log_line = function(...) cat(format(Sys.time(), "%H:%M:%S"), sprintf(...), "\n", sep = " ")
dq = function(p) gsub("\\\\", "/", p)

# Corpus rule fuel_regclass_swap = unswap_where_fueltype_gt_9 (base.yml; 2026-12-11): some county objects
# store fueltype and regclass in each other's columns (fueltype 10-49, regclass 1-9). Per row: if fueltype > 9
# and regclass <= 9, swap the two values. Returns the two SELECT expressions (fueltype first).
unswap_sql = function(f = "fueltype", r = "regclass") c(
  sprintf("CASE WHEN %s > 9 AND %s <= 9 THEN %s ELSE %s END", f, r, r, f),
  sprintf("CASE WHEN %s > 9 AND %s <= 9 THEN %s ELSE %s END", f, r, f, r))

# Per-county transform: by = 1, pollutant 98, years in the county's list; road type 1 takes the class's
# vehicles from road types 2-5 and vmt 0 (card.md rule 2); fuel/class unswap before anything else (rule 3).
county_sql = function(pq, geoid, years) sprintf(paste(
  "COPY (WITH d AS (SELECT year, sourcetype,", unswap_sql()[1], "AS fueltype,", unswap_sql()[2], "AS regclass,",
  " roadtype, vehicles, vmt FROM read_parquet('%s')",
  " WHERE \"by\"=1 AND pollutant=98 AND year IN (%s)),",
  "cv AS (SELECT year, sourcetype, fueltype, regclass, max(vehicles) AS cveh FROM d WHERE roadtype>1 GROUP BY 1,2,3,4)",
  "SELECT '%s' AS geoid, d.year::SMALLINT AS year, d.sourcetype::TINYINT AS sourcetype, d.fueltype::TINYINT AS fueltype,",
  " d.regclass::TINYINT AS regclass, d.roadtype::TINYINT AS roadtype,",
  " CASE WHEN d.roadtype=1 THEN coalesce(cv.cveh,0) ELSE d.vehicles END::DOUBLE AS vehicles,",
  " CASE WHEN d.roadtype=1 THEN 0 ELSE d.vmt END::DOUBLE AS vmt",
  " FROM d LEFT JOIN cv USING (year, sourcetype, fueltype, regclass)) TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)"),
  dq(pq), paste(years, collapse = ","), geoid, "%OUT%")

process_county = function(geoid, pq, out, years, expect_sha) {
  t0 = Sys.time()
  sha = tolower(digest(pq, algo = "sha256", file = TRUE))
  if (!identical(sha, tolower(expect_sha))) return(list(status = "sha_mismatch", rows = NA, found = NA, missing = NA, sha_ok = FALSE))
  con = dbConnect(duckdb(), dbdir = ":memory:"); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  dbExecute(con, "SET threads=2"); dbExecute(con, "SET memory_limit='2GB'")
  dbExecute(con, sub("%OUT%", dq(out), county_sql(pq, geoid, years), fixed = TRUE))
  s = dbGetQuery(con, sprintf("SELECT count(*) AS n, count(DISTINCT year) AS y FROM read_parquet('%s')", dq(out)))
  list(status = "ok", rows = s$n, found = s$y, missing = length(years) - s$y, sha_ok = TRUE)
}

build_corpus = function(args) {
  root = root_dir(); pin = read_pin(root)
  scratch = args$scratch; dir.create(scratch, recursive = TRUE, showWarnings = FALSE)
  mf = if (!is.null(args$`manifest-file`)) args$`manifest-file` else file.path(scratch, pin$name)
  msha = tolower(digest(mf, algo = "sha256", file = TRUE))
  if (!identical(msha, tolower(pin$sha)) || basename(mf) != pin$name) stop("pinned manifest check failed (name or sha256 differs from base.yml); refusing to run")
  man = read.delim(mf, sep = "\t", colClasses = "character", check.names = FALSE)
  det = man[grepl("^detail/", man$object), ]; det$geoid = sub("\\.parquet$", "", sub("^detail/", "", det$object))
  vm = read.csv(Sys.getenv("MOVESAI_V3_MANIFEST"), colClasses = "character")
  vm$geoid = pad5(vm$geoid); yrs = split(as.integer(vm$year), vm$geoid)
  geoids = sort(names(yrs))
  if (!is.null(args$limit)) geoids = head(geoids, as.integer(args$limit))
  corp = file.path(root, "data", "corpus"); dir.create(corp, recursive = TRUE, showWarnings = FALSE)
  prog = file.path(corp, "_progress.csv")
  if (!file.exists(prog)) writeLines("geoid,rows,years_found,years_missing,bytes,sha_ok,secs,status", prog)
  done = function() { p = read.csv(prog, colClasses = c(geoid = "character")); p$geoid[p$status == "ok"] }
  readRenviron(args$`env-file`); key = storage_key(); base = storage_base()
  if (!nzchar(key)) stop("no storage key found in the env file")
  log_line("build start: %d geoids in list, manifest %s verified, host %s", length(geoids), pin$name, sub("^(https://[^/]+)/.*$", "\\1", base))
  unlink(list.files(scratch, pattern = "^dl_.*\\.parquet$", full.names = TRUE))
  deadline = Sys.time() + 60 * as.numeric(if (!is.null(args$`timeout-min`)) args$`timeout-min` else 90)
  ahead = as.integer(if (!is.null(args$ahead)) args$ahead else 4); pace = as.numeric(if (!is.null(args$pace)) args$pace else 0.2)
  pool = new_pool(total_con = ahead, host_con = ahead)
  st = new.env()   # geoid -> HTTP status (integer) or "err:<msg>"
  queue = function(g) {
    h = new_handle(httpget = TRUE); handle_setopt(h, url = paste0(base, pin$prefix, g, ".parquet"))
    handle_setheaders(h, Authorization = paste("Bearer", key), apikey = key)
    dest = file.path(scratch, paste0("dl_", g, ".parquet")); unlink(dest)
    multi_add(h, data = dest, pool = pool,
              done = function(res) assign(g, as.character(res$status_code), envir = st),
              fail = function(msg) assign(g, paste0("err:", substr(gsub("https?://\\S+", "<url>", msg), 1, 80)), envir = st))
    Sys.sleep(pace)
  }
  attempt = function(todo, label) {
    consec = 0L; n_done = 0L; t_start = Sys.time(); queued = character()
    for (i in seq_along(todo)) {
      if (Sys.time() > deadline) { log_line("timeout reached; stopping (resume with the same command)"); return(invisible(FALSE)) }
      while (length(queued) < ahead && length(queued) + n_done < length(todo)) {
        nxt = todo[n_done + length(queued) + 1]; rm(list = intersect(nxt, ls(st)), envir = st); queue(nxt); queued = c(queued, nxt)
      }
      g = todo[i]; queued = setdiff(queued, g); t0 = Sys.time()
      while (!exists(g, envir = st, inherits = FALSE)) multi_run(timeout = 0.5, pool = pool)
      dest = file.path(scratch, paste0("dl_", g, ".parquet")); code = get(g, envir = st)
      r = tryCatch({
        if (!identical(code, "200")) list(status = paste0("http_", code), rows = NA, found = NA, missing = NA, sha_ok = NA)
        else process_county(g, dest, file.path(corp, paste0(g, ".parquet")), sort(unique(yrs[[g]])), det$sha256[det$geoid == g])
      }, error = function(e) list(status = paste0("error:", substr(conditionMessage(e), 1, 80)), rows = NA, found = NA, missing = NA, sha_ok = NA))
      bytes = if (file.exists(dest)) file.size(dest) else NA; unlink(dest)
      write.table(data.frame(geoid = g, rows = r$rows, years_found = r$found, years_missing = r$missing, bytes = bytes, sha_ok = r$sha_ok,
                             secs = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 2), status = r$status),
                  prog, append = TRUE, sep = ",", row.names = FALSE, col.names = FALSE)
      consec = if (r$status == "ok") 0L else consec + 1L; n_done = n_done + 1L
      if (r$status != "ok") log_line("%s %s FAILED: %s", label, g, r$status)
      if (n_done %% 25 == 0) log_line("%s: %d/%d, %.1f counties/min", label, n_done, length(todo), n_done / as.numeric(difftime(Sys.time(), t_start, units = "mins")))
      if (consec > 20) { log_line("more than 20 consecutive failures; stopping"); return(invisible(FALSE)) }
    }
    invisible(TRUE)
  }
  todo = setdiff(geoids, done())
  nm = setdiff(todo, det$geoid)
  if (length(nm)) { for (g in nm) write.table(data.frame(g, NA, NA, NA, NA, NA, 0, "not_in_manifest"), prog, append = TRUE, sep = ",", row.names = FALSE, col.names = FALSE); todo = setdiff(todo, nm) }
  log_line("to do: %d (already ok: %d, not in manifest: %d)", length(todo), length(done()), length(nm))
  if (isTRUE(attempt(todo, "pass1"))) {
    p = read.csv(prog, colClasses = c(geoid = "character")); last = p[!duplicated(p$geoid, fromLast = TRUE), ]
    fails = intersect(last$geoid[last$status != "ok" & last$status != "not_in_manifest"], geoids)
    if (length(fails)) { log_line("retrying %d failed once", length(fails)); attempt(fails, "retry") }
  }
  p = read.csv(prog, colClasses = c(geoid = "character")); last = p[!duplicated(p$geoid, fromLast = TRUE), ]
  log_line("build end: ok %d, not ok %d of %d", sum(last$status == "ok"), sum(last$status != "ok"), length(geoids))
  invisible(NULL)
}

# ---- finalize mode -----------------------------------------------------------------------
finalize_corpus = function(args) {
  root = root_dir(); pin = read_pin(root); scratch = args$scratch
  corp = file.path(root, "data", "corpus"); dd = file.path(root, "data")
  rd = file.path(root, "runs", "corpus_build"); dir.create(rd, recursive = TRUE, showWarnings = FALSE)
  p = read.csv(file.path(corp, "_progress.csv"), colClasses = c(geoid = "character"))
  last = p[!duplicated(p$geoid, fromLast = TRUE), ]; okg = sort(last$geoid[last$status == "ok"])
  files = file.path(corp, paste0(okg, ".parquet")); stopifnot(all(file.exists(files)), length(files) > 0)
  con = dbConnect(duckdb(), dbdir = ":memory:"); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  dbExecute(con, "SET threads=2"); dbExecute(con, "SET memory_limit='2GB'")
  tmpd = file.path(scratch, "duck_tmp"); dir.create(tmpd, showWarnings = FALSE); dbExecute(con, sprintf("SET temp_directory='%s'", dq(tmpd)))
  fl = paste(sprintf("'%s'", dq(files)), collapse = ",")
  out = file.path(dd, "activity_corpus.parquet")
  dbExecute(con, sprintf("COPY (SELECT * FROM read_parquet([%s])) TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)", fl, dq(out)))
  n_comb = dbGetQuery(con, sprintf("SELECT count(*) AS n FROM read_parquet('%s')", dq(out)))$n
  n_sum = sum(last$rows[last$status == "ok"]); combine_ok = identical(as.numeric(n_comb), as.numeric(n_sum))
  csha = digest(out, algo = "sha256", file = TRUE); writeLines(paste(csha, "activity_corpus.parquet"), file.path(dd, "CORPUS_SHA256.txt"))
  # per county-year manifest
  agg = dbGetQuery(con, sprintf("SELECT geoid, year::INTEGER AS year, count(*)::DOUBLE AS rows, sum(vmt) AS vmt_total, sum(vehicles) AS vehicles_total FROM read_parquet('%s') GROUP BY 1,2", dq(out)))
  man = read.delim(file.path(scratch, pin$name), sep = "\t", colClasses = "character", check.names = FALSE)
  osha = setNames(man$sha256, sub("\\.parquet$", "", sub("^detail/", "", man$object)))
  vm = read.csv(Sys.getenv("MOVESAI_V3_MANIFEST"), colClasses = "character"); vm$geoid = pad5(vm$geoid); vm$year = as.integer(vm$year)
  keep = intersect(c("geoid", "year", "gate", "exclude_from_training", "source_policy"), names(vm))
  mm = merge(vm[, keep], agg, by = c("geoid", "year"), all.x = TRUE)
  mm$source_object_sha256 = unname(osha[mm$geoid])
  st = setNames(last$status, last$geoid)
  mm$status = ifelse(!is.na(mm$rows), "ok", ifelse(mm$geoid %in% okg, "year_missing_in_object", paste0("county_", ifelse(is.na(st[mm$geoid]), "not_pulled", st[mm$geoid]))))
  mm$excluded_reasons = paste0(if ("exclude_from_training" %in% names(mm)) ifelse(mm$exclude_from_training == "1", "flagged_v3;", "") else "",
                               if ("gate" %in% names(mm)) paste0("gate=", mm$gate) else "")
  mm = mm[order(mm$geoid, mm$year), ]; write.csv(mm, file.path(dd, "MANIFEST.csv"), row.names = FALSE)
  # compare with corpus v3 (aggregates only)
  v3 = dq(Sys.getenv("MOVESAI_V3_PARQUET"))
  a3 = dbGetQuery(con, sprintf("SELECT geoid, year::INTEGER AS year, sum(vmt) AS vmt_v3, sum(vehicles) AS vehicles_v3 FROM read_parquet('%s') GROUP BY 1,2", v3))
  a3$geoid = pad5(a3$geoid)
  cmp = merge(agg[, c("geoid", "year", "vmt_total", "vehicles_total")], a3, by = c("geoid", "year"), all = TRUE)
  cmp$vmt_rel_diff = (cmp$vmt_total - cmp$vmt_v3) / ifelse(cmp$vmt_v3 == 0, NA, cmp$vmt_v3)
  cmp$vehicles_rel_diff = (cmp$vehicles_total - cmp$vehicles_v3) / ifelse(cmp$vehicles_v3 == 0, NA, cmp$vehicles_v3)
  cmp = cmp[order(cmp$geoid, cmp$year), ]; write.csv(cmp, file.path(rd, "compare_v3.csv"), row.names = FALSE)
  both = cmp[!is.na(cmp$vmt_total) & !is.na(cmp$vmt_v3), ]
  tier = function(x) sapply(c(0.001, 0.01, 0.1), function(t) sum(abs(x) <= t, na.rm = TRUE))
  fmt = function(nm, x) sprintf("- %s: within 0.1%% %d, within 1%% %d, within 10%% %d, of %d county-years compared", nm, tier(x)[1], tier(x)[2], tier(x)[3], sum(!is.na(x)))
  top = function(col) { o = both[order(-abs(both[[col]]), na.last = TRUE), ][1:min(10, nrow(both)), c("geoid", "year", col)]; paste0("  - ", o$geoid, " ", o$year, ": ", sprintf("%.4f", o[[col]]), collapse = "\n") }
  card = c("# Corpus build card", "",
    sprintf("- Built from pinned manifest `%s` (sha256 `%s`); LATEST not followed.", pin$name, pin$sha),
    sprintf("- Counties ok: %d of %d in the progress file; county-years with rows: %d of %d in the v3 list.", length(okg), nrow(last), sum(mm$status == "ok"), nrow(mm)),
    sprintf("- Combined file `data/activity_corpus.parquet`: %s rows (per-county rows sum %s; match: %s); sha256 `%s`.", format(n_comb, big.mark = ","), format(n_sum, big.mark = ","), combine_ok, csha),
    sprintf("- County-years not ok: %d (see data/MANIFEST.csv status column).", sum(mm$status != "ok")),
    "", "## Against corpus v3 (aggregate per county-year; vehicles include road type 1 as in v3)",
    fmt("VMT total", both$vmt_rel_diff), fmt("Vehicles total", both$vehicles_rel_diff),
    sprintf("- County-years only in object corpus: %d; only in v3: %d.", sum(is.na(cmp$vmt_v3)), sum(is.na(cmp$vmt_total))),
    "", "Largest VMT differences (relative, object minus v3):", top("vmt_rel_diff"), "", "Largest vehicle differences:", top("vehicles_rel_diff"))
  writeLines(card, file.path(rd, "card.md"))
  if (combine_ok && !isTRUE(args$keep)) { unlink(files); log_line("combine verified; removed %d per-county files", length(files)) }
  else log_line("per-county files kept (combine_ok=%s)", combine_ok)
  invisible(NULL)
}

# ---- apply-rules mode --------------------------------------------------------------------
# --apply-rules: apply the corpus rules (today: fuel_regclass_swap) to the existing data/activity_corpus.parquet
# without re-downloading. Writes the new file to a temp name, then renames it over the old one; updates
# data/MANIFEST.csv (column rule_unswapped), data/CORPUS_SHA256.txt and appends a section to
# runs/corpus_build/card.md (compared with corpus v3 from MOVESAI_V3_PARQUET, aggregates only).
# Options: --scratch <dir> (DuckDB temp files; default data/duck_tmp, removed after).
apply_rules = function(args) {
  root = root_dir(); dd = file.path(root, "data"); rd = file.path(root, "runs", "corpus_build")
  src = file.path(dd, "activity_corpus.parquet"); tmp = file.path(dd, "activity_corpus.parquet.tmp")
  stopifnot(file.exists(src))
  old_sha = digest(src, algo = "sha256", file = TRUE)
  con = dbConnect(duckdb(), dbdir = ":memory:"); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  dbExecute(con, "SET threads=4"); dbExecute(con, "SET memory_limit='2GB'"); dbExecute(con, "SET preserve_insertion_order=true")
  tmpd = if (!is.null(args$scratch)) file.path(args$scratch, "duck_tmp") else file.path(dd, "duck_tmp")
  dir.create(tmpd, recursive = TRUE, showWarnings = FALSE); dbExecute(con, sprintf("SET temp_directory='%s'", dq(tmpd)))
  on.exit(unlink(tmpd, recursive = TRUE), add = TRUE)
  S = sprintf("read_parquet('%s')", dq(src)); u = unswap_sql()
  n_old = dbGetQuery(con, sprintf("SELECT count(*) AS n FROM %s", S))$n
  hit = dbGetQuery(con, sprintf("SELECT geoid, year::INTEGER AS year, count(*)::DOUBLE AS rows_changed FROM %s WHERE fueltype > 9 AND regclass <= 9 GROUP BY 1,2 ORDER BY 1,2", S))
  log_line("rule unswap: %d rows in %d county-years in %d counties", sum(hit$rows_changed), nrow(hit), length(unique(hit$geoid)))
  keys = "geoid, year, sourcetype, fueltype, regclass, roadtype"
  proj = sprintf("SELECT geoid, year, sourcetype, (%s)::TINYINT AS fueltype, (%s)::TINYINT AS regclass, roadtype, vehicles, vmt FROM %s", u[1], u[2], S)
  coll = dbGetQuery(con, sprintf("SELECT count(*)::DOUBLE AS keys, coalesce(sum(n), 0)::DOUBLE AS rows FROM (SELECT %s, count(*) AS n FROM (%s) GROUP BY ALL HAVING count(*) > 1)", keys, proj))
  log_line("duplicate keys after the swap: %d keys (%d rows)", coll$keys, coll$rows)
  sel = if (coll$keys == 0) proj else sprintf(paste("SELECT geoid, year, sourcetype, fueltype, regclass, roadtype,",
    "CASE WHEN roadtype = 1 THEN max(vehicles) ELSE sum(vehicles) END AS vehicles, sum(vmt) AS vmt FROM (%s) GROUP BY ALL ORDER BY %s"), proj, keys)
  unlink(tmp)
  dbExecute(con, sprintf("COPY (%s) TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)", sel, dq(tmp)))
  T = sprintf("read_parquet('%s')", dq(tmp))
  chk = dbGetQuery(con, sprintf("SELECT count(*)::DOUBLE AS n, sum(CASE WHEN fueltype > 9 THEN 1 ELSE 0 END)::DOUBLE AS gt9, sum(vmt) AS vmt, sum(vehicles) AS veh FROM %s", T))
  chk0 = dbGetQuery(con, sprintf("SELECT sum(vmt) AS vmt, sum(vehicles) AS veh FROM %s", S))
  if (chk$gt9 != 0 || chk$n != n_old - coll$rows + coll$keys || abs(chk$vmt - chk0$vmt) > 1e-6 * chk0$vmt) { unlink(tmp); stop("apply-rules check failed; old corpus left in place") }
  # against corpus v3, cells (geoid, year, fueltype, regclass), affected county-years only, old file vs new temp file
  v3 = dq(Sys.getenv("MOVESAI_V3_PARQUET")); cmp_txt = "- MOVESAI_V3_PARQUET not set; no v3 comparison."
  if (nzchar(v3) && file.exists(v3) && nrow(hit)) {
    dbWriteTable(con, "hit", hit[, c("geoid", "year")])
    cell = function(from) sprintf("SELECT c.geoid, c.year::INTEGER AS year, fueltype::INTEGER AS f, regclass::INTEGER AS r, sum(vmt) AS vmt, sum(CASE WHEN roadtype > 1 THEN vmt END) AS vmt2 FROM %s c JOIN hit h ON c.geoid = h.geoid AND c.year::INTEGER = h.year GROUP BY 1,2,3,4", from)
    cmpq = function(from) dbGetQuery(con, sprintf(paste(
      "WITH a AS (%s), b AS (SELECT lpad(CAST(geoid AS VARCHAR), 5, '0') AS geoid, year::INTEGER AS year, fueltype::INTEGER AS f, regclass::INTEGER AS r, sum(vmt) AS vmt3",
      " FROM read_parquet('%s') WHERE lpad(CAST(geoid AS VARCHAR), 5, '0') IN (SELECT geoid FROM hit) GROUP BY 1,2,3,4),",
      "b2 AS (SELECT b.* FROM b JOIN hit h USING (geoid, year))",
      "SELECT count(*)::DOUBLE AS cells, sum(CASE WHEN a.vmt IS NOT NULL AND b2.vmt3 IS NOT NULL THEN 1 ELSE 0 END)::DOUBLE AS matched,",
      " sum(CASE WHEN abs(coalesce(a.vmt,0) - coalesce(b2.vmt3,0)) <= 1e-3 * greatest(1, abs(coalesce(b2.vmt3,0))) THEN 1 ELSE 0 END)::DOUBLE AS within_0_1pct,",
      " sum(CASE WHEN b2.vmt3 IS NULL THEN 1 ELSE 0 END)::DOUBLE AS only_corpus, sum(CASE WHEN a.vmt IS NULL THEN 1 ELSE 0 END)::DOUBLE AS only_v3",
      " FROM a FULL OUTER JOIN b2 USING (geoid, year, f, r)"), cell(from), v3))
    pre = cmpq(S); post = cmpq(T)
    f = function(lbl, x) sprintf("- %s: %d (geoid, year, fueltype, regclass) cells; in both %d; VMT within 0.1%% of v3 %d; only in corpus %d; only in v3 %d.",
                                 lbl, x$cells, x$matched, x$within_0_1pct, x$only_corpus, x$only_v3)
    cmp_txt = c(f("Before (as stored)", pre), f("After the rule", post))
  }
  if (!file.rename(tmp, src)) { unlink(tmp); stop("rename failed; old corpus left in place") }
  new_sha = digest(src, algo = "sha256", file = TRUE)
  writeLines(paste(new_sha, "activity_corpus.parquet"), file.path(dd, "CORPUS_SHA256.txt"))
  # manifest
  mp = file.path(dd, "MANIFEST.csv"); mm = read.csv(mp, colClasses = c(geoid = "character"))
  mm$rule_unswapped = paste(mm$geoid, mm$year) %in% paste(hit$geoid, hit$year)
  if (coll$keys > 0) {
    agg = dbGetQuery(con, sprintf("SELECT geoid, year::INTEGER AS year, count(*)::DOUBLE AS rows FROM %s GROUP BY 1,2", sprintf("read_parquet('%s')", dq(src))))
    i = match(paste(mm$geoid, mm$year), paste(agg$geoid, agg$year)); mm$rows[!is.na(i)] = agg$rows[i[!is.na(i)]]
  }
  write.csv(mm, mp, row.names = FALSE)
  sec = c("", sprintf("## Corpus rule applied: fuel_regclass_swap = unswap_where_fueltype_gt_9 (%s)", format(Sys.Date())),
    "Per row: if fueltype > 9 and regclass <= 9, swap the two values. Applied with `01_corpus.R --apply-rules` to the existing file; `--build` applies the same rule per county.",
    sprintf("- Counties (%d): %s.", length(unique(hit$geoid)), paste(sprintf("%s (%d years)", names(table(hit$geoid)), as.integer(table(hit$geoid))), collapse = ", ")),
    sprintf("- County-years changed: %d; rows changed: %s of %s.", nrow(hit), format(sum(hit$rows_changed), big.mark = ","), format(n_old, big.mark = ",")),
    sprintf("- Duplicate keys after the swap: %d keys (%d rows)%s.", coll$keys, coll$rows, if (coll$keys) "; summed (road type 1 vehicles: max)" else "; none to sum"),
    sprintf("- Rows after: %s; rows with fueltype > 9 after: %d; VMT and vehicle totals unchanged.", format(chk$n, big.mark = ","), chk$gt9),
    sprintf("- sha256 old `%s`; new `%s`.", old_sha, new_sha),
    "- Against corpus v3 (v3 has no fueltype > 9 rows), affected county-years only, cell VMT summed over source and road types:", cmp_txt,
    "- data/MANIFEST.csv: new column rule_unswapped (TRUE for the county-years above). Leaderboard rows built on the old sha are superseded.")
  cat(paste(sec, collapse = "\n"), "\n", file = file.path(rd, "card.md"), append = TRUE)
  # pin the new sha in base.yml
  by = file.path(root, "config", "base.yml"); y = readLines(by, warn = FALSE)
  y = sub("^(\\s*corpus_sha:\\s*)\\S+", paste0("\\1", new_sha), y); writeLines(y, by)
  log_line("apply-rules done: new sha %s", new_sha)
  invisible(list(hit = hit, coll = coll, old_sha = old_sha, new_sha = new_sha))
}

# ---- from-archive mode ------------------------------------------------------------------
# --from-archive <file>: the public route to step 01. Reads the deposited corpus file (activity_corpus.parquet), checks
# its sha256 against the value pinned in config/base.yml (corpus.corpus_sha), counts its rows, and puts a copy where the
# later steps read it (data/activity_corpus.parquet, plus data/CORPUS_SHA256.txt), unless it is already there. Nothing is
# downloaded and no key is read. A file whose sha256 differs from the pin stops with a message and installs nothing.
EXPECTED_CORPUS_ROWS = 29918106
from_archive = function(args) {
  f = args$`from-archive`
  if (!is.character(f) || !file.exists(f)) stop("--from-archive needs the path of the deposited activity_corpus.parquet (file not found: ", as.character(f), ")")
  root = root_dir(); pin = read_pin(root)
  want = tolower(as.character(yaml::read_yaml(file.path(root, "config", "base.yml"))$corpus$corpus_sha))
  got = digest(f, algo = "sha256", file = TRUE)
  cat("sha256:", got, "\n")
  if (!identical(got, want)) stop("sha256 does not match the pinned corpus (", want, "); this is not the deposited file")
  con = dbConnect(duckdb(), dbdir = ":memory:"); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  dbExecute(con, "SET threads=2")
  n = dbGetQuery(con, sprintf("SELECT count(*)::DOUBLE AS n FROM read_parquet('%s')", dq(normalizePath(f, winslash = "/"))))$n
  cat("rows:", format(n, big.mark = ","), "\n")
  if (n != EXPECTED_CORPUS_ROWS) stop("row count ", n, " differs from the expected ", EXPECTED_CORPUS_ROWS)
  dd = file.path(root, "data"); dir.create(dd, recursive = TRUE, showWarnings = FALSE)
  dest = file.path(dd, "activity_corpus.parquet")
  if (!file.exists(dest) || !identical(normalizePath(dest, winslash = "/"), normalizePath(f, winslash = "/"))) {
    if (!file.exists(dest) || !identical(digest(dest, algo = "sha256", file = TRUE), got)) file.copy(f, dest, overwrite = TRUE)
  }
  writeLines(paste(got, "activity_corpus.parquet"), file.path(dd, "CORPUS_SHA256.txt"))
  cat("corpus ok; later steps read", sub(paste0("^", root, "/?"), "", normalizePath(dest, winslash = "/")), "\n")
  invisible(list(sha256 = got, rows = n))
}

# ---- probe mode --------------------------------------------------------------------------
sq = function(con, sql) dbGetQuery(con, sql)

probe = function(args) {
  geoid = sprintf("%05s", args$probe); geoid = gsub(" ", "0", geoid)
  scratch = args$scratch; dir.create(scratch, recursive = TRUE, showWarnings = FALSE)
  out = if (!is.null(args$out)) args$out else file.path("runs", paste0("probe_", geoid))
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  readRenviron(args$`env-file`)
  key = storage_key(); cat("key present:", nzchar(key), "\n")
  base = storage_base(); cat("storage host:", sub("^(https://[^/]+)/.*$", "\\1", base), "\n")

  # (1) LATEST once, then the manifest
  latest = trimws(fetch_text(paste0(base, "LATEST?t=", format(round(as.numeric(Sys.time()) * 1000), scientific = FALSE)), key))
  stopifnot(grepl("^MANIFEST-[0-9a-f]{8}\\.tsv$", latest))
  man_path = file.path(scratch, latest)
  fetch_file(paste0(base, latest), man_path, key)
  man_sha = digest(man_path, algo = "sha256", file = TRUE)
  man = read.delim(man_path, sep = "\t", colClasses = "character", check.names = FALSE)
  man$bytes = as.numeric(man$bytes)
  cat("manifest:", latest, "rows:", nrow(man), "\n")

  # manifest totals (detail objects only)
  det = man[grepl("^detail/", man$object), ]
  det$geoid = sub("\\.parquet$", "", sub("^detail/", "", det$object))
  v3m = if (!is.null(args$`v3-manifest`)) {
    x = read.csv(args$`v3-manifest`, colClasses = "character")[, c("geoid", "year")]
    x$geoid = sprintf("%05d", as.integer(x$geoid)); x
  } else NULL
  v3_geoids = if (!is.null(v3m)) unique(v3m$geoid) else character()
  man_tot = list(n_objects_all = nrow(man), n_detail = nrow(det), detail_bytes = sum(det$bytes),
                 detail_bytes_gb = round(sum(det$bytes) / 1e9, 3),
                 n_detail_in_v3 = sum(det$geoid %in% v3_geoids), detail_bytes_in_v3 = sum(det$bytes[det$geoid %in% v3_geoids]),
                 n_v3_geoids = length(v3_geoids), v3_geoids_missing_in_manifest = sum(!v3_geoids %in% det$geoid),
                 manifest_columns = names(man))

  # (2) the county object, verified against the manifest
  row = det[det$geoid == geoid, ]; stopifnot(nrow(row) == 1)
  pq = file.path(scratch, paste0("detail_", geoid, ".parquet"))
  fetch_file(paste0(base, row$object), pq, key)
  sha = digest(pq, algo = "sha256", file = TRUE)
  sha_ok = identical(tolower(sha), tolower(row$sha256))
  cat("object bytes:", file.size(pq), "manifest bytes:", row$bytes, "sha256 ok:", sha_ok, "\n")
  if (!sha_ok) stop("sha256 mismatch against the manifest")

  # (3) read locally with DuckDB
  con = dbConnect(duckdb(), dbdir = ":memory:")
  on.exit({ dbDisconnect(con, shutdown = TRUE); unlink(pq) }, add = TRUE)
  dbExecute(con, "SET threads=2"); dbExecute(con, "SET memory_limit='2GB'")
  dbExecute(con, sprintf("CREATE VIEW d AS SELECT * FROM read_parquet('%s')", gsub("\\\\", "/", pq)))

  res = list(geoid = geoid, manifest_name = latest, manifest_sha256 = man_sha, object_bytes = file.size(pq),
             object_sha256 = sha, object_sha256_matches_manifest = sha_ok, manifest_totals = man_tot)
  res$schema = sq(con, "DESCRIBE d")[, c("column_name", "column_type")]
  res$rows_by_code = sq(con, "SELECT \"by\", count(*) AS n FROM d GROUP BY 1 ORDER BY 1")
  res$rows_by_year = sq(con, "SELECT year, count(*) AS n FROM d GROUP BY 1 ORDER BY 1")
  res$rows_total = sq(con, "SELECT count(*) AS n FROM d")$n

  # (b) by = 1: activity identical across pollutant rows of one key?
  res$b_pollutants = sq(con, "SELECT pollutant, count(*) AS n FROM d WHERE \"by\"=1 GROUP BY 1 ORDER BY 1")
  key_cols = "year, sourcetype, fueltype, regclass, roadtype"
  res$b_activity_varies = sq(con, sprintf(paste(
    "SELECT count(*) AS keys, sum(CASE WHEN nv>1 THEN 1 ELSE 0 END) AS keys_vehicles_vary,",
    "sum(CASE WHEN nm>1 THEN 1 ELSE 0 END) AS keys_vmt_vary, max(npoll) AS max_pollutants, min(npoll) AS min_pollutants FROM",
    "(SELECT %s, count(DISTINCT vehicles) AS nv, count(DISTINCT vmt) AS nm, count(DISTINCT pollutant) AS npoll",
    " FROM d WHERE \"by\"=1 GROUP BY %s)"), key_cols, key_cols))
  res$b_pollutant98_rows = sq(con, "SELECT count(*) AS n, count(DISTINCT year) AS years FROM d WHERE \"by\"=1 AND pollutant=98")
  # keys with no pollutant-98 row, and keys whose max over pollutants differs from the 98 row
  res$b_keys_without_98 = sq(con, sprintf(paste(
    "SELECT count(*) AS keys_without_98 FROM (SELECT %s FROM d WHERE \"by\"=1 GROUP BY %s HAVING sum(CASE WHEN pollutant=98 THEN 1 ELSE 0 END)=0)"),
    key_cols, key_cols))

  # (c) road type 1
  res$c_rt1 = sq(con, paste(
    "SELECT roadtype, count(*) AS n, sum(CASE WHEN vehicles=0 THEN 1 ELSE 0 END) AS veh_zero,",
    "sum(CASE WHEN vehicles>0 THEN 1 ELSE 0 END) AS veh_pos, sum(CASE WHEN vmt=0 THEN 1 ELSE 0 END) AS vmt_zero,",
    "sum(CASE WHEN vmt>0 THEN 1 ELSE 0 END) AS vmt_pos FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1 ORDER BY 1"))
  res$c_vehicles_const_across_roads = sq(con, paste(
    "SELECT count(*) AS classes, sum(CASE WHEN nveh>1 THEN 1 ELSE 0 END) AS classes_vehicles_vary,",
    "sum(CASE WHEN nveh_nonrt1>1 THEN 1 ELSE 0 END) AS classes_vary_excluding_rt1 FROM",
    "(SELECT year, sourcetype, fueltype, regclass, count(DISTINCT vehicles) AS nveh,",
    " count(DISTINCT CASE WHEN roadtype<>1 THEN vehicles END) AS nveh_nonrt1",
    " FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1,2,3,4)"))
  res$c_rt1_vs_class_max = sq(con, paste(
    "SELECT count(*) AS classes_with_rt1, sum(CASE WHEN abs(r1 - mx) <= 1e-9*greatest(1,mx) THEN 1 ELSE 0 END) AS rt1_equals_max_other,",
    "sum(CASE WHEN r1 = 0 THEN 1 ELSE 0 END) AS rt1_zero FROM",
    "(SELECT year, sourcetype, fueltype, regclass, max(CASE WHEN roadtype=1 THEN vehicles END) AS r1,",
    " max(CASE WHEN roadtype<>1 THEN vehicles END) AS mx FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1,2,3,4) WHERE r1 IS NOT NULL"))

  # (d) fuel / class ranges
  res$d_fueltype = sq(con, "SELECT fueltype, count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1 ORDER BY 1")
  res$d_regclass = sq(con, "SELECT regclass, count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1 ORDER BY 1")
  res$d_sourcetype = sq(con, "SELECT sourcetype, count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1 ORDER BY 1")
  res$d_roadtype = sq(con, "SELECT roadtype, count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 GROUP BY 1 ORDER BY 1")
  res$d_fuel_gt9 = sq(con, "SELECT count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 AND fueltype>9")

  # (e) combinations per year vs the 446-row template
  if (!is.null(args$template)) {
    tp = read.csv(args$template); dbWriteTable(con, "tmpl", tp)
    res$e_template_rows = nrow(tp)
    res$e_combos_by_year = sq(con, paste(
      "WITH c AS (SELECT DISTINCT year, sourcetype, fueltype, regclass, roadtype FROM d WHERE \"by\"=1 AND pollutant=98)",
      "SELECT c.year, count(*) AS combos, sum(CASE WHEN t.sourcetype IS NOT NULL THEN 1 ELSE 0 END) AS in_template,",
      "sum(CASE WHEN t.sourcetype IS NULL THEN 1 ELSE 0 END) AS not_in_template FROM c LEFT JOIN tmpl t USING (sourcetype, fueltype, regclass, roadtype)",
      "GROUP BY 1 ORDER BY 1"))
    res$e_template_missing_by_year = sq(con, paste(
      "WITH c AS (SELECT DISTINCT year, sourcetype, fueltype, regclass, roadtype FROM d WHERE \"by\"=1 AND pollutant=98),",
      "y AS (SELECT DISTINCT year FROM c), g AS (SELECT y.year, t.* FROM y CROSS JOIN tmpl t)",
      "SELECT g.year, count(*) AS template_rows_absent FROM g LEFT JOIN c USING (year, sourcetype, fueltype, regclass, roadtype)",
      "WHERE c.sourcetype IS NULL GROUP BY 1 ORDER BY 1"))
  }

  # (f) diff against corpus v3
  if (!is.null(args$`v3-parquet`)) {
    v3 = gsub("\\\\", "/", args$`v3-parquet`)
    res$f_v3_schema = sq(con, sprintf("DESCRIBE SELECT * FROM read_parquet('%s')", v3))[, c("column_name", "column_type")]
    dbExecute(con, sprintf("CREATE VIEW v3 AS SELECT * FROM read_parquet('%s') WHERE geoid = '%s'", v3, geoid))
    res$f_v3_rows = sq(con, "SELECT count(*) AS n FROM v3")$n
    res$v3_cols = names(sq(con, "SELECT * FROM v3 LIMIT 1"))
    # corpus object side: by=1, pollutant 98 (the v3 key grain)
    dbExecute(con, "CREATE VIEW o AS SELECT year, sourcetype, fueltype, regclass, roadtype, vehicles AS veh, vmt FROM d WHERE \"by\"=1 AND pollutant=98")
    dbExecute(con, "CREATE VIEW m AS SELECT * FROM o FULL OUTER JOIN (SELECT year AS y3, sourcetype AS s3, fueltype AS f3, regclass AS r3, roadtype AS rt3, vehicles AS veh3, vmt AS vmt3, exclude_from_training AS excl FROM v3) ON year=y3 AND sourcetype=s3 AND fueltype=f3 AND regclass=r3 AND roadtype=rt3")
    res$f_sides = sq(con, "SELECT sum(CASE WHEN y3 IS NULL THEN 1 ELSE 0 END) AS only_object, sum(CASE WHEN year IS NULL THEN 1 ELSE 0 END) AS only_v3, sum(CASE WHEN y3 IS NOT NULL AND year IS NOT NULL THEN 1 ELSE 0 END) AS matched FROM m")
    res$f_only_side_roadtype = sq(con, "SELECT CASE WHEN y3 IS NULL THEN 'object' ELSE 'v3' END AS side, coalesce(roadtype, rt3) AS roadtype, count(*) AS n FROM m WHERE y3 IS NULL OR year IS NULL GROUP BY 1,2 ORDER BY 1,2")
    res$f_only_side_year = sq(con, "SELECT coalesce(year, y3) AS year, sum(CASE WHEN y3 IS NULL THEN 1 ELSE 0 END) AS only_object, sum(CASE WHEN year IS NULL THEN 1 ELSE 0 END) AS only_v3 FROM m GROUP BY 1 HAVING only_object>0 OR only_v3>0 ORDER BY 1")
    res$f_rel_diff_by_year = sq(con, paste(
      "SELECT year, count(*) AS n, max(abs(vmt-vmt3)/nullif(vmt3,0)) AS vmt_max_rel, median(abs(vmt-vmt3)/nullif(vmt3,0)) AS vmt_med_rel,",
      "max(abs(veh-veh3)/nullif(veh3,0)) AS veh_max_rel, median(abs(veh-veh3)/nullif(veh3,0)) AS veh_med_rel,",
      "sum(CASE WHEN vmt IS DISTINCT FROM vmt3 THEN 1 ELSE 0 END) AS n_vmt_differ, sum(CASE WHEN veh IS DISTINCT FROM veh3 THEN 1 ELSE 0 END) AS n_veh_differ",
      "FROM m WHERE y3 IS NOT NULL AND year IS NOT NULL AND roadtype>1 GROUP BY 1 ORDER BY 1"))
    res$f_matched_null_pattern = sq(con, "SELECT roadtype, sum(CASE WHEN veh IS NULL THEN 1 ELSE 0 END) AS obj_veh_null, sum(CASE WHEN veh3 IS NULL THEN 1 ELSE 0 END) AS v3_veh_null, sum(CASE WHEN vmt IS NULL THEN 1 ELSE 0 END) AS obj_vmt_null, sum(CASE WHEN vmt3 IS NULL THEN 1 ELSE 0 END) AS v3_vmt_null, sum(CASE WHEN veh3 > 0 THEN 1 ELSE 0 END) AS v3_veh_pos FROM m WHERE y3 IS NOT NULL AND year IS NOT NULL GROUP BY 1 ORDER BY 1")
    res$f_totals_by_year = sq(con, "SELECT coalesce(year,y3) AS year, sum(vmt) AS vmt_obj, sum(vmt3) AS vmt_v3, sum(CASE WHEN roadtype=1 THEN NULL ELSE veh END) AS veh_obj_rt2_5_sum, sum(veh3) AS veh_v3_all_rt FROM m GROUP BY 1 ORDER BY 1")
    # fuel/class swap check: compare object's fuel x class mix with v3's for matched sourcetype/year
    res$f_fuelclass_mix = sq(con, paste(
      "SELECT 'object' AS side, fueltype, regclass, count(*) AS n FROM o WHERE roadtype=2 GROUP BY 2,3",
      "UNION ALL SELECT 'v3', fueltype, regclass, count(*) FROM v3 WHERE roadtype=2 GROUP BY 2,3 ORDER BY 2,3,1"))
    res$f_v3_rt1 = sq(con, "SELECT count(*) AS n, sum(CASE WHEN vehicles>0 THEN 1 ELSE 0 END) AS veh_pos, sum(CASE WHEN vmt>0 THEN 1 ELSE 0 END) AS vmt_pos FROM v3 WHERE roadtype=1")
  }
  # extra: road type 1 across pollutants, activity variation detail, template composition
  res$c_rt1_by_pollutant = sq(con, "SELECT pollutant, sum(CASE WHEN vehicles IS NOT NULL THEN 1 ELSE 0 END) AS veh_nonnull, sum(CASE WHEN vehicles>0 THEN 1 ELSE 0 END) AS veh_pos, sum(CASE WHEN vmt>0 THEN 1 ELSE 0 END) AS vmt_pos, count(*) AS n FROM d WHERE \"by\"=1 AND roadtype=1 GROUP BY 1 ORDER BY 1")
  res$b_vary_vs98 = sq(con, paste(
    "SELECT count(*) AS n_pairs, sum(CASE WHEN a.vehicles IS DISTINCT FROM p.vehicles THEN 1 ELSE 0 END) AS veh_differs,",
    "sum(CASE WHEN a.vmt IS DISTINCT FROM p.vmt THEN 1 ELSE 0 END) AS vmt_differs,",
    "max(abs(a.vmt-p.vmt)/nullif(p.vmt,0)) AS vmt_max_rel, max(abs(a.vehicles-p.vehicles)/nullif(p.vehicles,0)) AS veh_max_rel",
    "FROM (SELECT * FROM d WHERE \"by\"=1 AND pollutant<>98) a JOIN (SELECT * FROM d WHERE \"by\"=1 AND pollutant=98) p",
    "USING (year, sourcetype, fueltype, regclass, roadtype)"))
  res$b_vary_by_pollutant = sq(con, paste(
    "SELECT a.pollutant, count(*) AS n, sum(CASE WHEN a.vehicles IS DISTINCT FROM p.vehicles OR a.vmt IS DISTINCT FROM p.vmt THEN 1 ELSE 0 END) AS n_differs",
    "FROM (SELECT * FROM d WHERE \"by\"=1 AND pollutant<>98) a JOIN (SELECT * FROM d WHERE \"by\"=1 AND pollutant=98) p",
    "USING (year, sourcetype, fueltype, regclass, roadtype) GROUP BY 1 ORDER BY 1"))
  res$e_template_roadtypes = sq(con, "SELECT roadtype, count(*) AS n FROM tmpl GROUP BY 1 ORDER BY 1")
  res$e_combos_by_year_rt2_5 = sq(con, paste(
    "WITH c AS (SELECT DISTINCT year, sourcetype, fueltype, regclass, roadtype FROM d WHERE \"by\"=1 AND pollutant=98 AND roadtype>1)",
    "SELECT year, count(*) AS combos, sum(CASE WHEN t.sourcetype IS NOT NULL THEN 1 ELSE 0 END) AS in_template FROM c LEFT JOIN tmpl t USING (sourcetype, fueltype, regclass, roadtype) GROUP BY 1 ORDER BY 1"))
  res$precision = sq(con, "SELECT min(vehicles) FILTER (WHERE vehicles>0) AS min_pos_veh, quantile_cont(vehicles, 0.1) FILTER (WHERE vehicles>0) AS veh_p10, sum(CASE WHEN vehicles=0 THEN 1 ELSE 0 END) AS veh_zero, count(*) AS n FROM d WHERE \"by\"=1 AND pollutant=98 AND roadtype>1")
  res
}

# ---- main --------------------------------------------------------------------------------
# Runs when the file is the script (Rscript 01_corpus.R ...) or when runme.R starts it as step 01.
if (sys.nframe() == 0L || (basename(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])) == "runme.R" &&
                           isTRUE(commandArgs(trailingOnly = TRUE)[1] %in% c("01", "01_corpus")))) {
  args = parse_args(commandArgs(trailingOnly = TRUE))
  if (!is.null(args$`from-archive`)) {
    from_archive(args)
  } else if (!is.null(args$probe)) {
    res = probe(args)
    saveRDS(res, file.path(args$scratch, "probe_result.rds"))
    od = if (!is.null(args$out)) args$out else file.path("runs", paste0("probe_", res$geoid))
    dir.create(od, recursive = TRUE, showWarnings = FALSE)
    write(toJSON(res, auto_unbox = TRUE, digits = NA, pretty = TRUE, dataframe = "rows"), file.path(od, "probe.json"))
    cat("probe finished; result saved to scratch\n")
  } else if (!is.null(args$build)) {
    build_corpus(args)
  } else if (!is.null(args$finalize)) {
    finalize_corpus(args)
  } else if (!is.null(args$`apply-rules`)) {
    apply_rules(args)
  } else stop("usage: 01_corpus.R --from-archive <file> | --probe <geoid> | --build | --finalize | --apply-rules")
}
