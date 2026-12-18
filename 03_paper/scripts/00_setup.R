# 03_paper/scripts/00_setup.R
#
# Shared helpers for the paper scripts. Sourced by every 03_paper/scripts/*.R
# script. No side effects on source except package loads, path setup and,
# with MOVESAI_OFFLINE=1, the offline overrides at the bottom of this file.
#
# Copied from results/00_setup.R of the MOVESAI repo (commit d2b849c) with
# these changes only (exception E2 of the replication plan):
#   * paths: everything is found relative to this folder (no absolute paths);
#   * MOVESAI_OFFLINE=1, the only mode this package documents: the helpers that
#     used to call the MOVESAI service or the public results store read the
#     frozen files in 03_paper/data/ instead (see "Offline mode" at the bottom);
#   * the public results store address is the environment variable
#     MOVESAI_PUBLIC_SNAPSHOT_STORE (online mode only, never needed offline);
#   * geo_support.R and refs.json come from helpers/ and data/reference/.
# Nothing that computes a number was changed.

suppressPackageStartupMessages({
  library(httr2,    warn.conflicts = FALSE, quietly = TRUE)
  library(jsonlite, warn.conflicts = FALSE, quietly = TRUE)
  library(dplyr,    warn.conflicts = FALSE, quietly = TRUE)
  library(tidyr,    warn.conflicts = FALSE, quietly = TRUE)
  library(readr,    warn.conflicts = FALSE, quietly = TRUE)
  library(tibble,   warn.conflicts = FALSE, quietly = TRUE)
  library(purrr,    warn.conflicts = FALSE, quietly = TRUE)
})

# Paths -----------------------------------------------------------------------
# REPO_ROOT is the folder that holds 03_paper/. MOVESAI_REPO_ROOT wins if set;
# otherwise walk up from the working directory until 03_paper/scripts/00_setup.R
# is found, so the scripts run from the repo root, from 03_paper/ or from
# 03_paper/scripts/.
MOVESAI_OFFLINE = identical(Sys.getenv("MOVESAI_OFFLINE", unset = ""), "1")

REPO_ROOT = local({
  has_setup = function(d) file.exists(file.path(d, "03_paper", "scripts", "00_setup.R"))
  override = Sys.getenv("MOVESAI_REPO_ROOT", unset = "")
  if (nzchar(override) && has_setup(override)) return(normalizePath(override, winslash = "/"))
  d = normalizePath(getwd(), winslash = "/")
  repeat {
    if (has_setup(d)) return(d)
    up = dirname(d)
    if (identical(up, d)) stop("cannot find the repo root (03_paper/scripts/00_setup.R); run from inside the repo or set MOVESAI_REPO_ROOT")
    d = up
  }
})
PAPER_DIR   = file.path(REPO_ROOT, "03_paper")
SCRIPTS_DIR = file.path(PAPER_DIR, "scripts")
DATA_DIR    = file.path(PAPER_DIR, "data")
# Offline runs never write into the frozen files: they write to OUT_DIR
# (default 03_paper/out; MOVESAI_OUT_DIR overrides). check_stats_equal.py then
# compares OUT_DIR/block with the frozen 03_paper/block.
OUT_DIR     = if (MOVESAI_OFFLINE) {
  normalizePath(Sys.getenv("MOVESAI_OUT_DIR", unset = file.path(PAPER_DIR, "out")), winslash = "/", mustWork = FALSE)
} else PAPER_DIR
RESULTS_DIR = OUT_DIR
BLOCK_DIR   = if (MOVESAI_OFFLINE) file.path(OUT_DIR, "block") else file.path(PAPER_DIR, "block")
dir.create(BLOCK_DIR, recursive = TRUE, showWarnings = FALSE)
if (!MOVESAI_OFFLINE) dir.create(DATA_DIR, recursive = TRUE, showWarnings = FALSE)
# Puerto Rico is not supported (helpers/geo_support.R): no paper number may include it.
source(file.path(SCRIPTS_DIR, "helpers", "geo_support.R"))

API_BASE = Sys.getenv("MOVESAI_API_BASE", unset = "http://127.0.0.1:8001")

# Console logging -------------------------------------------------------------

log_step = function(msg) cat(sprintf("\U0001F539 %s\n", msg))
log_ok   = function(msg) cat(sprintf("✅ %s\n", msg))
log_warn = function(msg) cat(sprintf("⚠️  %s\n", msg))
log_fail = function(msg) cat(sprintf("❌ %s\n", msg))

# HTTP helpers ----------------------------------------------------------------
# Use the FAST endpoints only:
#   POST /emissions/baseline  -> wire-byte cache + agg cache
#   POST /activity/predict    -> activity surrogates (vehicles + VMT)
#   POST /cache/warm          -> pre-warm
#   POST /predict/batch       -> scenarios where custom VMT/vehicles needed
#   GET  /model/summary       -> training MAE / RMSE per pollutant
#   GET  /activity/model/fit  -> activity model R^2 / MAE per fueltype

# Bearer key for the shared ML API auth gate (app/scripts/api_key_filter.R).
# Never printed. Empty means the API has no auth gate configured (local dev).
MOVESAI_ML_API_KEY = Sys.getenv("MOVESAI_ML_API_KEY", unset = "")

req_auth = function(req) {
  if (nzchar(MOVESAI_ML_API_KEY)) {
    req = req |> req_headers("Authorization" = paste("Bearer", MOVESAI_ML_API_KEY))
  }
  req
}

api_post = function(path, body, timeout = 600) {
  url = paste0(API_BASE, path)
  req = request(url) |>
    req_method("POST") |>
    req_headers("Content-Type" = "application/json") |>
    req_auth() |>
    req_body_raw(jsonlite::toJSON(body, auto_unbox = TRUE, na = "null")) |>
    req_timeout(timeout) |>
    req_retry(max_tries = 3, backoff = \(i) 2^i,
              is_transient = \(resp) resp_status(resp) %in% c(429, 500, 502, 503, 504))
  resp = req_perform(req)
  resp |> resp_body_json(simplifyVector = TRUE)
}

api_get = function(path, query = list(), timeout = 60) {
  url = paste0(API_BASE, path)
  req = request(url) |>
    req_url_query(!!!query) |>
    req_auth() |>
    req_timeout(timeout) |>
    req_retry(max_tries = 3, backoff = \(i) 2^i,
              is_transient = \(resp) resp_status(resp) %in% c(429, 500, 502, 503, 504))
  resp = req_perform(req)
  resp |> resp_body_json(simplifyVector = TRUE)
}

# Save artifacts to results/data --------------------------------------------

# Offline runs write under OUT_DIR/data, never into the frozen DATA_DIR.
.write_dir = function() if (MOVESAI_OFFLINE) file.path(OUT_DIR, "data") else DATA_DIR

save_json = function(obj, name) {
  path = file.path(.write_dir(), paste0(name, ".json"))
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  # jsonlite default digits=4 silently truncates ~1e-5 magnitudes to 0;
  # bump precision so small percent / p-value-of-percent values survive
  # the roundtrip.
  writeLines(jsonlite::toJSON(obj, auto_unbox = TRUE, pretty = TRUE,
                              na = "null", digits = 10), path)
  log_ok(sprintf("wrote %s", path))
  invisible(path)
}

save_csv = function(df, name) {
  path = file.path(.write_dir(), paste0(name, ".csv"))
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  readr::write_csv(df, path)
  log_ok(sprintf("wrote %s (%d rows)", path, nrow(df)))
  invisible(path)
}

# LaTeX macro formatters ------------------------------------------------------

# Integer with \, as thousands separator.
fmt_int = function(x) {
  x = as.numeric(x)
  if (length(x) == 0 || !is.finite(x[[1]])) return("--")
  x = as.integer(round(x[[1]]))
  # formatC treats "\\," as ",", which makes 95% CIs unreadable
  # ([-73,311, -69,259]). Insert a real TeX thin space.
  raw = formatC(abs(x), format = "d", big.mark = ",")
  paste0(if (x < 0) "-" else "", gsub(",", "\\,", raw, fixed = TRUE))
}

# Real with N significant figures.
fmt_real = function(x, sig = 3) {
  formatC(signif(as.numeric(x), sig), format = "g", big.mark = "\\,")
}

# Year (no thousands separator).
fmt_year = function(x) {
  formatC(as.integer(round(as.numeric(x))), format = "d", big.mark = "")
}

# Real with N decimal places.
fmt_dec = function(x, digits = 2) {
  x = as.numeric(x)
  if (length(x) == 0 || !is.finite(x[[1]])) return("--")
  formatC(x[[1]], digits = digits, format = "f", big.mark = "\\,")
}

# Readable mass for paper tables. UNITS (P44-PAPER-UNITS, Tim 2026-10-01:
# "unit is US tons"): the training data and the ML API report emissions in
# US (short) tons per year (data/README.md:48; data/README_catserver.md:136),
# and the app prints them as US tons. Earlier versions of this file assumed
# grams and printed 273,252 US tons as "273.3 kg". Every mass here is US tons.
#   >= 1e6 tons  -> "906.8 million US tons"
#   >= 1e3 tons  -> "273,252 US tons"   (thin-space thousands separator)
#   else          -> 3 significant figures, "198 US tons", "3.64 US tons"
US_TON_TO_METRIC_TON = 0.90718474  # 2,000 lb; exact
qty_spec = function(t) {
  t = abs(as.numeric(t)[1])
  if (!is.finite(t)) return(list(scale = 1, unit = "US~tons", digits = 2))
  if (t >= 1e6) return(list(scale = 1e6, unit = "million~US~tons", digits = 1))
  if (t >= 1e3) return(list(scale = 1, unit = "US~tons", digits = 0))
  digits = if (t >= 100) 0 else if (t >= 10) 1 else if (t >= 1) 2 else 3
  list(scale = 1, unit = "US~tons", digits = digits)
}

fmt_qty = function(t, unit_from = NULL) {
  t = as.numeric(t)[1]
  if (!is.finite(t)) return("--")
  spec = qty_spec(if (is.null(unit_from)) t else unit_from)
  sprintf("%s~%s", fmt_dec(t / spec$scale, spec$digits), spec$unit)
}

# [lo, hi] in the unit of the point estimate; adds decimals (up to 4)
# only when the default width would print the same number twice.
fmt_qty_range = function(lo, hi, unit_from, style = c("auto", "bracket")) {
  style = match.arg(style)
  spec = qty_spec(unit_from)
  lo = as.numeric(lo)[1]
  hi = as.numeric(hi)[1]
  if (!is.finite(lo) || !is.finite(hi)) return("--")
  digits = spec$digits
  lo_s = fmt_dec(lo / spec$scale, digits)
  hi_s = fmt_dec(hi / spec$scale, digits)
  while (identical(lo_s, hi_s) && digits < 4) {
    digits = digits + 1
    lo_s = fmt_dec(lo / spec$scale, digits)
    hi_s = fmt_dec(hi / spec$scale, digits)
  }
  sprintf("[%s, %s]", lo_s, hi_s)
}

fmt_qty_ci = function(lo, hi, unit_from) {
  spec = qty_spec(unit_from)
  rng = fmt_qty_range(lo, hi, unit_from)
  if (identical(rng, "--")) return("--")
  sprintf("%s~%s", rng, spec$unit)
}

# Percent interval. Bump decimals (up to 6) when the
# default width collapses to the same printed number.
fmt_pct_range = function(lo, hi, digits = 3) {
  lo = as.numeric(lo)[1] * 100
  hi = as.numeric(hi)[1] * 100
  if (!is.finite(lo) || !is.finite(hi)) return("--")
  lo_s = fmt_dec(lo, digits)
  hi_s = fmt_dec(hi, digits)
  while (identical(lo_s, hi_s) && digits < 6) {
    digits = digits + 1
    lo_s = fmt_dec(lo, digits)
    hi_s = fmt_dec(hi, digits)
  }
  sprintf("[%s, %s]", lo_s, hi_s)
}

# Printed percent cell: always carry a percent sign.
fmt_pct = function(x, digits = 3) {
  x = as.numeric(x)[1]
  if (!is.finite(x)) return("--")
  sprintf("%s\\%%", fmt_dec(x, digits))
}

# Unsigned percent after "lowers" / "cuts" (no double negative).
# Number only; the manuscript adds \%.
fmt_dec_abs = function(x, digits = 3) {
  x = as.numeric(x)[1]
  if (!is.finite(x)) return("--")
  fmt_dec(abs(x), digits)
}

fmt_pct_abs = function(x, digits = 3) {
  x = as.numeric(x)[1]
  if (!is.finite(x)) return("--")
  sprintf("%s\\%%", fmt_dec(abs(x), digits))
}

# Percent interval with a trailing percent sign.
fmt_pct_range_signed = function(lo, hi, digits = 3) {
  rng = fmt_pct_range(lo, hi, digits)
  if (identical(rng, "--")) return("--")
  sprintf("%s\\%%", rng)
}

# P-value: < 0.001 if tiny, else 3-digit.
fmt_pvalue = function(p) {
  p = as.numeric(p)
  if (!is.finite(p)) return("--")
  if (p < 0.001) "{<}0.001" else formatC(p, digits = 3, format = "f")
}

# \newcommand line. TeX control-sequence names are letters only — a digit
# in `name` silently splits the token (\StatCo2eYear -> \StatCo + 2eYear).
newcmd = function(name, value) {
  if (grepl("[0-9]", name)) {
    stop(sprintf("newcmd(%s): TeX macro names cannot contain digits", name))
  }
  sprintf("\\newcommand{\\%s}{%s}", name, value)
}

# Pollutant code -> human label.
pollutant_label = function(code) {
  code = as.character(code)
  labels = c("2" = "CO", "3" = "NOx", "31" = "SO2", "33" = "NO2",
             "98" = "CO2e", "100" = "PM10", "106" = "PM10 BW", "107" = "PM10 TW",
             "110" = "PM25", "116" = "PM25 BW", "117" = "PM25 TW")
  unname(labels[code])
}

# Official MOVES source-type / fuel-type / road-type names.
# Source: data/reference/refs.json (the MOVESAI console
# dictionary). Do not invent labels. 41 is Intercity Bus
# there; data/reference/makedata.R calls the same id
# Other Buses. Use the console dictionary so the paper
# matches what a planner sees in MOVESAI.
mvs_moves_labels = function() {
  refs_path = file.path(DATA_DIR, "reference", "refs.json")
  if (!file.exists(refs_path)) {
    stop(sprintf("mvs_moves_labels(): missing %s", refs_path))
  }
  refs = jsonlite::fromJSON(refs_path, simplifyVector = TRUE)
  as_map = function(df) {
    stats::setNames(as.character(df$label), as.character(df$id))
  }
  list(
    sourcetype = as_map(refs$sourcetype),
    fueltype = as_map(refs$fueltype),
    roadtype = as_map(refs$roadtype),
    st_order = as.character(refs$sourcetype$id),
    ft_order = as.character(refs$fueltype$id),
    rt_order = as.character(refs$roadtype$id)
  )
}

mvs_moves_label = function(kind, code, labels = NULL) {
  if (is.null(labels)) labels = mvs_moves_labels()
  code = as.character(code)[1]
  m = labels[[kind]]
  if (is.null(m)) return(NA_character_)
  v = unname(m[code])
  if (length(v) == 0 || is.na(v)) NA_character_ else v
}

# Public table label: official MOVES name, then EPA ID in
# parentheses. Example: Passenger Car (21).
mvs_id_with_name = function(kind, code, labels = NULL) {
  if (is.null(labels)) labels = mvs_moves_labels()
  code = as.character(code)[1]
  nm = mvs_moves_label(kind, code, labels)
  if (is.na(nm)) return(sprintf("(%s)", code))
  sprintf("%s (%s)", nm, code)
}

# The set of pollutants the manuscript's Table 2 references.
TABLE2_POLLUTANTS = c("98", "2", "3", "31", "33", "110")

# All pollutants supported by the API.
ALL_POLLUTANTS = c("2", "3", "31", "33", "98", "100", "106", "107", "110",
                   "116", "117")

# --- API-only data access (P34) ---
#
# Every results/ generator reads data from exactly two sources:
#   1. The ML API itself (api_get/api_post above, or the mvs_* wrappers below).
#   2. Published snapshot objects discovered via GET /snapshots (never a
#      hardcoded bucket URL) -- see mvs_snapshots()/mvs_snapshot().
#
# FORBIDDEN as a data source for a paper number: the model-lab experiment
# ledger (lightGBM_demo/experiments/*), the app/volume/params/ booster dirs,
# or any in-process serving code (app/scripts/functions.R etc.) called
# directly in-R. Those are fine to *read for methods prose*, never to
# *compute a reported figure* -- if it isn't served, it isn't real.
#
# Litmus: results/smoke_api.R (task P2) exercises /health, /info,
# /snapshots, one snapshot object, one POST /emissions/baseline, and
# /model/summary. Run it first; if it fails, stop and report rather than
# improvising a local-file data path.

# Snapshot-object slugs (only these three have published year grids).
POLLUTANT_SLUGS = c("98" = "co2e", "3" = "nox", "110" = "pm25")

# Logging / provenance labels for all 11 corpus codes (not snapshot slugs).
POLLUTANT_CODES_ALL = c("2", "3", "31", "33", "98", "100", "106", "107", "110",
                        "116", "117")
POLLUTANT_NAME = c(
  "2" = "CO", "3" = "NOx", "31" = "SO2", "33" = "NO2", "98" = "CO2e",
  "100" = "PM10 exhaust", "106" = "PM10 brakewear", "107" = "PM10 tirewear",
  "110" = "PM2.5 exhaust", "116" = "PM2.5 brakewear", "117" = "PM2.5 tirewear"
)
POLLUTANT_LATEX = c(
  "2" = "CO", "3" = "NO$_x$", "31" = "SO$_2$", "33" = "NO$_2$",
  "98" = "CO$_2$e", "100" = "PM$_{10}$", "106" = "PM$_{10}$ BW",
  "107" = "PM$_{10}$ TW", "110" = "PM$_{2.5}$", "116" = "PM$_{2.5}$ BW",
  "117" = "PM$_{2.5}$ TW"
)

# Retired Stage A stored-results id, if a run still wants the old gate: set the
# environment variable MOVESAI_STAGE_A_FP. Unset (default) means Stage B is ready.
STAGE_A_FINGERPRINT = Sys.getenv("MOVESAI_STAGE_A_FP", unset = "")

pollutant_slug = function(pollutant) {
  pollutant = as.character(pollutant)
  if (pollutant %in% names(POLLUTANT_SLUGS)) return(unname(POLLUTANT_SLUGS[pollutant]))
  if (pollutant %in% POLLUTANT_SLUGS) return(pollutant)
  stop(sprintf("pollutant_slug(): unrecognized snapshot pollutant '%s' (known: %s)",
               pollutant, paste(names(POLLUTANT_SLUGS), POLLUTANT_SLUGS, sep = "=", collapse = ", ")))
}

pollutant_code = function(pollutant) {
  pollutant = as.character(pollutant)
  if (pollutant %in% POLLUTANT_CODES_ALL) return(pollutant)
  hit = names(POLLUTANT_SLUGS)[POLLUTANT_SLUGS == pollutant]
  if (length(hit) == 1) return(hit)
  stop(sprintf("pollutant_code(): unrecognized '%s'", pollutant))
}

SNAPSHOT_CACHE_DIR = file.path(if (MOVESAI_OFFLINE) OUT_DIR else DATA_DIR, "_snapshot_cache")
PROVENANCE_LOG = file.path(if (MOVESAI_OFFLINE) OUT_DIR else DATA_DIR, "_provenance.json")

.mvs_env = new.env(parent = emptyenv())

# Serving image label (internal provenance only; never printed into paper text).
# /info does not return a tag, so the run names it: MOVESAI_IMAGE_LABEL, default "unknown".
SERVING_IMAGE = Sys.getenv("MOVESAI_IMAGE_LABEL", unset = "unknown")

mvs_unbox = function(x) {
  if (is.null(x)) return(x)
  if (is.atomic(x) && length(x) == 1) return(x)
  if (is.list(x) && !is.data.frame(x) && length(x) == 1) return(x[[1]])
  x
}

# One record per API read, appended to results/data/_provenance.json.
# Never writes a key, token, or URL query secret.
mvs_log_provenance = function(helper, endpoint, pollutant = NA_character_,
                               year = NA_integer_, fingerprint = NA_character_,
                               n_rows = NA_integer_, from_cache = FALSE,
                               image = SERVING_IMAGE,
                               generated_at = NA_character_,
                               source_url_pattern = NA_character_,
                               artifact = NA_character_) {
  rec = list(
    ts = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z"),
    helper = helper,
    endpoint = endpoint,
    pollutant = as.character(pollutant),
    year = as.integer(year),
    fingerprint = as.character(fingerprint),
    n_rows = as.integer(n_rows),
    from_cache = isTRUE(from_cache),
    image = as.character(image),
    generated_at = as.character(generated_at),
    source_url_pattern = as.character(source_url_pattern),
    artifact = as.character(artifact)
  )
  prior = if (file.exists(PROVENANCE_LOG)) {
    raw = tryCatch(jsonlite::fromJSON(PROVENANCE_LOG, simplifyVector = FALSE),
                   error = function(e) list())
    if (is.list(raw) && !is.null(raw$reads)) raw$reads else if (is.list(raw) && is.null(raw$run)) raw else list()
  } else list()
  writeLines(jsonlite::toJSON(c(prior, list(rec)), auto_unbox = TRUE, pretty = TRUE, na = "null"),
             PROVENANCE_LOG)
  invisible(rec)
}

# Call at the start of a run to start a clean provenance trail.
mvs_provenance_reset = function() {
  writeLines("[]", PROVENANCE_LOG)
  log_ok(sprintf("reset %s", PROVENANCE_LOG))
  invisible(PROVENANCE_LOG)
}

# GET /snapshots -- discovery endpoint for published snapshot objects.
# Memoised in-session (per process). Errors loudly (never falls back to a
# local file) if the endpoint is missing, e.g. an old server without PR #187.
mvs_snapshots = function(refresh = FALSE) {
  if (!refresh && !is.null(.mvs_env$snapshots)) return(.mvs_env$snapshots)

  url = paste0(API_BASE, "/snapshots")
  req = request(url) |> req_auth() |> req_timeout(60) |> req_error(is_error = \(resp) FALSE)
  resp = req_perform(req)
  status = resp_status(resp)
  if (status >= 400) {
    stop(sprintf(
      "mvs_snapshots(): GET /snapshots returned HTTP %d at %s -- is this an old server without the /snapshots endpoint (PR #187)? Refusing to fall back to local files.",
      status, url))
  }
  out = resp |> resp_body_json(simplifyVector = TRUE)
  .mvs_env$snapshots = out
  mvs_log_provenance("mvs_snapshots", "/snapshots", fingerprint = out$fingerprint,
                      n_rows = length(out$objects), from_cache = FALSE)
  out
}

# County-level rows for one (pollutant, year) snapshot object, as a tibble.
#
# A published snapshot object is NOT a flat array -- it has the shape
#   { national: {...4 fields}, topGeoids: [...8], counties: [...3225 rows] }
# (see app/web/public/data/movesai-snapshots/<slug>/<year>.json for the raw
# bytes and app/web/src/data/snapshots.ts for how the console reads the same
# three parts). This helper returns the `counties` rows as the primary
# tibble and attaches the other two parts as attributes, so callers that
# only want county detail aren't forced to destructure three pieces:
#   attr(x, "national")    -- list, the national totals + byHpms breakdown
#   attr(x, "topGeoids")   -- tibble, the top-N geoid leaderboard
#   attr(x, "fingerprint") -- chr, the snapshot fingerprint (cache key)
# Use mvs_snapshot_national(pollutant, year) for a one-row tibble of just
# the national block.
#
# Disk-memoised per pair under results/data/_snapshot_cache/<fingerprint>/
# <slug>-<year>.rds (the memo stores the whole tibble, attributes included)
# so re-runs of a results/ script cost nothing once fetched.
mvs_snapshot = function(pollutant, year) {
  slug = pollutant_slug(pollutant)
  snaps = mvs_snapshots()
  fp = snaps$fingerprint
  objects = snaps$objects
  hit = objects[objects$slug == slug & as.integer(objects$year) == as.integer(year), ]
  if (nrow(hit) == 0) {
    avail = sort(unique(as.integer(objects$year[objects$slug == slug])))
    stop(sprintf("mvs_snapshot(): no snapshot object for pollutant='%s' (slug=%s) year=%s. Available years: %s",
                 pollutant, slug, year, paste(avail, collapse = ", ")))
  }

  cache_dir = file.path(SNAPSHOT_CACHE_DIR, fp)
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
  cache_path = file.path(cache_dir, sprintf("%s-%s.rds", slug, year))

  if (file.exists(cache_path)) {
    x = readRDS(cache_path)
    mvs_log_provenance("mvs_snapshot", hit$url[1], pollutant = slug, year = year,
                        fingerprint = fp, n_rows = nrow(x), from_cache = TRUE)
    return(mvs_snapshot_served(x))
  }

  req = request(hit$url[1]) |> req_timeout(120)
  resp = req_perform(req)
  obj = resp |> resp_body_json(simplifyVector = TRUE)
  x = tibble::as_tibble(obj$counties)
  attr(x, "national")    = obj$national
  attr(x, "topGeoids")   = tibble::as_tibble(obj$topGeoids)
  attr(x, "fingerprint") = fp
  saveRDS(x, cache_path)
  mvs_log_provenance("mvs_snapshot", hit$url[1], pollutant = slug, year = year,
                      fingerprint = fp, n_rows = nrow(x), from_cache = FALSE)
  mvs_snapshot_served(x)
}

# Puerto Rico (not supported) leaves the county table; a snapshot published before that ruling still holds it, and its
# `national` block then includes Puerto Rico, so it is flagged and mvs_snapshot_national() refuses it.
mvs_snapshot_served = function(x) {
  if (!"geoid" %in% names(x)) return(x)
  bad = movesai_geoid_not_supported(x$geoid)
  if (!any(bad)) return(x)
  keep = lapply(c(national = "national", topGeoids = "topGeoids", fingerprint = "fingerprint"), function(a) attr(x, a))
  x = x[!bad, , drop = FALSE]
  for (a in names(keep)) if (!is.null(keep[[a]])) attr(x, a) = keep[[a]]
  attr(x, "national_includes_not_supported") = sum(bad)
  x
}

# National block for one (pollutant, year) snapshot, as a one-row tibble.
# Thin wrapper over mvs_snapshot()'s "national" attribute -- shares the same
# disk memo, so calling this before or after mvs_snapshot() costs nothing.
mvs_snapshot_national = function(pollutant, year) {
  x = mvs_snapshot(pollutant, year)
  n_pr = attr(x, "national_includes_not_supported")
  if (!is.null(n_pr)) {
    stop(sprintf(paste0("mvs_snapshot_national(): the published %s %s snapshot's national total includes %d Puerto Rico ",
                        "counties (not supported). Rebuild and publish the stored results, then rerun."),
                 pollutant, year, n_pr), call. = FALSE)
  }
  tibble::as_tibble(attr(x, "national"))
}

# POST /emissions/baseline -- the console's cached-baseline path.
mvs_baseline = function(rows, by = "all", format = "columns") {
  body = list(by = by, format = format, data = rows)
  out = api_post("/emissions/baseline", body)
  df = tryCatch(as_tibble(out$data %||% out), error = function(e) as_tibble(out))
  mvs_log_provenance("mvs_baseline", "/emissions/baseline", n_rows = nrow(df))
  df
}

# POST /activity/predict -- activity surrogates (vehicles + VMT).
mvs_activity = function(rows) {
  out = api_post("/activity/predict", rows)
  df = tryCatch(as_tibble(out$data %||% out), error = function(e) as_tibble(out))
  mvs_log_provenance("mvs_activity", "/activity/predict", n_rows = nrow(df))
  df
}

# One or more counties, one year. Body shape matches 05 / 12.
mvs_activity_geoids = function(geoids, year) {
  geoids = unique(as.character(geoids))
  geoids = geoids[nzchar(geoids) & !is.na(geoids)]
  if (!length(geoids)) stop("mvs_activity_geoids(): empty geoid set")
  if (length(geoids) >= 500L) {
    stop(sprintf(paste(
      "mvs_activity_geoids(): refusing %d geoids (>= 500).",
      "Country-tier activity is not this paper path."),
      length(geoids)))
  }
  body = list(data = lapply(geoids, function(g) {
    list(geoid = g, year = as.integer(year)[1])
  }))
  df = mvs_activity(body)
  df |>
    mutate(
      across(any_of(c("geoid", "sourcetype", "fueltype",
                      "regclass", "roadtype")), as.character),
      year = as.integer(year)[1],
      vmt = as.numeric(.data$vmt),
      vehicles = as.numeric(.data$vehicles))
}

# Activity tibble -> /predict/batch row list (no invented fields).
mvs_activity_as_batch_rows = function(df) {
  if (!nrow(df)) stop("mvs_activity_as_batch_rows(): empty activity")
  lapply(seq_len(nrow(df)), function(i) {
    list(
      geoid = as.character(df$geoid[i]),
      year = as.integer(df$year[i]),
      sourcetype = as.character(df$sourcetype[i]),
      fueltype = as.character(df$fueltype[i]),
      regclass = as.character(df$regclass[i]),
      roadtype = as.character(df$roadtype[i]),
      vmt = as.numeric(df$vmt[i]),
      vehicles = as.numeric(df$vehicles[i])
    )
  })
}

# Unbox a served numeric vector (Plumber may wrap scalars).
mvs_num_vec = function(x) {
  if (is.null(x)) return(numeric(0))
  if (is.data.frame(x)) x = x[[1]]
  as.numeric(vapply(if (is.list(x) && !is.data.frame(x)) x else as.list(x),
                    function(v) as.numeric(mvs_unbox(v))[1], numeric(1)))
}

# GET /model/summary -- served-bundle validation + performance table (308 rows on :v26).
# Works for any EPA code; unserved codes return served=false and
# validation=null (not 404). Pollutant 999 must error (D-033).
mvs_model_summary = function(pollutant) {
  code = pollutant_code(pollutant)
  out = api_get("/model/summary", list(pollutant = code))
  meta = out$performance_meta %||% list()
  mvs_log_provenance(
    "mvs_model_summary", "/model/summary", pollutant = code,
    fingerprint = mvs_unbox(meta$split_fingerprint %||% meta$model_fingerprint),
    n_rows = if (is.data.frame(out$performance)) nrow(out$performance) else length(out$performance),
    generated_at = as.character(mvs_unbox(meta$generated_at %||% NA_character_)),
    source_url_pattern = "GET /model/summary?pollutant=<code>")
  out
}

# Resolve a URL that GET /snapshots already handed us. Never invent a bucket
# path. Disk-memoised under the current fingerprint.
mvs_fetch_discovered = function(url, helper, pollutant = NA_character_,
                                 year = NA_integer_, fingerprint = NA_character_) {
  if (is.null(url) || !nzchar(as.character(url)[1])) {
    stop(sprintf("%s(): empty URL -- the discovery endpoint did not list this object", helper))
  }
  url = as.character(url)[1]
  snaps = mvs_snapshots()
  fp = snaps$fingerprint %||% fingerprint
  cache_dir = file.path(SNAPSHOT_CACHE_DIR, fp %||% "_nofp")
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
  cache_path = file.path(cache_dir, paste0(digest_url(url), ".rds"))
  if (file.exists(cache_path)) {
    x = readRDS(cache_path)
    n = if (is.data.frame(x)) nrow(x) else length(x)
    mvs_log_provenance(helper, url, pollutant = pollutant, year = year,
                        fingerprint = fp, n_rows = n, from_cache = TRUE)
    return(x)
  }
  req = request(url) |> req_timeout(120)
  resp = req_perform(req)
  obj = resp |> resp_body_json(simplifyVector = TRUE)
  saveRDS(obj, cache_path)
  n = if (is.data.frame(obj)) nrow(obj) else length(obj)
  mvs_log_provenance(helper, url, pollutant = pollutant, year = year,
                      fingerprint = fp, n_rows = n, from_cache = FALSE)
  obj
}

digest_url = function(url) {
  raw = charToRaw(url)
  sprintf("%s_%s", substr(gsub("[^A-Za-z0-9]+", "_", url), 1, 40),
          as.integer(sum(as.integer(raw)) %% 1e9))
}

# Validation artifact index listed under GET /snapshots$manifest$artifacts.
mvs_validation_index = function() {
  snaps = mvs_snapshots()
  arts = snaps$manifest$artifacts$validation
  if (is.null(arts)) {
    stop("mvs_validation_index(): GET /snapshots manifest has no artifacts.validation -- the store has not published the 11-pollutant validation index")
  }
  rel = arts$index %||% arts$url %||% NA_character_
  if (is.list(rel) && !is.null(rel$url)) rel = rel$url
  rel = as.character(rel)[1]
  if (!nzchar(rel) || is.na(rel)) {
    stop("mvs_validation_index(): artifacts.validation.index is missing")
  }
  url = if (grepl("^https?://", rel)) rel else paste0(snaps$base_url, "/", sub("^/+", "", rel))
  mvs_fetch_discovered(url, "mvs_validation_index", fingerprint = snaps$fingerprint)
}

# One pollutant validation record from the store (discovered via /snapshots).
mvs_validation_artifact = function(pollutant) {
  code = pollutant_code(pollutant)
  snaps = mvs_snapshots()
  arts = snaps$manifest$artifacts$validation
  if (is.null(arts)) {
    stop("mvs_validation_artifact(): GET /snapshots manifest has no artifacts.validation")
  }
  rel = sprintf("artifacts/validation/%s.json", code)
  if (!is.null(arts$pollutants)) {
    # index-only listing is enough; the path convention is what publish_validation.R wrote
  }
  url = paste0(snaps$base_url, "/", rel)
  mvs_fetch_discovered(url, "mvs_validation_artifact", pollutant = code,
                        fingerprint = snaps$fingerprint)
}

# POST /predict/batch -- scenario path (perturbed VMT/vehicles). Same door as
# baseline: never scale a baseline total by arithmetic.
# se=TRUE must go in the JSON body. A ?se=1 query string is ignored.
mvs_predict_batch = function(rows, pollutant, timeout = 1200, se = FALSE) {
  code = pollutant_code(pollutant)
  body = list(pollutant = code, data = rows)
  if (isTRUE(se)) body$se = TRUE
  out = api_post("/predict/batch", body, timeout = timeout)
  preds = as.numeric(out$predictions %||% out$data %||% out)
  mvs_log_provenance(
    "mvs_predict_batch", "/predict/batch", pollutant = code,
    n_rows = length(preds),
    source_url_pattern = "POST /predict/batch (se in body)")
  if (isTRUE(se)) return(out)
  preds
}

# Public snapshot store the GET /snapshots pointer names.
# Used only when /snapshots itself is 503 (Firestore token) so the
# paper can still read the same fingerprint /health already reports.
# The address is the environment variable MOVESAI_PUBLIC_SNAPSHOT_STORE (online
# mode only); offline mode never reads it. data/published_pointer.json names the
# store the frozen results came from.
MVS_PUBLIC_SNAPSHOT_STORE = Sys.getenv("MOVESAI_PUBLIC_SNAPSHOT_STORE", unset = "")

mvs_health_snapshot_fp = function() {
  h = api_get("/health")
  fp = mvs_unbox(h$snapshots$fingerprint %||% NA_character_)
  fp = as.character(fp)[1]
  if (!nzchar(fp) || is.na(fp)) {
    stop("mvs_health_snapshot_fp(): /health has no snapshots.fingerprint")
  }
  mvs_log_provenance(
    "mvs_health_snapshot_fp", "/health", fingerprint = fp,
    source_url_pattern = "GET /health (snapshots.fingerprint)")
  fp
}

# County-year activity rows from the published detail RDS (by="all").
# 3225 counties x 446 identical strata. No interval in the object -- the
# interval comes from POST /predict/batch se=true (mvs_served_total).
mvs_snapshot_detail_all = function(pollutant, year) {
  slug = pollutant_slug(pollutant)
  year = as.integer(year)[1]
  fp = tryCatch(as.character(mvs_snapshots()$fingerprint)[1], error = function(e) {
    mvs_health_snapshot_fp()
  })
  cache_dir = file.path(SNAPSHOT_CACHE_DIR, fp)
  dir.create(cache_dir, recursive = TRUE, showWarnings = FALSE)
  cache_path = file.path(cache_dir, sprintf("detail-%s-%s.rds", slug, year))
  url = sprintf("%s/snapshots/%s/detail/%s/%s.rds",
                MVS_PUBLIC_SNAPSHOT_STORE, fp, slug, year)
  if (!file.exists(cache_path)) {
    req = request(url) |> req_timeout(180)
    resp = req_perform(req)
    writeBin(resp_body_raw(resp), cache_path)
  }
  obj = readRDS(cache_path)
  df = if (is.data.frame(obj)) obj else obj$all
  df = tibble::as_tibble(df)
  mvs_log_provenance(
    "mvs_snapshot_detail_all", url, pollutant = slug, year = year,
    fingerprint = fp, n_rows = nrow(df), from_cache = TRUE,
    source_url_pattern = "GET /snapshots fingerprint + public detail RDS")
  df |>
    mutate(
      across(any_of(c("geoid", "sourcetype", "fueltype",
                      "regclass", "roadtype", "pollutant")), as.character),
      year = as.integer(.data$year),
      vmt = as.numeric(.data$vmt),
      vehicles = as.numeric(.data$vehicles))
}

# ---- Served 95% intervals (R2, plan docs/PLAN_INTERVALS_R2_2026-10-02.md 3h) ----
# Every interval the paper prints is read from the ML API: totals from
# POST /predict/batch "se": true (h95_sum), changes from POST /predict/delta
# (totals$h95_delta_sum, totals$h95_pct). The paper does no interval
# arithmetic: it prints estimate +/- the served half-width. A response whose
# band_method is not split conformal stops the run (never an RMSE interval).
MVS_BAND_METHOD = "split_conformal_abs_q95"
MVS_ROW_COLS = c("geoid", "year", "sourcetype", "fueltype", "regclass",
                 "roadtype", "vmt", "vehicles")
# Rows per POST. Every paper total except the national series fits in one
# call; the national series (1,438,350 rows per year) needs 29 calls a year.
MVS_H95_CHUNK = 50000L

mvs_assert_band_method = function(bm, where) {
  bm = as.character(mvs_unbox(bm %||% NA_character_))[1]
  if (!identical(bm, MVS_BAND_METHOD)) {
    stop(sprintf(paste(
      "STOP: %s served band_method=%s (need %s).",
      "Refusing to print a non-conformal interval."),
      where, bm, MVS_BAND_METHOD))
  }
  bm
}

# Activity frame -> the eight request columns, keys as text.
mvs_request_rows = function(df) {
  miss = setdiff(MVS_ROW_COLS, names(df))
  if (length(miss)) {
    stop(sprintf("mvs_request_rows(): missing %s", paste(miss, collapse = ",")))
  }
  out = as.data.frame(df)[, MVS_ROW_COLS, drop = FALSE]
  for (k in c("geoid", "sourcetype", "fueltype", "regclass", "roadtype")) {
    out[[k]] = as.character(out[[k]])
  }
  out$year = as.integer(out$year)
  out$vmt = as.numeric(out$vmt)
  out$vehicles = as.numeric(out$vehicles)
  rownames(out) = NULL
  out
}

# POST with full-precision numbers in the body (jsonlite's default 4 decimal
# places would round the request vmt the API scales the band by).
mvs_post_full = function(path, body, timeout = 1200) {
  url = paste0(API_BASE, path)
  req = request(url) |>
    req_method("POST") |>
    req_headers("Content-Type" = "application/json") |>
    req_auth() |>
    req_body_raw(jsonlite::toJSON(body, auto_unbox = TRUE, na = "null",
                                  digits = NA, dataframe = "rows")) |>
    req_timeout(timeout) |>
    req_retry(max_tries = 3, backoff = \(i) 2^i,
              is_transient = \(resp) resp_status(resp) %in% c(429, 500, 502, 503, 504))
  resp_body_json(req_perform(req), simplifyVector = TRUE)
}

mvs_grain_counts = function(g) {
  g = as.character(unlist(g))
  if (!length(g)) return(list())
  tb = table(g)
  as.list(stats::setNames(as.integer(tb), names(tb)))
}

# Served h95_sum for one row set. One POST /predict/batch "se": true per
# chunk of MVS_H95_CHUNK rows. With one chunk the served h95_sum is printed
# as is. With several, the chunk h95_sum values are pooled by root sum of
# squares, which is exactly the served formula over all rows (the API pools
# rows the same way; card 207 / plan 3h).
# Returns list(h95_sum, n_rows, n_chunks, chunk_h95_sum, band_method,
# h95_grain, h95_method, interval, endpoint, pred_sum).
mvs_served_total = function(rows, pollutant, label, chunk = MVS_H95_CHUNK,
                            cache_path = NULL) {
  code = pollutant_code(pollutant)
  if (!is.null(cache_path) && file.exists(cache_path)) {
    rec = jsonlite::fromJSON(cache_path, simplifyVector = TRUE)
    mvs_assert_band_method(rec$band_method, paste(label, "(cache)"))
    mvs_log_provenance("mvs_served_total", "/predict/batch", pollutant = code,
                       n_rows = rec$n_rows, from_cache = TRUE,
                       source_url_pattern = "POST /predict/batch se=true (cached)")
    return(rec)
  }
  rows = mvs_request_rows(rows)
  n = nrow(rows)
  if (!n) stop(sprintf("mvs_served_total(%s): empty rows", label))
  starts = seq.int(1L, n, by = as.integer(chunk))
  ch = numeric(0); grains = list(); methods = list(); pred_sum = 0
  interval = NA_character_
  for (i in starts) {
    j = min(i + as.integer(chunk) - 1L, n)
    out = mvs_post_full("/predict/batch",
                        list(pollutant = code, se = TRUE, data = rows[i:j, , drop = FALSE]))
    bm = mvs_assert_band_method(out$band_method, sprintf("%s rows %d:%d", label, i, j))
    h = as.numeric(mvs_unbox(out$h95_sum %||% NA_real_))[1]
    if (!is.finite(h)) stop(sprintf("STOP: %s: null h95_sum on rows %d:%d", label, i, j))
    ch = c(ch, h)
    grains[[length(grains) + 1L]] = as.character(unlist(out$h95_grain))
    methods[[length(methods) + 1L]] = as.character(unlist(out$h95_method))
    pred_sum = pred_sum + sum(as.numeric(unlist(out$predictions)))
    interval = as.character(mvs_unbox(out$interval %||% NA_character_))[1]
  }
  h95_sum = if (length(ch) == 1L) ch else {
    sqrt(sum(ch^2))  # served-chunk-pool: exact RSS of served chunk h95_sum
  }
  rec = list(
    label = label, pollutant = code, endpoint = "POST /predict/batch (se in body)",
    n_rows = n, n_chunks = length(ch), chunk_size = as.integer(chunk),
    chunk_h95_sum = ch, h95_sum = h95_sum, pred_sum = pred_sum,
    band_method = MVS_BAND_METHOD,
    h95_grain = mvs_grain_counts(unlist(grains)),
    h95_method = mvs_grain_counts(unlist(methods)),
    interval = interval)
  mvs_log_provenance("mvs_served_total", "/predict/batch", pollutant = code,
                     n_rows = n, source_url_pattern = "POST /predict/batch se=true")
  if (!is.null(cache_path)) {
    dir.create(dirname(cache_path), recursive = TRUE, showWarnings = FALSE)
    writeLines(jsonlite::toJSON(rec, auto_unbox = TRUE, digits = NA, pretty = TRUE),
               cache_path)
  }
  rec
}

# Served change (scenario - baseline) and its interval from POST /predict/delta.
# Both sides go in one call so the served percent is against the baseline
# rows sent. Returns the served totals plus the request record.
mvs_served_delta = function(baseline, scenario, pollutant, label) {
  code = pollutant_code(pollutant)
  b = mvs_request_rows(baseline)
  s = mvs_request_rows(scenario)
  out = mvs_post_full("/predict/delta",
                      list(pollutant = code, baseline = b, scenario = s))
  tot = out$totals
  if (is.null(tot)) stop(sprintf("STOP: %s: /predict/delta returned no totals", label))
  mvs_assert_band_method(tot$band_method, label)
  num = function(x) as.numeric(mvs_unbox(x %||% NA_real_))[1]
  rec = list(
    label = label, pollutant = code, endpoint = "POST /predict/delta",
    n_rows_baseline = nrow(b), n_rows_scenario = nrow(s),
    base_total = num(tot$base_total), scen_total = num(tot$scen_total),
    delta_total = num(tot$delta_total), h95_delta_sum = num(tot$h95_delta_sum),
    pct_change = num(tot$pct_change), h95_pct = num(tot$h95_pct),
    band_method = MVS_BAND_METHOD,
    rule = mvs_grain_counts(out$rows$rule),
    interval = as.character(mvs_unbox(tot$interval %||% NA_character_))[1])
  for (f in c("delta_total", "h95_delta_sum", "pct_change", "h95_pct")) {
    if (!is.finite(rec[[f]])) stop(sprintf("STOP: %s: served %s is null", label, f))
  }
  mvs_log_provenance("mvs_served_delta", "/predict/delta", pollutant = code,
                     n_rows = nrow(b) + nrow(s),
                     source_url_pattern = "POST /predict/delta")
  rec
}

# TRUE when the published fingerprint has moved off the 2026-09-04 evening
# pointer -- the Stage B signal for CO2e baselines/scenarios.
mvs_stage_b_ready = function() {
  snaps = mvs_snapshots()
  !nzchar(STAGE_A_FINGERPRINT) || !identical(as.character(snaps$fingerprint), STAGE_A_FINGERPRINT)
}

`%||%` = function(a, b) if (is.null(a)) b else a


# Confirmation val_mean that authored the served NOx MAE (P36 fill).
# Live /model/summary on :v24 now serves mae_pct_of_mean for code 3
# (3.76559126576565). Keep this constant only as a cross-check.
NOX_VAL_MEAN_P36 = 2.53461948

# D-033: the measurement path must vary by pollutant. A gateway bug on
# 2026-09-06 returned pollutant 98's model for every code.
mvs_assert_pollutant_path = function() {
  url = paste0(API_BASE, "/model/summary")
  req = request(url) |>
    req_url_query(pollutant = "999") |>
    req_auth() |>
    req_timeout(60) |>
    req_error(is_error = function(resp) FALSE)
  resp = req_perform(req)
  body = tryCatch(resp_body_json(resp, simplifyVector = TRUE), error = function(e) NULL)
  err = paste(body$error %||% "", collapse = " ")
  ok = grepl("999", err) && grepl("not found", err, ignore.case = TRUE)
  mvs_log_provenance(
    "mvs_assert_pollutant_path", "/model/summary?pollutant=999",
    source_url_pattern = "GET /model/summary?pollutant=999")
  if (!ok) {
    stop(sprintf(paste(
      "STOP: GET /model/summary?pollutant=999 did not return",
      "{\"error\":[\"Pollutant 999 not found\"]}.",
      "The measurement path is not varying. HTTP %s body keys: %s"),
      resp_status(resp), paste(names(body %||% list()), collapse = ",")))
  }
  log_ok("D-033: pollutant 999 not found")
  invisible(TRUE)
}

mvs_as_perf_tbl = function(perf, pollutant) {
  if (is.null(perf)) {
    stop(sprintf("STOP: /model/summary?pollutant=%s performance is null", pollutant))
  }
  d = if (is.data.frame(perf)) perf else dplyr::bind_rows(lapply(perf, as.list))
  if (!nrow(d)) {
    stop(sprintf("STOP: /model/summary?pollutant=%s performance is empty", pollutant))
  }
  for (col in intersect(c(
    "grain", "strata", "n", "rmse", "mae", "r2", "rmse_rate", "n_rate",
    "val_mean", "rmse_pct_of_mean", "y_min", "y_max", "below_floor",
    "model_fingerprint", "split_fingerprint", "n_val_total", "generated_at"
  ), names(d))) {
    if (col %in% c("grain", "strata", "model_fingerprint",
                   "split_fingerprint", "generated_at")) {
      d[[col]] = vapply(d[[col]], function(v) as.character(mvs_unbox(v))[1], character(1))
    } else if (col == "below_floor") {
      d[[col]] = vapply(d[[col]], function(v) as.integer(mvs_unbox(v))[1], integer(1))
    } else {
      d[[col]] = vapply(d[[col]], function(v) as.numeric(mvs_unbox(v))[1], numeric(1))
    }
  }
  d
}

# Live /model/summary for one code. Stops if a field the paper needs is null.
mvs_served_summary = function(pollutant) {
  code = pollutant_code(pollutant)
  out = mvs_model_summary(code)
  rmse = mvs_served_heldout_rmse(out)
  if (!is.finite(rmse)) {
    stop(sprintf("STOP: /model/summary?pollutant=%s has no held-out rmse (validation or heldout_cell)", code))
  }
  perf = mvs_as_perf_tbl(out$performance, code)
  # :v26 serves 308 rows (236 fueltype x sourcetype x roadtype cells; road type 1
  # included); earlier images served 310. Require the headline row and a full ladder.
  if (nrow(perf) < 300L || !any(perf$strata == "heldout_cell")) {
    stop(sprintf("STOP: /model/summary?pollutant=%s performance has %d rows or no heldout_cell row",
                 code, nrow(perf)))
  }
  if (any(!is.finite(perf$rmse))) {
    stop(sprintf("STOP: /model/summary?pollutant=%s has a null performance$rmse", code))
  }
  out$performance = perf
  out
}

mvs_example_rows = function() {
  ex = api_get("/predict/example")
  mvs_log_provenance(
    "mvs_example_rows", "/predict/example",
    source_url_pattern = "GET /predict/example")
  n = length(ex$geoid)
  lapply(seq_len(n), function(i) {
    list(
      geoid = as.character(mvs_unbox(ex$geoid[[i]])),
      year = as.integer(mvs_unbox(ex$year[[i]])),
      sourcetype = as.character(mvs_unbox(ex$sourcetype[[i]])),
      fueltype = as.character(mvs_unbox(ex$fueltype[[i]])),
      regclass = as.character(mvs_unbox(ex$regclass[[i]])),
      roadtype = as.character(mvs_unbox(ex$roadtype[[i]])),
      vmt = as.numeric(mvs_unbox(ex$vmt[[i]])),
      vehicles = as.numeric(mvs_unbox(ex$vehicles[[i]]))
    )
  })
}

# Held-out RMSE of the served model. rate_v2 manifests carry no r2/mae/rmse in
# the validation block (the trainer's report.json holds them); the served
# performance table's heldout_cell row is the same two-part held-out set
# (all rows of the held-out half, road type 1 included), so it is the served
# source. The validation block still wins when an image provides it.
mvs_served_heldout_rmse = function(s) {
  r = suppressWarnings(as.numeric(mvs_unbox(s$validation$rmse))[1])
  if (is.finite(r)) return(r)
  perf = s$performance
  if (is.list(perf) && !is.data.frame(perf)) perf = dplyr::bind_rows(perf)
  if (is.data.frame(perf) && "strata" %in% names(perf)) {
    hit = perf[perf$strata == "heldout_cell", , drop = FALSE]
    if (nrow(hit) == 1L) return(suppressWarnings(as.numeric(hit$rmse[[1]])))
  }
  NA_real_
}

mvs_heldout_rmse = function(pollutant) {
  s = mvs_model_summary(pollutant)
  rmse = mvs_served_heldout_rmse(s)
  if (!is.finite(rmse)) {
    stop(sprintf("mvs_heldout_rmse(%s): /model/summary has no finite held-out rmse",
                 pollutant))
  }
  rmse
}


# rate_v2 validation block for one served code (card 234). Source:
# results/data/rate_v2_validation.json (trainer report.json + promoted manifest,
# full-precision targets, held-out half of the fixed split), cross-checked
# against the served heldout_cell row of GET /model/summary (same rows, so the
# MAE and n must agree). Returns the list shape `summary$validation` has on
# images that fill it.
mvs_rate_v2_val = function(code, summ) {
  nz = function(x) { v = suppressWarnings(as.numeric(unlist(x))[1]); if (length(v) == 0) NA_real_ else v }
  V2 = jsonlite::fromJSON(file.path(DATA_DIR, "rate_v2_validation.json"), simplifyVector = FALSE)
  v2 = V2$codes[[code]]
  if (is.null(v2)) stop(sprintf("rate_v2_validation.json has no code %s", code))
  perf = summ$performance
  if (is.list(perf) && !is.data.frame(perf)) perf = dplyr::bind_rows(lapply(perf, as.list))
  hit = perf[vapply(perf$strata, function(v) identical(as.character(unlist(v))[1], "heldout_cell"), logical(1)), , drop = FALSE]
  if (nrow(hit) != 1L) stop(sprintf("served heldout_cell row missing for %s", code))
  srv_mae = nz(hit$mae); rep_mae = nz(v2$two_part$mae)
  if (!is.finite(srv_mae) || abs(srv_mae - rep_mae) > 1e-6 * max(1, abs(rep_mae))) {
    stop(sprintf("STOP: %s served heldout_cell MAE %.10g != promoted report two-part MAE %.10g",
                 code, srv_mae, rep_mae))
  }
  if (!identical(as.integer(nz(hit$n)), as.integer(nz(v2$n_val)))) {
    stop(sprintf("STOP: %s served n=%s != manifest n_val=%s", code, nz(hit$n), nz(v2$n_val)))
  }
  list(
    r2 = nz(v2$two_part$r2), mae = rep_mae, rmse = nz(hit$rmse),
    mae_pct_of_mean = nz(v2$two_part$mae_pct_of_mean), val_mean = nz(hit$val_mean),
    sum_calibration_ratio = nz(v2$two_part$totals_ratio),
    n_negative_preds = as.integer(nz(v2$two_part$n_negative_preds)),
    trees_partA = as.integer(nz(v2$trees_partA)), trees_partB = as.integer(nz(v2$trees_partB)),
    direction = list(violating_cells = as.integer(nz(v2$direction$violations_battery_v2))),
    strategy = "rate_v2", version = "rate_v2.0",
    partB_strategy = if (isTRUE(v2$partB_constant_zero)) "constant_zero" else "booster",
    split = list(seed = 42L, fingerprint = as.character(V2$split_fingerprint), n_val = as.integer(nz(v2$n_val)))
  )
}

# Offline mode (MOVESAI_OFFLINE=1) -------------------------------------------------
# The package never calls the MOVESAI service or the public results store. In
# offline mode every helper that did is replaced by a read of the frozen record
# of the 2026-12-15 run, kept in 03_paper/data/:
#   * stored-results fingerprint  <- paper_provenance.json (snapshot_fingerprint)
#   * model summaries             <- served/summary_<code>.json
#   * served totals (Tompkins, example rows, national) and served deltas
#                                 <- paper_intervals.json (claims[].served, served_deltas)
#   * county map rates            <- frozen/snapshot_<fingerprint>_co2e_2025.json
#   * benchmarks, row count       <- frozen/ (see 99_write_macros.R)
# A served total or delta is looked up by the same label the online run gave it,
# so a changed label stops the run instead of printing a stale number.
if (MOVESAI_OFFLINE) {
  FROZEN_DIR = file.path(DATA_DIR, "frozen")
  dir.create(OUT_DIR, recursive = TRUE, showWarnings = FALSE)
  .net_stop = function(what) stop(sprintf(
    "MOVESAI_OFFLINE=1: %s needs the MOVESAI service or the public results store; it is not available in this package",
    what), call. = FALSE)
  api_get  = function(...) .net_stop("api_get")
  api_post = function(...) .net_stop("api_post")
  mvs_post_full = function(...) .net_stop("mvs_post_full")
  mvs_snapshot = function(...) .net_stop("mvs_snapshot")
  mvs_snapshot_detail_all = function(...) .net_stop("mvs_snapshot_detail_all")
  mvs_health_bundle_sha = function(...) .net_stop("mvs_health_bundle_sha")
  mvs_example_rows = function(...) .net_stop("mvs_example_rows")

  mvs_frozen_fingerprint = function() {
    pv = jsonlite::fromJSON(file.path(DATA_DIR, "paper_provenance.json"), simplifyVector = FALSE)
    as.character(pv$snapshot_fingerprint)[1]
  }
  mvs_snapshots = function(refresh = FALSE) list(fingerprint = mvs_frozen_fingerprint(), objects = NULL)
  mvs_health_snapshot_fp = function() mvs_frozen_fingerprint()
  mvs_assert_pollutant_path = function() invisible(TRUE)

  # Same steps the cache fallback of 99_write_macros.R takes.
  mvs_served_summary = function(pollutant) {
    code = pollutant_code(pollutant)
    disk = file.path(DATA_DIR, "served", paste0("summary_", code, ".json"))
    if (!file.exists(disk)) stop(sprintf("STOP: no frozen model summary for %s (%s)", code, disk))
    s = jsonlite::fromJSON(disk, simplifyVector = TRUE)
    s$performance = mvs_as_perf_tbl(s$performance, code)
    s
  }

  .mvs_frozen_env = new.env(parent = emptyenv())
  mvs_frozen_records = function() {
    if (!is.null(.mvs_frozen_env$rec)) return(.mvs_frozen_env$rec)
    pi_ = jsonlite::fromJSON(file.path(DATA_DIR, "paper_intervals.json"), simplifyVector = FALSE)
    totals = list(); deltas = list()
    add_total = function(x) if (!is.null(x$label)) totals[[x$label]] <<- x
    add_total(pi_$predict_batch_se)
    for (cl in pi_$claims) if (!is.null(cl$served) && !is.null(cl$served$h95_sum)) add_total(cl$served)
    for (d in pi_$served_deltas) deltas[[d$label]] = d
    .mvs_frozen_env$rec = list(totals = totals, deltas = deltas, by_key = pi_$served_deltas)
    .mvs_frozen_env$rec
  }
  mvs_frozen_total = function(label) {
    rec = mvs_frozen_records()$totals[[label]]
    if (is.null(rec)) stop(sprintf("STOP: no frozen served total labelled '%s' in data/paper_intervals.json", label))
    rec$chunk_h95_sum = as.numeric(unlist(rec$chunk_h95_sum))
    mvs_assert_band_method(rec$band_method, paste(label, "(frozen)"))
    rec
  }
  mvs_frozen_delta = function(label) {
    rec = mvs_frozen_records()$deltas[[label]]
    if (is.null(rec)) stop(sprintf("STOP: no frozen served delta labelled '%s' in data/paper_intervals.json", label))
    rec
  }
  mvs_served_total = function(rows, pollutant, label, chunk = MVS_H95_CHUNK, cache_path = NULL) mvs_frozen_total(label)
  mvs_served_delta = function(baseline, scenario, pollutant, label) mvs_frozen_delta(label)
  # Source types of the frozen Tompkins claims, for the by-source loop of 99.
  mvs_frozen_tompkins_sourcetypes = function(geoid, code) {
    labs = names(mvs_frozen_records()$totals)
    pat = sprintf("^Tompkins %s %s sourcetype (.+)$", geoid, code)
    sort(sub(pat, "\\1", grep(pat, labs, value = TRUE)))
  }
}

log_ok("00_setup.R loaded")

# Disk memo for served national totals (one file per pollutant-year). Keyed on
# what decides the number: the API host, the served band table's generated_at,
# and the served activity bundle (/health activity.bundle_manifest_sha256 +
# code_sha256). The stored-results fingerprint is NOT in the key, so a
# republish that only adds years keeps every cached band. When bundle_sha is
# NULL the legacy fingerprint-keyed path is returned (old files stay readable).
mvs_served_cache_path = function(fp, code, year, band_tag, bundle_sha = NULL) {
  host = gsub("[^A-Za-z0-9]+", "_", sub("^https?://", "", API_BASE))
  band = gsub("[^A-Za-z0-9]+", "_", as.character(band_tag)[1])
  if (is.null(bundle_sha) || !nzchar(as.character(bundle_sha)[1])) {
    return(file.path(SNAPSHOT_CACHE_DIR, fp, "served_h95",
                     sprintf("%s__%s__%s-%s.json", host, band, code, as.integer(year))))
  }
  file.path(SNAPSHOT_CACHE_DIR, "_served_h95",
            sprintf("%s__%s__%s__%s-%s.json", host, band,
                    gsub("[^A-Za-z0-9]+", "_", as.character(bundle_sha)[1]),
                    code, as.integer(year)))
}

# Served activity bundle identity from the public /health: manifest sha256 and
# code sha256 joined, so either changing changes the cache key.
mvs_health_bundle_sha = function() {
  h = api_get("/health")
  m = as.character(mvs_unbox(h$activity$bundle_manifest_sha256 %||% NA_character_))[1]
  cd = as.character(mvs_unbox(h$activity$code_sha256 %||% NA_character_))[1]
  if (is.na(m) || !nzchar(m)) stop("mvs_health_bundle_sha(): /health has no activity.bundle_manifest_sha256")
  paste0(substr(m, 1, 16), "_", if (is.na(cd)) "nocode" else substr(cd, 1, 16))
}
