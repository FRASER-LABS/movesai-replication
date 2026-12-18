# data/reference

Small reference tables the activity pipeline (`02_activity/`) reads. Copied byte for byte from the MOVESAI repository
(`app/volume/activity/reference/`, `app/volume/activity/activity_template.csv`, and two files from `data/reference/`).
Licence: CC BY 4.0 for what this project made; the original sources keep their terms (last column).

| File | What it is | Source | Licence |
|---|---|---|---|
| `VMT_wide.rds` | NEI 2020 vehicle miles by county, source type, fuel, class and road type (`vmt_mean`), with years projected for the new Connecticut counties | adapted from EPA NEI 2020 | US public domain (EPA) |
| `VPOP_wide.rds` | the same for vehicle counts (`vehicles_mean`) | adapted from EPA NEI 2020 | US public domain (EPA) |
| `area.rds` | county land area (km2), 2020 and 2022 county boundaries | US Census TIGER/Line via `tigris` | US public domain (Census) |
| `geoids_by_urban_type.rds` | county GEOIDs by urban type (urban, urban cluster, rural) for 2020 and 2022 | US Census urban areas via `tigris` | US public domain (Census) |
| `urban_areas.rds` | older urban-area table; superseded by `geoids_by_urban_type.rds` (its `geoid` is the urban area, not the county); kept as shipped | US Census | US public domain (Census) |
| `projections.rds` | county population projections 1990-2060, before the Connecticut adjustment | adapted from Hauer (2019), Sci. Data 6, 190005, doi:10.1038/sdata.2019.5 | CC BY 4.0, with attribution to Hauer (2019) |
| `projections2.rds` | `projections.rds` plus approximate values for the Connecticut counties created in 2022 (do not sum Connecticut state population from it) | adapted from Hauer (2019), as above | CC BY 4.0, with attribution to Hauer (2019) |
| `activity_template.csv` | the source type, fuel, class and road type combinations the March service models cover | this project | CC BY 4.0 |
| `roadtypedistribution.rds` | MOVES default national road-type split by source type (`translators::inputs$roadtypedistribution`) | EPA MOVES default input database | US public domain (EPA) |
| `2022tractcrosswalk.csv` | Census 2022 to 2020 tract crosswalk, used to re-key the Connecticut tracts to the 2020 counties | US Census | US public domain (Census) |

The last two files are not in the original list of nine; the activity tests (`roadtypedistribution.rds`) and step 02b
(`2022tractcrosswalk.csv`) read them.

For agents: `02_activity/R/functions.R` `input_paths()` lists every reference input and records its sha256 in each run's
`INPUTS.json`; `ref_dir()` is this folder. Tract inputs are in `02_activity/inputs/tract_prototype/`.
Large local-only files (the activity corpus) go in `data/local/`, which git ignores.
