# 01_emissions: the emissions model

Plain version: MOVESAI predicts MOVES emissions for a county, year, vehicle type, fuel, regulatory
class and road type. For each of 11 pollutants it fits two LightGBM models. Part A learns the
emission rate per mile and applies it where a row has travel (VMT above zero). Part B learns the rate
per vehicle and applies it where a row has no travel but has vehicles (parked and off-network
activity). This folder holds the code that trained them, a script that scores them, and the
records of the production run. The models themselves are in `models/emissions/`.

## What is here

| File | What it is |
|---|---|
| `train_rate_v2.py` | The trainer (copied from the model repository at commit d2b849c) |
| `harness.py`, `rate_score.py`, `lightgbm_dataparser.py`, `multi_lightgbm.py`, `metrics_utils.py` | Modules the trainer imports (same commit) |
| `make_split.py` | Rebuilds the fixed train/test split and checks its fingerprint |
| `score_models.py` | Scores the published models on the test rows and compares with the production reports |
| `production_run/` | Small records of training run 37335170702-1 (2026-10-05) |
| `tests/allow_*.txt` | Every line that differs from the original code; checked by `01_emissions/tests/ast_equal.py` |

Install the pinned packages first: `pip install -r environment/requirements.txt` (Python 3.12.10).

## The recipe

- Features (six categoricals): geoid, year, sourcetype, fueltype, regclass, roadtype.
- Objective: Tweedie with variance power 1.1; 63 leaves, learning rate 0.1, max_bin 3400,
  cat_smooth = cat_l2 = 1.0, 10 percent early-stopping holdout.
- Part A: rows with vmt > 0; target is emissions / vmt; weight vmt; prediction = vmt * max(0, rate).
- Part B: rows with vmt = 0 and vehicles > 0; target is emissions / vehicles; weight vehicles;
  prediction = vehicles * max(0, rate). With zero vehicles the prediction is exactly 0.
- The four tire and brake wear pollutants (106, 107, 116, 117) have no Part B (constant zero).
- Electric fuel type 9 is forced to zero in both parts.
- Split: 80/20 by a seed-42 shuffle of all rows (fingerprint `0b570c8c5e33eec1`, 5,983,617 test
  rows). Rows flagged `exclude_from_training` (partial MOVES orders) are dropped from training and
  scored separately on the test half.
- Trees are cut by prefix, not retrained. Part A uses the smallest budget within 0.001 R2 of the
  best. Part B uses the largest budget that passes the accuracy gate G3 and the prediction-cost
  gate G5 (100,000-row predict time at most twice Part A's).

## The production run

GitHub Action `train-rate-model`, run 37335170702-1, 2026-10-05, 15:45 to 16:27 UTC, one
c6i.4xlarge machine, 16 threads, 13-minute deadline per fit. For each pollutant, in the order
98 3 110 2 31 33 100 106 107 116 117:

    python 01_emissions/train_rate_v2.py --pollutant <id> --corpus data1_v3.parquet \
        --threads 16 --deadline-min 13 --gate-s gate_s.json --part A --out-dir <dir>
    python 01_emissions/train_rate_v2.py --pollutant <id> --corpus data1_v3.parquet \
        --threads 16 --deadline-min 13 --gate-s gate_s.json --part B --partA-from <dir> --out-dir <dir>

(`data1_v3.parquet` has sha256 `31a18bb5...`; get it with `data/fetch_data.py`.) Without
`--served-dir` the gate that compares with the earlier, unpublished `rate_v1` models is skipped and a
note is printed; this does not change the fit.

## Rerun one pollutant

Use the two commands above with `--threads 4` and your own `--out-dir`. It needs about 12 GB of free
RAM (`--min-free-gb`). The fit is not guaranteed to reproduce the published model:

- The Part B tree count is chosen by a timing gate (G5), which depends on the machine, and a
  wall-clock deadline can stop a fit early. A refit can therefore choose a different count.
- `report.json` holds timings and free-RAM figures that differ from run to run.

## Score the published models

    python 01_emissions/make_split.py --corpus data1_v3.parquet --check
    python 01_emissions/score_models.py --pollutant 98 --corpus data1_v3.parquet \
        --models models/emissions --out out/ --compare
    python 01_emissions/score_models.py --all --corpus data1_v3.parquet --models models/emissions \
        --out out/ --compare

`--check` prints the fingerprint, `n_val=5983617`, `excluded_val=18801` and `excluded_train=75399`.
`score_models.py` writes `out/scores_<id>.json` (test mean absolute error, RMSE, R2 and totals ratio
for Part A, for both parts together, for Part B on road type 1, and for the held-out partial orders).
`--compare` checks every field against `production_run/<id>/report.json` with relative tolerance
1e-9 and exits 1 on any difference. The comparison with the older `rate_v1` models is not
reproduced because those models are not published.

## Scoring check (runs 2026-12-17 and 2026-12-18)

    python 01_emissions/score_models.py --all --corpus data1_v3.parquet \
        --models models/emissions --out out --compare

Every pollutant: exit 0, every field within 1e-9 of `production_run/<id>/report.json`.

| Pollutant | Result | Wall time |
|---|---|---|
| 98 | MATCH | 139 s |
| 3 | MATCH | 141 s |
| 110 | MATCH | 88 s |
| 2 | MATCH | 173 s |
| 31 | MATCH | 92 s |
| 33 | MATCH | 134 s |
| 100 | MATCH | 77 s |
| 106 | MATCH | 69 s |
| 107 | MATCH | 65 s |
| 116 | MATCH | 61 s |
| 117 | MATCH | 55 s |

Wall times are from the 2026-12-18 `--all` run (time between successive `out/scores_<id>.json` files),
18 minutes in all. Peak memory was 11.6 GB when pollutant 98 was scored alone on 2026-12-17,
timed with a small `psutil` wrapper (resident memory of the process and its children, sampled twice a second).

## Checking the copy of the code

    python 01_emissions/tests/ast_equal.py <original file> 01_emissions/<file> --allow 01_emissions/tests/allow_<file>.txt

compares the two files after dropping comments and docstrings and fails on any difference not listed
in the allow file. The five support modules have empty allow files (identical code).

---
For agents: do not edit the six copied `.py` files except to fix a path; `01_emissions/tests/ast_equal.py` will fail
and the replication claim depends on it. Run scoring one pollutant at a time; loading the corpus
takes several GB.
