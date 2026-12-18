# Three ways to replicate

Pick the level that matches how much time and hardware you have. Each level builds on none of the others.

| Level | Question it answers | Time and size | Needs |
|---|---|---|---|
| 1. Check the numbers | Does every number in the paper come from the frozen results? | minutes, no download | R and Python |
| 2. Score the models | Do the published models give the paper's accuracy on the held-out rows? | 2.4 GB download; loading the corpus takes several GB of memory | the emissions corpus |
| 3. Retrain | Can I fit the models again from the data? | hours; 12 GB of free memory per pollutant | the corpora; 4 or more cores |

## Level 1. Check the numbers

```
Rscript environment/install_packages.R     # once
bash 03_paper/run_paper.sh
```

Offline. It rebuilds all 318 paper macros and 36 table-row files from the frozen results and checks them
against the paper's copy. It prints one final line and exits 0 on success. Steps that called the MOVESAI
service on 2026-12-15 are records and are not run (`docs/KNOWN_DIFFERENCES.md`, item 3). Details:
[`03_paper/README.md`](../03_paper/README.md).

## Level 2. Score the models

```
python data/fetch_data.py --only data1_v3.parquet
python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare
Rscript 02_activity/runme.R test
```

The first command downloads and checks the emissions corpus. The second scores the 11 published emissions
models on the 5,983,617 held-out rows and compares with the production reports (exit 1 on any difference).
The third is the activity check described in [`02_activity/README.md`](../02_activity/README.md). Details:
[`01_emissions/README.md`](../01_emissions/README.md).

## Level 3. Retrain

- Emissions: [`01_emissions/README.md`](../01_emissions/README.md), section "Rerun one pollutant". Expect
  results close to, not identical with, the published models (`docs/KNOWN_DIFFERENCES.md`, item 1).
- Activity: [`02_activity/README.md`](../02_activity/README.md). Step 01 takes the deposited corpus with
  `--from-archive`; steps 02 to 07 follow. The served model is the fold-1 fit (item 2).

The models are in [`models/`](../models/); hashes are checked by `python tests/test_manifest.py`.
