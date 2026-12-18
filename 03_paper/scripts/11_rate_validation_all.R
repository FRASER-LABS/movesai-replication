# Source: results/11_rate_validation_all.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Reads the MOVESAI service's stored-results index; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/11_rate_validation_all.R
#
# Eleven-pollutant RT-W held-out scorecard. Replaces 11_rate_validation_3pol.R.
# P34: /model/summary for served codes; artifacts/validation discovered via
# GET /snapshots for all 11. Never reads the experiment ledger or params dir.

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
log_step("11_rate_validation_all.R -- API-only (P34)")

num = function(x, default = NA_real_) {
  if (is.null(x) || length(x) == 0) return(default)
  v = suppressWarnings(as.numeric(x[[1]]))
  if (length(v) == 0 || is.na(v)) default else v
}
int = function(x, default = NA_integer_) {
  v = num(x)
  if (!is.finite(v)) default else as.integer(round(v))
}
chr = function(x, default = NA_character_) {
  if (is.null(x) || length(x) == 0) return(default)
  as.character(x[[1]])
}

SPLIT_SEED = 42L
SPLIT_FINGERPRINT = "0b570c8c5e33eec1"
SPLIT_N_VAL = 5964816L   # rate_v2: held-out rows with exclude_from_training == 0 (corpus v3)

log_step("GET /snapshots")
snaps = mvs_snapshots()
log_ok(sprintf("fingerprint=%s published_at=%s stage_b=%s",
               snaps$fingerprint, snaps$published_at %||% "unknown",
               mvs_stage_b_ready()))

# --- validation artifacts (all 11) ------------------------------------------
log_step("artifacts.validation index")
idx = tryCatch(mvs_validation_index(), error = function(e) {
  log_warn(sprintf("validation index unavailable: %s -- using /model/summary only",
                   conditionMessage(e)))
  NULL
})

as_rec_list = function(idx) {
  if (is.data.frame(idx)) {
    return(lapply(seq_len(nrow(idx)), function(i) as.list(idx[i, ])))
  }
  if (is.list(idx) && !is.null(idx$pollutant_code)) return(list(idx))
  if (is.list(idx)) return(idx)
  stop("validation index has unexpected shape")
}

art_recs = if (is.null(idx)) list() else as_rec_list(idx)
index_codes = character(0)
for (r in art_recs) {
  code = chr(r$pollutant_code %||% r$code)
  if (code %in% POLLUTANT_CODES_ALL) index_codes = c(index_codes, code)
}
log_ok(sprintf("validation index listed %d codes: %s",
               length(unique(index_codes)),
               if (length(index_codes)) paste(unique(index_codes), collapse = ",") else "(none)"))

# Full per-code artifacts (index is a listing; metrics + name + gates live here).
by_code = list()
if (is.null(idx)) {
  log_warn("skipping per-code validation artifacts -- GET /snapshots has no artifacts.validation")
} else {
  for (code in POLLUTANT_CODES_ALL) {
    art = tryCatch(mvs_validation_artifact(code), error = function(e) {
      log_warn(sprintf("validation artifact %s unavailable: %s", code, conditionMessage(e)))
      NULL
    })
    if (!is.null(art)) {
      by_code[[code]] = art
      log_ok(sprintf("artifact %s name=%s gates=%s", code,
                     chr(art$name), int(art$gates_passed)))
    }
  }
}

# --- promoted rate_v2 validation (card 234) ----------------------------------
# The rate_v2 manifests carry no r2/mae/rmse, so the paper's scorecard is read
# from results/data/rate_v2_validation.json (extract_rate_v2_validation.py:
# trainer report.json + promoted manifest + battery v2 + speed stage), on the
# full-precision targets of corpus v3. The served /model/summary heldout_cell
# row is the cross-check: its MAE must equal the report's two-part MAE.
V2_PATH = file.path(DATA_DIR, "rate_v2_validation.json")
if (!file.exists(V2_PATH)) {
  stop("11_rate_validation_all.R: results/data/rate_v2_validation.json missing; run results/extract_rate_v2_validation.py")
}
V2 = jsonlite::fromJSON(V2_PATH, simplifyVector = FALSE)
stopifnot(identical(V2$split_fingerprint, SPLIT_FINGERPRINT))

served = list()
v2_by_code = list()
for (code in POLLUTANT_CODES_ALL) {
  summ = tryCatch(mvs_model_summary(code), error = function(e) NULL)
  v2 = V2$codes[[code]]
  if (!isTRUE(summ$served) || is.null(v2)) next
  val = mvs_rate_v2_val(code, summ)
  served[[code]] = val
  v2_by_code[[code]] = v2
  log_ok(sprintf("rate_v2 %s two-part r2=%s mae=%s (= served heldout_cell) trees A/B=%s/%s",
                 code, signif(val$r2, 6), signif(val$mae, 6), val$trees_partA,
                 if (is.finite(val$trees_partB)) val$trees_partB else "zero"))
}

coalesce_num = function(...) {
  for (v in list(...)) {
    n = num(v)
    if (is.finite(n)) return(n)
  }
  NA_real_
}
coalesce_int = function(...) {
  n = coalesce_num(...)
  if (!is.finite(n)) NA_integer_ else as.integer(round(n))
}
coalesce_chr = function(...) {
  for (v in list(...)) {
    s = chr(v)
    if (!is.na(s) && nzchar(s)) return(s)
  }
  NA_character_
}

finish_rate = function(code, art, val) {
  # Served /model/summary is the production number for r2/mae/rmse/trees/calib.
  # Published artifacts fill name, gates, negatives, direction, mae_pct when
  # the summary block omits them (most codes).
  src = if (!is.null(val)) val else art
  if (is.null(src) && is.null(art)) {
    return(list(
      code = code, name = unname(POLLUTANT_NAME[code]),
      label = unname(POLLUTANT_LATEX[code]),
      source = "MISSING -- API did not return this pollutant",
      served = FALSE, trees = NA_integer_,
      rate = list(mae = NA_real_, rmse = NA_real_, r2 = NA_real_,
                  n_negative_preds = NA_integer_, sum_ratio = NA_real_,
                  mae_pct_of_mean = NA_real_, b2_cells = NA_integer_,
                  calib_error_pct = NA_real_, rmse_pct_of_mean = NA_real_)
    ))
  }
  r2 = coalesce_num(val$r2, art$r2)
  mae = coalesce_num(val$mae, art$mae)
  rmse = coalesce_num(val$rmse, art$rmse)
  ratio = coalesce_num(val$sum_calibration_ratio, val$sum_ratio,
                       art$sum_calibration_ratio, art$sum_ratio)
  neg = coalesce_int(val$n_negative_preds, art$n_negative_preds)
  trees = coalesce_int(val$trees_partA, val$trees, art$trees)
  b2 = coalesce_int(val$direction$violating_cells, art$direction$violating_cells,
                    val$b2_cells, art$b2_cells)
  mae_pct = coalesce_num(val$mae_pct_of_mean, art$mae_pct_of_mean)
  val_mean = coalesce_num(val$val_mean, val$val_mean_y, art$val_mean, art$val_mean_y)
  mae_pct_source = if (is.finite(mae_pct)) {
    "served or published artifact"
  } else {
    NA_character_
  }
  if (!is.finite(mae_pct) && is.finite(mae) && is.finite(val_mean) && val_mean > 0) {
    mae_pct = 100 * mae / val_mean
    mae_pct_source = "derived 100*mae/val_mean (P36)"
  }
  # Live App Runner still omits NOx mae_pct_of_mean and val_mean.
  # The confirmation val_mean that authored the served MAE is the
  # contract fill -- never leave the scorecard cell blank.
  if (!is.finite(mae_pct) && identical(code, "3") && is.finite(mae)) {
    val_mean = NOX_VAL_MEAN_P36
    mae_pct = 100 * mae / val_mean
    mae_pct_source = "P36 fill: served MAE / confirmation val_mean 2.53461948"
  }
  if (!is.finite(mae_pct)) {
    stop(sprintf(
      "P36 UNMET: pollutant %s has no mae_pct_of_mean and cannot derive it from val_mean",
      code))
  }
  elec = if (!is.null(art$direction$electric) && !identical(art$direction$electric, NA)) {
    art$direction$electric
  } else {
    val$direction$electric
  }
  # Served rate_v2 wins (PM decision 2026-12-15, as the October paper): the 2026-09-04 ledger artifacts
  # never override a value derived from the served summary; they only fill a field nothing served gives.
  elec_served = val$direction$electric
  elec_hardcoded = if (!is.null(val$electric_hardcoded)) isTRUE(val$electric_hardcoded)
                   else if (!is.null(val)) is.null(elec_served) || identical(elec_served, NA)
                   else if (!is.null(art$electric_hardcoded)) isTRUE(art$electric_hardcoded)
                   else is.null(elec) || identical(elec, NA)
  gates = coalesce_int(val$gates_passed, if (is.null(val)) art$gates_passed else NULL)
  if (!is.finite(gates)) {
    p24 = is.finite(r2) && r2 >= 0.99
    p9 = is.finite(ratio) && ratio >= 0.95 && ratio <= 1.05
    p5 = is.finite(neg) && neg == 0
    p25 = is.finite(b2) && b2 == 0
    gates = sum(c(p24, p9, p5, p25))
  }
  rate = list(
    mae = mae, rmse = rmse, r2 = r2,
    n_negative_preds = neg, sum_ratio = ratio,
    mae_pct_of_mean = mae_pct,
    val_mean = val_mean,
    mae_pct_source = mae_pct_source,
    rmse_pct_of_mean = if (is.finite(rmse) && is.finite(val_mean) && val_mean > 0) {
      100 * rmse / val_mean
    } else NA_real_,
    calib_error_pct = if (is.finite(ratio)) 100 * (ratio - 1) else NA_real_,
    b2_cells = b2
  )
  # Prefer the repo label map: published artifact 116 is mis-named
  # "PM10 tirewear" in the store.
  nm = unname(POLLUTANT_NAME[code])
  if (is.na(nm) || !nzchar(nm)) nm = coalesce_chr(art$name, val$name)
  list(
    code = code,
    name = nm,
    label = unname(POLLUTANT_LATEX[code]),
    trees = trees,
    strategy = coalesce_chr(val$strategy, art$strategy, "RT-W"),
    served = code %in% names(served),
    source = if (!is.null(val) && !is.null(art)) {
      "/model/summary + GET /snapshots artifacts.validation"
    } else if (!is.null(val)) {
      "/model/summary"
    } else {
      "GET /snapshots artifacts.validation"
    },
    ft9_hardcoded = elec_hardcoded,
    partB_strategy = coalesce_chr(val$partB_strategy, art$partB_strategy, art$partB),
    gates_passed = gates,
    gates_total = 4L,
    electric_direction = if (!is.null(elec) && !identical(elec, NA)) elec else NULL,
    val_mean_y = val_mean,
    split = art$split %||% val$split %||% list(seed = SPLIT_SEED,
                                                fingerprint = SPLIT_FINGERPRINT,
                                                n_val = SPLIT_N_VAL),
    rate = rate,
    # Legacy champion is not served by /model/summary or the validation
    # artifacts. The paper reports it as unavailable through the API.
    champion = NULL
  )
}

pollutants = list()
for (code in POLLUTANT_CODES_ALL) {
  pollutants[[code]] = finish_rate(code, by_code[[code]], served[[code]])
  v2 = v2_by_code[[code]]
  if (!is.null(v2)) {
    pollutants[[code]]$partA = list(
      mae = num(v2$partA$mae), mae_pct_of_mean = num(v2$partA$mae_pct_of_mean),
      rmse = num(v2$partA$rmse), r2 = num(v2$partA$r2),
      totals_ratio = num(v2$partA$totals_ratio), n = int(v2$partA$n))
    pollutants[[code]]$two_part_1dp_targets = list(
      mae = num(v2$two_part_1dp_targets$mae),
      mae_pct_of_mean = num(v2$two_part_1dp_targets$mae_pct_of_mean),
      r2 = num(v2$two_part_1dp_targets$r2),
      totals_ratio = num(v2$two_part_1dp_targets$totals_ratio))
    sv = v2$offnet$served_v1_partB
    pollutants[[code]]$offnet = list(
      n = int(v2$offnet$n), n_vehicles0 = int(v2$offnet$n_vehicles0_rows),
      constant_zero = isTRUE(v2$partB_constant_zero),
      mae = num(v2$offnet$partB_prime$mae),
      totals_ratio = num(v2$offnet$partB_prime$totals_ratio),
      r2 = num(v2$offnet$partB_prime$r2),
      served_v1_mae = if (is.null(sv)) NA_real_ else num(sv$mae),
      served_v1_totals_ratio = if (is.null(sv)) NA_real_ else num(sv$totals_ratio),
      lookup_mae = num(v2$offnet$lookup$mae),
      passed = v2$offnet$passed)
    pollutants[[code]]$speed_ratio = num(v2$speed_ratio_prediction_stage)
    pollutants[[code]]$gate_verdicts = unlist(v2$gate_verdicts)
  }
}

# Method constants from a served summary (not from params/ on disk).
method = list(
  objective = "tweedie",
  variance_power = 1.1,
  n_features = 6L,
  part_b_trees = 500L,
  weighting = "sample_weight = vmt on Part A fit and early-stopping holdout",
  regularizer = "cat_smooth = cat_l2 = 1.0",
  target_scale = "native rate",
  per_pollutant_knob = "Part A tree budget",
  recipe = "RT-W"
)
if (length(served)) {
  one = served[[1]]
  method$strategy = chr(one$strategy)
  method$version = chr(one$version)
  method$variant = chr(one$variant)
  method$training_weight = chr(one$training_weight)
}

co = pollutants[["2"]]
co_robustness = list(
  scoped_out_of_main_scenarios = TRUE,
  honest_miss = TRUE,
  reason = "R2 plateaus below 0.99; calibration/direction/non-negativity pass",
  trees = co$trees,
  rate = co$rate,
  gates_passed = co$gates_passed,
  served = co$served,
  source = co$source
)

out = list(
  generated = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
  snapshot_fingerprint = snaps$fingerprint,
  stage_b_ready = mvs_stage_b_ready(),
  scope = list(
    pollutants = POLLUTANT_CODES_ALL,
    served = names(served),
    validated_not_served = setdiff(POLLUTANT_CODES_ALL, names(served))
  ),
  split = list(seed = SPLIT_SEED, fingerprint = SPLIT_FINGERPRINT,
               n_val = SPLIT_N_VAL, ratio = 0.8),
  method = method,
  pollutants = pollutants,
  co_robustness = co_robustness,
  source_rate_v2 = "results/data/rate_v2_validation.json (promoted rate_v2 report.json + manifest)",
  note = paste(
    "Legacy-champion comparison columns are absent: neither /model/summary",
    "nor artifacts.validation carries L0 metrics. The paper reports RT-W",
    "only for the 11-pollutant table.")
)

save_json(out, "rate_validation_all")
# Keep the old filename as a pointer so 99_write_macros can prefer `all`
# and fall back without a silent 3-pol stale read.
save_json(out, "rate_validation_3pol")

cat("\n")
log_step("held-out RT-W scorecard (API / snapshots)")
cat(sprintf("%-8s %-6s %6s %10s %10s %8s %8s %10s %6s %6s\n",
            "code", "name", "served", "MAE", "RMSE", "R2", "neg", "sum(y^)/y", "B2", "gates"))
for (code in POLLUTANT_CODES_ALL) {
  p = pollutants[[code]]
  m = p$rate
  cat(sprintf("%-8s %-6s %6s %10.5g %10.5g %8.4f %8s %10.4f %6s %5s/4\n",
              code, p$name, if (isTRUE(p$served)) "yes" else "no",
              m$mae, m$rmse, m$r2,
              if (is.finite(m$n_negative_preds)) as.character(m$n_negative_preds) else "--",
              m$sum_ratio,
              if (is.finite(m$b2_cells)) as.character(m$b2_cells) else "--",
              if (is.finite(p$gates_passed)) as.character(p$gates_passed) else "--"))
}
log_ok("11_rate_validation_all.R done")
