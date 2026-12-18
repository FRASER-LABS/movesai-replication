# Source: results/15_activity_accuracy.R in the model repository, commit d2b849c.
# results/15_activity_accuracy.R
#
# Appendix tables for the activity model (miles and vehicles per county-year):
# live model against the new model, five held-out folds pooled.
#
# Reads (only):
#   02_activity/results/finals_s1_cap_b_summary_metrics.csv  (fold == "pooled")
#   02_activity/results/finals_s1_cap_b_summary_tract.csv
#   03_paper/data/reference/refs.json  (official source-type / fuel-type / road-type names)
# Writes:
#   03_paper/tables/tab_activity_accuracy.tex
#   03_paper/tables/tab_activity_by_type.tex
#   03_paper/tables/tab_activity_by_fuel_road.tex
#   03_paper/tables/tab_activity_tracts.tex
#   03_paper/tables/tab_activity_sources.csv   (table / cell group -> source file, filter, columns)
#   03_paper/block/_activity_rows.tex          (\StatActv* macros)
#
# Offline. Run from the repo root:  Rscript 03_paper/scripts/15_activity_accuracy.R
# No number is typed here: every cell is read from the CSVs above.

suppressPackageStartupMessages(library(jsonlite))

root = Sys.getenv("MOVESAI_REPO_ROOT", unset = "")
if (!nzchar(root)) root = getwd()
src_dir = file.path(root, "02_activity", "results")
f_metrics = "finals_s1_cap_b_summary_metrics.csv"
f_tract = "finals_s1_cap_b_summary_tract.csv"
# Offline runs (MOVESAI_OFFLINE=1) write under 03_paper/out/ and never into the frozen files;
# check_stats_equal.py then compares out/block with the frozen 03_paper/block.
out_base = if (identical(Sys.getenv("MOVESAI_OFFLINE"), "1")) file.path(root, "03_paper", "out") else file.path(root, "03_paper")
out_tab = file.path(out_base, "tables")
out_blk = file.path(out_base, "block")
dir.create(out_tab, showWarnings = FALSE, recursive = TRUE)
dir.create(out_blk, showWarnings = FALSE, recursive = TRUE)

m = read.csv(file.path(src_dir, f_metrics), colClasses = c(cat = "character", fold = "character"),
             stringsAsFactors = FALSE)
m = m[m$fold == "pooled" & m$model %in% c("LIVE", "S1"), ]
tr = read.csv(file.path(src_dir, f_tract), colClasses = c(sourcetype = "character"),
              stringsAsFactors = FALSE)
refs = jsonlite::fromJSON(file.path(root, "03_paper", "data", "reference", "refs.json"), simplifyVector = TRUE)
lab = function(kind) setNames(as.character(refs[[kind]]$label), as.character(refs[[kind]]$id))
lab_st = lab("sourcetype"); lab_ft = lab("fueltype"); lab_rt = lab("roadtype")

# --- formatting -----------------------------------------------------------------
tex_int = function(x) gsub(",", "\\\\,", formatC(round(x), format = "d", big.mark = ","))
fmt_rmse = function(x) ifelse(abs(x) >= 100, tex_int(x), formatC(x, format = "f", digits = 1))
fmt_pct = function(x, d = 2) sub("^-", "$-$", formatC(x, format = "f", digits = d))
fmt_ratio = function(x) formatC(x, format = "f", digits = 2)
tex_esc = function(s) gsub("&", "\\\\&", s)

get = function(target, level, cat, model, col) {
  r = m[m$target == target & m$level == level & m$cat == cat & m$model == model, ]
  stopifnot(nrow(r) == 1)
  r[[col]]
}

sources = list()
add_src = function(table, group, file, filter, columns) {
  sources[[length(sources) + 1]] <<- data.frame(table = table, cell_group = group, source_file = file,
    filter = filter, columns = columns, stringsAsFactors = FALSE)
}
src_path = function(f) paste0("02_activity/results/", f)

# --- table 1: overall -----------------------------------------------------------
measures = list(
  c("RMSE", "RMSE (per county-year and category)", "RMSE"),
  c("rmse_pct_of_range", "RMSE, percent of range", "rmse_pct_of_range"),
  c("mae_pct_of_range", "MAE, percent of range", "mae_pct_of_range"),
  c("typical_miss_pct", "Typical county miss (\\%)", "typical_miss_pct"),
  c("within25_pct", "County-years within 25\\% (\\%)", "within25_pct"),
  c("bias_pct", "Bias (\\%)", "bias_pct"))
fmt_for = function(col, x) if (col == "RMSE") fmt_rmse(x) else if (col == "mae_pct_of_range") fmt_pct(x, 3) else fmt_pct(x)
rows = character()
for (ms in measures) {
  col = ms[1]
  v = sapply(list(c("vmt", "LIVE"), c("vmt", "S1"), c("vehicles", "LIVE"), c("vehicles", "S1")),
             function(z) fmt_for(col, get(z[1], "overall", "all", z[2], col)))
  rows = c(rows, sprintf("%s & %s \\\\", ms[2], paste(v, collapse = " & ")))
}
cap1 = paste0("\\caption{\\textbf{Activity model accuracy on held-out counties, previous model against this model.}\\\\\n",
  "RMSE per county-year and category (vehicle type, fuel, regulatory class, road type), original units, five held-out folds pooled; typical miss and within 25\\% on county totals. The previous model trained on every county, so its figures are in-sample.}\n")
tab1 = c("\\begin{table}[ht]", "\\centering", "\\small", cap1, "\\label{tab:activity_accuracy}",
  "\\begin{tabular}{lrrrr}", "\\toprule",
  " & \\multicolumn{2}{c}{Miles} & \\multicolumn{2}{c}{Vehicles} \\\\",
  "\\cmidrule(lr){2-3}\\cmidrule(lr){4-5}",
  "Measure & Previous model & This model & Previous model & This model \\\\", "\\midrule", rows, "\\bottomrule", "\\end{tabular}", "\\end{table}")
writeLines(tab1, file.path(out_tab, "tab_activity_accuracy.tex"))
for (tg in c("vmt", "vehicles")) for (md in c("LIVE", "S1"))
  add_src("tab_activity_accuracy", sprintf("%s, %s, all rows", ifelse(tg == "vmt", "miles", "vehicles"), md),
          src_path(f_metrics), sprintf("fold=pooled; level=overall; target=%s; model=%s", tg, md),
          paste(sapply(measures, `[`, 3), collapse = "; "))

# --- panel builder for by-type and by-fuel/road ----------------------------------
panel = function(target, level, codes, names_map, title, tabname) {
  hdr = sprintf("\\multicolumn{7}{l}{\\textit{%s}} \\\\", title)
  cols = c("RMSE", "typical_miss_pct", "within25_pct")
  body = character()
  for (cd in codes) {
    cells = character()
    for (col in cols) for (md in c("LIVE", "S1")) {
      x = get(target, level, cd, md, col)
      cells = c(cells, if (col == "RMSE") fmt_rmse(x) else fmt_pct(x))
    }
    body = c(body, sprintf("%s (%s) & %s \\\\", tex_esc(names_map[[cd]]), cd, paste(cells, collapse = " & ")))
  }
  add_src(tabname, title, src_path(f_metrics),
          sprintf("fold=pooled; target=%s; level=%s; cat in {%s}; model in {LIVE,S1}", target, level, paste(codes, collapse = ",")),
          paste(cols, collapse = "; "))
  c(hdr, body)
}
col_head = c("\\toprule",
  " & \\multicolumn{2}{c}{RMSE} & \\multicolumn{2}{c}{Typical miss (\\%)} & \\multicolumn{2}{c}{Within 25\\% (\\%)} \\\\",
  "\\cmidrule(lr){2-3}\\cmidrule(lr){4-5}\\cmidrule(lr){6-7}",
  " & Previous model & This model & Previous model & This model & Previous model & This model \\\\", "\\midrule")
wrap = function(cap, label, body) c("\\begin{table}[ht]", "\\centering", "\\footnotesize",
  "\\setlength{\\tabcolsep}{4pt}", cap, label, "\\begin{tabular}{lrrrrrr}", col_head, body,
  "\\bottomrule", "\\end{tabular}", "\\end{table}")

st_codes = names(lab_st)
cap2 = paste0("\\caption{\\textbf{Activity accuracy by vehicle type, previous model against this model.}\\\\\n",
  "RMSE per county-year and category (vehicle type, fuel, regulatory class, road type), original units, five held-out folds pooled; typical miss and within 25\\% on county totals. Typical miss is the median absolute percentage miss of county totals.}\n")
body2 = c(panel("vmt", "sourcetype", st_codes, lab_st, "Miles", "tab_activity_by_type"),
          "\\midrule",
          panel("vehicles", "sourcetype", st_codes, lab_st, "Vehicles", "tab_activity_by_type"))
writeLines(wrap(cap2, "\\label{tab:activity_by_type}", body2), file.path(out_tab, "tab_activity_by_type.tex"))

ft_codes = c("1", "2", "3", "5", "9"); rt_codes = c("2", "3", "4", "5")
cap3 = paste0("\\caption{\\textbf{Activity accuracy by fuel type and road type, previous model against this model.}\\\\\n",
  "RMSE per county-year and category (vehicle type, fuel, regulatory class, road type), original units, five held-out folds pooled; typical miss and within 25\\% on county totals. Vehicles are not split by road type.}\n")
body3 = c(panel("vmt", "fueltype", ft_codes, lab_ft, "Miles by fuel type", "tab_activity_by_fuel_road"), "\\midrule",
          panel("vmt", "roadtype", rt_codes, lab_rt, "Miles by road type", "tab_activity_by_fuel_road"), "\\midrule",
          panel("vehicles", "fueltype", ft_codes, lab_ft, "Vehicles by fuel type", "tab_activity_by_fuel_road"))
writeLines(wrap(cap3, "\\label{tab:activity_by_fuel_road}", body3), file.path(out_tab, "tab_activity_by_fuel_road.tex"))

# --- tract table (new model; tract sum / county figure, before the pull) ---------
trs = tr[tr$model == "S1", ]
trow = character()
for (cd in st_codes) {
  cells = character()
  for (tg in c("vmt", "vehicles")) {
    r = trs[trs$target == tg & trs$sourcetype == cd, ]
    stopifnot(nrow(r) == 1)
    cells = c(cells, fmt_ratio(r$min), fmt_ratio(r$median), fmt_ratio(r$max), as.character(r$n_outside_0.80_1.25))
  }
  trow = c(trow, sprintf("%s (%s) & %s \\\\", tex_esc(lab_st[[cd]]), cd, paste(cells, collapse = " & ")))
}
n_cells = unique(trs$n_counties); stopifnot(length(n_cells) == 1)
cap4 = paste0("\\caption{\\textbf{Tract activity summed over the county, relative to the county figure.}\\\\\n",
  "This model, before any adjustment. Each ratio is tract sum over county figure; ", n_cells,
  " county-fold cells per row; outside counts ratios beyond 0.80 to 1.25.}\n")
tab4 = c("\\begin{table}[ht]", "\\centering", "\\footnotesize", "\\setlength{\\tabcolsep}{3pt}", cap4,
  "\\label{tab:activity_tracts}", "\\begin{tabular}{lrrrrrrrr}", "\\toprule",
  " & \\multicolumn{4}{c}{Miles} & \\multicolumn{4}{c}{Vehicles} \\\\",
  "\\cmidrule(lr){2-5}\\cmidrule(lr){6-9}",
  " & Min & Median & Max & Outside & Min & Median & Max & Outside \\\\", "\\midrule", trow,
  "\\bottomrule", "\\end{tabular}", "\\end{table}")
writeLines(tab4, file.path(out_tab, "tab_activity_tracts.tex"))
add_src("tab_activity_tracts", "miles and vehicles, 13 vehicle types", src_path(f_tract),
        "model=S1; target in {vmt,vehicles}", "min; median; max; n_outside_0.80_1.25; n_counties (caption)")

write.csv(do.call(rbind, sources), file.path(out_tab, "tab_activity_sources.csv"), row.names = FALSE)

# --- macros ------------------------------------------------------------------------
mac = character()
nm = function(name, val) mac <<- c(mac, sprintf("\\newcommand{\\StatActv%s}{%s}", name, val))
for (tg in c("vmt", "vehicles")) {
  T = ifelse(tg == "vmt", "Miles", "Vehicles")
  for (md in c("LIVE", "S1")) {
    M = ifelse(md == "LIVE", "Live", "New")
    nm(paste0(T, "Rmse", M), fmt_rmse(get(tg, "overall", "all", md, "RMSE")))
    nm(paste0(T, "RmsePct", M), fmt_pct(get(tg, "overall", "all", md, "rmse_pct_of_range")))
    nm(paste0(T, "MaePct", M), fmt_pct(get(tg, "overall", "all", md, "mae_pct_of_range"), 3))
    nm(paste0(T, "TypMiss", M), fmt_pct(get(tg, "overall", "all", md, "typical_miss_pct")))
    nm(paste0(T, "WithinQuarter", M), fmt_pct(get(tg, "overall", "all", md, "within25_pct")))
  }
  nm(paste0(T, "RmseRatio"), fmt_ratio(get(tg, "overall", "all", "S1", "RMSE") / get(tg, "overall", "all", "LIVE", "RMSE")))
}
# passenger-truck vehicles RMSE (cited in the limitations)
nm("VehPTruckRmseLive", fmt_rmse(get("vehicles", "sourcetype", "31", "LIVE", "RMSE")))
nm("VehPTruckRmseNew", fmt_rmse(get("vehicles", "sourcetype", "31", "S1", "RMSE")))
nm("TractCellsPerRow", n_cells)
out_cells = trs[trs$target == "vmt", "n_outside_0.80_1.25"]
nm("TractMilesOutside", sum(out_cells))
nm("TractMilesCells", n_cells * length(out_cells))
nm("TractVehiclesOutside", sum(trs[trs$target == "vehicles", "n_outside_0.80_1.25"]))
writeLines(c("% Auto-generated by results/15_activity_accuracy.R", "% Live against new activity model, five held-out folds pooled.", mac),
           file.path(out_blk, "_activity_rows.tex"))

cat("Activity accuracy, pooled five folds (RMSE):\n")
for (tg in c("vmt", "vehicles")) cat(sprintf("  %-8s live %s  new %s\n", tg,
  fmt_rmse(get(tg, "overall", "all", "LIVE", "RMSE")), fmt_rmse(get(tg, "overall", "all", "S1", "RMSE"))))
cat("Wrote tables to", out_tab, "and macros to", file.path(out_blk, "_activity_rows.tex"), "\n")
