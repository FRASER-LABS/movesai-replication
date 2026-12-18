# test_aggregate.R -- S1 (aggregate_bands) on simulated data, before any real fit (plan task 4).
# Counties are made of density bands with a KNOWN rate curve r(density, category). Training sees only county totals
# (sum over bands). Passes when fit_aggregate_model() recovers the curve at band densities within 8% (people-weighted
# mean absolute log error) and within 20% at the 5th-95th percentile ends. For contrast it fits today's form (one row per
# county at its people-weighted density, LightGBM Tweedie) and prints its error at the same points: that fit cannot see
# the curve's ends, which is the tract over-sum problem in miniature.
# Run: Rscript 02_activity/tests/test_aggregate.R   (about 1 minute, 4 threads)
options(activity.root = normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "..")))
suppressPackageStartupMessages({ source(file.path(getOption("activity.root"), "R", "functions.R")); library(lightgbm) })
set.seed(7)
n_cty = 900; years = 2020:2021; cats = 1:3; mult = c(1, 0.3, 0.05)
truth = function(d, cat) mult[cat] * (60 + 2400 / (1 + exp(1.3 * (log(d) - log(150)))))   # per 1,000 people; falls ~40x over density
cty = data.table(geoid = sprintf("%05d", seq_len(n_cty)), center = runif(n_cty, log(3), log(4000)), pop0 = exp(runif(n_cty, log(5e3), log(2e6))))
B = rbindlist(lapply(seq_len(n_cty), function(i) { nb = sample(1:4, 1, prob = c(.35, .25, .2, .2)); off = sort(rnorm(nb, 0, 1.4))
  sh = rgamma(nb, 2); data.table(geoid = cty$geoid[i], band = seq_len(nb), share = sh / sum(sh), dens_ref = exp(cty$center[i] + off)) }))
B[, dpw_ref := sum(share * dens_ref), by = geoid]; B[, pop_acs := share]; attr(B, "cuts") = c(185, 909, 2127)
.band_cache$b = B   # the real table is replaced for this process only
g = CJ(geoid = cty$geoid, year = years, sourcetype = cats)
g = merge(g, cty[, .(geoid, pop0)], by = "geoid")[, pop := pop0 * fifelse(year == 2021L, 1.02, 1)]
g = merge(g, unique(B[, .(geoid, dpw_ref)]), by = "geoid")[, density_pw := dpw_ref * pop / pop0][, log_density := log(density_pw)]
x = expand_bands(g)   # exact band rows: truth is built from them, so a perfect model exists
x[, tot := pop / 1000 * truth(density_pw, sourcetype)]
g[, value := as.numeric(rowsum(x$tot, x$.grp, reorder = FALSE))][, value := value * exp(rnorm(.N, 0, 0.03))]
setorder(g, geoid, year, sourcetype)   # expand_bands keeps d's row order; g's order is unchanged above
g[, rate := value / pop * 1000]
grp_c = sample(cty$geoid); inner = grp_c[1:180]; test = grp_c[181:360]
masks = list(train = !g$geoid %in% c(inner, test), inner = g$geoid %in% inner, test = g$geoid %in% test)
cfg = read_config(); cfg$model$learning_rate = 0.15; cfg$model$num_leaves = 15L; cfg$model$min_data_in_leaf = 20L; cfg$model$max_trees = 1000L
feats = c("sourcetype", "log_density")
fit = fit_aggregate_model(g, masks, feats, cfg, threads = 4)
cat("S1: trees", fit$trees_used, "; train band rows", fit$aggregate$n_train_rows, "groups", fit$aggregate$n_train_groups, "; init", round(fit$init, 3), "\n")
# evaluation points: band densities of the test counties (people-weighted), and the 5th / 95th percentile of all band densities
xt = expand_bands(g[masks$test])
pts = data.table(sourcetype = xt$sourcetype, log_density = xt$log_density, w = xt$pop)
hat = agg_rate(fit, pts, feats); tru = truth(exp(pts$log_density), pts$sourcetype)
mae_log = sum(pts$w * abs(log(hat / tru))) / sum(pts$w)
q = quantile(x$log_density, c(.05, .95)); ends = CJ(sourcetype = cats, log_density = q)
end_err = abs(log(agg_rate(fit, ends, feats) / truth(exp(ends$log_density), ends$sourcetype)))
cat(sprintf("S1 recovered curve: people-weighted mean |log error| at test band densities %.4f; at the 5th/95th percentile ends max %.4f\n", mae_log, max(end_err)))
# today's form: county rows at the county's people-weighted density, Tweedie with people weight
c1 = fit_rate_model(g, masks, feats, cfg, threads = 4)
hat1 = predict_rate(c1, pts, feats); mae1 = sum(pts$w * abs(log(hat1 / tru))) / sum(pts$w)
end1 = abs(log(predict_rate(c1, ends, feats) / truth(exp(ends$log_density), ends$sourcetype)))
cat(sprintf("County-trained (today's form): mean |log error| %.4f; ends max %.4f\n", mae1, max(end1)))
# adding-up: band rows summed over a test county against the county truth (as tracts against a county)
tt = g[masks$test]; tt[, s1 := reconstruct_total(stage1_rate(list(kind = "aggregate_bands", fit = fit, feats = feats), tt), pop)]
xt[, c1 := reconstruct_total(predict_rate(c1, xt, feats), pop)]
cat(sprintf("Sum over test bands / test county truth: S1 %.4f; county-trained model applied to bands %.4f\n", sum(tt$s1) / sum(tt$value), sum(xt$c1) / sum(tt$value)))
ok = mae_log < 0.08 && max(end_err) < 0.20
cat(if (ok) "PASS" else "FAIL", "- S1 recovers a known density curve from county totals\n")
if (!ok) quit(status = 1)
