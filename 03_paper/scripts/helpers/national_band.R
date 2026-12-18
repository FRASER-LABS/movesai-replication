# Copied unchanged from the MOVESAI repo (commit d2b849c, app/scripts/gen/national_band.R); only this header was added.
# The stored national band reader. Offline runs do not use it: no stored band exists for stored-results fingerprint 71f85c39bcde9faa, so 99_write_macros.R reads the frozen served national intervals in data/paper_intervals.json instead.
# =============================================================================
# app/scripts/gen/national_band.R -- stored national 95% band (plan E-4).
#
# Design note (E-4, PLAN_BANDS_MODEL_TO_DONE_2026-12-14 section 0c):
# - The national served band for one (pollutant, year) is computed ONCE, at
#   rebuild time, by build_pair.R --band, with the same calls the macro step
#   made live: POST /predict/batch se=true over every county's detail rows in
#   chunks of 50,000, and the one sanctioned exact RSS of the served chunk
#   h95_sum (same as results/00_setup.R mvs_served_total). No other arithmetic.
# - It is stored as a sidecar JSON in the website grid at
#   <web-out>/band/<slug>/<year>.json, so publish_snapshots.R uploads it with
#   the pair (snapshots/<fp>/band/<slug>/<year>.json) and lists it in the
#   manifest `band` block. The website JSON schema is unchanged.
# - The sidecar carries band_method, band_tag (GET /model/summary
#   performance_meta$generated_at), API host, chunk size, activity bundle and
#   code sha, git code sha, and pred_sum. results/99_write_macros.R accepts it
#   only when all of those match what it would compute live (and pred_sum
#   equals the printed national total); otherwise it warns loudly and computes
#   live as before.
# Pure functions only; the HTTP poster is injected so tests run offline.
# =============================================================================

NB_BAND_METHOD = "split_conformal_abs_q95"
NB_CHUNK = 50000L
NB_ROW_COLS = c("geoid", "year", "sourcetype", "fueltype", "regclass",
                "roadtype", "vmt", "vehicles")
NB_SLUG = list("98" = "co2e", "3" = "nox", "110" = "pm25")

nb_slug = function(code) { s = NB_SLUG[[as.character(code)]]; if (is.null(s)) as.character(code) else s }
nb_or = function(x) if (is.null(x) || !length(x)) NA_character_ else x
nb_first = function(x) if (is.null(x) || !length(x)) NA else unlist(x)[[1]]
nb_host = function(base) gsub("[^A-Za-z0-9]+", "_", sub("/+$", "", sub("^https?://", "", base)))

nb_sidecar_rel = function(code, year) {
  file.path("band", nb_slug(code), sprintf("%d.json", as.integer(year)))
}

nb_request_rows = function(df) {
  miss = setdiff(NB_ROW_COLS, names(df))
  if (length(miss)) stop(sprintf("nb_request_rows(): missing %s", paste(miss, collapse = ",")), call. = FALSE)
  out = as.data.frame(df)[, NB_ROW_COLS, drop = FALSE]
  for (k in c("geoid", "sourcetype", "fueltype", "regclass", "roadtype")) out[[k]] = as.character(out[[k]])
  out$year = as.integer(out$year)
  out$vmt = as.numeric(out$vmt)
  out$vehicles = as.numeric(out$vehicles)
  rownames(out) = NULL
  out
}

# post_fn(body) -> parsed /predict/batch answer (list with band_method, h95_sum,
# predictions, interval). Same loop and same pool as mvs_served_total.
nb_served_band = function(rows, code, label, post_fn, chunk = NB_CHUNK) {
  rows = nb_request_rows(rows)
  n = nrow(rows)
  if (!n) stop(sprintf("nb_served_band(%s): empty rows", label), call. = FALSE)
  ch = numeric(0); pred_sum = 0; interval = NA_character_
  for (i in seq.int(1L, n, by = as.integer(chunk))) {
    j = min(i + as.integer(chunk) - 1L, n)
    out = post_fn(list(pollutant = as.character(code), se = TRUE, data = rows[i:j, , drop = FALSE]))
    bm = as.character(nb_first(out$band_method))
    if (!identical(bm, NB_BAND_METHOD)) {
      stop(sprintf("STOP: %s rows %d:%d served band_method=%s (need %s)", label, i, j, bm, NB_BAND_METHOD), call. = FALSE)
    }
    h = as.numeric(nb_first(out$h95_sum))
    if (!is.finite(h)) stop(sprintf("STOP: %s: null h95_sum on rows %d:%d", label, i, j), call. = FALSE)
    ch = c(ch, h)
    pred_sum = pred_sum + sum(as.numeric(unlist(out$predictions)))
    interval = as.character(nb_first(out$interval))
  }
  h95_sum = if (length(ch) == 1L) ch else {
    sqrt(sum(ch^2))  # served-chunk-pool: exact RSS of served chunk h95_sum (copy of 00_setup.R mvs_served_total)
  }
  list(label = label, pollutant = as.character(code), endpoint = "POST /predict/batch (se in body)",
       n_rows = n, n_chunks = length(ch), chunk_size = as.integer(chunk),
       chunk_h95_sum = ch, h95_sum = h95_sum, pred_sum = pred_sum,
       band_method = NB_BAND_METHOD, interval = interval)
}

nb_write_sidecar = function(rec, path, band_tag, api_base, activity = NULL, code_sha = NA_character_) {
  rec$band_tag = as.character(band_tag)
  rec$api_host = nb_host(api_base)
  rec$activity_arch = if (is.null(activity)) "legacy" else as.character(nb_or(activity$arch))
  rec$activity_bundle_sha256 = if (is.null(activity)) NA_character_ else as.character(nb_or(activity$bundle_manifest_sha256))
  rec$activity_code_sha256 = if (is.null(activity)) NA_character_ else as.character(nb_or(activity$code_sha256))
  rec$code_sha = as.character(code_sha)
  rec$stored_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  rec$source = "stored at rebuild (build_pair.R --band); served /predict/batch se=true"
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  writeLines(jsonlite::toJSON(rec, auto_unbox = TRUE, digits = NA, pretty = TRUE, na = "null"), path)
  invisible(path)
}

# Returns list(ok, rec, reason). Accept only when every identity field matches
# what the macro step would use live.
nb_check_sidecar = function(rec, code, band_tag, api_base, estimate,
                            chunk = NB_CHUNK, rel_tol = 1e-6) {
  bad = function(r) list(ok = FALSE, rec = NULL, reason = r)
  if (is.null(rec)) return(bad("no stored band"))
  if (!identical(as.character(nb_first(rec$band_method)), NB_BAND_METHOD)) return(bad("band_method differs"))
  if (!identical(as.character(nb_first(rec$pollutant)), as.character(code))) return(bad("pollutant differs"))
  if (!identical(as.character(nb_first(rec$band_tag)), as.character(band_tag))) {
    return(bad(sprintf("band_tag %s != live %s", nb_first(rec$band_tag), band_tag)))
  }
  if (!identical(as.character(nb_first(rec$api_host)), nb_host(api_base))) return(bad("API host differs"))
  if (!identical(as.integer(nb_first(rec$chunk_size)), as.integer(chunk))) return(bad("chunk size differs"))
  h = as.numeric(nb_first(rec$h95_sum)); p = as.numeric(nb_first(rec$pred_sum)); e = as.numeric(estimate)[1]
  if (!is.finite(h) || h < 0) return(bad("h95_sum not finite"))
  if (!is.finite(p) || !is.finite(e)) return(bad("pred_sum or estimate missing"))
  rel = if (e == 0) abs(p) else abs(p - e) / abs(e)
  if (rel > rel_tol) return(bad(sprintf("pred_sum %.6g != printed total %.6g (rel %.2e): band is for other rows", p, e, rel)))
  list(ok = TRUE, rec = rec, reason = "ok")
}

nb_read_sidecar = function(url_or_path) {
  tryCatch({
    if (grepl("^https?://", url_or_path)) {
      resp = httr2::req_perform(httr2::req_timeout(httr2::request(url_or_path), 60))
      jsonlite::fromJSON(httr2::resp_body_string(resp), simplifyVector = TRUE)
    } else if (file.exists(url_or_path)) {
      jsonlite::fromJSON(url_or_path, simplifyVector = TRUE)
    } else NULL
  }, error = function(e) NULL)
}
