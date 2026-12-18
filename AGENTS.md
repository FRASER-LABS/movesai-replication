# Notes for any AI agent

This file is for agents that read `AGENTS.md` (Codex, Cursor, Copilot and others).

1. Read [`CLAUDE.md`](CLAUDE.md) first. It is written for every agent, not only Claude.
2. The skills are in [`.claude/skills/`](.claude/skills/), one folder each with a `SKILL.md`.
3. Load one skill, [`movesai-replication`](.claude/skills/movesai-replication/SKILL.md), for every request. It is the front door: it asks what the reader wants and tells you which of the other five to open. Do not pick among them yourself.

## The repository

| Folder | What it holds |
|---|---|
| `01_emissions/` | the emissions model: trainer, scoring script, production-run records |
| `02_activity/` | the activity model pipeline (vehicles and miles per person) |
| `03_paper/` | every script behind the paper's numbers, frozen results, `run_paper.sh` |
| `models/` | the published models (CC BY 4.0) |
| `data/` | list of Zenodo files, downloader, column definitions |
| `docs/` | the three replication levels, known differences |
| `environment/`, `tests/` | pinned packages; repository tests |

## The three levels

1. Check the numbers: `bash 03_paper/run_paper.sh` (offline, minutes).
2. Score the models: `python data/fetch_data.py --only data1_v3.parquet`, then
   `python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare`.
3. Retrain: [`01_emissions/README.md`](01_emissions/README.md) and [`02_activity/README.md`](02_activity/README.md).

## Rules

- Never call the live MOVESAI service, in a test or a run. Scripts that did on 2026-12-15 are records.
- No secrets: never open or print a `.env` file or a key. Put no absolute path or private address in a file.
- Do not edit the copied `.py` files in `01_emissions/` except to fix a path.
- One heavy job at a time, 4 threads, a time limit on anything over two minutes.
- Check your work with `bash tests/run_all.sh`.
- Every fact has one home; link to it, do not copy it.
