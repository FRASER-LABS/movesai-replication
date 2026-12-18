# MOVESAI activity model, per person

This folder builds and tests a new way for MOVESAI to estimate **vehicles** and **vehicle miles travelled (VMT)**
for any area that has a population and a land area: a county, a tract, a group of tracts, a city.

Instead of predicting a county's total directly, the model predicts a **rate**: VMT per 1,000 people and vehicles
per 1,000 people, for each vehicle category. The total is then `population / 1000 x rate`. Zero people gives
exactly zero. MOVESAI's emission models turn that activity into emissions.

**What an estimate means.** MOVES county VMT is travel on the county's roads, through-traffic included. A tract
estimate is the on-road activity the model assigns to an area with that population and density. It is **not**
miles driven by the tract's residents, and **not** miles on the tract's own roads.

**The model MOVESAI serves is the fold-1 fit of "capped Strategy 1 variant B"** (candidates `S1ga` for stage 1, `S1gD` for miles,
`S1gvD` for vehicles), live since 2026-12-15. Its files are in `models/activity/activity_v3/`; the March 2026 models it replaced
are in `models/activity/replaced_2026-03/`. Nothing here overwrites either.

## Where things are (public layout)

| What | Where |
|---|---|
| This pipeline (steps 01-07, `R/`, `config/`, `tests/`) | `02_activity/` |
| Reference tables (NEI, projections, areas) | `data/reference/` (see its README) |
| Tract inputs (`tracts_2023.csv`, `results.json`, tract emission examples) | `02_activity/inputs/tract_prototype/` |
| Published models | `models/activity/` |
| The deposited corpus `activity_corpus.parquet` (about 115 MB; Zenodo record) | download it, put it anywhere, run step 01 with `--from-archive` |
| Evaluation scripts and result tables of the final comparison (last week's `runs/tract_addup/`) | `02_activity/results/` |

The repository root is the folder above `02_activity/`; set `MOVESAI_REPO_ROOT` to override. Files the pipeline writes
(`data/`, `runs/`, `scratch/` inside `02_activity/`) are git-ignored. Run folders `runs/<run_id>/` are not part of this repository;
the fold-1 run folders of the served model are in the Zenodo record (`activity_served_runs.zip`).

## Prerequisites

- R 4.5 or later with the packages in [`PACKAGES.md`](PACKAGES.md) (duckdb, arrow, lightgbm, data.table, dplyr,
  yaml, digest, jsonlite, testthat).
- Step 01 has two routes. Public: `Rscript 02_activity/runme.R 01 --from-archive <activity_corpus.parquet>` checks the deposited
  corpus file (sha256 `d920c783...`, 29,918,106 rows), puts a copy in `02_activity/data/` and downloads nothing. Original: read access
  to the county objects in the project's private storage (key in `CATPLATFORM_STORAGE_KEY`); this route is a record and is not needed
  to reproduce anything.
- The B0 baseline (scoring the March models) needs the private service code and is not rerunnable from this repository.
- A machine with 16 GB of memory. Jobs use 4 threads and run one at a time.

## Reproduce the fold-1 fit of the published model

Two checks, from the repository root. The first takes seconds and confirms the published model files match their manifest:

```
Rscript 02_activity/tools/check_published_model.R
```

The second refits the three served models on county fold 1 (the fold-1 fit is the model that is served). It needs the corpus
installed by step 01 (`--from-archive`), 16 GB of memory and 4 threads, and takes up to about 75 minutes per fit, so run it as a
background job, one at a time:

```
Rscript 02_activity/runme.R 01 --from-archive <activity_corpus.parquet>
Rscript 02_activity/runme.R 02 && Rscript 02_activity/runme.R 03
bash 02_activity/results/run_finals_fold.sh 1
```

`run_finals_fold.sh` fits S1ga, S1g and S1gv on fold 1, records the run ids and scores the fold with `results/finals_s1.R --fold 1`.
The scores are compared with `results/finals_s1_metrics.csv` (fold 1 rows). This fit has not been rerun in this repository's build;
it is left for the first reader or for the maintainers.

## How to run it

Everything runs through one script, from the repository root:

```
Rscript 02_activity/runme.R test       # check the setup
Rscript 02_activity/runme.R 01         # run step 01 (and so on to 07)
Rscript 02_activity/runme.R C1         # train and score one candidate
Rscript 02_activity/runme.R rebuild    # check the leaderboard against the run folders
Rscript 02_activity/runme.R checkin    # regenerate STATE.md and LEADERBOARD.md
```

| Step | Script | Produces |
|---|---|---|
| 01 | `01_corpus.R` | `--from-archive <file>`: checks the deposited corpus and installs it as `data/activity_corpus.parquet`. Original route (`--build`, `--finalize`): `data/corpus/` Parquet of county activity and `data/MANIFEST.csv` with a sha256 per file |
| 02 | `02_features.R` | population, land area, population-weighted density, urban flags; the year-support grid with zeros |
| 03 | `03_splits.R` | exclusions (`data/excluded.csv`), size groups, the 25% selection sample, county 5-fold with inner holdouts (`data/splits.csv`), `data/SPLITS.json` fingerprints, and `runs/scale_check/card.md` (target scale, K6 pre-check) |
| 04 | `04_baselines.R` | B1 lookup rows; B0 (March models; needs the private service code) ; B2 is superseded and not runnable |
| 05 | `05_train.R <candidate> [--sample selection\|full] [--split county5\|yearout\|row] [--fold k] [--target vmt\|vehicles] [--save-model]` | one fit per target; `runs/<run_id>/` (config, metrics, strata, county totals, card) and a leaderboard row |
| 06 | `06_evaluate.R [--tracts <run_id>]` | scoring and gates used by 05 (K1, K4, K5 strata, K6); `--tracts` adds K2 and K3 for a saved model |
| 07 | `07_summary.R` | the summary tables and report from the leaderboard and run folders (`07_summary.R --light` for the light runs). The service bundle is built by a private script that is not published |

Steps not written yet print "not built yet". `runme.R C1 --split county5 --fold 2` is the same as `runme.R 05 C1 ...`.

## Choices live in config files

`config/base.yml` holds every choice: paths, seeds, threads, memory guards, the Tweedie objective, targets per
1,000 people, weights, splits, the selection metric and the gate thresholds. Each file in `config/candidates/`
changes only what that candidate tests:

| Candidate | What it tests |
|---|---|
| B0 | the served March models, scored only (in-sample) |
| B1 | a lookup: median rate per state and vehicle category |
| B2 | the winning design plus the NEI prior (what dropping the prior costs) |
| C1 | rate model with population-weighted density |
| C1la | C1 with land-area density |
| C2, C3 | C1 plus log population; plus log land area |
| C1w_sqrt, C1w_log | C1 weighted by the square root or the log of population |
| P1 | C1 plus the county's NEI figure per person as one feature |
| P2 | ratio of miles (or vehicles) to the county's NEI figure, the emissions models' shape |
| P3 | C1's rate by density times a learned county-level correction toward the NEI figure |
| P4 and variants (`P4f`, `P4n`, `P4t`, `P6n`, `P6s`, `P7`, `P7m`) | later rounds on the same design: density bands, NEI matching, tract checks, selection-sample variants |
| S1, S1a, S1g, S3 families | Strategy 1: stage 1 predicts a rate per density band; step 2 learns a correction toward the NEI figure. `S1ga` is stage 1, `S1gD` miles, `S1gvD` vehicles |
| **S1ga + S1gD + S1gvD** | **capped Strategy 1 variant B, the served model**: at most 175 trees for miles and 275 for vehicles, learning rate 0.2, stage 1 158 trees (fold-1 fit) |
| S1gaF, S1gDF, S1gvDF | the same three refit on all counties (`05_final.R`); this refit did not fit in memory on the build PC, so the fold-1 fit is served |

## Reading the leaderboard

`LEADERBOARD.csv` has one row per candidate, target, split and fold. It is only ever appended to. `LEADERBOARD.md`
is generated from it.

- `sel_metric` picks the winner: the median of `|log(predicted / actual)|` over county totals, averaged across
  county size groups and the two targets. Lower is better; 0.10 means a typical county is off by about 10%.
- `MAE`, `RMSE`, `RMSE_rel` (RMSE as a share of the mean), `R2` and `totals_ratio` (sum predicted / sum actual)
  are reported but do not pick the winner.
- `K1` to `K6` are pass/fail gates: county totals, parts adding up to the county, plausible vehicles per person,
  structure (zero in, zero out), no stratum much worse than B0, and no model collapsing to stumps.
- `run_id` names the folder in `runs/` that holds the config, metrics and a short card for that run.

`STATE.md` says what is done, what is in progress with the next command, and what is blocked.

## Inputs and their sources

| Input | Source | Licence |
|---|---|---|
| County activity (vehicles, VMT) by vehicle category: the corpus `activity_corpus.parquet` | MOVES runs by the CAT project, one object per county in the project's private storage; deposited as one file | CC BY 4.0 (`LICENSE-DATA`) |
| County population projections | Hauer (2019), Sci. Data 6, 190005, doi:10.1038/sdata.2019.5, adapted (`data/reference/projections2.rds`) | CC BY 4.0, with attribution |
| County land area | U.S. Census Bureau TIGER/Line (`data/reference/area.rds`) | U.S. government work, public domain |
| Tract population and land area, for density and tract checks | U.S. Census Bureau ACS 5-year 2023 and 2023 Gazetteer (`inputs/tract_prototype/tracts_2023.csv`) | U.S. government work, public domain |
| Urban flags | U.S. Census Bureau urban areas (`data/reference/geoids_by_urban_type.rds`) | U.S. government work, public domain |
| NEI figure per county (the model's starting figure; B2 uses it as a feature) | EPA National Emissions Inventory 2020 (`data/reference/VMT_wide.rds`, `VPOP_wide.rds`) | U.S. government work, public domain |

---

## For agents

- Plan of record: `docs/PLAN_ACTIVITY_PER_PERSON_2026-12-11.md`; its "Review changes" table overrides earlier text.
- Never write to `models/activity/` or `data/reference/`. No scaling of predictions, no share method.
- No absolute paths in any file here (a test fails on them). All paths come from `config/base.yml`.
- Append to the board only through `board_append()`; it refuses rows without `corpus_sha`, `code_hash` or
  `split_fp`, and rows of another `objective_version`. New columns go at the end via `board_upgrade()`.
- Gate thresholds are not edited after S4. Never print a key.
- End each unit with `runme.R checkin` and `runme.R rebuild`.

## Review fixes (2026-12-11)

- **Selection metric.** "County total" means one county's total in one year (the sum over that county-year's grid rows). `sel_metric` is the median |log(pred/true)| of those totals per size group, then the mean; a zero predicted total is floored at 1e-6 and counted (`n_zero_pred`). `runme.R 06 --select` runs `select_winner()`: newest rows per candidate, mean over folds, then over the two targets; gates K1-K6 from `base.yml`; an `UNTESTED` gate (K2, K3, K5 until measured) makes a candidate "pending", never the winner. Output: `runs/selection/SELECTION.md` and `selection.json`.
- **One county set.** All round-1 candidates use ONE common county set (the `no_density_pw` exclusion applies to every candidate, including C1la), so their scores are comparable. `excluded_by_reason.csv` and the scale-check card give counts per reason next to the plan's R9 numbers.
- **K4 is a structural check** (zero people gives zero; doubling people doubles the total), not an accuracy gate.
- **Board key** = candidate, config hash (includes sample, corpus dir, splits dir, threads, test-support flag and the inputs digest), corpus sha, code hash, split, fold, target. Same key with different provenance stops; a rerun after a code or corpus change appends a new row and readers use the newest.
- **Year support** is built once by `02_features.R` from the finalized corpus after exclusions; 04/05 stop without `data/year_support.csv` (the `--corpus-dir` test path builds a temporary one, flagged `test_support` in the run config).
- **Inputs from outside this folder** (hashed into `runs/inputs/INPUTS.json`, whose digest is in every run config and run id; listed in `input_paths()` in `R/functions.R`): `data/reference/{projections2,area,geoids_by_urban_type,VMT_wide,VPOP_wide}.rds`, `data/reference/activity_template.csv`, `02_activity/inputs/tract_prototype/{tracts_2023.csv,results.json}`. `MOVESAI_APP_DIR` (optional) points at the private service code for B0 and the live-model columns of `results/finals_*.R`.
