# MOVESAI replication package

MOVESAI estimates county on-road emissions in seconds. It is a machine-learning surrogate of EPA's MOVES
model: two LightGBM models per pollutant (11 pollutants) learned from MOVES runs for every US county, plus an
activity model that fills in vehicles and miles when a user supplies none. The models are also served through
the MOVESAI web app and programming interface.

MOVESAI is developed by Timothy Fraser (Systems Engineering, Cornell University) as lead developer, with
Jonathan Jaramillo, Gengkun Shao, Ruiyang Lu and H. Oliver Gao.

- Web app: https://movesai.org
- Paper (submitted): Fraser, Jaramillo, Shao, Lu and Gao, "Seconds-Scale County Emissions with MOVESAI for
  Climate and Air Quality Planning", 2026
- Data (Zenodo record, published with the paper's submission): https://doi.org/10.5281/zenodo.25367683
- CAT, the MOVES platform behind the training data: https://cat-apps.com

## Three ways to replicate

Pick a level. Details are in [`docs/REPLICATION_LEVELS.md`](docs/REPLICATION_LEVELS.md); what can differ from the
paper is in [`docs/KNOWN_DIFFERENCES.md`](docs/KNOWN_DIFFERENCES.md).

**1. Check the numbers.** Offline, a few minutes. Rebuilds all 318 paper macros and 36 table-row files from the
frozen results and checks them against the paper's copy.

```
Rscript environment/install_packages.R     # once
bash 03_paper/run_paper.sh
```

**2. Score the models.** Downloads the 2.4 GB emissions corpus, then scores the 11 published models on the
held-out rows and compares with the production reports.

```
python data/fetch_data.py --only data1_v3.parquet
python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare
```

The activity model has its own check: see [`02_activity/README.md`](02_activity/README.md).

**3. Retrain.** Refit an emissions model or the activity model from the corpora. Start with
[`01_emissions/README.md`](01_emissions/README.md) and [`02_activity/README.md`](02_activity/README.md).

## What is where

| Folder | What it holds |
|---|---|
| [`01_emissions/`](01_emissions/README.md) | the emissions model: trainer, scoring script, records of the production run |
| [`02_activity/`](02_activity/README.md) | the activity model pipeline |
| [`03_paper/`](03_paper/README.md) | the scripts behind every number in the paper, frozen results, `run_paper.sh` |
| [`models/`](models/README.md) | the published emissions and activity models |
| [`data/`](data/README.md) | the Zenodo file list, downloader, column definitions, reference tables |
| [`docs/`](docs/REPLICATION_LEVELS.md) | replication levels and known differences |
| [`environment/`](environment/PACKAGES.md) | pinned Python and R packages |
| [`tests/`](tests/run_all.sh) | repository tests: `bash tests/run_all.sh` |

## Working with an AI agent

Start your agent in this folder and ask it to replicate MOVESAI. It reads [`AGENTS.md`](AGENTS.md) and opens the
front-door skill, [`movesai-replication`](.claude/skills/movesai-replication/SKILL.md), which asks which level
you want.

## Licence

Code: MIT ([`LICENSE`](LICENSE)). Data and models: CC BY 4.0 ([`LICENSE-DATA`](LICENSE-DATA)). Sources and their
terms are in [`data/README.md`](data/README.md).

## How to cite

Cite the paper above and this package; [`CITATION.cff`](CITATION.cff) has the metadata (GitHub's "Cite this
repository" button reads it). Data: https://doi.org/10.5281/zenodo.25367683. If you use the county population
projections, also cite Hauer (2019), Scientific Data 6, 190005, https://doi.org/10.1038/sdata.2019.5.
