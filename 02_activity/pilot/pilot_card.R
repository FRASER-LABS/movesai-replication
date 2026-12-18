# pilot/pilot_card.R -- write runs/pilot_v3_density/card.md from metrics.json and per_county.csv
# (numbers only from computed values). Run after pilot_density.R:
#   Rscript 02_activity/pilot/pilot_card.R
script_dir = function() {
  f = sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
  if (length(f)) dirname(normalizePath(f[1])) else "pilot"
}
options(activity.root = normalizePath(file.path(script_dir(), ".."), winslash = "/"))
source(file.path(getOption("activity.root"), "R", "functions.R"))
d = act_path("runs", "pilot_v3_density")
m = jsonlite::read_json(file.path(d, "metrics.json"), simplifyVector = TRUE)
pc = fread(file.path(d, "per_county.csv"), colClasses = c(geoid = "character"))
sm = as.data.table(m$summary)
f3 = function(x) formatC(x, digits = 3, format = "fg", flag = "#")
row = function(k) { s = sm[model == k]; mm = m$models[[k]]
  sprintf("| %s | %s (%s to %s) | %s (%s to %s) | %s (max %s) | %d of 20 | %d | %s | %s |", mm$feature,
          f3(s$K2_pred_median), f3(s$K2_pred_min), f3(s$K2_pred_max), f3(s$K2_corpus_median), f3(s$K2_corpus_min),
          f3(s$K2_corpus_max), f3(s$abs_log_err_median), f3(s$abs_log_err_max), s$K2_pred_in_gate, mm$trees_used,
          f3(mm$leaves_mean), f3(s$tracts_out_of_range)) }
better = function() {
  a = sm[model == "la"]; b = sm[model == "pw"]
  da = abs(log(a$K2_pred_median)); db = abs(log(b$K2_pred_median))
  sprintf("Median |log(tract sum / county prediction)|: land-area %s, population-weighted %s. %s",
          f3(da), f3(db), if (db < da) "Population-weighted density brings tract sums closer to the county prediction."
          else "Population-weighted density does NOT bring tract sums closer to the county prediction.")
}
wide = dcast(pc, geoid + name + near_year + corpus_vmt + n_tracts ~ model,
             value.var = c("abs_log_err", "K2_pred", "K2_corpus", "vpp_p50", "share_out_of_range"))
tab = c("| geoid | county | year | tracts | abs log err la / pw | K2 pred la / pw | K2 corpus la / pw | VMT/person p50 la / pw | out of range la / pw |",
        "|---|---|---|---|---|---|---|---|---|",
        wide[, sprintf("| %s | %s | %d | %d | %s / %s | %s / %s | %s / %s | %s / %s | %s / %s |", geoid, name, near_year, n_tracts,
                       f3(abs_log_err_la), f3(abs_log_err_pw), f3(K2_pred_la), f3(K2_pred_pw), f3(K2_corpus_la), f3(K2_corpus_pw),
                       f3(vpp_p50_la), f3(vpp_p50_pw), f3(share_out_of_range_la), f3(share_out_of_range_pw))])
tr = m$training
lines = c("# PILOT: land-area vs population-weighted density (S0b, plan change R16)", "",
  "**Pilot, not on the leaderboard**: trained on corpus v3 (local Parquet), not the Supabase corpus.",
  "VMT rate model only (VMT per 1,000 people, road types 2-5, zero-filled inside year support), LightGBM Tweedie 1.1,",
  sprintf("lr %s, %d leaves, up to %d trees, early stopping on an inner county-grouped holdout (%d counties).",
          m$params$lr, m$params$leaves, m$params$max_trees, tr$inner_holdout_counties),
  sprintf("Training: %d counties (25%% stratified by state and size group, seed %d, the 20 test counties excluded), %s grid rows (%s zero).",
          tr$counties, m$params$seed, format(tr$grid_rows, big.mark = ","), format(tr$zero_rows, big.mark = ",")),
  sprintf("County-years dropped before sampling: flagged %d, no pop or area %d, no density_pw %d.",
          tr$dropped_county_years$flagged, tr$dropped_county_years$no_pop_or_area, tr$dropped_county_years$no_density_pw), "",
  "## Answer", "", better(), "",
  "| feature | K2 tract sum / county prediction, median (range) | K2 tract sum / corpus total, median (range) | county abs log error, median | K2 in 0.8-1.25 | trees | mean leaves | tracts beyond training density range |",
  "|---|---|---|---|---|---|---|---|", row("la"), row("pw"), "",
  "Tracts are evaluated in 2023; county prediction and corpus total use the corpus year nearest 2023 per county (column year below);",
  "K2 pred divides by the 2023 county prediction. K2 corpus divides by the corpus total of the nearest year.", "",
  sprintf("K4: doubling population at fixed density, total ratio la %s, pw %s; zero population total la %s, pw %s.",
          f3(m$K4$la$doubling_ratio), f3(m$K4$pw$doubling_ratio), m$K4$la$zero_pop_total, m$K4$pw$zero_pop_total), "",
  "## Per county", "", tab, "",
  sprintf("Counties without density_pw (no tracts matched): %d: %s", length(m$counties_without_density_pw),
          paste(m$counties_without_density_pw, collapse = ", ")), "",
  sprintf("Runtime %s s; R heap peak %s MB (gc max used; LightGBM native memory not counted).",
          round(m$runtime_s), round(m$r_heap_peak_mb)))
writeLines(lines, file.path(d, "card.md"))
cat(lines, sep = "\n")
