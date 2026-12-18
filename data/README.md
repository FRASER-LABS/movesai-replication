# data

The large files live in a Zenodo record, not in git: DOI [10.5281/zenodo.25367683](https://doi.org/10.5281/zenodo.25367683)
(published with the paper's submission). This folder holds the list of files, a downloader and the column
definitions.

| File | What it is |
|---|---|
| `MANIFEST.csv` | each Zenodo file with its size, sha256, row count and column count |
| `fetch_data.py` | downloads the files into `data/raw/` (git ignores it) and checks every sha256 |
| `DATA_DICTIONARY.md` | the columns of the two corpora, with units |
| `reference/` | small lookup tables the activity model reads (its own README lists each file) |

## Get the data

```
python data/fetch_data.py --only data1_v3.parquet     # the 2.4 GB emissions corpus
python data/fetch_data.py                             # everything in the manifest
python data/fetch_data.py --verify --local <folder>   # check files you already have; downloads nothing
```

The script prints `OK <file>` for each file whose sha256 matches. A row marked `pending` in the manifest is
skipped with a warning. It uses only the Python standard library; if `duckdb` is installed it also checks the
row count of each parquet file. Expect `data1_v3.parquet` to have 29,918,081 rows and 24 columns.

## Sources and licences

| Data | Source | Licence |
|---|---|---|
| Emissions and activity of every county-year | Runs of EPA's MOVES model made through CAT (https://cat-apps.com) | EPA MOVES outputs are US government work, public domain; the compiled corpora are CC BY 4.0 |
| County vehicle miles and vehicle counts (the starting figure of the activity model) | EPA National Emissions Inventory 2020 | US government work, public domain |
| County population and land area, urban flags, tract tables | US Census Bureau | US government work, public domain |
| County population projections to 2060 | Adapted from Hauer (2019), "Population projections for U.S. counties by age, sex, and race controlled to shared socioeconomic pathway", Scientific Data 6, 190005, https://doi.org/10.1038/sdata.2019.5 | CC BY 4.0, with attribution to Hauer (2019) |
| Everything this repository made (corpora, splits, models) | Fraser Labs | CC BY 4.0, see `LICENSE-DATA` |

If you use the projections, cite Hauer (2019) as well as the paper.

---

For agents: never commit anything from `data/raw/`. Do not edit `MANIFEST.csv` by hand except to fill a
`pending` row after the file is in the record; `tests/test_manifest.py` and `fetch_data.py` read it.
