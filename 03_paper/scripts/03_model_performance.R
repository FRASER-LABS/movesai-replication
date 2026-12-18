# Source: results/03_model_performance.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/03_model_performance.R
#
# Table 2 / NGF R^2 range: per-pollutant MAE, RMSE, R^2.
# P34: every number comes from the ML API or from snapshot validation
# artifacts discovered via GET /snapshots. The legacy
# app/volume/params/model_metrics.txt read is retired.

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
log_step("03_model_performance.R -- API-only (P34)")

num = function(x, default = NA_real_) {
  if (is.null(x) || length(x) == 0) return(default)
  as.numeric(x[[1]])
}

served_codes = character(0)
rows = list()

for (code in POLLUTANT_CODES_ALL) {
  log_step(sprintf("GET /model/summary?pollutant=%s", code))
  summ = tryCatch(mvs_model_summary(code), error = function(e) {
    log_warn(sprintf("  /model/summary %s failed: %s", code, conditionMessage(e)))
    NULL
  })
  val = if (!is.null(summ)) summ$validation else NULL
  # rate_v2: manifests carry no r2/mae/rmse; overlay the promoted report's
  # two-part held-out figures (checked against the served heldout_cell row).
  if (isTRUE(summ$served) && file.exists(file.path(DATA_DIR, "rate_v2_validation.json"))) {
    val = mvs_rate_v2_val(code, summ)
  }
  served = isTRUE(summ$served) && !is.null(val) && !identical(val, NA)
  if (served) {
    served_codes = c(served_codes, code)
    rows[[code]] = list(
      pollutant = code,
      pollutant_label = pollutant_label(code),
      source = "/model/summary",
      served = TRUE,
      strategy = val$strategy %||% NA_character_,
      trees = num(val$trees_partA %||% val$trees),
      mae = num(val$mae),
      rmse = num(val$rmse),
      r2 = num(val$r2),
      sum_calibration_ratio = num(val$sum_calibration_ratio),
      mae_pct_of_mean = num(val$mae_pct_of_mean)
    )
    log_ok(sprintf("  %s served strategy=%s r2=%s", code,
                   rows[[code]]$strategy, rows[[code]]$r2))
  } else {
    log_warn(sprintf("  %s not served (or validation block absent); will try artifacts.validation", code))
    rows[[code]] = list(
      pollutant = code,
      pollutant_label = pollutant_label(code),
      source = NA_character_,
      served = FALSE,
      strategy = NA_character_,
      trees = NA_real_, mae = NA_real_, rmse = NA_real_, r2 = NA_real_,
      sum_calibration_ratio = NA_real_, mae_pct_of_mean = NA_real_
    )
  }
}

# Fill unserved (and any served-but-null) rows from the published validation
# index, discovered via GET /snapshots -- never a hardcoded bucket path.
log_step("GET /snapshots -> artifacts.validation")
idx = tryCatch(mvs_validation_index(), error = function(e) {
  log_fail(sprintf("validation index unavailable: %s", conditionMessage(e)))
  NULL
})

if (!is.null(idx)) {
  recs = if (is.data.frame(idx)) idx else {
    # index may be a list of records
    tryCatch(bind_rows(lapply(idx, as.list)), error = function(e) NULL)
  }
  if (is.null(recs) && is.list(idx)) {
    recs = bind_rows(lapply(seq_along(idx), function(i) {
      r = idx[[i]]
      if (is.null(r$pollutant_code) && !is.null(names(idx))) {
        r$pollutant_code = names(idx)[i]
      }
      as.list(r)
    }))
  }
  if (!is.null(recs) && nrow(recs) > 0) {
    for (i in seq_len(nrow(recs))) {
      code = as.character(recs$pollutant_code[i] %||% recs$code[i])
      if (!nzchar(code) || !code %in% POLLUTANT_CODES_ALL) next
      if (isTRUE(rows[[code]]$served) && is.finite(rows[[code]]$r2)) next
      rows[[code]]$source = "GET /snapshots artifacts.validation"
      rows[[code]]$strategy = as.character(recs$strategy[i] %||% "RT-W")
      rows[[code]]$trees = num(recs$trees[i])
      rows[[code]]$mae = num(recs$mae[i])
      rows[[code]]$rmse = num(recs$rmse[i])
      rows[[code]]$r2 = num(recs$r2[i])
      rows[[code]]$sum_calibration_ratio = num(recs$sum_calibration_ratio[i])
      rows[[code]]$mae_pct_of_mean = num(recs$mae_pct_of_mean[i])
      log_ok(sprintf("  %s from validation artifact r2=%s", code, rows[[code]]$r2))
    }
  }
}

table2 = bind_rows(rows) |>
  mutate(pollutant_label = pollutant_label(pollutant)) |>
  select(pollutant, pollutant_label, source, served, strategy, trees,
         mae, rmse, r2, sum_calibration_ratio, mae_pct_of_mean)

print(table2)

missing = table2$pollutant[!is.finite(table2$r2)]
if (length(missing)) {
  log_warn(sprintf("no API-sourced R2 for: %s -- paper must say so",
                   paste(missing, collapse = ", ")))
}

model_performance = list(
  source = c("GET /model/summary?pollutant=<code>",
             "GET /snapshots -> artifacts.validation"),
  strata_basis = "held-out full split (served bundle or published validation artifact)",
  served_codes = served_codes,
  by_pollutant = table2,
  table2_subset = TABLE2_POLLUTANTS,
  generated = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
)
save_json(model_performance, "model_performance")
save_csv(table2, "table2_metrics")
log_ok("03_model_performance.R done")
