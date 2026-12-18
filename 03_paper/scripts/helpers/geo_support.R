# Copied unchanged from the MOVESAI repo (commit d2b849c, app/scripts/geo_support.R); only this header was added.
# Sourced by 03_paper/scripts/00_setup.R: the Puerto Rico filter (state FIPS 72 is not supported).
# Counties the API does not serve (Tim's ruling 2026-12-15, "Retired out, PR 'not supported'").
#
# Puerto Rico (state FIPS 72, 78 municipios) stays on the website map but the models were never fitted for it, so the API
# returns NO numbers for it: its geoids are taken out of the request before anything is computed, and the response says so,
# per county, in one field:
#
#   "not_supported": [{"geoid": "72001", "status": "not_supported", "reason": "Puerto Rico (state FIPS 72) is not supported ..."}, ...]
#
# The field is present only when a requested geoid is not supported. Its rows are never in `data` (never 0, never NA).
# Binary formats of POST /emissions/baseline (arrow, parquet, rds) carry the same list in the response header
# X-Movesai-Not-Supported (comma-separated geoids). A request whose geoids are ALL unsupported is answered 200 with
# `data` empty (JSON, whatever format was asked) and the list. POST /activity/areas (one county) answers 422 with
# status "not_supported". Documented in docs/ACTIVITY_V3_SERVING.md ("Grid and not-supported counties").
#
# Stored results follow the same rule: the builders (app/scripts/gen/build_activity_year.R, build_pair.R,
# app/scripts/build_cache_snapshot.R, app/web/scripts/generate_snapshots.R) take their county list through
# movesai_served_geoids(); the read path (app/scripts/cache_snapshot.R) drops any Puerto Rico row an older stored file
# still holds; check_snapshot_coherence.R and publish_snapshots.R refuse a stored file that holds one.

MOVESAI_NOT_SUPPORTED_STATES <- c("72")
MOVESAI_NOT_SUPPORTED_REASON <- c(
  "72" = "Puerto Rico (state FIPS 72) is not supported: the MOVESAI models were not fitted for Puerto Rico, so no numbers are returned."
)

#' TRUE for geoids (county or tract codes) the API does not serve.
movesai_geoid_not_supported <- function(geoid) {
  g <- as.character(geoid)
  !is.na(g) & substr(g, 1L, 2L) %in% MOVESAI_NOT_SUPPORTED_STATES
}

#' The per-county not-supported list for the unsupported geoids among `geoid` (unique, sorted); NULL when there are none.
#' Returns a data.frame (geoid, status, reason) so jsonlite writes an array of objects.
movesai_not_supported_block <- function(geoid) {
  g <- sort(unique(as.character(geoid[movesai_geoid_not_supported(geoid)])))
  if (!length(g)) return(NULL)
  data.frame(geoid = g, status = "not_supported",
             reason = unname(MOVESAI_NOT_SUPPORTED_REASON[substr(g, 1L, 2L)]), stringsAsFactors = FALSE)
}

#' The geoids among `geoid` the API serves (order kept). Every builder of stored results (the stored activity objects,
#' the stored emissions files, the website JSON tier and their national totals) takes its county list through this, so
#' a stored file built from now on never holds a Puerto Rico row.
movesai_served_geoids <- function(geoid) {
  g <- as.character(geoid)
  g[!movesai_geoid_not_supported(g)]
}

#' `x` (a data.frame or data.table with a `geoid` column) without its not-supported rows. Returned unchanged (same
#' object, attributes and key kept) when it has none, so the read path costs nothing on a clean stored file. Used where a
#' stored answer is read back (app/scripts/cache_snapshot.R): an old stored file that still holds Puerto Rico never
#' returns those rows.
movesai_drop_not_supported_rows <- function(x) {
  if (is.null(x) || !is.data.frame(x) || !("geoid" %in% names(x)) || !nrow(x)) return(x)
  bad <- movesai_geoid_not_supported(x$geoid)
  if (!any(bad)) return(x)
  if (data.table::is.data.table(x)) x[which(!bad)] else x[which(!bad), , drop = FALSE]
}

#' Add `not_supported` to a response list when `ns` (from movesai_not_supported_block) is not NULL.
movesai_with_not_supported <- function(body, ns) {
  if (!is.null(ns)) body$not_supported <- ns
  body
}
