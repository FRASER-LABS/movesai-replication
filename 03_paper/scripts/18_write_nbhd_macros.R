# Source: results/18_write_nbhd_macros.R in the model repository, commit d2b849c.
# Patch-in-place tool, not run by run_paper.sh: 99_write_macros.R writes the same macros. Offline, no service call.
# results/18_write_nbhd_macros.R
# Regenerates ONLY the neighbourhood macros (StatNbhd*) in results/block/_stats.tex from results/data/neighborhood.json,
# with the same function 99_write_macros.R uses (nbhd_macros in results/neighborhood_lib.R). Existing lines are
# rewritten in place; macros new to the block are inserted after the last StatNbhd line. Offline, no API.
# Use this when only the neighbourhood block changed and a full 99 run would recompute unrelated numbers.
#   Rscript 03_paper/scripts/18_write_nbhd_macros.R
.r = Sys.getenv("MOVESAI_REPO_ROOT", unset = getwd()); Sys.setenv(MOVESAI_REPO_ROOT = .r)
source(file.path(.r, "03_paper", "scripts", "00_setup.R"))
source(file.path(.r, "03_paper", "scripts", "neighborhood_lib.R"))
nb = jsonlite::fromJSON(file.path(DATA_DIR, "neighborhood.json"), simplifyVector = TRUE)
if (!isTRUE(nb$checks$roles_rank_ok) && !identical(Sys.getenv("NBHD_ALLOW_ROLE_MISMATCH"), "1"))
  stop("neighborhood.json roles_rank_ok is FALSE; set NBHD_ALLOW_ROLE_MISMATCH=1 to write anyway (as in 99)")
new = nbhd_macros(nb)
newcmd = function(name, val) sprintf("\\newcommand{\\%s}{%s}", name, val)
p = file.path(.r, "03_paper", "block", "_stats.tex")
raw_txt = readBin(p, "raw", file.info(p)$size); crlf = any(raw_txt == as.raw(13L))
x = sub("\r$", "", readLines(p, warn = FALSE))
n_new = 0L
for (nm in names(new)) {
  i = grep(paste0("^\\\\newcommand\\{\\\\", nm, "\\}"), x)
  stopifnot(length(i) <= 1L)
  if (length(i) == 1L) { x[i] = newcmd(nm, new[[nm]]); next }
  last = max(grep("^\\\\newcommand\\{\\\\StatNbhd", x))
  x = append(x, newcmd(nm, new[[nm]]), after = last); n_new = n_new + 1L
}
con = file(p, "wb"); writeLines(x, con, sep = if (crlf) "\r\n" else "\n"); close(con)
log_ok(sprintf("%d StatNbhd macros written in %s (%d new)", length(new), p, n_new))
