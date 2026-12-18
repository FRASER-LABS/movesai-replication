# CAPPED VARIANTS (FINALS_KEY = s1_cap_a | s1_cap_b), otherwise as below.
# Task 6 of docs/PLAN_STRATEGY1_SPEED_AND_FINALS_2026-12-14.md: the Strategy 1 speed-round winner on the FULL sample, five county-grouped
# test rounds (county folds 1-5), against today's new model and the live model in every table. No fit (fits: runme.R, see the plan).
# Run ids: runs/light/finalists.json -- "folds" (today's new model, cut to trees[target] as served) and "s1_speed" (the winner's run id per
# fold; its trees are those of the fit, the tree limit having been set during fitting). Folds missing from "s1_speed" are skipped and named.
# Unit of every accuracy cell: one county-year's figure for one category row (the repo's standard metrics, original scale), plus the
# county-year totals of each category for the typical county miss = exp(median |log(pred / true)|) - 1. Live rows are in-sample for the
# live model (it trained on every county); today and the winner never trained on the fold they are scored on.
# Tract check: each fold's winner and today's model on the 20 never-trained test counties, 2023, as modelled (no adjustment).
# Writes runs/tract_addup/: finals_s1_rows.csv (sums per target x fold x level x category x model, pooled rows added), finals_s1_metrics.csv,
#   finals_s1_tract.csv (tract sum / county per fold x model x target x county x vehicle type), finals_s1_spread.csv.
# Run from the repo root: MOVESAI_REPO_ROOT=<repo> Rscript 02_activity/results/finals_s1.R [--fold N] [--summary-only]
# --fold N runs one county fold and saves its parts to finals_s1_parts_foldN.rds; the tables are then written from every saved
#   fold part on disk (so after fold 1 they hold fold 1 only; after five folds, all five and "pooled"). --summary-only skips fitting work.
options(activity.root = "02_activity"); out = Sys.getenv("FINALS_OUT", "02_activity/results/")   # FINALS_OUT: write the tables elsewhere (the model check in the README does)
suppressPackageStartupMessages({ source("02_activity/R/functions.R"); library(duckdb); library(lightgbm) }); setDTthreads(4); options(activity.predict_threads = 4)
KEY = Sys.getenv("FINALS_KEY", "s1_cap_a"); PFX = paste0("finals_", KEY)   # copy of finals_s1.R for the capped Strategy 1 variants (finalists.json[[KEY]]); outputs finals_<KEY>_*
fin = jsonlite::read_json("02_activity/runs/light/finalists.json"); W = fin[[KEY]]; if (is.null(W)) stop("finalists.json has no ", KEY, " entry")
mtrees = function(id) as.integer(jsonlite::read_json(act_path("runs", id, "metrics.json"))$trees_used)
load_w = function(id) { r = load_run(id); r$fit$trees_used = mtrees(id); if (!is.null(r$stage1)) r$stage1$fit$trees_used = mtrees(r$stage1$run_id)
  if (!is.null(W$band_merge)) { r$rc$band_merge_min_share = W$band_merge; if (!is.null(r$stage1)) r$stage1$rc$band_merge_min_share = W$band_merge }   # L2 at prediction
  r }
models = c("live", "today", "winner")
levs = function(tg) { l = list(overall = character(), sourcetype = "sourcetype", fueltype = "fueltype", roadtype = "roadtype"); if (tg == "vehicles") l$roadtype = NULL; l }
ca = commandArgs(trailingOnly = TRUE); FOLDS = if ("--fold" %in% ca) ca[which(ca == "--fold") + 1] else as.character(1:5); SUMMARY_ONLY = "--summary-only" %in% ca
rows = list(); tm = list(); trc = list(); spr = list(); skipped = character()
if (!SUMMARY_ONLY) { YEAR = 2023L; test = tract_test_counties(); trT = read_tracts()[parent_geoid %in% test]; cf23 = county_features(YEAR, trT); af = area_features(trT, YEAR, cf23) }
for (tg in c("vmt", "vehicles")) for (fold in (if (SUMMARY_ONLY) character() else FOLDS)) {
  wid = W[[tg]][[fold]]; tid = finalist_folds(fin, tg)[[fold]]
  if (is.null(wid) || !file.exists(act_path("runs", wid, "model.txt"))) { skipped = c(skipped, paste(tg, "fold", fold)); next }
  rw = load_w(wid); rt = truncate_run(load_run(tid), fin$trees[[tg]])
  for (r in list(rw, rt, rw$stage1, rt$stage1)) if (!is.null(r)) { if (as.integer(r$rc$run$fold) != as.integer(fold) || !identical(r$rc$run$sample, "full")) stop("run ", r$run_id, " is not full-sample fold ", fold) }
  if (!identical(rw$rc$nei_match, rt$rc$nei_match)) stop("winner and today match NEI differently; the shared grid would feed one of them the wrong NEI inputs")
  rg = run_grid(rw$rc, test_only = TRUE); g = rg$g[rg$m$test]; rm(rg); invisible(gc())
  g[, winner := as.numeric(predict_total(rw, copy(g)))][, today := as.numeric(predict_total(rt, copy(g)))]
  ids = intersect(c("geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"), names(g))
  base = g[, c(ids, "value", "today", "winner"), with = FALSE]
  sv = served_march_predict(copy(g), tg)$d; rm(g); invisible(gc())
  base = merge(base, sv[, c(ids, "pred_total"), with = FALSE], by = ids, all.x = TRUE); setnames(base, "pred_total", "live"); rm(sv)
  cat(tg, "fold", fold, "winner", wid, "today", tid, "rows", nrow(base), "without a live prediction", sum(is.na(base$live)), "\n")
  n_live_na = sum(is.na(base$live)); share_live_na = base[is.na(live), sum(value)] / sum(base$value)
  base = base[!is.na(live)]   # every model is scored on the rows the live model predicts (review finding 5); the dropped count is stored
  tm[[paste(tg, fold, "dropped")]] = data.table(target = tg, fold = fold, level = "rows_without_live", model = "all", p = n_live_na, t = share_live_na)
  if (anyNA(base$winner) || anyNA(base$today)) stop("NA predictions, ", tg, " fold ", fold)
  for (ln in names(levs(tg))) { bb = levs(tg)[[ln]]
    for (mm in models) { base[, e_ := get(mm) - value]
      rows[[paste(tg, fold, ln, mm)]] = base[, .(n = .N, sv = sum(value), sv2 = sum(value^2), sse = sum(e_^2), sae = sum(abs(e_)), se = sum(e_), vmin = min(value), vmax = max(value)), by = bb][, `:=`(target = tg, fold = fold, level = ln, model = mm)]
      ct = base[, .(p = sum(get(mm)), t = sum(value)), by = c("geoid", "year", bb)][, `:=`(target = tg, fold = fold, level = ln, model = mm)]
      tm[[paste(tg, fold, ln, mm)]] = ct }
    base[, e_ := NULL] }
  rm(base); invisible(gc())
  # tract check (as modelled) for the winner and today's model of this fold
  for (mm in c("today", "winner")) { run = if (mm == "winner") rw else rt
    t = predict_areas(run, af, YEAR, county_feats = cf23)[, .(pred = sum(pred)), by = .(parent_geoid, geoid, pop, sourcetype)]
    q = predict_areas(run, cf23[geoid %in% test], YEAR, county_feats = cf23)[, .(cty = sum(pred)), by = .(parent_geoid = geoid, sourcetype)]
    s = merge(t[, .(tsum = sum(pred)), by = .(parent_geoid, sourcetype)], q, by = c("parent_geoid", "sourcetype"), all = TRUE)
    s[is.na(tsum), tsum := 0]; s[is.na(cty), cty := 0]; s[, `:=`(ratio = tsum / cty, target = tg, fold = fold, model = mm, run_id = run$run_id)]; trc[[paste(tg, fold, mm)]] = s
    if (tg == "vmt") { pp = t[, .(rate = sum(pred) / pop[1]), by = .(parent_geoid, geoid)][is.finite(rate)]
      spr[[paste(fold, mm)]] = data.table(fold = fold, model = mm, p90_p10_within_county_median = median(pp[, .(r = quantile(rate, .9) / quantile(rate, .1)), by = parent_geoid]$r),
        p90_p10_pooled = quantile(pp$rate, .9) / quantile(pp$rate, .1)) } }
  rm(rw, rt); invisible(gc()) }
for (fold in (if (SUMMARY_ONLY) character() else FOLDS)) { pick = function(l) l[grepl(paste0("^(vmt|vehicles) ", fold, " "), names(l)) | grepl(paste0("^", fold, " "), names(l))]
  saveRDS(list(rows = pick(rows), tm = pick(tm), trc = pick(trc), spr = pick(spr)), paste0(out, PFX, "_parts_fold", fold, ".rds")) }
parts = lapply(sort(list.files(out, paste0("^", PFX, "_parts_fold[0-9]\\.rds$"), full.names = TRUE)), readRDS); if (!length(parts)) stop("no fold parts saved")
rows = do.call(c, lapply(parts, `[[`, "rows")); tm = do.call(c, lapply(parts, `[[`, "tm")); trc = do.call(c, lapply(parts, `[[`, "trc")); spr = do.call(c, lapply(parts, `[[`, "spr"))
cat("folds in the tables:", paste(sort(unique(rbindlist(rows, fill = TRUE)$fold)), collapse = ", "), "\n")
RW = rbindlist(rows, fill = TRUE); kc = intersect(c("sourcetype", "fueltype", "roadtype"), names(RW))
RW = rbind(RW, RW[, .(fold = "pooled", n = sum(n), sv = sum(sv), sv2 = sum(sv2), sse = sum(sse), sae = sum(sae), se = sum(se), vmin = min(vmin), vmax = max(vmax)), by = c("target", "level", "model", kc)], fill = TRUE)
RW[, `:=`(RMSE = sqrt(sse / n), MAE = sae / n, range_true = vmax - vmin, R2 = 1 - sse / (sv2 - sv^2 / n), bias = se / sv)][, `:=`(rmse_pct_of_range = 100 * RMSE / range_true, mae_pct_of_range = 100 * MAE / range_true)]
TM = rbindlist(tm, fill = TRUE); DR = TM[level == "rows_without_live"]; TM = TM[level != "rows_without_live"]; TM = rbind(TM, copy(TM)[, fold := "pooled"])
fwrite(DR[, .(target, fold, rows_without_live = p, share_of_true_total = t)], paste0(out, PFX, "_live_missing.csv"))
TMs = TM[t > 0 & p > 0, .(typical_miss = exp(median(abs(log(p / t)))) - 1, n_county_years = .N, totals_ratio = sum(p) / sum(t)), by = c("target", "fold", "level", "model", kc)]
M = merge(RW, TMs, by = c("target", "fold", "level", "model", kc), all.x = TRUE)
fwrite(RW, paste0(out, PFX, "_rows.csv")); fwrite(M[, c("target", "fold", "level", kc, "model", "n", "RMSE", "MAE", "range_true", "rmse_pct_of_range", "mae_pct_of_range", "R2", "bias", "typical_miss", "n_county_years", "totals_ratio"), with = FALSE], paste0(out, PFX, "_metrics.csv"))
fwrite(rbindlist(trc, fill = TRUE), paste0(out, PFX, "_tract.csv")); fwrite(rbindlist(spr, fill = TRUE), paste0(out, PFX, "_spread.csv"))
if (length(skipped)) cat("SKIPPED (no saved winner run):", paste(skipped, collapse = "; "), "\n")
options(width = 200); print(M[level == "overall", .(target, fold, model, RMSE = signif(RMSE, 5), rmse_pct_of_range = round(rmse_pct_of_range, 4), typical_miss = round(typical_miss, 4))])
