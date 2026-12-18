# Source: results/05_case_study_1_pm25.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/05_case_study_1_pm25.R
#
# Case Study 1: Tompkins County, NY (geoid 36109), one year, three
# headline pollutants (CO2e / NOx / PM2.5) by sourcetype, with 95%
# prediction intervals from the held-out RMSE.
# P34: POST /activity/predict + POST /predict/batch + GET /model/summary.
# Never loads app/scripts/functions.R.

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

GEOID = "36109"
YEAR  = 2026L
CODES = c("98", "3", "110")

ST_LABEL = c(
  "11" = "Motorcycle", "21" = "Passenger car", "31" = "Passenger truck",
  "32" = "Light commercial truck", "41" = "Transit bus",
  "42" = "Intercity bus", "43" = "School bus", "51" = "Refuse truck",
  "52" = "Single-unit short-haul truck", "53" = "Single-unit long-haul truck",
  "54" = "Motor home", "61" = "Combination short-haul truck",
  "62" = "Combination long-haul truck"
)
st_name = function(code) {
  code = as.character(code)[1]
  if (code %in% names(ST_LABEL)) unname(ST_LABEL[[code]]) else sprintf("sourcetype %s", code)
}

mvs_provenance_reset()
log_step(sprintf("05: Tompkins %s %s -- activity + batch + RMSE CIs", GEOID, YEAR))

# Rows from the published snapshot detail (the activity the snapshot totals are
# built from). Since :v26 they include the off-network road type 1;
# POST /activity/predict returns the four on-network road types only, so a
# total built on it would leave out the off-network part (check_units.py
# compares this total with GET /emissions/baseline).
snap_detail = mvs_snapshot_detail_all("98", as.integer(YEAR))
activity = tibble::as_tibble(mvs_request_rows(
  snap_detail[as.character(snap_detail$geoid) == GEOID, , drop = FALSE]))
if (!nrow(activity)) stop("05: snapshot detail has no rows for the Tompkins geoid")
mvs_log_provenance("mvs_activity", "snapshot detail rows (activity)", n_rows = nrow(activity))
activity = activity |>
  mutate(across(any_of(c("geoid", "sourcetype", "fueltype", "regclass", "roadtype")),
                as.character),
         year = as.integer(YEAR),
         vmt = as.numeric(vmt),
         vehicles = as.numeric(vehicles))
log_ok(sprintf("activity %d rows", nrow(activity)))

predict_chunked = function(rows, pollutant, chunk = 20000L) {
  if (!nrow(rows)) return(numeric(0))
  preds = numeric(0)
  for (i in seq(1, nrow(rows), by = chunk)) {
    sub = rows[i:min(i + chunk - 1L, nrow(rows)), ]
    preds = c(preds, mvs_predict_batch(sub, pollutant))
  }
  preds
}

by_pollutant = list()
for (code in CODES) {
  rmse = mvs_heldout_rmse(code)
  preds = predict_chunked(activity, code)
  df = activity |>
    mutate(emissions = preds) |>
    group_by(sourcetype) |>
    summarise(emissions = sum(emissions), n_rows = n(), .groups = "drop") |>
    arrange(desc(emissions))
  total = sum(df$emissions)
  # Intervals are not computed here: 99_write_macros.R prints the served
  # R2 interval (POST /predict/batch se=true, h95_sum) for every total.
  df$share = df$emissions / total
  top1 = df[1, ]
  by_pollutant[[code]] = list(
    pollutant = code,
    pollutant_label = pollutant_label(code),
    total = total,
    n_rows = nrow(activity),
    rmse = rmse,
    top_sourcetype = as.character(top1$sourcetype),
    top_sourcetype_name = st_name(top1$sourcetype),
    top_sourcetype_share = as.numeric(top1$share),
    by_sourcetype = lapply(seq_len(nrow(df)), function(i) {
      list(sourcetype = as.character(df$sourcetype[i]),
           name = st_name(df$sourcetype[i]),
           emissions = df$emissions[i],
           n_rows = df$n_rows[i],
           share = df$share[i])
    })
  )
  log_ok(sprintf("  %s total=%.4g top=%s (%.1f%%)",
                 code, total,
                 top1$sourcetype, 100 * top1$share))
}

# Backward-compatible PM2.5 block for 99_write_macros / appendix.
pm = by_pollutant[["110"]]
pm_src = bind_rows(lapply(pm$by_sourcetype, as.data.frame))
case1 = list(
  geoid = GEOID,
  year = YEAR,
  pollutant_code = "110",
  pollutant_name = "PM25",
  total_emissions_pm25_tons = pm$total,
  by_sourcetype = lapply(pm$by_sourcetype, function(r) {
    list(sourcetype = r$sourcetype, emissions = r$emissions)
  }),
  top_sourcetype = pm$top_sourcetype,
  top_sourcetype_share = pm$top_sourcetype_share,
  by_pollutant = by_pollutant,
  interval_method = "served by the API at print time (99_write_macros.R, R2 h95_sum)",
  source = "POST /activity/predict + POST /predict/batch + GET /model/summary"
)

save_json(case1, "case_study_1")
save_csv(pm_src[, c("sourcetype", "emissions", "share")],
         "case_study_1_by_sourcetype")

log_ok("05_case_study_1_pm25.R done")
