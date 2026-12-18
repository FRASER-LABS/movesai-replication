# Activity models

Two sets of activity models (miles driven and vehicle counts per county, source type, fuel, class and road type).

| Folder | What it is | Status |
|---|---|---|
| `activity_v3/` | The model the MOVESAI service serves. It is the fold-1 fit of "capped Strategy 1 variant B" (candidates `S1ga`, `S1gD`, `S1gvD` in `02_activity/config/candidates/`). Bundle version `activity_v3-bdc142130eb6`, built 2026-12-15, live since 2026-12-15. | Current |
| `replaced_2026-03/` | The activity models the service ran until 2026-12-15 (the March 2026 fit, one LightGBM model per fuel group and target). The paper compares against them. | Replaced |

## activity_v3

How it predicts (full rules are in `manifest.json`): stage 1 gives a rate per 1,000 people for each density band of a county;
step 2 corrects that rate with a model that sees how far the National Emissions Inventory (NEI) figure for the county sits
from stage 1 (`z`), and the total is rate x people / 1,000. Vehicles use one stage (275 trees). Tree counts: stage 1 158,
miles step 2 175, vehicles 275.

| File | What it is |
|---|---|
| `vmt/stage1.txt` | LightGBM text model, stage 1 of miles (158 trees, features year, state, urban flags, source type, fuel, class, road type, log density) |
| `vmt/model.txt` | LightGBM text model, step 2 of miles (175 trees, a correction on the NEI figure) |
| `vehicles/model.txt` | LightGBM text model for vehicles (275 trees) |
| `vmt/nei_rate.csv`, `vehicles/nei_rate.csv` | NEI 2020 rate per 1,000 people for each county, source type and fuel (and road type for miles); the model's starting figure. Built from `data/reference/VMT_wide.rds` and `VPOP_wide.rds` |
| `county_density_bands.csv` | density bands per county (population share and relative density), from tract data |
| `year_support.csv` | which source type, fuel, class and road type rows exist in each county and year |
| `county_pop_split.csv`, `county_pop_filled.csv` | population for counties with no projection of their own (code changes, edge counties); Census PEP Vintage 2024 where used |
| `manifest.json` | the bundle record: source runs, tree counts, features, rules, and the sha256 and size of every file |

Not published (decision B5): the compiled `.c` kernels (`lgb_*.c`) that the service builds from the text models, and the
script that builds the bundle. The text models give the same numbers. `manifest.json` still lists the `.c` files and their
hashes as a record. `.gitattributes` in this folder stops line-ending conversion, because the files are hashed.

Check the files against the manifest: `Rscript 02_activity/tools/check_published_model.R`.
Training and checking: see `02_activity/README.md` ("Check the published model").

## replaced_2026-03

`vmt/` and `vehicles/` each hold `model_1.txt`, `model_2.txt`, `model_3.txt`, `model_5.txt`, `model_9.txt` (one per fuel type id),
`model_params.json` and `fit_metrics.csv`. `02_activity/04_baselines.R` (baseline B0) scores these on the same grid as the new
candidates. B0 needs the private service code that turns them into predictions, which this repository does not ship, so B0 cannot be
rerun here; its rows on the leaderboard are a record. The model files are published so that the old model itself is not lost.

## Licence

CC BY 4.0 (`LICENSE-DATA`). `nei_rate.csv` and `year_support.csv` derive from the EPA National Emissions Inventory (US public domain).
