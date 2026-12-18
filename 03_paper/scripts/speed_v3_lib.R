# Source: results/speed_v3_lib.R in the model repository, commit d2b849c.
# Helper sourced by other scripts of this folder; it makes no service call.
# results/speed_v3_lib.R
#
# Reads the measured speed file of the bands activity model and builds the list that
# results/data/speed_v3.json holds (99_write_macros.R reads it for the StatSpeed* macros).
# No hand assembly: every number is a median of rows in the CSV.
#
# INPUT: verify/activity_v3/speed_v3.csv  (written by the D4 speed run), one row per probe:
#   pollutant       code: 98 | 3 | 110
#   request         country | county | tracts   ("state" is also accepted)
#   rep             probe number within (pollutant, request)
#   server_ms       server-side total time of the probe, milliseconds
#   snapshot_taken  TRUE if stored results answered it (not a genuine compute); FALSE = genuine
#   host            machine or service the probe hit (text)
#   threads         compute threads the host used
#   measured_utc    ISO 8601 UTC time of the probe
# Only snapshot_taken == FALSE rows count. A file whose first line starts with "# FAKE DATA"
# is a test fixture: it is refused unless the caller passes fixture = TRUE (--fixture).

SPEED_V3_COLUMNS = c("pollutant", "request", "rep", "server_ms", "snapshot_taken",
                     "host", "threads", "measured_utc")

.speed_med = function(x) if (length(x)) as.numeric(stats::median(x)) else NA_real_

read_speed_v3_csv = function(path, fixture = FALSE) {
  if (!file.exists(path)) stop(sprintf("speed file not found: %s", path))
  first = readLines(path, n = 1, warn = FALSE)
  is_fake = length(first) == 1 && grepl("^#\\s*FAKE DATA", first)
  if (is_fake && !isTRUE(fixture)) {
    stop(sprintf("%s is marked '# FAKE DATA'; refusing to use it (pass --fixture for tests)", path))
  }
  d = utils::read.csv(path, comment.char = "#", stringsAsFactors = FALSE,
                      colClasses = c(pollutant = "character", request = "character"))
  miss = setdiff(SPEED_V3_COLUMNS, names(d))
  if (length(miss)) stop(sprintf("speed file lacks columns: %s", paste(miss, collapse = ", ")))
  d$snapshot_taken = as.logical(d$snapshot_taken)
  d$server_ms = as.numeric(d$server_ms)
  if (anyNA(d$snapshot_taken) || anyNA(d$server_ms)) stop("snapshot_taken / server_ms hold NA")
  if (!all(d$request %in% c("country", "county", "tracts", "state"))) stop("unknown request value")
  d[!d$snapshot_taken, , drop = FALSE]
}

build_speed_v3 = function(path, fixture = FALSE, carried = NULL) {
  g = read_speed_v3_csv(path, fixture = fixture)
  ctry = g[g$request == "country", , drop = FALSE]
  by_pol = lapply(split(ctry$server_ms, ctry$pollutant), .speed_med)
  by_pol = by_pol[order(names(by_pol))]
  req_ms = function(r) g$server_ms[g$request == r]
  out = list(
    source = c(sprintf("%s (genuine rows only: snapshot_taken == FALSE)",
                       if (fixture) "FIXTURE" else basename(path))),
    measured_at = format(as.Date(substr(max(g$measured_utc), 1, 10))),
    country_ms_by_pollutant = by_pol,
    country_n = as.integer(min(table(ctry$pollutant))),
    county_ms = .speed_med(req_ms("county")), county_n = length(req_ms("county")),
    tracts_ms = .speed_med(req_ms("tracts")), tracts_n = length(req_ms("tracts")),
    hosts = sort(unique(g$host)), threads = sort(unique(as.integer(g$threads))))
  # State rows are optional. Without them, state figures and the county counts are carried
  # from the previous numbers file, and the file says so.
  if (any(g$request == "state")) {
    out$state_ms = .speed_med(req_ms("state")); out$state_n = length(req_ms("state"))
  } else if (!is.null(carried)) {
    out$state_ms = carried$state_ms; out$state_n = carried$state_n
    out$state_carried_from = carried$source_label
  }
  if (!is.null(carried)) {
    out$state_counties = carried$state_counties
    out$country_counties = carried$country_counties
  }
  out
}
