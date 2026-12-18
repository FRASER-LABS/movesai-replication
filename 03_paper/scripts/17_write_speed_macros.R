# Source: results/17_write_speed_macros.R in the model repository, commit d2b849c.
# Patch-in-place tool, not run by run_paper.sh: 99_write_macros.R writes the same macros. Offline, no service call.
# Run after 99_write_macros.R: patches the speed and payload macros in 99's _stats.tex (BLOCK_DIR), as on 2026-12-15.
# country_payload_size.csv is frozen in 03_paper/data/frozen/.
# results/17_write_speed_macros.R
# Regenerates ONLY the speed macros in results/block/_stats.tex from results/data/speed_v3.json (county and state
# medians and probe count come from verify/activity_v3/speed_county_state.csv via 14_speed_from_verify.R; the
# country times from speed_v3.csv). Same formulas as the speed block of 99_write_macros.R, which reads the same file;
# use this when 99 cannot run (it needs a local API and recomputes unrelated numbers). Offline, no API.
#   Rscript 03_paper/scripts/17_write_speed_macros.R
.r = Sys.getenv("MOVESAI_REPO_ROOT", unset = getwd()); Sys.setenv(MOVESAI_REPO_ROOT = .r)
source(file.path(.r, "03_paper", "scripts", "00_setup.R"))
sp = jsonlite::fromJSON(file.path(DATA_DIR, "speed_v3.json"), simplifyVector = TRUE)
stopifnot(sp$county_n >= 5, sp$state_n >= 5)
newcmd = function(name, val) sprintf("\\newcommand{\\%s}{%s}", name, val)
pl = utils::read.csv(file.path(DATA_DIR, "frozen", "country_payload_size.csv"))
n_st = as.numeric(sp$state_counties); n_us = as.numeric(sp$country_counties)
new = c(
  StatSpeedCountyMs = fmt_int(sp$county_ms), StatSpeedStateMs = fmt_int(sp$state_ms),
  StatSpeedNationCOtwoeS = fmt_dec(sp$country_ms_by_pollutant[["98"]] / 1000, 1),
  StatSpeedNationNOxS = fmt_dec(sp$country_ms_by_pollutant[["3"]] / 1000, 1),
  StatSpeedNationPMS = fmt_dec(sp$country_ms_by_pollutant[["110"]] / 1000, 1),
  StatSpeedProbesCountyState = fmt_int(sp$county_n),
  StatSpeedDate = format(as.Date(sp$measured_at), "%d %B %Y"),
  StatSpeedStateCounties = fmt_int(n_st), StatSpeedNationCounties = fmt_int(n_us),
  StatBenchCountyMs = fmt_int(sp$county_ms), StatBenchStateMs = fmt_int(sp$state_ms),
  StatBenchCountryServerS = fmt_dec(sp$country_ms_by_pollutant[["98"]] / 1000, 1),
  StatBenchCountryWallS = fmt_dec(sp$country_wall_ms_co2e / 1000, 1),
  StatBenchCountryRows = fmt_int(n_us * as.numeric(gsub("[^0-9]", "", sub(".*\\{(.*)\\}.*", "\\1", grep("^\\\\newcommand\\{\\\\StatRowsPerCountyYearPollutant\\}", readLines(file.path(BLOCK_DIR, "_stats.tex"), warn = FALSE), value = TRUE))))),
  StatBenchCountryWireMB = fmt_dec(pl$wire_bytes / 1e6, 1), StatBenchCountryDecodedMB = fmt_int(pl$decoded_bytes / 1e6),
  StatMovesStateHoursLow = fmt_dec(n_st * 5 / 60, 1), StatMovesStateHoursHigh = fmt_dec(n_st * 10 / 60, 1),
  StatMovesNationDaysLow = fmt_dec(n_us * 5 / 60 / 24, 1), StatMovesNationDaysHigh = fmt_dec(n_us * 10 / 60 / 24, 1))
p = file.path(BLOCK_DIR, "_stats.tex")
crlf = any(grepl("\r", readLines(p, n = 3, warn = FALSE, encoding = "bytes")))
raw_txt = readBin(p, "raw", file.info(p)$size); crlf = any(raw_txt == as.raw(13L))
x = sub("\r$", "", readLines(p, warn = FALSE))
for (nm in names(new)) {
  i = grep(paste0("^\\\\newcommand\\{\\\\", nm, "\\}"), x)
  stopifnot(length(i) == 1L)
  x[i] = newcmd(nm, new[[nm]])
}
con = file(p, "wb"); writeLines(x, con, sep = if (crlf) "\r\n" else "\n"); close(con)
log_ok(sprintf("%d speed macros rewritten in %s", length(new), p))
