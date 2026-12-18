# 02_features.R -- county features (pop, land area, urban flags, state, density_la, density_pw)
# for every year in the reference projections, and the year-support table from the corpus.
# Run: Rscript 02_activity/runme.R 02
# Inputs: the reference .rds tables and the tract table (see county_features() in R/functions.R);
#         the corpus Parquet files under paths$corpus_dir (built by 01_corpus.R).
# Outputs (under paths$data_dir, gitignored): county_features.csv, county_no_density_pw.csv,
#         and paths$year_support when the corpus is present; runs/inputs/nei_rate_coverage.csv (T2).
# Run: Rscript 02_activity/runme.R 02 --nei-only   writes ONLY the NEI coverage file (features and
#      year support are pinned and are not rebuilt).
cfg = read_config()
suppressPackageStartupMessages(library(duckdb))

# NEI rate coverage over the corpus rows (non-excluded county-years; VMT: road types 2-5; vehicles: one row per class),
# by target x source type x fuel x year block x nei_status, plus level = "all" rows per target x nei_status with
# pct_rows and pct_qty. Done in DuckDB: the NEI cell table is joined to the corpus without building the R grid.
nei_coverage = function(cfg) {
  fin = act_path(cfg$paths$data_dir, "activity_corpus.parquet")
  exf = act_path(cfg$paths$data_dir, "excluded.csv")
  if (!file.exists(fin) || !file.exists(exf)) stop("Needs the finalized corpus and data/excluded.csv (01_corpus.R, 03_splits.R)")
  ex = fread(exf, colClasses = c(geoid = "character"))[excluded == FALSE, .(geoid, year = as.integer(year))]
  con = DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, sprintf("SET threads = %d; SET memory_limit = '%dGB'", as.integer(cfg$machine$threads), as.integer(cfg$machine$duckdb_memory_gb)))
  DBI::dbWriteTable(con, "keep", as.data.frame(ex))
  src = sprintf("read_parquet('%s')", gsub("\\\\", "/", normalizePath(fin, winslash = "/")))
  out = list()
  for (tg in c("vmt", "vehicles")) {
    nr = nei_rate(tg); keys = c("geoid", "sourcetype", "fueltype", if (tg == "vmt") "roadtype")
    DBI::dbWriteTable(con, "nei", as.data.frame(nr[, c(keys, "nei_status"), with = FALSE]), overwrite = TRUE)
    DBI::dbWriteTable(con, "ncty", data.frame(geoid = attr(nr, "counties")), overwrite = TRUE)
    on = paste(sprintf("n.%s = c.%s", keys, keys), collapse = " AND ")
    rows = if (tg == "vmt")
      sprintf("SELECT c.geoid, c.year::INTEGER AS year, c.sourcetype::INTEGER AS sourcetype, c.fueltype::INTEGER AS fueltype, c.roadtype::INTEGER AS roadtype, c.vmt AS qty FROM %s c JOIN keep k ON c.geoid = k.geoid AND c.year = k.year WHERE c.roadtype BETWEEN 2 AND 5", src)
    else
      sprintf("SELECT c.geoid, c.year::INTEGER AS year, c.sourcetype::INTEGER AS sourcetype, c.fueltype::INTEGER AS fueltype, c.regclass::INTEGER AS regclass, MAX(c.vehicles) AS qty FROM %s c JOIN keep k ON c.geoid = k.geoid AND c.year = k.year GROUP BY ALL", src)
    q = sprintf("SELECT '%s' AS target, c.sourcetype, c.fueltype,
      CASE WHEN c.year IN (2011, 2014, 2017, 2020) THEN 'nei_year' ELSE 'other_year' END AS year_block,
      CASE WHEN n.nei_status IS NOT NULL THEN n.nei_status WHEN k.geoid IS NOT NULL THEN 'no_cell' ELSE 'no_county' END AS nei_status,
      COUNT(*) AS n_rows, SUM(c.qty) AS qty
      FROM (%s) c LEFT JOIN nei n ON %s LEFT JOIN (SELECT DISTINCT geoid FROM ncty) k ON k.geoid = c.geoid
      GROUP BY ALL", tg, rows, on)
    out[[tg]] = as.data.table(DBI::dbGetQuery(con, q))
  }
  cell = rbindlist(out)[, level := "cell"]
  all = cell[, .(n_rows = sum(n_rows), qty = sum(qty)), by = .(target, nei_status)][, level := "all"]
  all[, `:=`(pct_rows = 100 * n_rows / sum(n_rows), pct_qty = 100 * qty / sum(qty)), by = target]
  res = rbind(cell, all, fill = TRUE)
  setcolorder(res, c("level", "target", "sourcetype", "fueltype", "year_block", "nei_status", "n_rows", "qty", "pct_rows", "pct_qty"))
  setorder(res, level, target, sourcetype, fueltype, year_block, nei_status)
  d = act_path("runs", "inputs"); dir.create(d, recursive = TRUE, showWarnings = FALSE)
  fwrite(res, file.path(d, "nei_rate_coverage.csv"))
  print(all[, .(level, target, nei_status, n_rows, qty = round(qty), pct_rows = round(pct_rows, 1), pct_qty = round(pct_qty, 1))][order(target, nei_status)])
  invisible(res)
}

if (isTRUE(parse_opts(commandArgs(trailingOnly = TRUE))$`nei-only`)) {
  nei_coverage(cfg)
  cat("wrote", act_path("runs", "inputs", "nei_rate_coverage.csv"), "\n")
  quit(save = "no", status = 0)
}
tracts = read_tracts()
years = sort(unique(as.integer(read_refs()$pop$year)))
cf = county_features(years, tracts)
out_dir = act_path(cfg$paths$data_dir)
dir.create(out_dir, showWarnings = FALSE, recursive = TRUE)
fwrite(cf, file.path(out_dir, "county_features.csv"))
fwrite(data.table(geoid = attr(cf, "no_pw")), file.path(out_dir, "county_no_density_pw.csv"))
cat("county features:", nrow(cf), "rows;", length(attr(cf, "no_pw")), "counties without density_pw\n")

# Year support: built ONCE here, from the finalized data/activity_corpus.parquet after exclusions
# (exclusion_table() with the manifest). 04/05 require the file and stop without it.
fin = act_path(cfg$paths$data_dir, "activity_corpus.parquet")
if (file.exists(fin)) {
  cy = read_corpus(fin, cfg, cols = "DISTINCT geoid, year")
  mf = act_path(cfg$paths$manifest)
  manifest = if (file.exists(mf)) fread(mf, colClasses = c(geoid = "character")) else NULL
  keep = exclusion_table(cy, manifest, county_features(sort(unique(cy$year)), tracts))[excluded == FALSE, .(geoid, year)]
  con = DBI::dbConnect(duckdb::duckdb())
  DBI::dbExecute(con, sprintf("SET threads = %d; SET memory_limit = '%dGB'", as.integer(cfg$machine$threads), as.integer(cfg$machine$duckdb_memory_gb)))
  DBI::dbWriteTable(con, "keep", as.data.frame(keep))
  sup = as.data.table(DBI::dbGetQuery(con, sprintf(
    "SELECT DISTINCT c.year, c.sourcetype, c.fueltype, c.regclass, c.roadtype FROM read_parquet('%s') c JOIN keep k ON c.geoid = k.geoid AND c.year = k.year",
    gsub("\\\\", "/", fin))))
  DBI::dbDisconnect(con, shutdown = TRUE)
  fwrite(sup, act_path(cfg$paths$year_support))
  cat("year support:", nrow(sup), "rows (finalized corpus, after exclusions)\n")
} else cat("No finalized corpus (01_corpus.R --finalize); year support not written\n")
nei_coverage(cfg)
