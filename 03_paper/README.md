# 03_paper: the paper's numbers

Every number the paper prints comes from a script in `scripts/`. The scripts write LaTeX macros
(`block/_stats.tex`), tables and JSON files; the figures read the JSON files and never type a number.

## Run it

```
Rscript environment/install_packages.R     # once; versions in environment/PACKAGES.md
bash 03_paper/run_paper.sh                 # offline, no service, no key
```

`run_paper.sh` sets `MOVESAI_OFFLINE=1`, runs the five offline steps in order, stops at the first failure and
prints one final line. The last step compares the regenerated numbers with the frozen ones. Logs go to
`03_paper/logs/` (not tracked).

## What each script makes

| Script | Makes | Status |
|---|---|---|
| `15_activity_accuracy.R` | appendix tables of the activity model (`tables/tab_activity_*.tex`) and its macros (`block/_activity_rows.tex`) | runs offline |
| `99_write_macros.R` | every `\Stat*` macro in `block/_stats.tex`, the interval records `data/paper_intervals.json`; the numbers behind Table 2, Table 3, Table 4, Fig 3 and the appendix tables | runs offline |
| `write_paper_stats.py` | `data/paper_stats.json`, the numbers Fig 1 reads | runs offline |
| `check_scenario_intervals.py` | checks that each printed interval equals the served estimate and half-width | runs offline (live re-request skipped) |
| `11_rate_validation_all.R` | the held-out scorecard of all 11 pollutants (Table 2) | record |
| `02_data_summary.R`, `03_model_performance.R`, `04_listing.R` | data summary, model performance and model listing numbers | record |
| `05_case_study_1_pm25.R`, `06_case_study_2_bus.R`, `12_scenarios_api.R` | case studies and scenarios (Table 4, Figs 6 and 7) | record |
| `13_co2e_trajectory_snapshots.R`, `national_check.py` | the national CO2e trajectory (Fig 3) and the comparison with independent US totals | record |
| `14_speed_from_verify.R` | speed of the service (Table 3) | record |
| `16_neighborhood.R` | the Tompkins County neighbourhood analysis (Figs 8 to 10, Fig A1) | record |
| `smoke_api.R`, `check_units.py` | service smoke test and the units check | record |

## Records

A record is the script of a step that called the MOVESAI service on 2026-12-15 (or read files of the private
development repository). It is shipped so a reader can see exactly how each number was made. Each starts with a
header saying so. `run_paper.sh` never runs one, and no test does. Their outputs are frozen in `data/`. A record
that needs an address or key stops with a plain message; nothing here contains a private address.

## Other files

- `RUN_ORDER.md`: the seventeen steps of the 2026-12-15 run, each marked recorded or offline.
- `run_2026-12-15/`: the exit-code log of the run, the before/after table of the numbers, and the activity
  model's accuracy and speed records (CSV and Markdown).
- `scripts/17_write_speed_macros.R`, `18_write_nbhd_macros.R`: patch single macro families into `_stats.tex`;
  not part of the run.
- `scripts/neighborhood_lib.R`, `speed_v3_lib.R`, `snapshot_fp.py`: helpers.

## Known limits

- `check_scenario_intervals.py` skips its fifth check (a live re-request of every served interval) when
  `MOVESAI_OFFLINE=1`. The other checks run.
- `data/paper_stats.json` as frozen on 2026-12-15 is a little older than `block/_stats.tex`; regenerating it adds
  23 macros that the frozen file lacks. The paper's text does not change.
