# report.R -- helpers for 07_summary.R. Reads the board and run folders; never writes them.
# Every number in the summary is read from LEADERBOARD.csv or runs/<id>/{metrics.json,strata.csv,county_totals.csv}.

library(ggplot2)

# Lab palette (no green): blue, yellow, orange, pink-red, purple.
LAB_COLS = c("#1f77b4", "#f2c12e", "#FE6100", "#d62759", "#6a3d9a")

#' Colour and shape per candidate, recycled when there are more than five.
candidate_style = function(cands) {
  cands = sort(unique(cands))
  data.table(candidate = cands,
             col = LAB_COLS[(seq_along(cands) - 1) %% 5 + 1],
             shp = c(16, 17, 15, 18, 3, 4, 8)[(seq_along(cands) - 1) %/% 5 + 1])
}

#' Markdown table from a data.frame (values formatted by the caller).
md_table = function(df) {
  if (is.null(df) || !NROW(df)) return("_none_")
  df = as.data.frame(df, stringsAsFactors = FALSE)
  df[] = lapply(df, function(x) { x = as.character(x); x[is.na(x)] = ""; x })
  c(paste0("| ", paste(names(df), collapse = " | "), " |"),
    paste0("|", paste(rep("---", ncol(df)), collapse = "|"), "|"),
    apply(df, 1, function(r) paste0("| ", paste(r, collapse = " | "), " |")))
}

fmt = function(x, d = 3) ifelse(is.na(x), "", formatC(x, format = "f", digits = d))
fmt_range = function(lo, hi, d = 3) ifelse(is.na(lo), "", paste0(fmt(lo, d), " to ", fmt(hi, d)))

#' Run folder (relative to the activity root) of a board row, from card_path.
run_dir = function(card_path) act_path(dirname(card_path))

#' Read one run's file if present, else NULL.
read_run_csv = function(card_path, file) {
  p = file.path(run_dir(card_path), file)
  if (is.na(card_path) || !file.exists(p)) return(NULL)
  hdr = names(fread(p, nrows = 0))
  fread(p, colClasses = list(character = intersect(c("geoid", "state", "sourcetype", "fueltype", "roadtype", "regclass"), hdr)))
}
read_run_json = function(card_path) {
  p = file.path(run_dir(card_path), "metrics.json")
  if (is.na(card_path) || !file.exists(p)) return(NULL)
  fromJSON(p, simplifyVector = FALSE)
}

#' Share of grid rows the run scored (1 when the run has no coverage block).
coverage_scored = function(card_path) {
  m = read_run_json(card_path)
  if (is.null(m) || is.null(m$coverage)) return(NA_real_)
  m$coverage$by_reason$scored / m$coverage$n_grid_rows
}

#' Totals ratio by size group for every board row (pred / true summed over counties and years).
size_group_ratios = function(rows) {
  out = rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    ct = read_run_csv(rows$card_path[i], "county_totals.csv")
    if (is.null(ct)) return(NULL)
    ct[, .(ratio = sum(pred) / sum(true), n_counties = uniqueN(geoid)), by = size_group][
      , `:=`(candidate = rows$candidate[i], target = rows$target[i], fold = rows$fold[i])]
  }), fill = TRUE)
  out
}

#' Strata of every board row, stacked, with the stratum key as one text column.
read_strata = function(rows) {
  rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    s = read_run_csv(rows$card_path[i], "strata.csv")
    if (is.null(s)) return(NULL)
    if (!"roadtype" %in% names(s)) s[, roadtype := NA_character_]
    if (!"regclass" %in% names(s)) s[, regclass := NA_character_]
    s[, `:=`(candidate = rows$candidate[i], target = rows$target[i], fold = rows$fold[i])]
  }), fill = TRUE)
}

summary_theme = function() {
  theme_minimal(base_size = 22) +
    theme(plot.background = element_rect(fill = "white", colour = NA),
          panel.background = element_rect(fill = "white", colour = NA),
          legend.position = "bottom", strip.text = element_text(face = "bold"),
          plot.title = element_text(face = "bold"))
}

#' Save a figure as 1600 x 1000 PNG on a white background.
save_fig = function(p, path) {
  ggsave(path, p, device = ragg::agg_png, width = 16, height = 10, dpi = 100, bg = "white")
  invisible(path)
}

# ---- Light variant (07_summary.R --light) ----------------------------------------------------------
LIGHT_CANDS = c("C1", "P1", "P2", "P3", "P4")

#' "C1:vmt=<id>,C1:vehicles=<id>" -> data.table(candidate, target, run_id).
parse_runs_arg = function(x) {
  p = strsplit(strsplit(x, ",")[[1]], "[:=]")
  data.table(candidate = vapply(p, `[`, "", 1), target = vapply(p, `[`, "", 2), run_id = vapply(p, `[`, "", 3))
}

read_json_file = function(f) if (file.exists(f)) fromJSON(f, simplifyVector = FALSE) else NULL

#' sel_metric on county-year totals of one subset of a county_totals.csv table.
sel_of = function(ct) {
  if (!nrow(ct)) return(NA_real_)
  as.numeric(sel_metric(ct[, .(county = paste(geoid, year), size_group, pred, true)]))
}

#' Write runs/light/SUMMARY_LIGHT.md and summary_light.json. Reads only the board, run folders and
#' activity/tract_prototype/out/emissions_36109_<cand>.json. Missing pieces are listed, never typed.
write_light_summary = function(runs_arg = NULL) {
  out_dir = act_path("runs", "light"); dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
  missing = character(); note = function(...) missing <<- c(missing, paste0(...))
  b = board_read(); b[, sample := board_sample(.SD)]
  if (!is.null(runs_arg)) {
    ra = parse_runs_arg(runs_arg)
    rows = b[run_id %in% ra$run_id]
    for (r in setdiff(ra$run_id, rows$run_id)) note("run ", r, " is not on the board")
  } else {
    rows = board_newest(b)[candidate %in% LIGHT_CANDS & split == "county5" & as.integer(fold) == 1L]
  }
  if (!nrow(rows)) { writeLines(c("# Light variant summary", "", "No board rows found.", "", "## Not computed", "- everything"), file.path(out_dir, "SUMMARY_LIGHT.md")); return(invisible(NULL)) }
  rows = rows[candidate %in% LIGHT_CANDS]
  rows[, `:=`(fold = as.integer(fold), ord = match(candidate, LIGHT_CANDS))]
  rows = rows[, .SD[.N], by = .(candidate, target, sample)][order(sample, target, ord)]
  for (c in setdiff(LIGHT_CANDS, rows$candidate)) note("candidate ", c, " has no run yet")
  num = function(x) as.numeric(x)
  met = lapply(rows$card_path, read_run_json)
  rows[, `:=`(guard = vapply(met, function(m) if (is.null(m) || is.null(m$wall_guard_hit)) NA else isTRUE(m$wall_guard_hit), NA))]
  key = function(r) paste(r$sample, r$target, r$candidate)
  md = c("# Light variant summary", "", sprintf("Candidates present: %s. Fold %s. Every number is read from LEADERBOARD.csv and the run folders.",
         paste(unique(rows$candidate), collapse = ", "), paste(unique(rows$fold), collapse = ", ")), "")
  js = list()

  # 1. M1
  t1 = rows[, .(sample, target, candidate, sel_metric = fmt(num(sel_metric), 4), totals_ratio = fmt(num(totals_ratio), 4), R2 = fmt(num(R2), 4),
                RMSE_rel = fmt(num(RMSE_rel), 4), trees = trees_used, wall_s = round(num(wall_s)), wall_guard_hit = guard, run_id)]
  yk = rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    ct = read_run_csv(rows$card_path[i], "county_totals.csv")
    if (is.null(ct)) { note("county_totals.csv missing for run ", rows$run_id[i]); return(NULL) }
    kind = nei_year_block(ct$year); blk = ifelse(ct$year <= 2010, "<=2010", ifelse(ct$year <= 2020, "2011-2020", "2021+"))
    data.table(sample = rows$sample[i], target = rows$target[i], candidate = rows$candidate[i], all = fmt(sel_of(ct), 4),
               nei_year = fmt(sel_of(ct[kind == "nei_year"]), 4), other_year = fmt(sel_of(ct[kind == "other_year"]), 4),
               `<=2010` = fmt(sel_of(ct[blk == "<=2010"]), 4), `2011-2020` = fmt(sel_of(ct[blk == "2011-2020"]), 4), `2021+` = fmt(sel_of(ct[blk == "2021+"]), 4))
  }), fill = TRUE)
  # N0: no model, the county's NEI total per person x population, on the same held-out county-years as each sample x target
  n0 = rbindlist(lapply(which(!duplicated(rows[, .(sample, target)])), function(i) {
    ct = read_run_csv(rows$card_path[i], "county_totals.csv"); if (is.null(ct)) return(NULL)
    ct = nei_yardstick(ct, rows$target[i]); kind = nei_year_block(ct$year)
    blk = ifelse(ct$year <= 2010, "<=2010", ifelse(ct$year <= 2020, "2011-2020", "2021+"))
    data.table(sample = rows$sample[i], target = rows$target[i], candidate = "N0 (no model)", all = fmt(sel_of(ct), 4),
               nei_year = fmt(sel_of(ct[kind == "nei_year"]), 4), other_year = fmt(sel_of(ct[kind == "other_year"]), 4),
               `<=2010` = fmt(sel_of(ct[blk == "<=2010"]), 4), `2011-2020` = fmt(sel_of(ct[blk == "2011-2020"]), 4), `2021+` = fmt(sel_of(ct[blk == "2021+"]), 4),
               totals_ratio = fmt(ct[, sum(pred) / sum(true)], 4))
  }), fill = TRUE)
  yk = rbind(yk, n0, fill = TRUE)[order(sample, target)]; js$n0 = n0
  m1s = rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    s = read_run_csv(rows$card_path[i], "m1_splits.csv")
    if (is.null(s)) { note("m1_splits.csv missing for ", key(rows[i]), " (run 06 --m1 ", rows$run_id[i], ")"); return(NULL) }
    s[, `:=`(sample = rows$sample[i], target = rows$target[i], candidate = rows$candidate[i])]
  }), fill = TRUE)
  nei_tab = if (nrow(m1s)) m1s[split_kind == "nei_status", .(sample, target, candidate, nei_figure = ifelse(level == "ok", "with", "without"),
              share_rows = fmt(share_rows, 3), share_qty = fmt(share_qty, 3), sel_metric = fmt(sel_metric, 4), totals_ratio = fmt(totals_ratio, 4))] else data.table()
  md = c(md, "## 1. M1 held-out counties (fold 1)", "", md_table(t1), "",
         "Selection metric by year kind and year block (county-year totals). N0 is a yardstick with no model: the county's NEI total per person (2020 population) x the year's population. A candidate that does not beat N0 adds nothing at county level.", "", md_table(yk), "",
         "Rows with and without an NEI figure:", "", md_table(nei_tab), "",
         "The NEI figure is this county's own past total, so this is \"counties with an NEI record\", not \"unseen county\" skill.", "")
  js$m1 = t1; js$m1_by_year = yk; js$m1_nei = nei_tab
  el = if (nrow(m1s)) m1s[split_kind == "fueltype_x_year_block" & grepl("^9 x", level), .(sample, target, candidate, level, share_qty = fmt(share_qty, 4), sel_metric = fmt(sel_metric, 4), totals_ratio = fmt(totals_ratio, 4), RMSE_rel = fmt(RMSE_rel, 3))][order(sample, target, level, candidate)] else data.table()
  md = c(md, "Electric (fuel 9) by year block, where the NEI figures are tiny and rounded:", "", md_table(el), ""); js$m1_electric = el

  # 2. by class
  cls_tab = list()
  if (nrow(m1s)) {
    wide = function(s, lv) {
      w = dcast(s, sample + target + level ~ candidate, value.var = c("totals_ratio", "RMSE_rel"))
      for (j in setdiff(names(w), c("sample", "target", "level"))) w[, (j) := fmt(get(j), 3)]
      w
    }
    st = m1s[split_kind == "sourcetype"]
    cl = m1s[split_kind %in% c("sourcetype_fueltype_roadtype", "sourcetype_fueltype")]
    top = cl[, .(q = mean(share_qty)), by = .(sample, target, level)][order(-q), head(.SD, 15), by = .(sample, target)]
    cl = merge(cl, top[, .(sample, target, level)], by = c("sample", "target", "level"))
    qty = cl[, .(share_qty = fmt(mean(share_qty), 3)), by = .(sample, target, level)]
    tab_st = if (nrow(st)) wide(st) else data.table()
    tab_cl = if (nrow(cl)) merge(wide(cl), qty, by = c("sample", "target", "level"))[order(sample, target, -as.numeric(share_qty))] else data.table()
    cls_tab = list(sourcetype = tab_st, class = tab_cl)
  }
  md = c(md, "## 2. M1 by source type, and by source type x fuel x road type (largest 15 by quantity)", "", md_table(cls_tab$sourcetype), "", md_table(cls_tab$class), "")
  js$m1_by_class = cls_tab

  # 3. M2
  m2 = rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    pr = read_json_file(file.path(run_dir(rows$card_path[i]), "pop_response.json"))
    if (is.null(pr)) { note("pop_response.json missing for ", key(rows[i]), " (run 06 --popcheck ", rows$run_id[i], ")"); return(NULL) }
    rbindlist(lapply(c("density_fixed", "density_moves"), function(v) rbindlist(lapply(c("counties", "tracts"), function(a) {
      x = pr[[v]][[a]]; data.table(target = rows$target[i], candidate = ifelse(rows$sample[i] == "full", rows$candidate[i], paste(rows$candidate[i], rows$sample[i])), version = v, areas = a, n = x$n,
                                   min = fmt(x$min, 4), median = fmt(x$median, 4), max = fmt(x$max, 4), share_below_1 = fmt(if (is.null(x$share_below_1)) NA_real_ else x$share_below_1, 2)) })))) }), fill = TRUE)
  md = c(md, "## 3. M2 response to +10% population", "", "`density_fixed`: area also x1.10 (each ratio should be within 0.1% of 1.10). `density_moves`: area unchanged, density rises 10%.", "", md_table(m2), "")
  js$m2 = m2

  # 4. M3
  tj = lapply(rows$card_path, function(cp) read_json_file(file.path(run_dir(cp), "tracts.json")))
  m3 = rbindlist(lapply(seq_len(nrow(rows)), function(i) {
    tc = read_run_csv(rows$card_path[i], "tracts.csv")
    if (is.null(tc)) { note("tracts.csv missing for ", key(rows[i]), " (run 06 --tracts ", rows$run_id[i], ")"); return(NULL) }
    tc[, `:=`(target = rows$target[i], candidate = ifelse(rows$sample[i] == "full", rows$candidate[i], paste(rows$candidate[i], rows$sample[i])))]
  }), fill = TRUE)
  m3_ratio = if (nrow(m3)) dcast(m3, geoid ~ target + candidate, value.var = "ratio")[, lapply(.SD, function(x) if (is.numeric(x)) fmt(x, 3) else x)] else data.table()
  m3_sum = rbindlist(lapply(seq_len(nrow(rows)), function(i) { x = tj[[i]]; if (is.null(x)) return(NULL)
    data.table(target = rows$target[i], candidate = ifelse(rows$sample[i] == "full", rows$candidate[i], paste(rows$candidate[i], rows$sample[i])), counties = x$K2_counties, ratio_min = fmt(x$ratio_min, 3), ratio_median = fmt(x$ratio_median, 3),
               ratio_max = fmt(x$ratio_max, 3), within10_count = x$within10_count, spread_p10_median = fmt(x$spread_p10_median, 3), spread_p90_median = fmt(x$spread_p90_median, 3),
               cor_log_density_median = fmt(x$cor_log_density_median, 3), slope_log_density_median = fmt(x$slope_log_density_median, 3),
               share_pred_no_nei = fmt(x$share_pred_no_nei, 3), flat_share = fmt(if (is.null(x$flat_share_tracts)) NA_real_ else x$flat_share_tracts, 3)) }), fill = TRUE)
  m3_sp = if (nrow(m3) && "spread_p50" %in% names(m3)) m3[, .(target, candidate, geoid, n_tracts, spread_p10 = fmt(spread_p10, 2), spread_p50 = fmt(spread_p50, 2),
              spread_p90 = fmt(spread_p90, 2), cor_log_density = fmt(cor_log_density, 2), slope_log_density = fmt(slope_log_density, 2))] else data.table()
  md = c(md, "## 4. M3 adding up over the 20 prototype counties (tract sum / county prediction)", "", "`flat_share`: share of tracts whose per-person rate is within 1% of the county's, which is a population share in effect. A ratio near 1 with a high flat share is not a success.", "", md_table(m3_ratio), "", md_table(m3_sum), "",
         "Spread of tract per-person quantity around the county's (tract / county, unweighted tracts) and its relation to log density:", "", md_table(m3_sp), "")
  js$m3_ratio = m3_ratio; js$m3_summary = m3_sum; js$m3_spread = m3_sp

  # 5. M4
  ed = tract_dir()
  em = lapply(unique(rows$candidate), function(cd) read_json_file(file.path(ed, paste0("emissions_36109_", cd, ".json"))))
  names(em) = unique(rows$candidate)
  for (cd in names(em)) if (is.null(em[[cd]])) note("emissions_36109_", cd, ".json missing (03_emissions.R --variant per_person)")
  m4 = rbindlist(lapply(names(em), function(cd) { e = em[[cd]]; if (is.null(e)) return(NULL); s = e$per_person_summary; car = e$meta$tonnes_co2e_per_car_year
    data.table(candidate = cd, county_tons = fmt(s$county_total$us_short_tons, 0), county_95 = fmt(s$county_h95$us_short_tons, 0),
               tract_sum_tons = fmt(s$tract_sum$us_short_tons, 0), ratio = fmt(s$ratio, 3), county_cars = fmt(s$county_total$cars, 0), tract_cars = fmt(s$tract_sum$cars, 0),
               tonnes_per_car_year = car) }), fill = TRUE)
  m4_src = rbindlist(lapply(names(em), function(cd) { e = em[[cd]]; if (is.null(e)) return(NULL); s = e$per_person_summary
    rbindlist(lapply(names(s$county_by_sourcetype), function(st) { c1 = s$county_by_sourcetype[[st]]; t1 = s$tract_sum_by_sourcetype[[st]]
      data.table(candidate = cd, sourcetype = st, county_tons = fmt(c1$total$us_short_tons, 0), county_95 = fmt(c1$h95$us_short_tons, 0),
                 tract_sum_tons = fmt(if (is.null(t1)) NA_real_ else t1$us_short_tons, 0), county_cars = fmt(c1$total$cars, 0)) })) }), fill = TRUE)
  md = c(md, "## 5. M4 Tompkins County 36109, 2023 (CO2e)", "", "Tons are labelled US short tons per the project plan (the API states no units); cars = tons / tonnes_co2e_per_car_year.", "",
         md_table(m4), "", "By source type:", "", md_table(m4_src), "")
  js$m4 = m4; js$m4_by_sourcetype = m4_src

  md = c(md, "## Not computed", "", if (length(missing)) paste0("- ", unique(missing)) else "_nothing missing_")
  writeLines(md, file.path(out_dir, "SUMMARY_LIGHT.md"))
  js$not_computed = unique(missing)
  jsonlite::write_json(js, file.path(out_dir, "summary_light.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA, na = "null", dataframe = "rows")
  cat("Wrote", file.path(out_dir, "SUMMARY_LIGHT.md"), "\n")
  invisible(js)
}
