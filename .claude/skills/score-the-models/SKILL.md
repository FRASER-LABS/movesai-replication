---
name: score-the-models
description: Level 2 of the MOVESAI replication for the emissions models. Download the emissions corpus, rebuild the fixed 80/20 split, score the 11 published models on the held-out rows and compare with the production reports. Use for "score the models", "reproduce the accuracy", "R2 of the published models", "check the split fingerprint".
---

# score-the-models: level 2 (emissions)

Nothing is fitted. The published models in `models/emissions/` are scored on the 5,983,617 held-out rows and
every figure is compared with the production run's `report.json`.

## Steps

1. Get the corpus (2.4 GB; checks its sha256):

```
python data/fetch_data.py --only data1_v3.parquet
```

   Expect `OK data1_v3.parquet`. Without network: `python data/fetch_data.py --verify --local <folder>`.

2. Check the split before scoring (prints the fingerprint, `n_val`, `excluded_val`, `excluded_train`):

```
python 01_emissions/make_split.py --corpus data/raw/data1_v3.parquet --check
```

   Expect fingerprint `0b570c8c5e33eec1`, `n_val=5983617`, `excluded_val=18801`, `excluded_train=75399`.

3. Score and compare. One pollutant first (loading the corpus takes several GB), then all:

```
python 01_emissions/score_models.py --pollutant 98 --corpus data/raw/data1_v3.parquet --compare
python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare
```

   Writes `out/scores_<id>.json`. `--compare` checks every field against
   `01_emissions/production_run/<id>/report.json` with relative tolerance 1e-9 and exits 1 on any difference.

## Know before you report

- The comparison with the older `rate_v1` models is not reproduced: those models are not published.
- Scoring does not depend on the tree-count caveat; retraining does
  ([`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 1).
- The model files are checked by `python tests/test_manifest.py`.

For the activity model open [`activity-model`](../activity-model/SKILL.md). For the code behind the scoring:
[`01_emissions/README.md`](../../../01_emissions/README.md). A failure: [`troubleshoot`](../troubleshoot/SKILL.md).
