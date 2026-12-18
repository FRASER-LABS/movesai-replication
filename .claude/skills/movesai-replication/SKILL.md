---
name: movesai-replication
description: Start here for ANY request about replicating, checking, scoring or retraining MOVESAI, the machine-learning surrogate of EPA MOVES, or about the numbers in its paper. The one front-door skill. It asks what the reader wants and opens the matching skill, so nobody needs to know their names.
---

# movesai-replication: the front door

This repository replicates the MOVESAI paper: county on-road emissions in seconds, from machine-learning
models trained on EPA MOVES output. Lead developer: Timothy Fraser (Cornell Systems Engineering). This skill
does not do the work. It finds out what the reader wants, then opens one of the skills below and follows it.

## How to use this skill

1. Ask one short question if it is not already clear: "Do you want to check the paper's numbers, score the
   published models, or retrain them?"
2. Match the answer against the table. Open that `SKILL.md` and follow it; read the file, not this summary.
3. Tell the reader in one line which level you chose and why, before you start.
4. A command failed or an error appeared? Open [`troubleshoot`](../troubleshoot/SKILL.md).

## Route the request

| The reader says something like | Level | Open |
|---|---|---|
| "check the numbers", "do the paper's numbers hold", "rebuild the macros", "I have an hour" | 1 | [`check-the-numbers`](../check-the-numbers/SKILL.md) |
| "score the models", "is the accuracy real", "R2 of the published models", "held-out rows" | 2 | [`score-the-models`](../score-the-models/SKILL.md) |
| "retrain", "refit a pollutant", "train the emissions model", "new pollutant", "why is R2 low" | 3 | [`retrain-emissions`](../retrain-emissions/SKILL.md) |
| "activity model", "vehicles and miles", "tract", "default activity", "per person" | 2 or 3 | [`activity-model`](../activity-model/SKILL.md) |
| "it failed", "missing file", "hash mismatch", "out of memory", "numbers differ" | any | [`troubleshoot`](../troubleshoot/SKILL.md) |

If the reader gives no preference, start at level 1: it needs no download and takes minutes.

## The three levels in one place

1. **Check the numbers** (minutes, offline): `bash 03_paper/run_paper.sh`
2. **Score the models** (2.4 GB download): `python data/fetch_data.py --only data1_v3.parquet`, then
   `python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare`
3. **Retrain**: [`01_emissions/README.md`](../../../01_emissions/README.md) and
   [`02_activity/README.md`](../../../02_activity/README.md)

The full description is in [`docs/REPLICATION_LEVELS.md`](../../../docs/REPLICATION_LEVELS.md). Differences a
reader should expect are in [`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md).

## Rules for every skill

- Never call the live MOVESAI service, in a test or otherwise. Steps that did are records and are not run.
- No secrets: never open a `.env` file or print a key.
- One heavy job at a time (4 threads), with a time limit on anything over two minutes.
- Do not edit the copied `.py` files in `01_emissions/` except to fix a path.
