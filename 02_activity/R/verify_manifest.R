# verify_manifest(dir): recompute sha256 and byte size of every file listed in <dir>/manifest.json and compare.
# Stops with a message naming each file that is missing, has a different size or a different sha256. Returns the manifest
# (invisibly) when all match. Needs digest and jsonlite. Self-contained on purpose: app/scripts/activity_bands.R can source
# or copy this file as it is (no dependency on 02_activity/R/functions.R).
verify_manifest = function(dir, manifest = "manifest.json") {
  mf = file.path(dir, manifest)
  if (!file.exists(mf)) stop("verify_manifest: no ", mf)
  man = jsonlite::read_json(mf)
  fl = man$files
  if (is.null(fl) || !length(fl)) stop("verify_manifest: manifest lists no files")
  bad = character(0)
  for (f in names(fl)) {
    p = file.path(dir, f)
    if (!file.exists(p)) { bad = c(bad, paste0(f, ": missing")); next }
    if (file.size(p) != fl[[f]]$bytes) { bad = c(bad, paste0(f, ": ", file.size(p), " bytes, manifest ", fl[[f]]$bytes)); next }
    if (!identical(digest::digest(p, algo = "sha256", file = TRUE), fl[[f]]$sha256)) bad = c(bad, paste0(f, ": sha256 differs"))
  }
  if (length(bad)) stop("verify_manifest (", dir, "): ", paste(bad, collapse = "; "))
  invisible(man)
}
