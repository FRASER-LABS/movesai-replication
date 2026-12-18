# Data dictionary

Two corpora are deposited in the Zenodo record (DOI 10.5281/zenodo.25367683). Both hold one row per
county, year, vehicle type, fuel type, regulatory class and road type.

## `data1_v3.parquet`: the emissions corpus

29,918,081 rows, 24 columns, 61,639 county-years (1990 to 2060). It is the training and test data of the 11
emissions models. Source: MOVES runs made through the CAT project (https://cat-apps.com), rebuilt at full precision.

| Column | Type | Meaning |
|---|---|---|
| `geoid` | text | County FIPS code (state and county) |
| `year` | integer | Calendar year of the MOVES run |
| `sourcetype` | integer | MOVES source use type: 11 motorcycle, 21 passenger car, 31 passenger truck, 32 light commercial truck, 41 intercity bus, 42 transit bus, 43 school bus, 51 refuse truck, 52 single-unit short-haul truck, 53 single-unit long-haul truck, 54 motor home, 61 combination short-haul truck, 62 combination long-haul truck |
| `fueltype` | integer | MOVES fuel type: 1 gasoline, 2 diesel, 3 compressed natural gas, 5 E-85 ethanol, 9 electricity |
| `regclass` | integer | MOVES regulatory class (10 motorcycle, 20 light-duty, 30 light-duty truck, 40 and 41 bus, 42 transit bus, 46 single-unit truck, 47 combination truck, 48 other heavy-duty) |
| `roadtype` | integer | MOVES road type: 1 off-network (starts, idling, parking, evaporation), 2 rural restricted, 3 rural unrestricted, 4 urban restricted, 5 urban unrestricted |
| `emissions_98` | double | CO2 equivalent, US short tons for the county-year row |
| `emissions_2` | double | Carbon monoxide (CO), US short tons |
| `emissions_3` | double | Oxides of nitrogen (NOx), US short tons |
| `emissions_31` | double | Sulfur dioxide (SO2), US short tons |
| `emissions_33` | double | Nitrogen dioxide (NO2), US short tons |
| `emissions_100` | double | Primary exhaust PM10, US short tons |
| `emissions_106` | double | Brake wear PM10, US short tons |
| `emissions_107` | double | Tire wear PM10, US short tons |
| `emissions_110` | double | Primary exhaust PM2.5, US short tons |
| `emissions_116` | double | Brake wear PM2.5, US short tons |
| `emissions_117` | double | Tire wear PM2.5, US short tons |
| `vehicles` | double | Vehicle population of the class (count). On road type 1 it equals the largest value over the class's road rows, so off-network rows carry the population too |
| `vmt` | double | Vehicle miles travelled in the year (miles); 0 on road type 1 |
| `mpv` | double | Miles per vehicle: the class's road VMT divided by its population; 0 when the population is 0; repeated on every row of the class |
| `precision_dp` | integer | Decimal places of the source values: 6 for 29,881,666 rows, 1 for 36,415 rows (county-years where only the rounded older values survive) |
| `v2_row` | integer | Position of the row in the earlier (rounded) version of the corpus; it keeps the 80/20 split identical to the one the models were trained on |
| `source_policy` | text | Where the county-year came from: `same_order`, `fallback_order`, `any_order_82`, `replaced_partial`, `kept_v2` (names no storage location) |
| `exclude_from_training` | integer | 1 on 94,200 rows (199 county-years) from partial MOVES orders; the trainer drops them from training and scores them separately |

A "class" is one county, year, vehicle type, regulatory class and fuel type. Electric vehicles (`fueltype` 9)
emit nothing for the exhaust pollutants and are forced to zero by the models. The 80/20 split is a seed-42
shuffle of all rows (`01_emissions/make_split.py`); `split_v3_seed42.parquet` stores it as
`row_id, role, exclude` with roles `train` and `test`.

Other files in the record: `corpus_v3_sample_manifest.csv` (the list of the 201 county-years in the trainer's
timing sample; the sample file itself, `corpus_v3_sample.parquet`, was not preserved, and the tree count it
chose depends on the machine's speed anyway) and `gate_s.json` (the check that the rebuilt corpus reproduces the earlier one), `emissions_partB_full.zip`
(the seven untrimmed second-part models).

## `activity_corpus.parquet`: the activity corpus

29,918,106 rows, 8 columns. It is the training data of the activity model (`02_activity/`). Its sha256 is
pinned in `02_activity/README.md` and `MANIFEST.csv`.

| Column | Type | Meaning |
|---|---|---|
| `geoid` | text | County FIPS code |
| `year` | integer | Calendar year |
| `sourcetype`, `fueltype`, `regclass`, `roadtype` | integer | Same MOVES codes as above |
| `vehicles` | double | Vehicle population (count) |
| `vmt` | double | Vehicle miles travelled in the year (miles) |

`activity_splits.zip` holds the county 5-fold splits, the exclusions and the file manifest of the run.
