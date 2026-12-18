# Models

Trained MOVESAI models, licensed CC BY 4.0 (see `LICENSE-DATA`). Hashes are in each emissions
`manifest.json`; `python tests/test_manifest.py` checks them.

- `emissions/<id>/rate_v2/`: the emissions model for one pollutant (this folder).
- `activity/`: the default-activity model (vehicles and vehicle-miles when a user supplies none).
  Its own README is written separately; see `models/activity/README.md`.

## Pollutants

Pollutant ids are MOVES pollutant codes (names as in `results/00_setup.R` of the source repo).

| id  | Pollutant | Source label | Part A trees | Part B trees |
|----:|---|---|---:|---:|
| 98  | CO2 equivalent (CO2e) | CO2e | 50 | 50 |
| 3   | Oxides of nitrogen (NOx) | NOx | 100 | 200 |
| 110 | Primary exhaust PM2.5 | PM2.5 exhaust | 50 | 50 |
| 2   | Carbon monoxide (CO) | CO | 100 | 100 |
| 31  | Sulfur dioxide (SO2) | SO2 | 50 | 50 |
| 33  | Nitrogen dioxide (NO2) | NO2 | 100 | 200 |
| 100 | Primary exhaust PM10 | PM10 exhaust | 50 | 50 |
| 106 | Brake wear PM10 | PM10 brakewear | 50 | none |
| 107 | Tire wear PM10 | PM10 tirewear | 50 | none |
| 116 | Brake wear PM2.5 | PM2.5 brakewear | 50 | none |
| 117 | Tire wear PM2.5 | PM2.5 tirewear | 50 | none |

Tree counts are the `file_contains_trees` values in each manifest. That file has 29 files:
11 `partA.txt`, 7 `partB.txt` and 11 `manifest.json`.

## What the two parts predict

Each emissions model is two LightGBM boosters with a Tweedie loss (variance power 1.1, identity
link, categorical smoothing 1.0). Inputs: `geoid, year, sourcetype, fueltype, regclass, roadtype`.
The structure follows Methods, "The rate model" (paper `sections/methods.tex`).

**Part A (`partA.txt`)** predicts an emission rate per mile for records with travel, trained with
VMT as the weight. Predicted emissions for one record are

    yhat = VMT * max(0, rhat)

where `rhat` is the predicted rate. The rate never depends on VMT itself, and the floor at zero
means no prediction is negative.

**Part B (`partB.txt`)** covers off-network records (MOVES road type 1: starts, idling, evaporation)
and any other record with no travel. It predicts a rate per vehicle, trained on rows with
`vmt == 0 and vehicles > 0` and weighted by vehicle count. Predicted emissions are

    yhat = V * max(0, rhat_B)

where `V` is the vehicle count and `rhat_B` the predicted per-vehicle rate. The four wear
pollutants (106, 107, 116, 117) have no Part B: they need travel, so their manifest records
`constant_zero` and off-network emissions are zero.

Routing is `vmt > 0` to Part A, `vmt == 0` to Part B. Electric vehicles are set to zero for
tailpipe pollutants and stay in the model for wear pollutants (Methods).

Training recipe, split (seed 42, fingerprint `0b570c8c5e33eec1`) and gates are in `01_emissions/`.
Each manifest also records the source run path from the training machine; those are recorded
values, not paths in this repository.
