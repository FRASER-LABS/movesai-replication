# Profile of one whole-country county prediction (2025), step by step, for two activity model pairs. 4 threads.
# Re-implements predict_areas() (same code, copied) with a timer around each step. Median of 3 reps, all 3 recorded.
#   MOVESAI_REPO_ROOT=<repo> Rscript 02_activity/results/profile_s1.R
options(activity.root = "02_activity"); out = "02_activity/results/"
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(lightgbm) })
TH = 4L; setDTthreads(TH); options(activity.predict_threads = TH)
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
load_s = function(id) { r = load_run(id); r$fit$trees_used = mtrees(id); if (!is.null(r$stage1)) r$stage1$fit$trees_used = mtrees(r$stage1$run_id); r }
tm = function(f) { t0 = Sys.time(); v = f(); list(v = v, s = as.numeric(difftime(Sys.time(), t0, units = "secs"))) }
cf = county_features(2025L); cf = cf[!is.na(density_pw) & geoid %in% read_density_bands()$geoid]
yr = 2025L
sf = act_path(read_config()$paths$year_support); sup0 = fread(sf)
respred = function(fit, X) predict(fit$model, X, num_iteration = fit$trees_used, type = "response", params = list(num_threads = TH))
rawpred = function(fit, X) predict(fit$model, X, num_iteration = fit$trees_used, type = "raw", params = list(num_threads = TH))

# one repetition; returns list(steps = named numeric, pred, info)
one = function(run) {
  T = list(); tk = function(nm, f) { r = tm(f); T[[nm]] <<- (if (is.null(T[[nm]])) 0 else T[[nm]]) + r$s; r$v }
  info = list(); target = run$target; sup = copy(sup0)
  yy = unique(sup$year); sup = sup[year == yy[which.min(abs(yy - yr))]][, year := yr]
  dens = if (identical(run$rc$features$density, "land_area")) "density_la" else "density_pw"
  d = tk("1_expand", function() {
    s = if (target == "vmt" && !class_grain(run$rc)) unique(sup[roadtype %in% 2:5]) else unique(sup[roadtype %in% 2:5 | target != "vmt", .(year, sourcetype, fueltype, regclass)])
    keep = intersect(c("geoid", "parent_geoid", "year", "pop", "area_land", "state", "urban_c", "urban_u", "urban", "density_la", "density_pw"), names(cf))
    d = merge(as.data.table(cf)[year == yr, ..keep], s, by = "year", allow.cartesian = TRUE)
    d[, log_density := log(get(dens))]; d[, log_pop := log(pop)][, log_area_land := log(area_land)]
    if (any(BAND_SHARES %in% run$feats)) add_band_shares(d)
    d })
  info$rows_in = nrow(d)
  road = !identical(run$rc$nei_match, "no_road")
  d = tk("2_add_nei", function() add_nei(d, target, "geoid", road = road))
  # prepare_rows (nei_status present so no extra join)
  d = as.data.table(d)
  if (run$kind %in% c("per_capita", "aggregate_bands")) {
    tk("6_other", function() d[, exposure := pop / 1000])
    rate = stage1_steps(run, d, tk, "3_stage1", info)
    pred = tk("6_other", function() as.numeric(reconstruct_total(rate$rate, d$pop)))
  } else {   # nei_correction
    s1 = run$stage1
    rate = stage1_steps(s1, d, tk, "3_stage1", info)
    f_own = rate$rate
    tk("6_other", function() d[, exposure := pop / 1000 * f_own])
    # nei_z, step by step (county_rows NULL: d holds the county rows)
    cell = c("sourcetype", "fueltype", if (run$target == "vmt" && road) "roadtype")
    ce = tk("4_nei_z_rest", function() { cr = d[, c("geoid", "year", cell), with = FALSE]; cr[, f := f_own]; cr[, .(ce = sum(f)), by = c("geoid", "year", cell)] })
    ce = tk("4a_nei_z_add_nei", function() add_nei(ce, run$target, "geoid", road = road))
    tk("4_nei_z_rest", function() {
      ce[, z := fifelse(is.na(nei_rate) | ce <= 0, NA_real_, log(nei_rate) - log(ce))]
      q = data.table(geoid = d[["geoid"]], year = d$year); for (k in cell) set(q, j = k, value = d[[k]])
      setkeyv(ce, c("geoid", "year", cell)); d[, z := ce$z[ce[q, on = c("geoid", "year", cell), which = TRUE, mult = "first"]]] })
    X = tk("5a_stage2_matrix", function() feature_matrix(d, run$feats))
    info$s2_rows = nrow(X); info$s2_distinct = nrow(unique(as.data.table(X)))
    raw = tk("5b_stage2_lgb_predict", function() respred(run$fit, X))
    pred = tk("6_other", function() { r = d$exposure * pmax(0, raw); r[d$exposure == 0] = 0; r })
  }
  list(steps = unlist(T), pred = pred, info = info)
}
# stage 1 rate (per_capita or aggregate_bands), timed
stage1_steps = function(run, d, tk, lab, info) {
  if (identical(run$kind, "aggregate_bands")) {
    x = tk("3a_s1_expand_bands", function() expand_bands(d, run$rc$band_density))
    info$band_rows = nrow(x)
    X = tk("3b_s1_matrix", function() feature_matrix(x, run$feats))
    info$s1_rows = nrow(X); info$s1_distinct = nrow(unique(as.data.table(X)))
    raw = tk("3c_s1_lgb_predict", function() rawpred(run$fit, X))
    rate = tk("3d_s1_rowsum", function() { r = exp(raw + run$fit$init); as.numeric(rowsum(r * x$.share, x$.grp, reorder = FALSE)) })
  } else {
    X = tk("3b_s1_matrix", function() feature_matrix(d, run$feats))
    info$s1_rows = nrow(X); info$s1_distinct = nrow(unique(as.data.table(X)))
    rate = tk("3c_s1_lgb_predict", function() respred(run$fit, X))
  }
  list(rate = rate)
}

pairs = list(S1g = c(vmt = "e03da0f590ae", veh = "8758a87094eb"), today = c(vmt = "e47222de2762", veh = "6984ba56b487"))
rows = list()
for (pn in names(pairs)) for (tg in c("vmt", "veh")) {
  id = pairs[[pn]][[tg]]; run = load_s(id)
  ref = tm(function() predict_areas(run, cf, yr, county_feats = cf))
  reps = lapply(1:3, function(k) one(run))
  rel = max(abs(reps[[1]]$pred - ref$v$pred) / pmax(abs(ref$v$pred), 1e-300))
  cat(pn, tg, "max rel diff vs predict_areas:", rel, "\n"); if (!is.finite(rel) || rel > 1e-9) stop("step-by-step predictions differ from predict_areas()")
  pa = sapply(1:3, function(k) tm(function() predict_areas(run, cf, yr, county_feats = cf))$s)
  trees = list(main = run$fit$trees_used, s1 = if (!is.null(run$stage1)) run$stage1$fit$trees_used else NA_integer_)
  nm = unique(unlist(lapply(reps, function(r) names(r$steps)))); inf = reps[[1]]$info
  for (s in nm) { v = sapply(reps, function(r) r$steps[[s]])
    rr = if (grepl("^3", s)) c(inf$band_rows, inf$s1_rows)[1] else if (grepl("^5", s)) inf$s2_rows else inf$rows_in
    dr = if (grepl("^3[bc]", s)) inf$s1_distinct else if (grepl("^5", s)) inf$s2_distinct else NA
    tr = if (grepl("^5", s) || (is.na(trees$s1) && grepl("^3", s))) trees$main else if (grepl("^3", s)) (if (is.na(trees$s1)) trees$main else trees$s1) else NA
    nz = function(x) if (is.null(x) || !length(x)) NA_real_ else as.numeric(x[1]); rr = nz(rr); dr = nz(dr); tr = nz(tr)
    rows[[length(rows) + 1]] = data.table(model = pn, target = tg, step = s, seconds_median = round(median(v), 3), seconds_all = paste(round(v, 3), collapse = " "),
      rows = rr, distinct_rows = dr, trees = tr) }
  rows[[length(rows) + 1]] = data.table(model = pn, target = tg, step = "0_predict_areas_total", seconds_median = round(median(pa), 3), seconds_all = paste(round(pa, 3), collapse = " "), rows = as.numeric(inf$rows_in), distinct_rows = NA_real_, trees = as.numeric(trees$main))
  rm(reps, ref); invisible(gc())
}
r = rbindlist(rows, fill = TRUE); fwrite(r, paste0(out, "profile_s1.csv")); print(r, nrows = 200)
