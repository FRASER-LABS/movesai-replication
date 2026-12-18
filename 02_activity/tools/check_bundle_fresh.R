# Independent check of an activity_v3 bundle in a FRESH R process (no run objects, no models from the training runs).
# Usage: Rscript 02_activity/tools/check_bundle_fresh.R <bundle dir> <reference csv>
# The reference csv is written by build_serving_bundle_v3.R: columns yr, tg, geoid, sourcetype, fueltype, regclass, roadtype, pred
# (predict_areas() on freshly loaded runs, tree counts from metrics.json). Checks:
#   1. each bundle model file's text tree count ("Tree=" lines) equals the manifest's `trees`;
#   2. bundle_totals() (bundle files only) equals the reference row by row, max relative difference <= 1e-12.
options(activity.root = "02_activity")
suppressPackageStartupMessages({ library(data.table); library(lightgbm); source("02_activity/R/functions.R"); source("02_activity/tools/bundle_totals.R") })
a = commandArgs(TRUE); dir = a[1]; refcsv = a[2]
man = jsonlite::read_json(file.path(dir, "manifest.json"))
mods = list(vmt_stage1 = man$models$vmt$stage1, vmt_step2 = man$models$vmt$step2, vehicles = man$models$vehicles)
for (nm in names(mods)) {
  n = sum(startsWith(readLines(file.path(dir, mods[[nm]]$file)), "Tree="))
  cat(sprintf("fresh check: %-10s %-18s text trees %d, manifest trees %d\n", nm, mods[[nm]]$file, n, mods[[nm]]$trees))
  if (n != mods[[nm]]$trees) stop(nm, ": text tree count differs from manifest")
}
ref = fread(refcsv, colClasses = c(geoid = "character")); worst = 0
for (Y in unique(ref$yr)) for (G in c("vmt", "vehicles")) {
  yr = Y; tg = G; pr = ref[ref[["yr"]] == Y & ref[["tg"]] == G]
  cf = county_features(as.integer(yr))
  bt = bundle_totals(dir, cf[geoid %in% unique(pr$geoid)], yr, tg)
  ks = c("geoid", "sourcetype", "fueltype", "regclass", if (tg == "vmt") "roadtype")
  j = merge(bt[, c(ks, "total"), with = FALSE], pr[, c(ks, "pred"), with = FALSE], by = ks)
  if (nrow(j) != nrow(pr) || nrow(j) != nrow(bt)) stop(tg, " ", yr, ": rows differ (bundle ", nrow(bt), ", reference ", nrow(pr), ", joined ", nrow(j), ")")
  if (!identical(is.na(j$total), is.na(j$pred))) stop(tg, " ", yr, ": NA pattern differs")
  ok = !is.na(j$pred); r = max(abs(j$total[ok] - j$pred[ok]) / pmax(abs(j$pred[ok]), 1e-12)); worst = max(worst, r)
  cat(sprintf("fresh check: %s %s: %d rows, max rel diff %.3g, sum %.8g\n", tg, yr, nrow(j), r, sum(j$pred, na.rm = TRUE)))
}
cat(sprintf("fresh check: max relative difference %.3g (tolerance 1e-12)\n", worst))
if (!is.finite(worst) || worst > 1e-12) stop("fresh-process bundle check FAILED")
cat("fresh check: PASS\n")
