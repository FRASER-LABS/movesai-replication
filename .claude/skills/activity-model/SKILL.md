---
name: activity-model
description: The MOVESAI activity model, which estimates vehicles and vehicle miles for an area from its population and land area when a user supplies none. Use for "activity model", "default vehicles and VMT", "tract estimate", "per person rate", "retrain the activity model", "check the activity corpus".
---

# activity-model

The model predicts a rate per 1,000 people for each vehicle category; the total is population / 1000 times the
rate, so zero people gives exactly zero.

The model MOVESAI serves is the fold-1 fit of "capped Strategy 1
variant B" (candidates `S1ga`, `S1gD`, `S1gvD`;
[`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 2). Its files are in
[`models/activity/`](../../../models/activity/README.md). The pipeline and every choice are in
[`02_activity/README.md`](../../../02_activity/README.md); read it before running anything.

## Level 2: check the setup and the data

```
Rscript 02_activity/runme.R test
python data/fetch_data.py --only activity_corpus.parquet
```

`test` runs the checks of the folder (a test also fails on any absolute path). The second command downloads the
115 MB corpus (sha256 `d920c783...`, 29,918,106 rows).

## Level 3: rebuild

1. `Rscript 02_activity/runme.R 01 --from-archive data/raw/activity_corpus.parquet` checks the deposited corpus
   and installs it in `02_activity/data/`. The original route needs private storage and is a record.
2. Steps 02 to 07 follow, one at a time: `Rscript 02_activity/runme.R 02`, and so on.
3. Train and score one candidate: `Rscript 02_activity/runme.R C1`.
4. End with `runme.R rebuild` and `runme.R checkin`.

## Rules

- Use 4 threads and one job at a time; 16 GB of memory.
- The all-county refit (`05_final.R`) ran out of memory on the build machine. Do not expect it to fit in 16 GB.
- The B0 baseline (the March models) needs private service code and cannot be run here.
- Never write to `models/activity/` or `data/reference/`. No scaling of predictions.

A failure: [`troubleshoot`](../troubleshoot/SKILL.md).
