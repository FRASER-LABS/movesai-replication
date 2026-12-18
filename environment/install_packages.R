# environment/install_packages.R
# Installs the R packages the paper scripts (03_paper/scripts/) and the numbers script use, at the versions
# installed on the machine that made the 2026-12-15 paper run (R 4.5.2). Versions are listed in PACKAGES.md.
# Run once:  Rscript environment/install_packages.R
# Packages not at the listed version are reinstalled from the CRAN archive with remotes.
pkgs = c(jsonlite = "2.0.0", httr2 = "1.2.1", dplyr = "1.2.1", tidyr = "1.3.1", readr = "2.2.0",
         tibble = "3.3.1", purrr = "1.1.0", ggplot2 = "4.0.1", here = "1.0.2", digest = "0.6.37")
if (!requireNamespace("remotes", quietly = TRUE)) install.packages("remotes", repos = "https://cloud.r-project.org")
for (p in names(pkgs)) {
  have = if (requireNamespace(p, quietly = TRUE)) as.character(packageVersion(p)) else NA_character_
  if (identical(have, pkgs[[p]])) { cat(sprintf("ok      %s %s\n", p, have)); next }
  cat(sprintf("install %s %s (found %s)\n", p, pkgs[[p]], have))
  remotes::install_version(p, version = pkgs[[p]], repos = "https://cloud.r-project.org", upgrade = "never")
}
cat("done\n")
