# Run order of the paper numbers

This is the run of 2026-12-15 that produced the numbers in the paper, in order. Seventeen steps. Each step is
marked **recorded 2026-12-15** (it called the MOVESAI service or read files of the private development
repository; the script is here as a record and its outputs are frozen in `03_paper/data/`) or **runs offline**
(`bash 03_paper/run_paper.sh` runs it). Never run `07_case_study_3_texas.R`; it is not part of the paper and is
not shipped.

Run from the repository root, one script after another, stopping at the first non-zero exit.

| # | Command | Writes | Status |
|---|---|---|---|
| 1 | `Rscript 03_paper/scripts/smoke_api.R` | none (pass/fail) | recorded 2026-12-15 |
| 2 | `Rscript 03_paper/scripts/02_data_summary.R` | `03_paper/data/` | recorded 2026-12-15 |
| 3 | `Rscript 03_paper/scripts/03_model_performance.R` | `03_paper/data/` | recorded 2026-12-15 |
| 4 | `Rscript 03_paper/scripts/04_listing.R` | `03_paper/data/` | recorded 2026-12-15 |
| 5 | `Rscript 03_paper/scripts/05_case_study_1_pm25.R` | `03_paper/data/case_study_1.json` | recorded 2026-12-15 |
| 6 | `Rscript 03_paper/scripts/06_case_study_2_bus.R` | `03_paper/data/` | recorded 2026-12-15 |
| 7 | `Rscript 03_paper/scripts/11_rate_validation_all.R` | `03_paper/data/` (Table 2 scorecard) | recorded 2026-12-15 (reads the stored-results index) |
| 8 | `Rscript 03_paper/scripts/12_scenarios_api.R` | `03_paper/data/` | recorded 2026-12-15 |
| 9 | `Rscript 03_paper/scripts/13_co2e_trajectory_snapshots.R` | `03_paper/data/co2e_trajectory.json` | recorded 2026-12-15 |
| 10 | `Rscript 03_paper/scripts/14_speed_from_verify.R` | `03_paper/data/storage_bench.json`, `speed_v3.json` | recorded 2026-12-15 (reads measurement files of the private repository; copies of the speed files are in `run_2026-12-15/`) |
| 11 | `Rscript 03_paper/scripts/15_activity_accuracy.R` | `03_paper/tables/tab_activity_*.tex`, `03_paper/block/_activity_rows.tex` | runs offline |
| 12 | `Rscript 03_paper/scripts/16_neighborhood.R` | `03_paper/data/neighborhood.json` | recorded 2026-12-15 |
| 13 | `python 03_paper/scripts/national_check.py` | `03_paper/data/national_check.json` | recorded 2026-12-15 |
| 14 | `Rscript 03_paper/scripts/99_write_macros.R` | `03_paper/block/_stats.tex`, `03_paper/data/paper_intervals.json` | runs offline (`MOVESAI_OFFLINE=1`) |
| 15 | `python 03_paper/scripts/write_paper_stats.py` | `03_paper/data/paper_stats.json` | runs offline |
| 16 | `python 03_paper/scripts/check_units.py` | none (must pass) | recorded 2026-12-15 |
| 17 | `python 03_paper/scripts/check_scenario_intervals.py` | none | runs offline (check 5, the live re-request, is skipped and says so) |

Steps 10 to 12 finished before step 14: the `tab_activity_*` tables are written for the paper's appendix, and
`99_write_macros.R` reads `neighborhood.json` for every `\StatNbhd*` macro.

After step 17 the last offline step, `03_paper/scripts/check_stats_equal.py`, compares the regenerated numbers
with the frozen ones.

## What happened on 2026-12-15

The run stopped twice and was resumed; `run_2026-12-15/_order.txt` is the log of every exit code. Step 1
(smoke test) passed 5 of 6 checks: the model summary's r2 is empty in the rate_v2 manifests. Step 13 first failed
because the stored results lacked CO2e for 2022 and 2023; after publishing them the run restarted from step 2.
Step 14 was stopped once to add the neighbourhood-name macros and rerun from step 12. Step 17 first failed on a
sanctioned check line and passed after it was marked. Step 7 was rerun with the served-first precedence and
steps 14 to 17 were rerun after it. The final pass of steps 14 to 17 is the one the paper uses.

## Scripts that are not steps

- `17_write_speed_macros.R`, `18_write_nbhd_macros.R`: patch the speed and neighbourhood macros into an existing
  `_stats.tex` in place. `99_write_macros.R` writes the same macros; these were used when 99 could not be rerun.
  Not run by `run_paper.sh`.
- `neighborhood_lib.R`, `speed_v3_lib.R`, `snapshot_fp.py`: helpers sourced by the scripts above.
- `00_setup.R`, `99_write_macros.R`: the shared setup and the numbers script (with the offline switch).
