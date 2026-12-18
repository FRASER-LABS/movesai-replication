# test_final.R -- the final-fit code (05_final.R, fixed_trees in R/functions.R) on simulated data. No real fit, no corpus.
# Run: Rscript 02_activity/tests/test_final.R   (about 1-2 minutes, 4 threads)
# Checks:
#  1. NO BEHAVIOUR CHANGE: with fixed_trees NULL, fit_aggregate_model() and fit_rate_model() give predictions identical to
#     tests/golden_default_fit.rds, written by the code BEFORE fixed_trees existed (regenerate only with the old code:
#     ACTIVITY_GOLDEN_FROM=<path to the old R/functions.R> Rscript tests/test_final.R).
#  2. fixed_trees = k trains exactly k trees with no inner set, and equals the default fit's first k trees (same params, same data).
#  3. The final masks: test empty, tract test counties in no mask, inner about 20% of counties, stratified, deterministic.
#  4. final_fit() end to end on simulated data writes a run folder + board row (split final) that load_run() loads unchanged.
options(activity.root = normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "..")))
suppressPackageStartupMessages(library(lightgbm))
real_root = getOption("activity.root")
gold_from = Sys.getenv("ACTIVITY_GOLDEN_FROM", "")
source(if (nzchar(gold_from)) gold_from else file.path(real_root, "R", "functions.R"))
options(activity.final_no_main = TRUE)
if (!nzchar(gold_from)) source(file.path(real_root, "05_final.R"))

results = list()
check = function(name, code) {
  ok = tryCatch({ force(code); TRUE }, error = function(e) { message("  ", conditionMessage(e)); FALSE })
  cat(if (ok) "PASS" else "FAIL", "-", name, "\n"); results[[name]] <<- ok
}

# ---- simulated counties made of density bands (as test_aggregate.R, smaller) ----
set.seed(11)
n_cty = 300; years = 2020:2021; cats = 1:3; mult = c(1, 0.3, 0.05)
truth = function(d, cat) mult[cat] * (60 + 2400 / (1 + exp(1.3 * (log(d) - log(150)))))
cty = data.table(geoid = sprintf("%05d", seq_len(n_cty)), center = runif(n_cty, log(3), log(4000)), pop0 = exp(runif(n_cty, log(5e3), log(2e6))))
B = rbindlist(lapply(seq_len(n_cty), function(i) { nb = sample(1:4, 1, prob = c(.35, .25, .2, .2)); off = sort(rnorm(nb, 0, 1.4))
  sh = rgamma(nb, 2); data.table(geoid = cty$geoid[i], band = seq_len(nb), share = sh / sum(sh), dens_ref = exp(cty$center[i] + off)) }))
B[, dpw_ref := sum(share * dens_ref), by = geoid]; B[, pop_acs := share]; attr(B, "cuts") = c(185, 909, 2127)
.band_cache$b = B
g = CJ(geoid = cty$geoid, year = years, sourcetype = cats)
g = merge(g, cty[, .(geoid, pop0)], by = "geoid")[, pop := pop0 * fifelse(year == 2021L, 1.02, 1)]
g = merge(g, unique(B[, .(geoid, dpw_ref)]), by = "geoid")[, density_pw := dpw_ref * pop / pop0][, log_density := log(density_pw)]
x = expand_bands(g); x[, tot := pop / 1000 * truth(density_pw, sourcetype)]
g[, value := as.numeric(rowsum(x$tot, x$.grp, reorder = FALSE))][, value := value * exp(rnorm(.N, 0, 0.03))]
setorder(g, geoid, year, sourcetype); g[, rate := value / pop * 1000]
grp_c = sample(cty$geoid); inner = grp_c[1:60]; test = grp_c[61:120]
masks = list(train = !g$geoid %in% c(inner, test), inner = g$geoid %in% inner, test = g$geoid %in% test)
cfg = read_config(); cfg$model$learning_rate = 0.15; cfg$model$num_leaves = 15L; cfg$model$min_data_in_leaf = 20L; cfg$model$max_trees = 200L
cfg$model$early_stopping_rounds = 20L
feats = c("sourcetype", "log_density")
xt = expand_bands(g[masks$test]); pts = data.table(sourcetype = xt$sourcetype, log_density = xt$log_density)
fa = fit_aggregate_model(g, masks, feats, cfg, threads = 4)
fr = fit_rate_model(g, masks, feats, cfg, threads = 4)
cur = list(agg_trees = fa$trees_used, agg_pred = agg_rate(fa, pts, feats), rate_trees = fr$trees_used, rate_pred = predict_rate(fr, pts, feats))
gf = file.path(real_root, "tests", "golden_default_fit.rds")
if (nzchar(gold_from)) { saveRDS(cur, gf); cat("Wrote golden file from", gold_from, ": aggregate trees", cur$agg_trees, ", rate trees", cur$rate_trees, "\n"); quit(status = 0) }

check("1. default path (fixed_trees NULL) gives predictions identical to the code before fixed_trees existed", {
  gold = readRDS(gf)
  stopifnot(identical(gold$agg_trees, cur$agg_trees), identical(gold$rate_trees, cur$rate_trees))
  stopifnot(identical(gold$agg_pred, cur$agg_pred), identical(gold$rate_pred, cur$rate_pred))
})

check("2a. fixed_trees: aggregate fit has exactly k trees, no inner set, same first k trees as the early-stopped fit", {
  k = fa$trees_used; stopifnot(k > 5)
  m0 = masks; m0$inner = rep(FALSE, nrow(g))
  ff = fit_aggregate_model(g, m0, feats, cfg, threads = 4, fixed_trees = k)
  stopifnot(ff$trees_used == k, ff$model$current_iter() == k, ff$aggregate$n_inner_rows == 0, is.na(ff$aggregate$inner_dev_best), !ff$wall_guard_hit)
  stopifnot(isTRUE(all.equal(agg_rate(ff, pts, feats), cur$agg_pred, tolerance = 1e-10)))
  ff2 = fit_aggregate_model(g, m0, feats, cfg, threads = 4, fixed_trees = k + 25L)   # more than the early-stopping point: still exactly that many
  stopifnot(ff2$trees_used == k + 25L)
})
check("2b. fixed_trees: rate fit has exactly k trees, no inner set, same first k trees as the early-stopped fit", {
  k = fr$trees_used; stopifnot(k > 5)
  m0 = masks; m0$inner = rep(FALSE, nrow(g))
  ff = fit_rate_model(g, m0, feats, cfg, threads = 4, fixed_trees = k)
  stopifnot(ff$trees_used == k, ff$model$current_iter() == k, !ff$wall_guard_hit)
  stopifnot(isTRUE(all.equal(predict_rate(ff, pts, feats), cur$rate_pred, tolerance = 1e-10)))
})

# ---- final masks and an end-to-end final fit on the simulated counties ----
sp = data.table(geoid = cty$geoid, state = rep(c("01", "02", "03"), length.out = n_cty), pop_median = cty$pop0)
sp[, size_group := size_group_of(pop_median, cfg)][, tract_test := geoid %in% cty$geoid[1:6]]
check("3. final masks: test empty, tract test counties in no mask, inner about 20%, deterministic", {
  m = final_masks(g, sp, cfg)
  tr = g$geoid %in% sp$geoid[sp$tract_test]
  stopifnot(!any(m$test), !any(m$train & tr), !any(m$inner & tr), !any(m$train & m$inner), all(m$train | m$inner | tr))
  nin = uniqueN(g$geoid[m$inner]); nall = n_cty - 6L
  stopifnot(nin > 0.15 * nall, nin < 0.25 * nall)
  stopifnot(identical(final_masks(g, sp, cfg), m))
  pre = copy(g[m$inner])[, exposure := pop / 1000]; s2 = final_stage2_masks(pre, cfg)
  stopifnot(!any(s2$train & s2$inner), length(s2$val) == max(1L, round(0.2 * uniqueN(pre$geoid))), all(pre$geoid[s2$inner] %in% s2$val), !any(pre$geoid[s2$train] %in% s2$val))
})

check("4. final_fit() on simulated data writes a run that load_run() loads; board row has split final", {
  tmp = tempfile("activity_final_"); dir.create(file.path(tmp, "config", "candidates"), recursive = TRUE); dir.create(file.path(tmp, "R"))
  file.copy(file.path(real_root, "config", "base.yml"), file.path(tmp, "config"))
  file.copy(file.path(real_root, "R", "functions.R"), file.path(tmp, "R")); file.copy(file.path(real_root, "05_final.R"), tmp)
  file.copy(file.path(real_root, "config", "candidates", "C1.yml"), file.path(tmp, "config", "candidates"))   # knob_diff() compares with C1
  writeLines(c("label: simulated final fit", "target_kind: aggregate_bands", "features:", "  only: [sourcetype, log_density]", "model:",
               "  learning_rate: 0.15", "  num_leaves: 15", "  min_data_in_leaf: 20", "  fixed_trees: 30"), file.path(tmp, "config", "candidates", "T1F.yml"))
  writeLines(paste(BOARD_COLS, collapse = ","), file.path(tmp, "LEADERBOARD.csv"))
  old = options(activity.root = tmp); on.exit(options(old), add = TRUE)
  gs = copy(g)[, nei_status := "none"]; fl = file.path(tmp, "sim_corpus.txt"); writeLines("sim", fl)
  id = final_fit(list(candidate = "T1F", target = "vehicles", sample = "full", threads = 4, command = "test"), g = gs, sp = sp, files = fl)
  rd = file.path(tmp, "runs", id); mt = jsonlite::read_json(file.path(rd, "metrics.json"))
  stopifnot(file.exists(file.path(rd, "model.txt")), file.exists(file.path(rd, "config.json")), mt$trees_used == 30, is.numeric(mt$init_score), mt$split == "final", mt$n_test == 0)
  b = board_read(); stopifnot(nrow(b) == 1, b$split == "final", b$fold == "0", b$run_id == id, as.integer(b$trees_used) == 30)
  run = load_run(id)
  stopifnot(run$kind == "aggregate_bands", run$fit$trees_used == 30, isTRUE(all.equal(run$fit$init, mt$init_score)))
  m = final_masks(gs, sp, cfg); d = prepare_rows(gs[m$inner], run); p = .predict_prepared(run, d)
  ct = fread(file.path(rd, "county_totals.csv"), colClasses = list(character = "geoid"))
  stopifnot(isTRUE(all.equal(sum(p), sum(ct$pred), tolerance = 1e-9)), uniqueN(ct$geoid) == mt$n_counties_scored, !any(ct$geoid %in% sp$geoid[sp$tract_test]))
  stopifnot(!any(ct$geoid %in% unique(gs$geoid[m$train])))   # scored only on counties the model did not train on
})
if (!all(unlist(results))) quit(status = 1)
cat("All final-fit checks passed\n")
