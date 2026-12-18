# Source: results/13_co2e_trajectory_snapshots.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/13_co2e_trajectory_snapshots.R
#
# Stage B: regenerate every published CO2e national total from snapshot
# objects discovered via GET /snapshots. Never adjust an old number.
# Never interpolate a missing year. Never POST a whole-country
# /emissions/baseline (those cost ~15 s on v18 and restarted the host).
#
# If 2000 or 2060 (or any other year the manuscript wants) is not in the
# published object list, it is recorded as missing. The paper must say so.

.detect_root = function() {
  r = Sys.getenv("MOVESAI_REPO_ROOT", unset = "")
  if (nzchar(r) && file.exists(file.path(r, "03_paper", "scripts", "00_setup.R"))) return(r)
  if (file.exists(file.path(getwd(), "03_paper", "scripts", "00_setup.R"))) return(getwd())
  if (basename(getwd()) == "scripts" && file.exists("00_setup.R")) {
    return(normalizePath("../.."))
  }
  stop("cannot find movesai repo root; set MOVESAI_REPO_ROOT")
}
Sys.setenv(MOVESAI_REPO_ROOT = .detect_root())
source(file.path(Sys.getenv("MOVESAI_REPO_ROOT"), "03_paper", "scripts", "00_setup.R"))

mvs_provenance_reset()
log_step("13_co2e_trajectory_snapshots.R -- snapshot objects only (P34)")

if (identical(API_BASE, "http://127.0.0.1:8001") && !nzchar(MOVESAI_ML_API_KEY)) {
  stop(paste0(
    "13_co2e_trajectory_snapshots.R: MOVESAI_API_BASE is the local default ",
    "and MOVESAI_ML_API_KEY is unset. Per PLAN Part 2: stop. Do not invent ",
    "a data path. Set MOVESAI_API_BASE and MOVESAI_ML_API_KEY, then re-run ",
    "results/smoke_api.R first."))
}

snaps = mvs_snapshots(refresh = TRUE)
if (!mvs_stage_b_ready()) {
  stop(sprintf(
    "13_co2e_trajectory_snapshots.R: Stage B has not fired (fingerprint=%s). Refusing the old CO2e grid.",
    snaps$fingerprint))
}

objects = snaps$objects
if (!is.data.frame(objects)) objects = dplyr::bind_rows(objects)
slug = pollutant_slug("98")
years = sort(unique(as.integer(objects$year[objects$slug == slug])))
if (!length(years)) {
  stop("13_co2e_trajectory_snapshots.R: GET /snapshots lists no CO2e objects")
}
log_ok(sprintf("fingerprint=%s published CO2e years: %s",
               snaps$fingerprint, paste(years, collapse = ",")))

WANTED_ENDPOINTS = c(2000L, 2060L)
missing_years = setdiff(WANTED_ENDPOINTS, years)
if (length(missing_years)) {
  log_warn(sprintf(
    "published objects do not include year(s) %s -- will NOT interpolate or compute country-tier",
    paste(missing_years, collapse = ",")))
}

rows = lapply(years, function(yr) {
  log_step(sprintf("mvs_snapshot_national(98, %s)", yr))
  nat = mvs_snapshot_national("98", yr)
  em = as.numeric(nat$emissions[[1]])
  tibble::tibble(
    pollutant = "98",
    year = as.integer(yr),
    emissions = em,
    source = "GET /snapshots -> object national.emissions"
  )
})
traj = dplyr::bind_rows(rows)

decline = list(
  from_year = 2000L,
  to_year = 2060L,
  from_emissions = NA_real_,
  to_emissions = NA_real_,
  pct_decline = NA_real_,
  status = "missing_endpoints"
)
if (all(c(2000L, 2060L) %in% traj$year)) {
  e0 = traj$emissions[traj$year == 2000L][1]
  e1 = traj$emissions[traj$year == 2060L][1]
  decline = list(
    from_year = 2000L,
    to_year = 2060L,
    from_emissions = e0,
    to_emissions = e1,
    pct_decline = if (is.finite(e0) && e0 != 0) (e0 - e1) / e0 else NA_real_,
    status = "from_snapshot_objects"
  )
}

out = list(
  generated = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  fingerprint = snaps$fingerprint,
  published_at = snaps$published_at %||% NA_character_,
  pollutant = "98",
  n_years = nrow(traj),
  years = years,
  missing_years = missing_years,
  trajectory = traj,
  decline_2000_2060 = decline,
  note = paste(
    "Whole-country CO2e totals from published snapshot objects only.",
    "No linear stand-in. No country-tier POST /emissions/baseline.",
    if (length(missing_years)) {
      sprintf("Years not in the store: %s.", paste(missing_years, collapse = ", "))
    } else ""
  )
)
save_json(out, "co2e_trajectory")
save_csv(traj, "co2e_trajectory")

log_ok(sprintf("13_co2e_trajectory_snapshots.R done (%d years, missing=%s)",
               nrow(traj),
               if (length(missing_years)) paste(missing_years, collapse = ",") else "none"))
