# 03_splits.R -- exclusions (R9), size groups, the 25% selection sample (R13), county 5-fold grouped by
# county and stratified by state x size group (R8), year-out and row-split definitions, inner county
# holdouts, and the target-scale table (R4, K6 pre-check).
# Run: Rscript 02_activity/runme.R 03 [--corpus-dir <dir of <geoid>.parquet>] [--out-dir <dir>]
# Inputs: data/activity_corpus.parquet + data/MANIFEST.csv (01_corpus.R --finalize), or per-county files
#         with --corpus-dir (testing; no manifest exclusions then). County features from R/functions.R.
# Outputs (in --out-dir, default paths$data_dir): splits.csv (one row per county), excluded.csv (one row per
#         county-year with reasons), SPLITS.json (fingerprints and counts); runs/scale_check/card.md.
# The row 80/20 split is a rule (seeded over grid rows sorted by key) applied in 05_train.R; year-out is
# test years 2021-2025 (called interpolation, R8). Neither needs a stored table.
suppressPackageStartupMessages({ library(duckdb) })
cfg = read_config()
o = parse_opts(commandArgs(trailingOnly = TRUE))
out_dir = if (is.null(o$`out-dir`)) act_path(cfg$paths$data_dir) else o$`out-dir`
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
files = corpus_files(cfg, o$`corpus-dir`)
cy = read_corpus(files, cfg, cols = "DISTINCT geoid, year")
cf = county_features(sort(unique(cy$year)))
mf = act_path(cfg$paths$manifest)
manifest = if (is.null(o$`corpus-dir`) && file.exists(mf)) fread(mf, colClasses = c(geoid = "character")) else NULL
ex = exclusion_table(cy, manifest, cf)
counties = ex[excluded == FALSE, .(pop_median = median(pop)), by = geoid][, state := substr(geoid, 1, 2)]
sp = make_county_splits(counties, cfg, tract_test_counties())
fwrite(sp, file.path(out_dir, "splits.csv"))
fwrite(ex[, .(geoid, year, excluded, reason)], file.path(out_dir, "excluded.csv"))
reasons = ex[excluded == TRUE, .N, by = reason][order(-N)]
ec = exclusion_counts(ex)   # one row per single reason; ONE common county set for all round-1 candidates
plan_r9 = cfg$corpus$exclude
ec[, plan_R9 := vapply(reason, function(r) if (is.null(plan_r9[[r]])) NA_real_ else as.numeric(plan_r9[[r]]), 0)]
fwrite(ec, file.path(out_dir, "excluded_by_reason.csv"))
fps = splits_fingerprints(sp)
info = list(corpus_sha = corpus_sha_of(files, cfg), corpus_files = length(files), manifest_used = !is.null(manifest),
            county_years = nrow(ex), county_years_excluded = ex[excluded == TRUE, .N],
            excluded_by_reason = setNames(as.list(reasons$N), reasons$reason), excluded_by_single_reason = ec,
            counties = nrow(sp), tract_test_counties = sp[tract_test == TRUE, geoid],
            selection_counties = sp[in_selection == TRUE, .N], fold_sizes = as.list(table(sp$fold)),
            size_group_counts = as.list(table(sp$size_group)), size_breaks = cfg$size_groups$breaks,
            year_out_test_years = cfg$splits$year_out$test_years, row_split = cfg$splits$row_80_20,
            seeds = cfg$seeds, fingerprints = fps)
jsonlite::write_json(info, file.path(out_dir, "SPLITS.json"), auto_unbox = TRUE, pretty = TRUE, digits = NA)
cat("splits:", nrow(sp), "counties;", info$selection_counties, "in the selection sample;",
    info$county_years_excluded, "county-years excluded\n")

# ---- Target-scale table (R4) on the selection sample --------------------------------
sel = sp[in_selection == TRUE, geoid]
corp = merge(read_corpus(files, cfg, geoids = sel), ex[excluded == FALSE, .(geoid, year)], by = c("geoid", "year"))
support = year_support(corp)
qs = c(0, 0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99, 1)
lines = c("# Target scale check (R4, K6 pre-check)", "",
          sprintf("Selection sample: %d counties, %s corpus rows. Targets per %d people on the year-support grid.",
                  length(sel), format(nrow(corp), big.mark = ","), cfg$targets$per_people), "",
          "## Exclusions (one common county set for every round-1 candidate)", "",
          "| reason | county-years | counties | plan R9 number |", "|---|---|---|---|",
          sprintf("| %s | %d | %d | %s |", ec$reason, ec$county_years, ec$counties, ifelse(is.na(ec$plan_R9), "(not in plan)", ec$plan_R9)), "")
for (tg in c("vmt", "vehicles")) {
  g = design_grid(corp, support, cf, tg, cfg)
  q_all = quantile(g$rate, qs); q_nz = quantile(g[rate > 0, rate], qs)
  lines = c(lines, sprintf("## %s per 1,000 people (%s grid rows, %.1f%% zero)", tg, format(nrow(g), big.mark = ","), 100 * mean(g$rate == 0)), "",
            paste0("| | ", paste(names(q_all), collapse = " | "), " |"), paste0("|", strrep("---|", length(qs) + 1)),
            paste0("| all | ", paste(signif(q_all, 4), collapse = " | "), " |"),
            paste0("| non-zero | ", paste(signif(q_nz, 4), collapse = " | "), " |"), "",
            "| weight kind | min | median | max | share of weight in counties under 10,000 people |", "|---|---|---|---|---|")
  for (wk in c("pop", "sqrt_pop", "log_pop")) {
    w = make_weight(g$pop, wk)
    lines = c(lines, sprintf("| %s | %.4g | %.4g | %.4g | %.4f |", wk, min(w), median(w), max(w),
                             sum(w[g$pop < cfg$size_groups$small_county_pop]) / sum(w)))
  }
  h = hessian_precheck(g$rate, make_weight(g$pop, cfg$weight$kind), cfg)
  lines = c(lines, "", sprintf("K6 pre-check (weight %s): typical leaf hessian sum %.4g (p05 rows: %.4g) vs min_sum_hessian_in_leaf %.4g and lambda_l2 %.4g -> %s",
                               cfg$weight$kind, h$leaf_hessian_typical, h$leaf_hessian_p05, h$min_sum_hessian_in_leaf, h$lambda_l2,
                               if (h$leaf_hessian_p05 > 10 * h$min_sum_hessian_in_leaf && h$leaf_hessian_typical > 10 * h$lambda_l2) "OK (regularizers small against leaf hessians)" else "WARN (regularizers comparable to leaf hessians; playbook 9A)"), "")
}
sc_dir = act_path(cfg$paths$runs_dir, "scale_check"); dir.create(sc_dir, recursive = TRUE, showWarnings = FALSE)
writeLines(lines, file.path(sc_dir, "card.md"))
cat("wrote", file.path("runs", "scale_check", "card.md"), "\n")
