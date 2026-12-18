# check_published_model.R -- check the published activity model files against the bundle's manifest.json.
# Usage (from the repository root):  Rscript 02_activity/tools/check_published_model.R [<bundle dir>]
# Default bundle dir: models/activity/activity_v3. Needs digest and jsonlite.
# Every file listed under "files" in manifest.json is hashed (sha256) and its size compared. The compiled .c kernels
# listed there are not published (they are build products; the R and LightGBM text models give the same numbers), so
# they are reported as "not published" and do not count as a failure. The three "source_model_sha256" values (stage 1
# miles, step 2 miles, vehicles) must equal the hashes of vmt/stage1.txt, vmt/model.txt and vehicles/model.txt.
suppressPackageStartupMessages({ library(digest); library(jsonlite) })
a = commandArgs(trailingOnly = TRUE)
d = if (length(a)) a[1] else "models/activity/activity_v3"
m = read_json(file.path(d, "manifest.json"))
bad = 0L; n_ok = 0L
for (f in names(m$files)) {
  p = file.path(d, f); want = m$files[[f]]
  if (!file.exists(p)) { cat(sprintf("%-28s not published (%s)\n", f, if (grepl("\\.c$", f)) "compiled kernel, B5" else "MISSING")); if (!grepl("\\.c$", f)) bad = bad + 1L; next }
  got = digest(p, algo = "sha256", file = TRUE); ok = identical(got, want$sha256) && file.size(p) == want$bytes
  cat(sprintf("%-28s %s  %s\n", f, if (ok) "ok  " else "DIFF", substr(got, 1, 16)))
  if (ok) n_ok = n_ok + 1L else bad = bad + 1L
}
src = c(`vmt/stage1.txt` = m$models$vmt$stage1$source_model_sha256, `vmt/model.txt` = m$models$vmt$step2$source_model_sha256,
        `vehicles/model.txt` = m$models$vehicles$source_model_sha256)
for (f in names(src)) {
  ok = identical(digest(file.path(d, f), algo = "sha256", file = TRUE), src[[f]])
  cat(sprintf("%-28s %s  source_model_sha256\n", f, if (ok) "ok  " else "DIFF")); if (!ok) bad = bad + 1L
}
cat(sprintf("%d files match manifest.json; %d problems\n", n_ok, bad))
if (bad > 0L) quit(status = 1L)
