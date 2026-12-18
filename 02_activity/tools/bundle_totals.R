# County totals computed from the activity_v3 bundle files only (the path the API serves). Used by build_serving_bundle_v3.R and
# tools/check_bundle_fresh.R. Needs data.table and lightgbm attached; cf = county_features() rows.
# Every predict() passes num_iteration from the manifest's `trees` (never Booster$current_iter(), which is wrong in lightgbm 4.6.0
# once more than one model is loaded in a session).
bundle_totals = function(dir, cf, yr, target) {
  yr = as.integer(yr)
  sp = fread(file.path(dir, "year_support.csv")); yy = unique(sp$year); sp = sp[year == yy[which.min(abs(yy - yr))]][, year := yr]
  bands = fread(file.path(dir, "county_density_bands.csv"), colClasses = c(geoid = "character"))
  nei = fread(file.path(dir, "vmt", "nei_rate.csv"), colClasses = c(geoid = "character"))
  nei = if (target == "vmt") nei else fread(file.path(dir, "vehicles", "nei_rate.csv"), colClasses = c(geoid = "character"))
  man = jsonlite::read_json(file.path(dir, "manifest.json")); M = man$models
  s = if (target == "vmt") unique(sp[roadtype %in% 2:5]) else unique(sp[, .(year, sourcetype, fueltype, regclass)])
  d = merge(cf[year == yr, .(geoid, year, pop, state, urban_c, urban_u, urban, density_pw)], s, by = "year", allow.cartesian = TRUE)
  d[, .id := .I]
  x = merge(d, bands, by = "geoid", allow.cartesian = TRUE)
  if (uniqueN(x$.id) != nrow(d)) stop("bundle_totals: counties without a band row")
  setorder(x, .id, band)
  x[, `:=`(density_pw = dens_geo * density_pw / dpw_ref)][, log_density := log(density_pw)]
  mat = function(dd, feats) { m = sapply(unlist(feats), function(f) as.double(dd[[f]])); storage.mode(m) = "double"; m }
  srate = function(mdl) {   # people-weighted band rate per county row: sum share x exp(raw + init)
    rt = exp(predict(lgb.load(file.path(dir, mdl$file)), mat(x, mdl$features), num_iteration = as.integer(mdl$trees), type = "raw") + mdl$init_score)
    as.numeric(rowsum(rt * x$share, x$.id, reorder = FALSE)) }
  if (target == "vehicles") {
    mv = M$vehicles; x[, nei_rate := nei[x, on = .(geoid, sourcetype, fueltype), nei_rate]][, log_nei_rate := log(nei_rate)]
    rate = srate(mv)
    d[, total := pop / 1000 * pmax(0, rate)]
  } else {
    f = srate(M$vmt$stage1)
    d[, `:=`(f = f, exposure = pop / 1000 * f)]
    cs = d[, .(csum = sum(f)), by = .(geoid, sourcetype, fueltype)]
    cs[, nei_rate := nei[cs, on = .(geoid, sourcetype, fueltype), nei_rate]]
    cs[, z := fifelse(is.na(nei_rate) | csum <= 0, NA_real_, log(nei_rate) - log(csum))]
    d[, z := cs[d, on = .(geoid, sourcetype, fueltype), z]]
    p2 = predict(lgb.load(file.path(dir, M$vmt$step2$file)), mat(d, M$vmt$step2$features), num_iteration = as.integer(M$vmt$step2$trees), type = "response")
    d[, total := exposure * pmax(0, p2)]
  }
  d[pop == 0, total := 0][]
}
