# 05_final.R -- final (serving) fit of the bands activity model by the tested recipe, with NO test fold.
# Spec: docs/PLAN_BANDS_MODEL_TO_DONE_2026-12-14.md rows M1 / M2, design note docs/ACTIVITY_V3_FINAL_FIT.md.
#
# Counties: every county of the full sample except the 20 tract test counties (those stay out entirely).
# Split (as county5 does, one level): 20% of those counties, stratified by state x size group, are the INNER part; the other 80%
# is the OUTER (training) part. Nothing is held back as a test fold.
#   stage 1 (S1gaF, miles) and vehicles (S1gvDF): train on the outer 80%, exactly `fixed_trees` trees, no early stopping.
#   miles step 2 (S1gDF, nei_correction): trains on the inner 20% counties, on stage 1's rate, as county5 does (80% of the inner
#     counties train, 20% of them are left out and only scored), exactly 175 trees.
# Scored for the record on counties the model did not train on (the inner counties for stage 1 and vehicles, the left-out inner
# counties for miles step 2). This is NOT a test: tree counts are fixed, so nothing here was tuned on these counties, but the five-round
# pooled figure remains the held-out accuracy of the recipe.
#
# Run (from the repository root; each is one real fit, about an hour for stage 1; one heavy job at a time):
#   Rscript 02_activity/05_final.R --dry-run                       (prints masks and configs, fits nothing)
#   Rscript 02_activity/05_final.R S1gaF  --target vmt      --threads 4
#   Rscript 02_activity/05_final.R S1gDF  --target vmt      --threads 4   (needs the S1gaF run on the board)
#   Rscript 02_activity/05_final.R S1gvDF --target vehicles --threads 4
# Options: --sample full (default) | selection (testing), --threads n (default 4), --time-limit-min m (wall guard, default 90),
#   --corpus-dir / --splits-dir / --max-counties (testing only, as 05_train.R).
# Writes runs/<run_id>/{config.json, metrics.json (trees_used, init_score, stage-1 sha256 in config run block), strata.csv,
# county_totals.csv, card.md, model.txt} and one board row with split "final", fold 0.

FINAL_CANDIDATES = c(S1gaF = "vmt", S1gDF = "vmt", S1gvDF = "vehicles")   # run in this order; S1gDF needs S1gaF's board row

#' Counties of the final fit's INNER part: 20% (cfg$splits$county_5fold$inner_holdout_frac) of the non-tract-test counties in
#' `use`, stratified by state x size group. Deterministic: seed = cfg$seeds$folds + 300 (county5 uses +1..+5, year-out +100, row +200).
final_inner_counties = function(sp, cfg, use = sp$geoid) {
  pool = sp[sp$tract_test == FALSE & sp$geoid %in% use]
  pool$geoid[stratified_sample(pool$geoid, paste(pool$state, pool$size_group), cfg$splits$county_5fold$inner_holdout_frac, cfg$seeds$folds + 300)]
}

#' Masks of the final fit over grid rows g: test is empty, inner = the inner counties, train = every other non-tract-test county.
final_masks = function(g, sp, cfg) {
  inner = g$geoid %in% final_inner_counties(sp, cfg, unique(g$geoid))
  never = g$geoid %in% sp$geoid[sp$tract_test == TRUE]
  list(test = rep(FALSE, nrow(g)), train = !inner & !never, inner = inner & !never)
}

#' Miles step 2's own split of the inner counties, as run_candidate does for county5: 20% of the inner counties (seeded with
#' cfg$seeds$lightgbm) are left out; rows with no exposure are dropped. pre = the inner rows with `exposure` and `geoid`.
final_stage2_masks = function(pre, cfg) {
  ctys = sort(unique(pre$geoid)); set.seed(cfg$seeds$lightgbm)
  val = sample(ctys, max(1L, round(0.2 * length(ctys))))
  ok = is.finite(pre$exposure) & pre$exposure > 0
  list(train = ok & !pre$geoid %in% val, inner = ok & pre$geoid %in% val, val = val)
}

#' One final fit. opts: candidate, target, sample, threads, time_limit_min, corpus_dir, splits_dir, max_counties, command.
#' g, sp, files: pass them to skip run_grid() (tests on simulated data). Returns the run id.
final_fit = function(opts, g = NULL, sp = NULL, files = NULL) {
  t0 = Sys.time()
  cfg = read_config(opts$candidate)
  kind = target_kind(cfg); ft = cfg$model$fixed_trees
  if (is.null(ft)) stop(opts$candidate, " has no model$fixed_trees; 05_final.R only fits final candidates (S1gaF, S1gDF, S1gvDF)")
  if (!kind %in% c("aggregate_bands", "nei_correction")) stop("05_final.R: target_kind ", kind, " is not a final-fit kind")
  threads = if (is.null(opts$threads)) 4L else as.integer(opts$threads)
  cfg$machine$fit_time_limit_min = if (is.null(opts$time_limit_min)) 90 else as.numeric(opts$time_limit_min)
  sample = if (is.null(opts$sample)) "full" else opts$sample
  inp = inputs_manifest()
  cfg$run = list(sample = sample, split = "final", fold = 0L, target = opts$target,
                 corpus_dir = if (is.null(opts$corpus_dir)) cfg$paths$corpus_dir else basename(opts$corpus_dir),
                 splits_dir = if (is.null(opts$splits_dir)) cfg$paths$data_dir else basename(opts$splits_dir),
                 threads = threads, test_support = !is.null(opts$corpus_dir), inputs_digest = inp$digest, fixed_trees = as.integer(ft))
  if (!is.null(opts$max_counties)) cfg$run$max_counties = as.integer(opts$max_counties)
  if (kind == "nei_correction") { cfg$run$stage1_run_id = find_dependency_run(cfg, cfg$stage1_candidate); cfg$run$stage1_model_sha256 = model_sha(cfg$run$stage1_run_id) }
  feats = feature_names(cfg)
  if (is.null(g)) {
    gcfg = cfg; gcfg$run$split = "county5"; gcfg$run$fold = 1L   # run_grid() builds county5 masks that are not used here
    gr = run_grid(gcfg, opts$corpus_dir, opts$splits_dir); g = gr$g; sp = gr$sp; rm(gr)
    files = corpus_files(cfg, opts$corpus_dir)
  }
  m = final_masks(g, sp, cfg)
  if (!any(m$train) || !any(m$inner)) stop("Empty train or inner set")
  if (any(m$test)) stop("final fit: the test set must be empty")
  fp = split_fp_keys(g, m, "final")
  check_dependency(cfg$run$stage1_run_id, corpus_sha_of(files, cfg), fp)
  s1 = if (is.null(cfg$run$stage1_run_id)) NULL else load_run(cfg$run$stage1_run_id)
  if (kind == "aggregate_bands") {
    fit = fit_aggregate_model(g, m, feats, cfg, threads, fixed_trees = ft); cfg$run$init_score = fit$init
    run = make_run(cfg, fit, feats); sc_mask = m$inner; scored_on = "inner counties (not trained on)"
  } else {
    pre = prepare_rows(g[m$inner], make_run(cfg, NULL, feats, stage1 = s1))
    pm = final_stage2_masks(pre, cfg)
    fit = fit_rate_model(pre, pm, feats, cfg, threads, y = pre$value / pre$exposure, expo = pre$exposure, fixed_trees = ft)
    run = make_run(cfg, fit, feats, stage1 = s1); sc_mask = m$inner & g$geoid %in% pm$val
    scored_on = "inner counties left out of step 2 (not trained on by either step)"
    fit$n_train = sum(pm$train); fit$n_inner = sum(pm$inner); rm(pre)
  }
  if (isTRUE(fit$wall_guard_hit) || fit$trees_used != ft) stop("final fit stopped at ", fit$trees_used, " of ", ft, " trees (wall guard hit: ", isTRUE(fit$wall_guard_hit), "); raise --time-limit-min and rerun")
  d = prepare_rows(g[sc_mask], run)
  tot_hat = .predict_prepared(run, d)
  if (!all(is.finite(tot_hat))) stop("non-finite predictions")
  d[, pred := as.numeric(tot_hat)][, true := value][, fallback := FALSE]
  d = merge(d, sp[, .(geoid, size_group)], by = "geoid")
  sc = record_scores(d$pred, d$true); ct = county_totals(d, sp)
  sm = sel_metric(ct[, .(county = paste(geoid, year), size_group, pred, true)])
  k1 = gate_K1(ct, cfg); k6 = gate_K6(fit); strata = k5_strata(d, opts$target, cfg)
  corpus_sha = corpus_sha_of(files, cfg); ch = config_hash(cfg); code = code_hash()
  run_id = make_run_id(ch, corpus_sha, fp, code, inp$digest)
  rdir = act_path(cfg$paths$runs_dir, run_id); dir.create(rdir, recursive = TRUE, showWarnings = FALSE)
  jsonlite::write_json(c(cfg, list(features_used = feats)), file.path(rdir, "config.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA, null = "null")
  fwrite(strata, file.path(rdir, "strata.csv")); fwrite(ct, file.path(rdir, "county_totals.csv"))
  lightgbm::lgb.save(fit$model, file.path(rdir, "model.txt"), num_iteration = fit$trees_used)
  n_saved = sum(startsWith(readLines(file.path(rdir, "model.txt")), "Tree="))  # text count; Booster$current_iter() is unreliable (lightgbm 4.6.0)
  if (n_saved != ft) stop("saved model.txt has ", n_saved, " trees, wanted ", ft)
  met = list(run_id = run_id, candidate = opts$candidate, target = opts$target, split = "final", fold = 0L, sample = sample,
             final_fit = TRUE, fixed_trees = as.integer(ft), trees_used = fit$trees_used, init_score = if (is.null(fit$init)) NULL else fit$init,
             stage1_run_id = cfg$run$stage1_run_id, stage1_model_sha256 = cfg$run$stage1_model_sha256,
             n_train = fit$n_train, n_inner = fit$n_inner, n_test = 0L, n_scored = nrow(d), n_counties_scored = uniqueN(d$geoid), scored_on = scored_on,
             n_train_counties = uniqueN(g$geoid[m$train]), n_inner_counties = uniqueN(g$geoid[m$inner]),
             scores_in_record_only = sc, sel_metric = as.numeric(sm), K1 = k1, K6 = k6, leaves_mean = fit$leaves_mean, wall_s = fit$wall_s,
             wall_guard_hit = fit$wall_guard_hit, r_heap_peak_gb = fit$r_heap_peak_gb, aggregate = fit$aggregate, board_rows = list())
  jsonlite::write_json(met, file.path(rdir, "metrics.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA, na = "null", null = "null")
  pf = function(x) if (is.na(x)) "" else if (isTRUE(x)) "PASS" else "FAIL"
  writeLines(c(sprintf("# Final fit %s: %s (%s), target %s, sample %s", run_id, opts$candidate, cfg$label, opts$target, sample), "",
    sprintf("- Trees %s (fixed), mean leaves %s, wall %.0f s", fit$trees_used, format(fit$leaves_mean, digits = 3), fit$wall_s),
    sprintf("- Train rows %s; inner rows %s; no test fold (the 20 tract test counties are not in the sample)", fit$n_train, fit$n_inner),
    sprintf("- Scored for the record on %s: %s counties, %s rows. Not a test.", scored_on, uniqueN(d$geoid), nrow(d)),
    sprintf("- sel_metric %.4f; totals ratio %.4f; K1 %s; K6 %s", as.numeric(sm), sc$totals_ratio, pf(k1$pass), pf(k6$pass))), file.path(rdir, "card.md"))
  board_append(list(run_id = run_id, candidate = opts$candidate, label = cfg$label, target = opts$target, split = "final", fold = 0L,
    config_hash = ch, params_json = as.character(jsonlite::toJSON(cfg$model, auto_unbox = TRUE)), corpus_sha = corpus_sha,
    manifest_name = cfg$corpus$manifest_name, split_fp = fp, code_hash = code,
    git_commit = tryCatch(suppressWarnings(system2("git", c("-C", act_root(), "rev-parse", "--short", "HEAD"), stdout = TRUE, stderr = FALSE))[1], error = function(e) NA),
    objective_version = cfg$objective_version, n_train = fit$n_train, n_test = nrow(d), n_counties = uniqueN(d$geoid), weight = cfg$weight$kind,
    trees_used = fit$trees_used, leaves_mean = fit$leaves_mean, sel_metric = as.numeric(sm), MAE = sc$MAE, RMSE = sc$RMSE, RMSE_rel = sc$RMSE_rel,
    R2 = sc$R2, totals_ratio = sc$totals_ratio, K1 = pf(k1$pass), K2 = "UNTESTED", K3 = "UNTESTED", K4 = "", K5 = "UNTESTED", K6 = pf(k6$pass),
    wall_s = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1), peak_mem_gb = fit$r_heap_peak_gb, command = opts$command,
    card_path = file.path("runs", run_id, "card.md"), hypothesis = cfg$hypothesis, knob_diff = knob_diff(cfg),
    notes = paste0("final fit, no test fold; sample=", sample, "; scored on ", scored_on, " (record only)")), cfg)
  run_id
}

#' --dry-run: counts from the split table (no corpus read) and the three configs.
final_dry_run = function(smp = "full") {
  cfg = read_config("S1gaF"); sdir = act_path(cfg$paths$data_dir)
  sp = fread(file.path(sdir, "splits.csv"), colClasses = c(geoid = "character", state = "character"))
  ex = fread(file.path(sdir, "excluded.csv"), colClasses = c(geoid = "character"))
  use = sp[tract_test == FALSE & (smp == "full" | in_selection == TRUE)]
  kept = use[geoid %in% ex[excluded == FALSE, geoid]]
  inner = final_inner_counties(sp, cfg, kept$geoid); train = setdiff(kept$geoid, inner)
  set.seed(cfg$seeds$lightgbm); val = sample(sort(inner), max(1L, round(0.2 * length(inner))))
  cat(sprintf("Final fit, dry run (sample %s). Counts are counties with at least one kept county-year; no corpus is read.\n", smp))
  cat(sprintf("  Counties in the splits table: %d; tract test counties (never trained on, never scored): %d\n", nrow(sp), sum(sp$tract_test)))
  cat(sprintf("  Sample counties kept: %d\n", nrow(kept)))
  cat(sprintf("  test mask: 0 counties (empty by design)\n  train mask (outer 80%%): %d counties\n  inner mask (20%%): %d counties\n", length(train), length(inner)))
  cat(sprintf("  miles step 2: trains on %d of the inner counties, %d left out (scored only)\n", length(inner) - length(val), length(val)))
  cat(sprintf("  inner seed %d (folds seed + 300), step 2 seed %d (lightgbm seed)\n", cfg$seeds$folds + 300L, cfg$seeds$lightgbm))
  cat("\nRun order (each a separate real fit, one at a time):\n")
  for (i in seq_along(FINAL_CANDIDATES)) {
    c1 = names(FINAL_CANDIDATES)[i]; cf = read_config(c1); mp = cf$model
    cat(sprintf("  %d. %s --target %s: %s; trees %d fixed, learning rate %s, leaves %s, min_data_in_leaf %s%s\n", i, c1, FINAL_CANDIDATES[[i]], target_kind(cf),
      mp$fixed_trees, mp$learning_rate, if (is.null(mp$num_leaves)) "base" else mp$num_leaves, if (is.null(mp$min_data_in_leaf)) "base" else mp$min_data_in_leaf,
      if (!is.null(cf$stage1_candidate)) paste0("; stage 1 = ", cf$stage1_candidate) else ""))
    cat(sprintf("     features: %s; band density %s; weight %s\n", paste(feature_names(modifyList(cf, list(run = list(target = FINAL_CANDIDATES[[i]])))), collapse = ", "),
      if (is.null(cf$band_density)) "-" else cf$band_density, cf$weight$kind))
  }
  invisible(NULL)
}

final_main = function(args) {
  o = parse_opts(args)
  if (isTRUE(o$`dry-run`)) return(final_dry_run(if (is.null(o$sample)) "full" else o$sample))
  cand = o$pos[1]
  if (is.na(cand) || !cand %in% names(FINAL_CANDIDATES)) stop("Usage: 05_final.R <", paste(names(FINAL_CANDIDATES), collapse = "|"), "> [--target ..] [--threads n] | --dry-run")
  tg = if (is.null(o$target)) FINAL_CANDIDATES[[cand]] else o$target
  id = final_fit(list(candidate = cand, target = tg, sample = o$sample, threads = if (is.null(o$threads)) 4L else o$threads, time_limit_min = o$`time-limit-min`,
                      corpus_dir = o$`corpus-dir`, splits_dir = o$`splits-dir`, max_counties = o$`max-counties`, command = paste("05_final.R", paste(args, collapse = " "))))
  cat(cand, tg, "final -> run", id, "\n")
}

# Main block is opt-in: sourcing this file for its functions (tests) sets options(activity.final_no_main = TRUE) first.
if (!isTRUE(getOption("activity.final_no_main")) && !interactive()) {
  if (!exists("read_config")) {
    f = sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
    options(activity.root = if (length(f)) dirname(normalizePath(f[1])) else ".")
    source(file.path(getOption("activity.root"), "R", "functions.R"))
  }
  suppressPackageStartupMessages({ library(duckdb); library(lightgbm) })
  final_main(commandArgs(trailingOnly = TRUE))
}
