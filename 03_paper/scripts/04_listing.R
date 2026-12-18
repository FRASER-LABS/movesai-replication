# Source: results/04_listing.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/04_listing.R
#
# Live Listing block in the manuscript. The Listing shows a sample query
# (request body + response body) for Tompkins County, NY (geoid 36109)
# returning predicted PM2.5 emissions, vehicles and VMT for year 2026.
#
# Output:
#   data/listing_request.json   (canonical request body)
#   data/listing_response.json  (raw API response, _timing stripped)
#   data/listing.json           (flattened macros for _stats.tex)

.movesai_repo_root = Sys.getenv("MOVESAI_REPO_ROOT", unset = getwd())
source(file.path(.movesai_repo_root, "03_paper", "scripts", "00_setup.R"))

GEOID = "36109"
YEAR  = 2026L
POLL  = "110"   # PM2.5

# ---- Request body ----------------------------------------------------------
request_body = list(
  by = "overall",
  data = list(list(geoid = GEOID, year = YEAR, pollutant = POLL))
)
save_json(request_body, "listing_request")

# ---- Call /emissions/baseline ---------------------------------------------
log_step(sprintf("POST /emissions/baseline for geoid=%s year=%d pollutant=%s",
                 GEOID, YEAR, POLL))
t0 = Sys.time()
resp = api_post("/emissions/baseline", request_body)
dt = as.numeric(difftime(Sys.time(), t0, units = "secs"))
log_ok(sprintf("baseline call returned in %.1fs", dt))

# Strip _timing for the displayed response (manuscript shows the substance).
resp_for_display = resp
resp_for_display$`_timing` = NULL
save_json(resp_for_display, "listing_response")

# Pull the values out for the macros.
if (!is.null(resp$data) && length(resp$data) > 0) {
  rec = as.data.frame(resp$data)[1, ]
  emissions_pm25 = as.numeric(rec$emissions)
  vehicles       = as.numeric(rec$vehicles)
  vmt            = as.numeric(rec$vmt)
} else {
  stop("listing response had no data field")
}

log_ok(sprintf("PM2.5 emissions=%.4f tons/yr  vehicles=%.0f  vmt=%.0f",
               emissions_pm25, vehicles, vmt))

listing = list(
  geoid          = GEOID,
  county_name    = "Tompkins County, NY",
  year           = YEAR,
  pollutant_code = POLL,
  pollutant_name = pollutant_label(POLL),
  emissions_pm25 = emissions_pm25,
  vehicles       = vehicles,
  vmt            = vmt
)
save_json(listing, "listing")

log_ok("04_listing.R done")
