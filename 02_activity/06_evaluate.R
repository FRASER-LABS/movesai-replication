# 06_evaluate.R -- evaluation. The scoring functions (record_scores, sel_metric, gate_K1, gate_K4, k5_strata,
# gate_K6, hessian_precheck) live in R/functions.R and are called by 05_train.R for every run.
# Standalone use:
#   Rscript 02_activity/runme.R 06 --select [--sample selection|full] [--split county5]   (R6 ranking with gates K1-K6 -> runs/selection/)
#   Rscript 02_activity/runme.R 06 --tracts <run_id> [--year 2023] [--trees n]
#     --trees n cuts the run to n trees (both stages of a two-model run) before predicting, as finalists.json does.
#     K3 floor: k3_floor() (2026-12-14) = margin x the lowest county light-duty vehicles per person in the training table
#     (counties with pop >= small_county_pop); the fixed 0.2 sat above real counties (Kings County NY 0.18).
#     K2 (adding up: median tract sum / county prediction over the 20 prototype counties, Connecticut
#     skipped) and K3 (light-duty vehicles per person, middle 90% of tracts; vehicles runs only).
#     Needs a run saved with --save-model. Writes runs/<run_id>/tracts.csv and tracts.json.
#     The leaderboard is append-only, so K2/K3 live in the run folder, not on the board row.
#     Also writes tract spread columns (n_tracts, within10, county_nei, spread_p10/p50/p90, cor_log_density,
#     slope_log_density) to tracts.csv, more fields to tracts.json, and tract_rates.csv. K2/K3 are unchanged.
#   Rscript 02_activity/runme.R 06 --popcheck <run_id>
#     Input population x 1.10 on 100 test-fold county-years and 100 tracts (seed 42); writes pop_response.json
#     with density_fixed (area x 1.10 too; ratios should be 1.10) and density_moves (area unchanged).
#   Rscript 02_activity/runme.R 06 --m1 <run_id>
#     Rebuilds the run's held-out fold, predicts with the shared predictor, asserts the county-year totals equal
#     county_totals.csv, writes m1_splits.csv (scores by NEI status, year kind, year block, class).
# All prediction goes through load_run() / predict_total() / predict_areas() in R/functions.R.
suppressPackageStartupMessages({ library(lightgbm) })
o = parse_opts(commandArgs(trailingOnly = TRUE))
write_json_run = function(x, f) jsonlite::write_json(x, f, auto_unbox = TRUE, pretty = TRUE, digits = NA, na = "null")
nearest_support = function(base, yr) {
  sup_f = act_path(base$paths$year_support)
  if (!file.exists(sup_f)) stop("Needs ", sup_f, " (02_features.R)")
  sup = fread(sup_f); yy = unique(sup$year); sup[year == yy[which.min(abs(yy - yr))]][, year := yr]
}

# ---- --tracts ---------------------------------------------------------------------------------
tracts_main = function(rid, yr, trees = NULL) {
  base = read_config()
  rdir = act_path(base$paths$runs_dir, rid)
  if (!file.exists(file.path(rdir, "model.txt"))) stop("No saved model in ", rdir, "; rerun 05_train.R with --save-model")
  run = load_run(rid); if (!is.null(trees)) run = truncate_run(run, trees); rc = run$rc; target = run$target
  test = tract_test_counties(); skip = unlist(rc$gates$K2_adding_up$skip_states)
  if ("CT" %in% skip) test = test[substr(test, 1, 2) != "09"]   # CT: legacy counties vs planning regions (R9)
  tracts = read_tracts()[parent_geoid %in% test]
  cf = county_features(yr, tracts)
  af = area_features(tracts, yr, cf)
  sup = nearest_support(base, yr)
  td = predict_areas(run, af, yr, sup = sup, county_feats = cf)
  cd = predict_areas(run, cf[geoid %in% test], yr, sup = sup, county_feats = cf)
  per_tract = td[, .(pred = sum(pred), ldv = sum(pred[sourcetype %in% LDV_SOURCETYPES])), by = .(geoid)]
  per_tract = merge(per_tract, af[, .(geoid, parent_geoid, pop, density = density_pw)], by = "geoid")
  k2 = merge(per_tract[, .(tract_sum = sum(pred)), by = .(geoid = parent_geoid)], cd[, .(county_pred = sum(pred)), by = geoid], by = "geoid")
  k2[, ratio := tract_sum / county_pred]
  g2 = rc$gates$K2_adding_up; g3 = rc$gates$K3_plausible
  out = list(run_id = rid, year = yr, target = target, trees = if (is.null(trees)) NA_integer_ else as.integer(trees), K2_median = median(k2$ratio),
             K2_pass = median(k2$ratio) >= g2$low && median(k2$ratio) <= g2$high, K2_counties = nrow(k2))
  if (target == "vehicles") {
    vpp = per_tract$ldv / per_tract$pop
    out$K3_p05 = unname(quantile(vpp, 0.05)); out$K3_p95 = unname(quantile(vpp, 0.95))
    fl = k3_floor(read_config());   # current base.yml rule, not the run's saved config
    out$K3_low = fl$low; out$K3_high = g3$high; out$K3_low_min_value = fl$min_value; out$K3_low_min_geoid = fl$min_geoid
    out$K3_low_min_year = fl$min_year; out$K3_low_rule = sprintf("%s x lowest county value with pop >= %s", fl$margin, fl$min_pop)
    out$K3_pass = out$K3_p05 >= fl$low && out$K3_p95 <= g3$high
  }
  # spread of a tract's per-person quantity around its county's predicted per-person quantity
  cty_pp = merge(cd[, .(county_pred = sum(pred)), by = geoid], cf[, .(geoid, county_pop = pop)], by = "geoid")
  cty_pp[, county_pp := county_pred / county_pop]
  tr = merge(per_tract, cty_pp[, .(parent_geoid = geoid, county_pp)], by = "parent_geoid")
  tr[, rel_rate := (pred / pop) / county_pp]
  st = tr[pop > 0 & is.finite(rel_rate), {
    ok = rel_rate > 0 & density > 0
    lr = log(rel_rate[ok]); ld = log(density[ok])
    enough = length(lr) >= 5
    q = quantile(rel_rate, c(0.1, 0.5, 0.9), names = FALSE)
    .(n_tracts = .N, flat_share = mean(abs(rel_rate - 1) < 0.01), spread_p10 = q[1], spread_p50 = q[2], spread_p90 = q[3],
      cor_log_density = if (enough) cor(lr, ld) else NA_real_,
      slope_log_density = if (enough && var(ld) > 0) cov(lr, ld) / var(ld) else NA_real_)
  }, by = parent_geoid]
  setnames(st, "parent_geoid", "geoid")
  # NEI mean total of the county: one figure per cell (the rate does not depend on regulatory class)
  kc = intersect(c("sourcetype", "fueltype", "roadtype"), names(cd))
  nei_cty = if (all(c("nei_rate", "nei_status") %in% names(cd))) {
    cu = unique(cd[nei_status == "ok", c("geoid", kc, "nei_rate"), with = FALSE])
    cu = merge(cu, cf[, .(geoid, pop)], by = "geoid")
    cu[, .(county_nei = sum(nei_rate * pop / 1000)), by = geoid]
  } else data.table(geoid = character(), county_nei = numeric())
  k2 = merge(k2, st, by = "geoid", all.x = TRUE)
  k2 = merge(k2, nei_cty, by = "geoid", all.x = TRUE)
  k2[, within10 := ratio >= 0.9 & ratio <= 1.1]
  setcolorder(k2, c("geoid", "tract_sum", "county_pred", "ratio", "n_tracts", "within10", "county_nei"))
  setorder(k2, geoid)
  enough = k2[!is.na(n_tracts) & n_tracts >= 5]
  no_nei = if ("nei_status" %in% names(td)) td[nei_status != "ok", sum(pred)] / td[, sum(pred)] else NA_real_
  big = tr[parent_geoid %in% enough$geoid & pop > 0 & is.finite(rel_rate)]   # flat: tract rate within 1% of the county's, a population share in effect
  out = c(out, list(flat_share_tracts = big[, mean(abs(rel_rate - 1) < 0.01)], flat_share_county_median = median(enough$flat_share), within10_count = sum(k2$within10), ratio_min = min(k2$ratio), ratio_median = median(k2$ratio), ratio_max = max(k2$ratio),
                    spread_p10_median = median(enough$spread_p10), spread_p90_median = median(enough$spread_p90),
                    cor_log_density_median = median(enough$cor_log_density, na.rm = TRUE),
                    slope_log_density_median = median(enough$slope_log_density, na.rm = TRUE),
                    n_counties_5plus = nrow(enough), share_pred_no_nei = no_nei))
  fwrite(k2, file.path(rdir, "tracts.csv"))
  write_json_run(out, file.path(rdir, "tracts.json"))
  fwrite(tr[, .(geoid, parent_geoid, pop, density, pred, rel_rate)], file.path(rdir, "tract_rates.csv"))
  str(out)
}

# ---- --popcheck --------------------------------------------------------------------------------
popcheck_main = function(rid) {
  base = read_config()
  rdir = act_path(base$paths$runs_dir, rid)
  run = load_run(rid)
  ct = fread(file.path(rdir, "county_totals.csv"), colClasses = c(geoid = "character"))
  set.seed(42); pick = ct[sample.int(nrow(ct), min(100, nrow(ct))), .(geoid, year)]
  tracts_all = read_tracts(); test = tract_test_counties()
  scale_one = function(a, f, keep_density) {
    a = copy(a); a[, `:=`(pop = pop * f)]
    if (keep_density) a[, area_land := area_land * f] else a[, `:=`(density_la = density_la * f, density_pw = density_pw * f)]
    a
  }
  tot = function(x) x[, .(tot = sum(pred)), by = .(geoid, year)]
  ratios = function(keep) {   # counties: one call per year
    r = rbindlist(lapply(sort(unique(pick$year)), function(y) {
      cf = county_features(y, tracts_all); a = cf[geoid %in% pick[year == y, geoid]]
      sup = nearest_support(base, y)
      b0 = tot(predict_areas(run, a, y, sup = sup, county_feats = cf))
      a1 = scale_one(a, 1.10, keep)
      b1 = tot(predict_areas(run, a1, y, sup = sup, county_feats = cf))
      merge(b0, b1, by = c("geoid", "year"), suffixes = c("0", "1"))[, ratio := tot1 / tot0]
    }))
    cf = county_features(2023L, tracts_all); af = area_features(tracts_all[parent_geoid %in% test], 2023L, cf)
    set.seed(42); a = af[sample.int(nrow(af), min(100, nrow(af)))]
    sup = nearest_support(base, 2023L)
    b0 = tot(predict_areas(run, a, 2023L, sup = sup, county_feats = cf))
    a1 = scale_one(a, 1.10, keep)
    b1 = tot(predict_areas(run, a1, 2023L, sup = sup, county_feats = cf))   # parent county features stay at baseline
    rt = merge(b0, b1, by = c("geoid", "year"), suffixes = c("0", "1"))[, ratio := tot1 / tot0]
    s = function(x) list(n = length(x), min = min(x), median = median(x), max = max(x), share_below_1 = mean(x < 1 - 1e-9))   # below 1: more people, smaller total
    list(counties = s(r$ratio), tracts = s(rt$ratio))
  }
  fixed = ratios(TRUE); moves = ratios(FALSE)
  within = function(v) all(c(v$counties$min, v$counties$max, v$tracts$min, v$tracts$max) >= 1.10 * 0.999 &
                           c(v$counties$min, v$counties$max, v$tracts$min, v$tracts$max) <= 1.10 * 1.001)
  out = list(run_id = rid, population_factor = 1.10, density_fixed = fixed, density_moves = moves,
             density_fixed_pass = within(fixed))
  write_json_run(out, file.path(rdir, "pop_response.json")); str(out)
}

# ---- --m1 ---------------------------------------------------------------------------------------
m1_main = function(rid) {
  base = read_config()
  rdir = act_path(base$paths$runs_dir, rid)
  run = load_run(rid); rc = run$rc
  rg = run_grid(rc, test_only = TRUE)
  d = rg$g[rg$m$test]; sp = rg$sp
  d[, pred := predict_total(run, d)][, true := value]
  d = merge(d, sp[, .(geoid, size_group)], by = "geoid")
  mine = county_totals(d, sp)[, .(geoid, year, pred)]
  ref = fread(file.path(rdir, "county_totals.csv"), colClasses = c(geoid = "character"))[, .(geoid, year, ref = pred)]
  chk = merge(mine, ref, by = c("geoid", "year"), all = TRUE)
  rel = abs(chk$pred - chk$ref) / pmax(abs(chk$ref), 1e-12)
  if (anyNA(rel) || max(rel) > 1e-6) stop(sprintf("--m1: county-year totals differ from county_totals.csv (max rel diff %.3g, %d unmatched)", max(rel, na.rm = TRUE), sum(is.na(rel))))
  cat(sprintf("m1: %d county-years match county_totals.csv (max rel diff %.2e)\n", nrow(chk), max(rel)))
  d[, `:=`(year_kind = nei_year_block(year),
           year_block = fifelse(year <= 2010, "<=2010", fifelse(year <= 2020, "2011-2020", "2021+")),
           nei_class = fifelse(nei_status == "ok", "ok", "none"),
           cls = if (run$target == "vmt") paste(sourcetype, fueltype, roadtype, sep = "_") else paste(sourcetype, fueltype, sep = "_"))]
  d[, nei_x_year := paste(nei_class, year_kind, sep = " x ")]
  d[, all_rows := "all"][, fuel_x_block := paste(fueltype, year_block, sep = " x ")]
  tot_n = nrow(d); tot_q = sum(d$true)
  kinds = list(all = "all_rows", year_kind = "year_kind", year_block = "year_block", nei_status = "nei_class",
               nei_status_x_year_kind = "nei_x_year", sourcetype = "sourcetype",
               sourcetype_fueltype_roadtype = "cls", fueltype_x_year_block = "fuel_x_block")
  if (run$target != "vmt") names(kinds)[7] = "sourcetype_fueltype"
  one = function(kind, col) {
    d[, lvl := as.character(get(col))]
    sc = d[, c(list(n_rows = .N, n_county_years = uniqueN(paste(geoid, year)), qty = sum(true)), score_totals(pred, true)), by = lvl]
    agg = d[, .(pred = sum(pred), true = sum(true)), by = .(lvl, geoid, year, size_group)]
    sm = agg[, .(sel_metric = as.numeric(sel_metric(data.table(county = paste(geoid, year), size_group, pred, true)))), by = lvl]
    r = merge(sc, sm, by = "lvl")
    r[, `:=`(split_kind = kind, level = lvl, share_rows = n_rows / tot_n, share_qty = qty / tot_q)]
    r[, .(split_kind, level, n_rows, n_county_years, share_rows, share_qty, sel_metric, totals_ratio, MAE, RMSE_rel)]
  }
  res = rbindlist(lapply(names(kinds), function(k) one(k, kinds[[k]])))
  fwrite(res, file.path(rdir, "m1_splits.csv"))
  print(res[split_kind %in% c("all", "year_kind", "nei_status")])
}

# ---- dispatch -------------------------------------------------------------------------------------
if (isTRUE(o$select)) { print(write_selection(select_winner(splits = if (is.null(o$split)) "county5" else o$split, sample = if (is.null(o$sample)) "selection" else o$sample)))
} else if (!is.null(o$tracts)) { tracts_main(o$tracts, if (is.null(o$year)) 2023L else as.integer(o$year), if (is.null(o$trees)) NULL else as.integer(o$trees))
} else if (!is.null(o$popcheck)) { popcheck_main(o$popcheck)
} else if (!is.null(o$m1)) { m1_main(o$m1)
} else { cat("--select: select_winner() -> runs/selection/SELECTION.md + selection.json\n"); cat("06_evaluate: functions are in R/functions.R; standalone use: --tracts <run_id> | --popcheck <run_id> | --m1 <run_id>\n") }
