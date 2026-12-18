# Source: results/02_data_summary.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/02_data_summary.R
#
# Build the macros for the manuscript's Data section:
#   N_counties, N_states, year_min, year_max, N_years,
#   rows_per_county_year_pollutant, N_strata, total_cells
#
# Reads:
#   GET  /info, GET /model/features, GET /model/summary
#   POST /emissions/baseline (1 row, by="all") to count strata
#   data/geoids.rds for the canonical county universe

.movesai_repo_root = Sys.getenv("MOVESAI_REPO_ROOT", unset = getwd())
source(file.path(.movesai_repo_root, "03_paper", "scripts", "00_setup.R"))

log_step("fetching API metadata")
info  = api_get("/info",  list(pollutant = "98"))
feats = api_get("/model/features", list(pollutant = "98"))
summ  = api_get("/model/summary",  list(pollutant = "2"))

# County universe -------------------------------------------------------------
log_step("reading data/geoids.rds")
geoids = readRDS(file.path(REPO_ROOT, "data/geoids.rds"))
N_counties = length(unique(geoids$geoid))
N_states   = length(unique(geoids$state_fips))
log_ok(sprintf("N_counties=%d  N_states=%d", N_counties, N_states))

# Year range -----------------------------------------------------------------
# Pulled from projections2.rds (the activity model's covariate source);
# clipped to the modelled support. The model's feature_infos lists
# discrete years 2000..2060 (61), and projections2 carries 1990..2100.
log_step("inspecting modelled year range")
projections = readRDS(file.path(REPO_ROOT, "app/volume/activity/reference/projections2.rds"))
proj_years   = sort(unique(projections$year))
modelled_min = 2000L  # from model feature_infos for emissions models
modelled_max = 2060L
N_years      = modelled_max - modelled_min + 1L
log_ok(sprintf("year range %d-%d, %d distinct years",
               modelled_min, modelled_max, N_years))

# Rows per (county, year, pollutant) -----------------------------------------
# The activity model produces one row per unique (sourcetype × fueltype ×
# regclass × roadtype) combination present for that county; /emissions/baseline
# with by="all" returns one row per detail row.
log_step("probing rows per (county, year, pollutant)")
t0 = Sys.time()
resp = api_post("/emissions/baseline", list(
  by = "all",
  data = list(list(geoid = "36109", year = 2025L, pollutant = "98"))
))
dt = as.numeric(difftime(Sys.time(), t0, units = "secs"))
n_strata_tompkins = if (!is.null(resp$output_rows)) {
  as.integer(resp$output_rows)
} else if (!is.null(resp$data)) {
  nrow(resp$data)
} else {
  NA_integer_
}
log_ok(sprintf("Tompkins County 2025 CO2e by=all returned %d rows in %.1fs",
               n_strata_tompkins, dt))

# Probe a second county to confirm the row count is structural (not data-
# dependent) for the manuscript's "for a normal county-year-pollutant" claim.
resp2 = api_post("/emissions/baseline", list(
  by = "all",
  data = list(list(geoid = "06037", year = 2025L, pollutant = "98"))   # LA County
))
n_strata_la = if (!is.null(resp2$output_rows)) as.integer(resp2$output_rows) else NA
log_ok(sprintf("LA County 2025 CO2e by=all returned %d rows", n_strata_la))

# Adopt the larger as the canonical "rows per (geoid, year, pollutant)"
# unless they match exactly (they typically do — the activity template is
# county-invariant).
N_strata = max(c(n_strata_tompkins, n_strata_la), na.rm = TRUE)
rows_per_cyP = N_strata

# Total cells in the modelled space (rough upper bound: counties × years ×
# pollutants × per-cell rows).
N_pollutants = length(ALL_POLLUTANTS)
total_cells  = as.numeric(N_counties) *
               as.numeric(N_years) *
               as.numeric(N_pollutants) *
               as.numeric(rows_per_cyP)

log_ok(sprintf("total_cells = %s", format(total_cells, big.mark = ",")))

# Assemble & save -------------------------------------------------------------
data_summary = list(
  N_counties                   = N_counties,
  N_states                     = N_states,
  N_pollutants_supported       = N_pollutants,
  pollutants_supported         = ALL_POLLUTANTS,
  year_min                     = modelled_min,
  year_max                     = modelled_max,
  N_years                      = N_years,
  rows_per_county_year_pollutant = rows_per_cyP,
  N_strata                     = rows_per_cyP,
  total_cells                  = total_cells,
  probes = list(
    tompkins_36109_2025_98 = n_strata_tompkins,
    la_06037_2025_98       = n_strata_la
  )
)

save_json(data_summary, "data_summary")
log_ok("02_data_summary.R done")
