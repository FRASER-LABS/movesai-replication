# pilot/pilot_density.R -- PILOT (plan change R16; stage S0b). NOT on the leaderboard: it trains on
# corpus v3 (the local Parquet), not the Supabase corpus that 01_corpus.R builds.
# Question: does population-weighted density (density_pw) make tract sums match county totals
# better than land-area density (density_la)? Two VMT rate models that differ ONLY in that feature.
#
# Run (from the repository root), one R process, background, with a time limit:
#   MOVESAI_V3_PARQUET=<path to data1_v3.parquet> Rscript 02_activity/pilot/pilot_density.R
# Writes runs/pilot_v3_density/{metrics.json, card.md, per_county.csv}.

t0 = Sys.time()
script_dir = function() {
  f = sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
  if (length(f)) dirname(normalizePath(f[1])) else "pilot"
}
options(activity.root = normalizePath(file.path(script_dir(), ".."), winslash = "/"))
source(file.path(getOption("activity.root"), "R", "functions.R"))
suppressPackageStartupMessages({ library(duckdb); library(lightgbm) })
invisible(gc(reset = TRUE))

cfg = read_config()
v3 = Sys.getenv("MOVESAI_V3_PARQUET", "")
if (!nzchar(v3) || !file.exists(v3)) stop("Set MOVESAI_V3_PARQUET to the corpus v3 Parquet file")
out_dir = act_path("runs", "pilot_v3_density"); dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
P = list(frac = 0.25, seed = cfg$seeds$sample_25pct, lr = 0.1, leaves = 63L, max_trees = 300L,
         early_stop = 20L, power = 1.1, threads = 4L, inner_frac = 0.2, eval_year = 2023L)
say = function(...) cat(format(Sys.time(), "%H:%M:%S"), ..., "\n")

con = dbConnect(duckdb())
dbExecute(con, "SET threads = 2"); dbExecute(con, "SET memory_limit = '4GB'")
src = sprintf("read_parquet('%s')", v3)
q = function(sql) as.data.table(dbGetQuery(con, sql))

# ---- County-years, exclusions, support --------------------------------------
cy = q(sprintf("SELECT geoid, CAST(year AS INTEGER) AS year, max(exclude_from_training) AS ex FROM %s GROUP BY 1, 2", src))
support = q(sprintf("SELECT DISTINCT CAST(year AS INTEGER) AS year, CAST(sourcetype AS INTEGER) AS sourcetype,
  CAST(fueltype AS INTEGER) AS fueltype, CAST(regclass AS INTEGER) AS regclass, CAST(roadtype AS INTEGER) AS roadtype
  FROM %s WHERE exclude_from_training = 0 AND roadtype BETWEEN 2 AND 5", src))
say("county-years", nrow(cy), "; flagged", cy[ex > 0, .N], "; support rows", nrow(support))

tracts = read_tracts()
cf = county_features(sort(unique(c(cy$year, P$eval_year))), tracts)
no_pw = attr(cf, "no_pw")
cy = merge(cy, cf, by = c("geoid", "year"), all.x = TRUE)
drop = list(flagged = cy[ex > 0, .N],
            no_pop_or_area = cy[ex == 0 & (is.na(pop) | pop <= 0 | is.na(area_land) | area_land <= 0), .N],
            no_density_pw = cy[ex == 0 & !is.na(pop) & pop > 0 & area_land > 0 & is.na(density_pw), .N])
keep = cy[ex == 0 & pop > 0 & area_land > 0 & !is.na(density_pw)]

# ---- Test set (the 20 prototype counties) and the 25% training sample ---------
res = jsonlite::read_json(file.path(tract_dir(), "results.json"))
test = vapply(res$counties, function(x) x$geoid, ""); names(test) = vapply(res$counties, function(x) x$name, "")
cty = keep[!geoid %in% test, .(pop = median(pop)), by = .(geoid, state)]
cty[, size_group := cut(pop, cfg$size_groups$breaks, right = FALSE, labels = FALSE)]
set.seed(P$seed)
cty[, u := runif(.N)]
setorder(cty, state, size_group, u)
cty[, take := seq_len(.N) <= round(P$frac * .N + runif(1) - 0.5), by = .(state, size_group)]
train_counties = cty[take == TRUE, geoid]
say("training counties", length(train_counties), "of", nrow(cty))

pull = function(geoids) {
  dbExecute(con, "CREATE OR REPLACE TEMP TABLE pick (geoid VARCHAR)")
  dbAppendTable(con, "pick", data.frame(geoid = geoids))
  q(sprintf("SELECT v.geoid, CAST(year AS INTEGER) AS year, CAST(sourcetype AS INTEGER) AS sourcetype,
    CAST(fueltype AS INTEGER) AS fueltype, CAST(regclass AS INTEGER) AS regclass,
    CAST(roadtype AS INTEGER) AS roadtype, vmt FROM %s v JOIN pick p ON v.geoid = p.geoid
    WHERE roadtype BETWEEN 2 AND 5", src))
}
raw = pull(train_counties)
raw = merge(raw, keep[, .(geoid, year)], by = c("geoid", "year"))
grid = build_grid(raw, support, "vmt"); rm(raw)
feat_cols = c("pop", "state", "urban_c", "urban_u", "urban", "density_la", "density_pw")
grid = merge(grid, keep[, c("geoid", "year", feat_cols), with = FALSE], by = c("geoid", "year"))
grid[, target := vmt / pop * 1000][, w := pop / mean(pop)]
say("training grid rows", nrow(grid), "; zero rows", grid[vmt == 0, .N])

# ---- Fit two models -----------------------------------------------------------
cats = c("state", "sourcetype", "fueltype", "regclass", "roadtype")
X = function(d, dens) {
  m = cbind(year = d$year, state = as.integer(d$state), urban_c = d$urban_c, urban_u = d$urban_u, urban = d$urban,
            sourcetype = d$sourcetype, fueltype = d$fueltype, regclass = d$regclass, roadtype = d$roadtype,
            log_density = log(d[[dens]]))
  storage.mode(m) = "double"; m
}
set.seed(P$seed + 1)
inner = sample(train_counties, round(P$inner_frac * length(train_counties)))
is_in = grid$geoid %in% inner
fit = function(dens) {
  t1 = Sys.time()
  dtr = lgb.Dataset(X(grid[!is_in], dens), label = grid$target[!is_in], weight = grid$w[!is_in], categorical_feature = cats)
  dva = lgb.Dataset.create.valid(dtr, X(grid[is_in], dens), label = grid$target[is_in], weight = grid$w[is_in])
  m = lgb.train(params = list(objective = "tweedie", tweedie_variance_power = P$power, learning_rate = P$lr,
                              num_leaves = P$leaves, min_data_in_leaf = 20L, num_threads = P$threads, seed = P$seed,
                              verbosity = -1L, metric = "tweedie"),
                data = dtr, nrounds = P$max_trees, valids = list(inner = dva), early_stopping_rounds = P$early_stop, verbose = -1L)
  tr = lgb.model.dt.tree(m)
  best = if (m$best_iter > 0) m$best_iter else P$max_trees
  leaves = tr[tree_index < best & !is.na(leaf_index), .N, by = tree_index]$N
  say(dens, "trees", best, "mean leaves", round(mean(leaves), 1))
  list(model = m, dens = dens, trees = best, leaves_mean = mean(leaves),
       wall_s = as.numeric(difftime(Sys.time(), t1, units = "secs")),
       range = range(log(grid[[dens]])))
}
models = list(la = fit("density_la"), pw = fit("density_pw"))
dens_train = list(la = range(grid$density_la), pw = range(grid$density_pw))

# ---- Evaluate on the 20 held-out counties ------------------------------------
predict_total = function(M, d) {
  r = predict(M$model, X(d, M$dens), num_iteration = M$trees, type = "response")
  reconstruct_total(r, d$pop)
}
sup_for = function(y) { yy = unique(support$year); support[year == yy[which.min(abs(yy - y))]][, year := y][] }
on_grid = function(areas, y) {   # areas: geoid, pop, state, urban flags, densities (one year)
  s = sup_for(y)
  merge(areas[, c("geoid", feat_cols), with = FALSE][, year := y], s, by = "year", allow.cartesian = TRUE)
}
traw = pull(test)
tk = keep[geoid %in% test]
near = tk[, .SD[which.min(abs(year - P$eval_year))], by = geoid][, .(geoid, near_year = year)]
truth = merge(traw, near, by.x = c("geoid", "year"), by.y = c("geoid", "near_year"))[, .(corpus_vmt = sum(vmt, na.rm = TRUE)), by = .(geoid, year)]
setnames(truth, "year", "near_year")
af = area_features(tracts[parent_geoid %in% test], P$eval_year, cf)
rows = list()
for (k in names(models)) {
  M = models[[k]]
  for (g in test) {
    ny = near[geoid == g, near_year]
    c_near = on_grid(cf[geoid == g & year == ny], ny); c23 = on_grid(cf[geoid == g & year == P$eval_year], P$eval_year)
    a = af[parent_geoid == g]; tg = on_grid(a, P$eval_year)
    tg[, vmt := predict_total(M, tg)]
    per = tg[, .(vmt = sum(vmt)), by = geoid][a, on = "geoid"][, vpp := vmt / pop]
    pred_near = sum(predict_total(M, c_near)); pred23 = sum(predict_total(M, c23)); tsum = sum(per$vmt)
    cv = truth[geoid == g, corpus_vmt]
    rng = M$range
    rows[[length(rows) + 1]] = data.table(model = k, geoid = g, name = names(test)[test == g], near_year = ny,
      corpus_vmt = cv, pred_near = pred_near, abs_log_err = abs(log(pred_near / cv)), pred_2023 = pred23,
      tract_sum = tsum, K2_pred = tsum / pred23, K2_corpus = tsum / cv, n_tracts = nrow(a),
      vpp_p05 = quantile(per$vpp, 0.05), vpp_p50 = quantile(per$vpp, 0.5), vpp_p95 = quantile(per$vpp, 0.95),
      share_out_of_range = mean(log(a[[M$dens]]) > rng[2] | log(a[[M$dens]]) < rng[1]),
      share_above_range = mean(log(a[[M$dens]]) > rng[2]))
  }
}
pc = rbindlist(rows)
# K4 on the first test county's 2023 row: doubling pop at fixed density; zero pop
k4 = lapply(models, function(M) {
  d = on_grid(cf[geoid == test[1] & year == P$eval_year], P$eval_year)
  base = sum(predict_total(M, d)); d2 = copy(d)[, pop := 2 * pop]; d0 = copy(d)[, pop := 0]
  list(doubling_ratio = sum(predict_total(M, d2)) / base, zero_pop_total = sum(predict_total(M, d0)))
})
dbDisconnect(con, shutdown = TRUE)

# ---- Write outputs -------------------------------------------------------------
sm = pc[, .(K2_pred_median = median(K2_pred), K2_pred_min = min(K2_pred), K2_pred_max = max(K2_pred),
            K2_corpus_median = median(K2_corpus), K2_corpus_min = min(K2_corpus), K2_corpus_max = max(K2_corpus),
            abs_log_err_median = median(abs_log_err), abs_log_err_max = max(abs_log_err),
            K2_pred_in_gate = sum(K2_pred >= 0.8 & K2_pred <= 1.25),
            vpp_p50_median = median(vpp_p50), share_out_of_range_median = median(share_out_of_range),
            tracts_out_of_range = sum(share_out_of_range * n_tracts) / sum(n_tracts)), by = model]
mem = gc(); peak_mb = sum(mem[, ncol(mem)])
fwrite(pc, file.path(out_dir, "per_county.csv"))
meta = list(pilot = TRUE, on_leaderboard = FALSE, corpus = "v3 local Parquet (MOVESAI_V3_PARQUET)", params = P,
            training = list(counties = length(train_counties), inner_holdout_counties = length(inner),
                            grid_rows = nrow(grid), zero_rows = grid[vmt == 0, .N], dropped_county_years = drop,
                            density_train_range = dens_train),
            counties_without_density_pw = no_pw,
            models = lapply(models, function(M) list(feature = M$dens, trees_used = M$trees,
                                                     leaves_mean = M$leaves_mean, wall_s = M$wall_s)),
            K4 = k4, summary = sm, per_county = pc,
            runtime_s = as.numeric(difftime(Sys.time(), t0, units = "secs")), r_heap_peak_mb = peak_mb)
jsonlite::write_json(meta, file.path(out_dir, "metrics.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA)
say("done; summary:"); print(sm)
