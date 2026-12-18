# Source: FRASER-LABS/movesai results/neighborhood_lib.R at commit d2b849c (comments-only header added).
# results/neighborhood_lib.R
#
# Pure helpers for results/16_neighborhood.R (no network, no side effects on source).
# Tested offline by results/tests/test_neighborhood_helpers.R.
# Arithmetic here is only sums, differences, ratios and percents of served numbers;
# interval half-widths are never combined here except the RSS identity used as a CHECK
# on the served h95_sum (the API pools rows by root sum of squares).

# Relative difference |a - b| / max(|a|, |b|); 0 when both are 0.
nb_rel_diff = function(a, b) {
  d = max(abs(a), abs(b))
  if (!is.finite(d) || d == 0) return(0)
  abs(a - b) / d
}

# TRUE when sqrt(sum(h95_rows^2)) equals the served h95_sum to a relative tolerance.
nb_rss_matches = function(h95_rows, h95_sum, tol = 1e-9) {
  if (!length(h95_rows) || anyNA(h95_rows) || !is.finite(h95_sum)) return(FALSE)
  nb_rel_diff(sqrt(sum(h95_rows^2)), h95_sum) <= tol  # served-rss-check: compares served values, prints nothing
}

# Scenario rows: vmt x (1 - cut/100); vehicles and everything else unchanged (an input change).
nb_scale_vmt = function(rows, cut_pct) {
  rows$vmt = rows$vmt * (1 - cut_pct / 100)
  rows
}

# Per source type: total emissions and share of the squared row h95.
# rows: data.frame(sourcetype, pred, h95). names: named character vector code -> label (optional).
# Returns a list of records (sourcetype, name, total, h95_sq_share); shares sum to 1.
nb_by_sourcetype = function(rows, names = NULL) {
  st = as.character(rows$sourcetype)
  sq_all = sum(rows$h95^2)
  codes = sort(unique(st))
  lapply(codes, function(s) {
    i = st == s
    nm = if (!is.null(names) && s %in% base::names(names)) unname(names[[s]]) else NA_character_
    list(sourcetype = s, name = nm, total = sum(rows$pred[i]),
         h95_sq_share = if (sq_all > 0) sum(rows$h95[i]^2) / sq_all else NA_real_)
  })
}

# Signed percent of each other label's total versus the reference label's total.
# totals: named numeric (names = labels). Returns a named list.
nb_pct_vs_ref = function(totals, ref, others) {
  stats::setNames(lapply(others, function(l) 100 * (totals[[l]] - totals[[ref]]) / totals[[ref]]), others)
}

# Percent change of a (year) value against a base-year value.
nb_trend_pct = function(value_year, value_base) 100 * (value_year - value_base) / value_base

# Labels ordered from highest to lowest total.
nb_rank_labels = function(totals) names(sort(totals, decreasing = TRUE))

# TRUE when `high` has the highest total, `low` the lowest, and `ref` is between (of the three).
nb_roles_rank_ok = function(totals, high, ref, low) {
  r = nb_rank_labels(totals[c(high, ref, low)])
  identical(unname(r), c(high, ref, low))
}

# |delta| / served half-width; NA when the half-width is not positive.
nb_ratio = function(delta_total, h95_delta_sum) {
  if (!is.finite(h95_delta_sum) || h95_delta_sum <= 0) return(NA_real_)
  abs(delta_total) / h95_delta_sum
}

# Tract request body rows for POST /activity/areas from the committed input table
# (columns tract_geoid, pop, area_km2) -- the route calls the land area `area_land`, km2.
nb_area_tracts = function(tbl) {
  data.frame(tract_geoid = as.character(tbl$tract_geoid), pop = as.numeric(tbl$pop),
             area_land = as.numeric(tbl$area_km2), stringsAsFactors = FALSE)
}

# Route tract rows -> the eight /predict/batch request columns, geoid = the parent county
# (the emissions model's county input).
nb_route_to_request = function(tract_rows, county) {
  data.frame(
    geoid = rep(as.character(county), nrow(tract_rows)),
    year = as.integer(tract_rows$year),
    sourcetype = as.character(tract_rows$sourcetype),
    fueltype = as.character(tract_rows$fueltype),
    regclass = as.character(tract_rows$regclass),
    roadtype = as.character(tract_rows$roadtype),
    vmt = as.numeric(tract_rows$vmt),
    vehicles = as.numeric(tract_rows$vehicles),
    stringsAsFactors = FALSE)
}

# TRUE when every tract has at least one road-type-1 (off-network) row.
nb_offnetwork_present = function(tract_rows) {
  has1 = tapply(as.character(tract_rows$roadtype) == "1", as.character(tract_rows$tract_geoid), any)
  length(has1) > 0 && all(has1)
}

# Tract label as the paper prints it: census tract code / 100, trailing ".00" dropped
# (36109001600 -> "16", 36109000201 -> "2.01").
nb_tract_label = function(geoid) {
  code = as.integer(substr(as.character(geoid), 6L, 11L))
  format(code / 100, trim = TRUE, nsmall = 0L, scientific = FALSE, drop0trailing = TRUE)
}

# ---------------------------------------------------------------------------------
# Uncertainty budget and comparison robustness, ported from Gengkun Li's module
# (origin/feature/gengkun-neighborhood-v10: app/neighborhood/live/uncertainty.py,
# tract_service.py, neighborhood-v10-layout.js). Formulas: docs/NEIGHBORHOOD_PIPELINE.md
# "Uncertainty budget (module v10)". Defaults are the module's: structural VMT
# allocation CV 20 %, shared systematic CV 5 %, spatial correlation 0.5.
NB_ACS_MOE90_Z = 1.645
NB_ALLOCATION_CV = 20
NB_SHARED_CV = 5
NB_SPATIAL_RHO = 0.5

# /model/summary performance table -> named rmse_rate lookup (strata -> rate RMSE),
# keeping rows with a finite rmse_rate >= 0 and n_rate > 0 (uncertainty.rate_rmse_lookup).
nb_rate_rmse_lookup = function(perf) {
  ok = is.finite(perf$rmse_rate) & perf$rmse_rate >= 0 & is.finite(perf$n_rate) & perf$n_rate > 0 &
    !is.na(perf$strata)
  stats::setNames(perf$rmse_rate[ok], perf$strata[ok])
}

# Most specific stratum first (uncertainty.row_rate_rmse).
nb_row_rate_rmse = function(fuel, source, road, lookup) {
  keys = c(sprintf("fueltype_x_sourcetype_x_roadtype|%sx%sx%s", fuel, source, road),
           sprintf("fueltype_x_sourcetype|%sx%s", fuel, source),
           sprintf("sourcetype|%s", source), sprintf("fueltype|%s", fuel), "heldout_cell")
  hit = keys[keys %in% names(lookup)]
  if (!length(hit)) NA_real_ else unname(lookup[[hit[1]]])
}

# Model validation RMSE of a tract total: sqrt(sum_rows (vmt * rate_rmse)^2), independent
# category residuals (uncertainty.propagated_rmse). rows: fueltype, sourcetype, roadtype, vmt.
# Also returns the share of the squared RMSE by source type, fuel type and road type.
nb_propagated_rmse = function(rows, lookup) {
  f = as.character(rows$fueltype); s = as.character(rows$sourcetype); r = as.character(rows$roadtype)
  rate = mapply(nb_row_rate_rmse, f, s, r, MoreArgs = list(lookup = lookup), USE.NAMES = FALSE)
  if (anyNA(rate) || any(!is.finite(rows$vmt) | rows$vmt < 0)) return(NULL)
  sq = (rows$vmt * rate)^2
  tot = sum(sq)
  shares = lapply(list(sourcetype = s, fueltype = f, roadtype = r), function(k)
    as.list(if (tot > 0) tapply(sq, k, sum) / tot else tapply(sq, k, sum)))
  exact = sprintf("fueltype_x_sourcetype_x_roadtype|%sx%sx%s", f, s, r)
  list(rmse = sqrt(tot), rows = nrow(rows), fallback_rows = sum(!exact %in% names(lookup)),
       variance_shares = shares)
}

# ACS population-share relative SE, first-order delta method on P_i / sum(P), tracts
# independent, SE = MOE90 / 1.645 (uncertainty.population_share_uncertainty).
nb_acs_share_rel_se = function(pop, pop_moe) {
  D = sum(pop); v = (pop_moe / NB_ACS_MOE90_Z)^2; V = sum(v)
  own = (D - pop) / D^2; other = -pop / D^2
  se = sqrt(pmax(0, own^2 * v + other^2 * (V - v)))
  ifelse(pop > 0, se / (pop / D), NA_real_)
}

# One tract's budget (neighborhood-v10-layout.js uncertaintyBudgetFor):
# acs = estimate x share relative SE; data = sqrt(model^2 + acs^2);
# structural = estimate x allocation CV; shared = estimate x shared CV;
# total (combined sensitivity RMS) = sqrt(data^2 + structural^2 + shared^2).
nb_budget = function(estimate, model, acs, allocation_cv = NB_ALLOCATION_CV, shared_cv = NB_SHARED_CV) {
  data = if (is.na(acs)) model else sqrt(model^2 + acs^2)
  structural = abs(estimate) * allocation_cv / 100; shared = abs(estimate) * shared_cv / 100
  list(estimate = estimate, model = model, acs = acs, data = data, structural = structural,
       shared = shared, total = sqrt(data^2 + structural^2 + shared^2))
}

# Comparison robustness (robustnessMatrix cell): |Ea - Eb| / sqrt(Ta^2 + Tb^2 - 2 cov),
# cov = rho Sa Sb + Ha Hb (shared systematic error cancels; structural errors correlate at rho).
nb_robust_ratio = function(a, b, rho = NB_SPATIAL_RHO) {
  cv = rho * a$structural * b$structural + a$shared * b$shared
  den = sqrt(max(0, a$total^2 + b$total^2 - 2 * cv))
  if (!is.finite(den) || den <= 0) NA_real_ else abs(a$estimate - b$estimate) / den
}

# ---------------------------------------------------------------------------------
# Macro values for the 99 block (plan row N7). Pure: takes the parsed neighborhood.json
# (any jsonlite shape), returns a named character vector macro name -> formatted value.
# Needs fmt_int / fmt_dec / fmt_year from results/00_setup.R (sourced by 99 and the test).
# Names follow docs/NEIGHBORHOOD_PIPELINE.md. Values: tons fmt_int, percents fmt_dec(1),
# ratios fmt_dec(2), RMSE and sensitivity RMS fmt_dec(2) (as the original figure printed them).
NB_POLLUTANT_STEM = c("98" = "COtwo", "3" = "NOx", "110" = "PM")
# Source-type codes behind the three model-error share macros (MOVES: 31 passenger truck,
# 61 combination short-haul truck, 62 combination long-haul truck).
NB_SHARE_STEM = c("31" = "PassengerTruck", "62" = "LongHaul", "61" = "ShortHaul", "52" = "SingleShort", "21" = "Car")

nbhd_macros = function(nb) {
  # normalise to plain nested lists (data.frames from simplifyVector=TRUE become records)
  nb = jsonlite::fromJSON(jsonlite::toJSON(nb, auto_unbox = TRUE, digits = NA, null = "null", na = "null"),
                          simplifyVector = FALSE)
  cfg = nb$config; yr = cfg$year; pol = "98"
  role = function(r) Filter(function(x) x$role == r, cfg$roles)[[1]]
  ref = role("ref"); hi = role("high"); lo = role("low")
  rec = function(label, pollutant, year) {
    h = Filter(function(e) e$label == label && e$pollutant == pollutant && e$year == year, nb$emissions)
    stopifnot(length(h) == 1L); h[[1]]
  }
  scen = function(label) { h = Filter(function(s) s$label == label, nb$scenario); stopifnot(length(h) == 1L); h[[1]] }
  out = character(0)
  add = function(name, value) { out[[name]] <<- value }
  add("StatNbhdYear", fmt_year(yr))
  add("StatNbhdVmtCut", format(cfg$vmt_cut_pct, trim = TRUE))
  add("StatNbhdRefTract", ref$label); add("StatNbhdHighTract", hi$label); add("StatNbhdLowTract", lo$label)
  if (!is.null(ref$name)) { add("StatNbhdRefName", ref$name); add("StatNbhdHighName", hi$name); add("StatNbhdLowName", lo$name) }
  for (r in list(ref, hi, lo)) {
    w = r$word
    add(sprintf("StatNbhdTract%sCOtwo", w), fmt_int(rec(r$label, pol, yr)$total))
    add(sprintf("StatNbhdTract%sScenario", w), fmt_int(scen(r$label)$scen_total))
    add(sprintf("StatNbhdTract%sSaved", w), fmt_int(-scen(r$label)$delta_total))
  }
  for (r in list(hi, lo)) add(sprintf("StatNbhdTract%sDiff", r$word), fmt_dec(abs(nb$derived$pct_vs_ref[[r$label]]), 1))
  for (p in names(NB_POLLUTANT_STEM)) for (r in list(ref, hi, lo)) {
    add(sprintf("StatNbhd%sTrend%s", NB_POLLUTANT_STEM[[p]], r$word), fmt_dec(nb$derived$trend_pct[[p]][[r$label]], 1))
  }
  # Uncertainty (module v10 method, F1): model validation RMSE, combined sensitivity RMS,
  # variance shares by source type, robustness ratios on the combined budget.
  u = nb$uncertainty
  ub = Filter(function(x) x$label == ref$label, u$tracts)[[1]]
  add("StatNbhdRMSE", fmt_dec(ub$model_rmse, 2))
  add("StatNbhdSensitivityRMS", fmt_dec(ub$total, 2))
  for (code in names(NB_SHARE_STEM)) {
    s = ub$variance_shares$sourcetype[[code]]
    stopifnot(!is.null(s))
    add(sprintf("StatNbhd%sRMSEShare", NB_SHARE_STEM[[code]]), fmt_dec(100 * s, 1))
  }
  word_of = stats::setNames(c(ref$word, hi$word, lo$word), c(ref$label, hi$label, lo$label))
  for (cmp in u$robustness) {
    add(sprintf("StatNbhdRobust%s%s", word_of[[cmp$a]], word_of[[cmp$b]]), fmt_dec(cmp$ratio, 2))
  }
  out
}
