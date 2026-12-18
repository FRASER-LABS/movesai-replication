---
name: retrain-emissions
description: Level 3 of the MOVESAI replication for the emissions models. The two-part Tweedie recipe (rate model weighted by vehicle miles), the exact parameters, the one per-pollutant knob, the diagnostics every refit must report and the traps that have each produced a wrong answer. Use for "retrain a pollutant", "refit NOx", "new pollutant", "why is R2 low", "mean_leaves", "cat_smooth", "pick a tree budget".
---

# retrain-emissions: level 3 (cleaned copy of the recipe the production run used)

How to refit a MOVESAI emissions model with `01_emissions/train_rate_v2.py`, and what to check. The run
commands and the production run are in [`01_emissions/README.md`](../../../01_emissions/README.md); this skill is
the reasoning and the checks. A refit is not guaranteed to reproduce the published model
([`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 1).

## Before you start

- Get the corpus: `python data/fetch_data.py --only data1_v3.parquet` (sha256 `31a18bb5...`, 29,918,081 rows).
- Check the split: `python 01_emissions/make_split.py --corpus data/raw/data1_v3.parquet --check` must print
  fingerprint `0b570c8c5e33eec1` and `n_val=5983617`. Abort on any other value.
- Install the pinned packages: `pip install -r environment/requirements.txt` (Python 3.12.10).
- About 12 GB of free memory, 4 threads, one pollutant at a time, with a time limit (`timeout`).

## The recipe

Two LightGBM boosters per pollutant, routed by travel.

- **Part A** (`vmt > 0`): predict the rate `y / vmt`; the prediction is `vmt * max(0, rate)`. Sample weight is
  `vmt`, and the early-stopping holdout is weighted too.
- **Part B** (`vmt = 0`, `vehicles > 0`): predict `y / vehicles`, weight `vehicles`; the prediction is
  `vehicles * max(0, rate)`. With no vehicles it is exactly 0. The four wear pollutants (106, 107, 116, 117) have
  no Part B.
- Features, all categorical: `geoid, year, sourcetype, fueltype, regclass, roadtype`. Vehicles and miles are not
  features. Electric fuel (`fueltype` 9) is forced to zero.
- Parameters (set in the trainer): Tweedie objective, variance power 1.1, 63 leaves, learning rate 0.1,
  `max_bin` 3400, `cat_smooth` = `cat_l2` = 1.0, early stopping 50 on a 10 percent holdout carved from the
  training half. The held-out half is never used to fit or to stop.
- Rate scale is native: no multiplying the target, no log link. The weighting makes it unnecessary.

## The one per-pollutant knob

The tree budget, and nothing else. The trainer fits up to 500 trees once and gets the whole curve by cutting at
a prefix. Part A takes the smallest budget within 0.001 R2 of the best. Part B takes the largest budget that
passes the accuracy gate G3 and the prediction-cost gate G5. Because G5 is a timing gate, the count can differ by
machine.

## Read this before any metric: `mean_leaves`

Part A's `mean_leaves` must sit at the ceiling (63). A value of 2 to 4 means the fit collapsed to stumps and every
later number, including a plausible MAE, is meaningless.

Cause: LightGBM's categorical split gain divides by
`sum_hess + cat_smooth`, and `cat_smooth` is an absolute number. At a tiny rate scale (NOx about 2e-6) the
hessians are negligible and every categorical split is cancelled. Weighting by `vmt` multiplies the hessians and
restores the signal.

## What every refit reports

In original units (US short tons), never rate or log scale: MAE, RMSE, R2, the count of negative predictions
(must be 0), the ratio of summed predictions to summed actuals (accept 0.95 to 1.05), `mean_leaves`,
`best_iteration`, the file size of each part, and the held-out partial orders scored separately.

The trainer writes them to `report.json`. Compare with `01_emissions/production_run/<id>/report.json`.

## Traps that have each produced a wrong answer

1. **`cat_smooth` is absolute.** The default 10 destroys small-rate pollutants; 0 over-corrects. The optimum is
   interior, at 1.0 (NOx R2: 0.3 gives 0.99958, 1.0 gives 0.99960, 10 gives 0.99935).
2. **MAE and R2 can disagree** on zero-heavy targets. Rescaling the NOx target once cut MAE by 24 percent while
   R2 fell 0.068 and the sum ratio went to 1.15. Never select on MAE alone.
3. **Timings from a shared machine are only an ordering.** The same configuration measured 144 s, 95 s and 54 s in
   different phases of one run when two jobs shared the cores. Decide tree budgets on an idle machine.
4. **A subsample cannot certify the universe.** One million rows held only 35 of the 36 non-electric
   sourcetype-by-fueltype cells. `--subset-frac` ranks configurations; it still loads all rows. Only a full fit
   counts as a result.
5. **Do not overwrite `models/`.** Write refits to your own `--out-dir`.

## Settled, do not rerun

Square-root weighting (worse than `vmt`), variance power other than 1.1, a mask for structurally zero cells (no
effect once weighted), extra regularisation (noise once weighted). Still open: a lower learning rate with a longer
budget, 255 leaves, `max_cat_threshold` and `min_data_per_group`.

Failures: open [`troubleshoot`](../troubleshoot/SKILL.md).
