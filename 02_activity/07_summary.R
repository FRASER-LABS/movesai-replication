# 07_summary.R -- generate runs/summary/{SUMMARY.md, summary.json, fig_*.png} from the leaderboard
# and the run folders. Run from the repository root:
#   Rscript 02_activity/07_summary.R
# Reads LEADERBOARD.csv (newest row per candidate/split/fold/target/sample, via board_newest()) and
# runs/<id>/{metrics.json, strata.csv, county_totals.csv}. Writes only under runs/summary/.
# No number is typed here; anything missing is listed under "Not computed".

t0 = Sys.time()
args = commandArgs(trailingOnly = FALSE)
f = sub("^--file=", "", args[grepl("^--file=", args)])
root = if (length(f)) dirname(normalizePath(f)) else "."
options(activity.root = root)
Sys.setenv(OMP_NUM_THREADS = "2")
data.table::setDTthreads(2)
source(file.path(root, "R", "functions.R"))
source(file.path(root, "R", "report.R"))

# --light: the light variant (C1, P1, P2, P3) -> runs/light/{SUMMARY_LIGHT.md, summary_light.json}; nothing else runs.
cli = commandArgs(trailingOnly = TRUE)
if ("--light" %in% cli) {
  ri = match("--runs", cli)
  write_light_summary(if (!is.na(ri) && ri < length(cli)) cli[ri + 1] else NULL)
  quit(save = "no", status = 0)
}

out_dir = act_path("runs", "summary")
dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
missing = character()
note = function(...) missing <<- c(missing, paste0(...))

# ---- Data ----------------------------------------------------------------------------------
n = board_newest(board_read())
n = n[split == "county5" & sample == "selection"]
cfg = read_config()
gates = sub("_.*$", "", names(cfg$gates))
for (v in c("sel_metric", "totals_ratio", "R2", "RMSE_rel", "trees_used", "wall_s", "n_counties", "fold"))
  n[, (v) := as.numeric(get(v))]
n[, cov := vapply(card_path, coverage_scored, numeric(1))]
n[, in_sample := candidate == "B0" & !is.na(cov) & (1 - cov) > 0.01]
cands = sort(unique(n$candidate))
trainable = setdiff(cands, c("B0", "B1", "B2"))
sty = candidate_style(cands)

# ---- 1. Leader and overview ----------------------------------------------------------------
per_t = n[candidate %in% trainable, .(sm = mean(sel_metric, na.rm = TRUE), folds = uniqueN(fold)), by = .(candidate, target)]
lead_tab = per_t[, .(sel_metric = if (all(c("vmt", "vehicles") %in% target)) mean(sm) else NA_real_,
                     folds = min(folds)), by = candidate][order(sel_metric)]
leader = if (nrow(lead_tab) && !is.na(lead_tab$sel_metric[1])) lead_tab$candidate[1] else NA_character_
untested = unique(unlist(lapply(gates, function(k) if (any(is.na(n[candidate %in% trainable][[k]]) | n[candidate %in% trainable][[k]] == "UNTESTED")) k)))
fold_sets = n[, .(f = paste(sort(unique(fold)), collapse = ",")), by = .(candidate, target)]
folds_differ = uniqueN(fold_sets$f) > 1
provisional = length(untested) > 0 || folds_differ || is.na(leader)
corpus = unique(n$corpus_sha); corpus_short = paste(substr(corpus, 1, 8), collapse = ", ")
n_counties = if (!is.na(leader)) n[candidate == leader, .(c = sum(n_counties, na.rm = TRUE)), by = target][, max(c)] else NA
ov = c(
  sprintf("Corpus sha: %s.", corpus_short),
  sprintf("Candidates on the board (selection sample, county5): %d (%s).", length(cands), paste(cands, collapse = ", ")),
  sprintf("Folds scored: %s; counties scored for the leader: %s (sum over folds, per target).",
          paste(sort(unique(n$fold)), collapse = ", "), ifelse(is.na(n_counties), "n/a", n_counties)),
  if (is.na(leader)) "Current leader: none yet (needs vmt and vehicles rows for a trainable candidate)." else
    sprintf("Current leader (lowest mean sel_metric over available folds and both targets, B-candidates excluded): %s at %s%s.",
            leader, fmt(lead_tab$sel_metric[1], 4),
            if (provisional) sprintf(" -- PROVISIONAL (%s)", paste(c(if (length(untested)) paste("gates untested:", paste(untested, collapse = ", ")),
                                                                    if (folds_differ) "folds differ between candidates"), collapse = "; ")) else "")
)

# ---- 2. Leaderboard ------------------------------------------------------------------------
lb = n[, .(n_folds = uniqueN(fold),
           sel = fmt_range(min(sel_metric), max(sel_metric), 4), sel_mean = mean(sel_metric),
           ratio_mean = mean(totals_ratio), ratio_rng = fmt_range(min(totals_ratio), max(totals_ratio)),
           R2_mean = mean(R2), R2_rng = fmt_range(min(R2), max(R2)),
           RMSE_rel_mean = mean(RMSE_rel), RMSE_rel_rng = fmt_range(min(RMSE_rel), max(RMSE_rel), 2),
           trees = if (all(is.na(trees_used))) "" else fmt(mean(trees_used, na.rm = TRUE), 0),
           wall_s = fmt(mean(wall_s, na.rm = TRUE), 0), in_sample = any(in_sample)), by = .(candidate, target)]
lb[, cand_label := ifelse(in_sample, paste0(candidate, " (in-sample; coverage under review)"), candidate)]
setorder(lb, target, sel_mean)
lb_md = lb[, .(target, candidate = cand_label, folds = n_folds, `sel_metric mean (range)` = paste0(fmt(sel_mean, 4), " (", sel, ")"),
               `totals_ratio mean (range)` = paste0(fmt(ratio_mean), " (", ratio_rng, ")"),
               `R2 mean (range)` = paste0(fmt(R2_mean), " (", R2_rng, ")"),
               `RMSE_rel mean (range)` = paste0(fmt(RMSE_rel_mean, 2), " (", RMSE_rel_rng, ")"),
               trees_used = trees, wall_s = wall_s)]

# ---- 3. Size groups ------------------------------------------------------------------------
sg = size_group_ratios(n)
if (is.null(sg) || !nrow(sg)) { note("county_totals.csv missing for every run: size-group table not computed"); sg_mean = data.table() } else {
  sg_mean = sg[, .(ratio = mean(ratio), n_counties = sum(n_counties)), by = .(candidate, target, size_group)]
}
sg_md = list()
for (tg in c("vmt", "vehicles")) if (nrow(sg_mean[target == tg])) {
  w = dcast(sg_mean[target == tg], size_group ~ candidate, value.var = "ratio")
  w[, (setdiff(names(w), "size_group")) := lapply(.SD, fmt), .SDcols = setdiff(names(w), "size_group")]
  sg_md[[tg]] = md_table(w)
} else note("no size-group data for target ", tg)

# ---- 4. Strata -----------------------------------------------------------------------------
st = read_strata(n)
st_md = list(); worst_md = list(); worst_dt = list()
if (is.null(st) || !nrow(st)) note("strata.csv missing for every run") else {
  st[, key := paste(sourcetype, fueltype, ifelse(is.na(roadtype) | roadtype == "", regclass, roadtype), sep = " x ")]
  st[, key := ifelse(level == "sourcetype", sourcetype, key)]
  by_st = st[level == "sourcetype", .(RMSE_rel = mean(RMSE_rel)), by = .(candidate, target, sourcetype)]
  for (tg in c("vmt", "vehicles")) if (nrow(by_st[target == tg])) {
    w = dcast(by_st[target == tg], sourcetype ~ candidate, value.var = "RMSE_rel")
    w[, (setdiff(names(w), "sourcetype")) := lapply(.SD, fmt, d = 2), .SDcols = setdiff(names(w), "sourcetype")]
    st_md[[tg]] = md_table(w)
  } else note("no per-source-type strata for target ", tg)
  if (!is.na(leader)) for (tg in c("vmt", "vehicles")) {
    b0_cov = n[candidate == "B0" & target == tg, mean(1 - cov, na.rm = TRUE)]
    ref = if (!is.na(b0_cov) && n[candidate == "B0" & target == tg, .N] > 0 && b0_cov <= 0.01) "B0" else "B1"
    if (!ref %in% cands) { note("no reference (B0/B1) rows for ", tg, ": worst strata not computed"); next }
    fine = st[level != "sourcetype" & target == tg & candidate %in% c(leader, ref),
              .(RMSE_rel = mean(RMSE_rel), below_floor = any(as.logical(below_floor)), n = sum(n)), by = .(candidate, key)]
    a = fine[candidate == leader]; r = fine[candidate == ref]
    j = merge(a, r, by = "key", suffixes = c("_leader", "_ref"))
    if (!nrow(j)) { note("leader and ", ref, " share no strata for ", tg); next }
    j[, rel := RMSE_rel_leader / RMSE_rel_ref - 1]
    setorder(j, -rel); j = head(j[is.finite(rel)], 15)
    worst_dt[[tg]] = j[, .(target = tg, reference = ref, stratum = key, RMSE_rel_leader, RMSE_rel_ref, rel_worse = rel, below_n_floor = below_floor_leader | below_floor_ref)]
    worst_md[[tg]] = md_table(j[, .(`sourcetype x fueltype x roadtype/regclass` = key, n = n_leader,
                                    `RMSE_rel leader` = fmt(RMSE_rel_leader, 2), `RMSE_rel ref` = fmt(RMSE_rel_ref, 2),
                                    `leader vs ref` = paste0(ifelse(rel >= 0, "+", ""), fmt(100 * rel, 0), "%"),
                                    `n floor` = ifelse(below_floor_leader | below_floor_ref, "BELOW FLOOR", ""))])
    st_md[[paste0("ref_", tg)]] = ref
  }
}

# ---- Figures -------------------------------------------------------------------------------
figs = character()
pts = n[!is.na(sel_metric)]
if (nrow(pts)) {
  means = pts[, .(sel_metric = mean(sel_metric)), by = .(candidate, target)]
  p1 = ggplot(pts, aes(x = sel_metric, y = reorder(candidate, -sel_metric, FUN = mean), colour = candidate, shape = candidate)) +
    geom_point(size = 6, alpha = 0.8) +
    geom_point(data = means, size = 9, shape = 18, colour = "black") +
    facet_wrap(~target) +
    scale_colour_manual(values = setNames(sty$col, sty$candidate)) +
    scale_shape_manual(values = setNames(sty$shp, sty$candidate)) +
    labs(x = "Selection metric (median |log(pred/true)| of county totals; lower is better)",
         y = "Candidate", colour = NULL, shape = NULL,
         title = "Selection metric by candidate", subtitle = "Coloured points are folds; black diamonds are fold means") +
    summary_theme()
  figs = c(figs, save_fig(p1, file.path(out_dir, "fig_sel_metric.png")))
} else note("no sel_metric values: fig_sel_metric.png not drawn")
if (nrow(sg_mean)) {
  p2 = ggplot(sg_mean, aes(x = factor(size_group), y = ratio, colour = candidate, shape = candidate, group = candidate)) +
    geom_hline(yintercept = 1, colour = "grey40", linetype = "dashed", linewidth = 1) +
    geom_line(linewidth = 1.3) + geom_point(size = 6) + facet_wrap(~target) +
    scale_colour_manual(values = setNames(sty$col, sty$candidate)) +
    scale_shape_manual(values = setNames(sty$shp, sty$candidate)) +
    labs(x = "County size group (1 = smallest population, by config size_groups)", y = "Totals ratio (predicted / observed, unitless)",
         colour = NULL, shape = NULL, title = "Totals ratio by county size group", subtitle = "Dashed line = 1 (predicted equals observed); mean over folds") +
    summary_theme()
  figs = c(figs, save_fig(p2, file.path(out_dir, "fig_size_groups.png")))
} else note("no size-group data: fig_size_groups.png not drawn")

# ---- Missing data checks -------------------------------------------------------------------
for (k in gates) {
  u = n[candidate %in% trainable & (is.na(get(k)) | get(k) == "UNTESTED"), unique(candidate)]
  if (length(u)) note("gate ", k, " is UNTESTED for: ", paste(u, collapse = ", "))
}
one = lb[n_folds < 2, paste0(candidate, "/", target)]
if (length(one)) note("only one fold for: ", paste(one, collapse = ", "), " (ranges are empty)")
if (folds_differ) note("candidates have different fold sets, so means are not strictly comparable")

# ---- Write ---------------------------------------------------------------------------------
md = c("# Activity model summary (generated by 07_summary.R; do not edit)", "",
       "## Overview", "", paste0("- ", ov), "",
       "## Leaderboard (county5, selection sample; newest row per key)", "",
       "sel_metric = median |log(pred/true)| of county totals, mean over size groups; lower is better.", "",
       md_table(lb_md), "",
       "## Totals ratio by size group (mean over folds; 1 = exact)", "")
for (tg in names(sg_md)) md = c(md, paste0("**", tg, "**"), "", sg_md[[tg]], "")
md = c(md, "![size groups](fig_size_groups.png)", "", "![selection metric](fig_sel_metric.png)", "",
       "## RMSE_rel by source type (mean over folds)", "")
for (tg in c("vmt", "vehicles")) if (!is.null(st_md[[tg]])) md = c(md, paste0("**", tg, "**"), "", st_md[[tg]], "")
if (!is.na(leader)) {
  md = c(md, sprintf("## Worst strata for the leader (%s): 15 largest RMSE_rel increases against the reference", leader), "")
  for (tg in c("vmt", "vehicles")) if (!is.null(worst_md[[tg]]))
    md = c(md, sprintf("**%s** (reference: %s; %s)", tg, st_md[[paste0("ref_", tg)]],
                       if (tg == "vmt") "sourcetype x fueltype x roadtype" else "sourcetype x fueltype x regclass"), "", worst_md[[tg]], "")
}
md = c(md, "## Not computed or incomplete", "", if (length(missing)) paste0("- ", missing) else "- nothing missing", "",
       sprintf("_Generated %s UTC._", format(Sys.time(), "%Y-%m-%d %H:%M", tz = "UTC")))
writeLines(md, file.path(out_dir, "SUMMARY.md"))
write_json(list(overview = ov, leader = leader, provisional = provisional, corpus_sha = corpus,
                candidates = cands, leaderboard = as.list(lb[, .(candidate, target, n_folds, sel_metric = sel_mean, totals_ratio = ratio_mean,
                                                                 R2 = R2_mean, RMSE_rel = RMSE_rel_mean, in_sample)]),
                size_groups = sg_mean, worst_strata = rbindlist(worst_dt, fill = TRUE), missing = missing, figures = basename(figs)),
           file.path(out_dir, "summary.json"), auto_unbox = TRUE, pretty = TRUE, na = "null", dataframe = "rows")
cat(paste0(ov, collapse = "\n"), "\n", sprintf("Done in %.1f s\n", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
