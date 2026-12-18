# R packages for the paper scripts

Versions as installed on the machine that made the 2026-12-15 paper run: R 4.5.2, Python 3.12.10 (the Python
scripts use only the standard library). `Rscript environment/install_packages.R` installs these versions.

| Package | Version | Used by |
|---|---|---|
| jsonlite | 2.0.0 | every script (reads and writes the JSON files) |
| httr2 | 1.2.1 | `00_setup.R`, `99_write_macros.R` (service calls; unused offline) |
| dplyr | 1.2.1 | `00_setup.R`, `99_write_macros.R` |
| tidyr | 1.3.1 | `00_setup.R` |
| readr | 2.2.0 | `00_setup.R`, `99_write_macros.R` |
| tibble | 3.3.1 | `00_setup.R`, `99_write_macros.R` |
| purrr | 1.1.0 | `00_setup.R` |
| ggplot2 | 4.0.1 | `99_write_macros.R`, `12_scenarios_api.R` (record) |
| here | 1.0.2 | `00_setup.R`, `99_write_macros.R` (finds the repository root) |
| digest | 0.6.37 | `16_neighborhood.R` (record) |

`stats` and `utils` come with R.
