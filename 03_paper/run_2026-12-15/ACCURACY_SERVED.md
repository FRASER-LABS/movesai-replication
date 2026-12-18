# Accuracy of the served activity fit on the 20 tract test counties

These 20 counties are the only counties never seen by the served fit (nor by any model in the project: they were held out of every training split). They are a small, fixed set, so the five-round pooled held-out figures in `FINALS_S1_CAP.md` remain the main held-out accuracy; this file is a check on counties no fold ever touched.

Truth is the activity training table for these counties. Both models are scored on the same rows, those the live model predicts (rows without a live prediction are dropped from both; counts below). Units are the original units: miles per year for miles, vehicles for vehicles. Years: every year these counties have in the corpus after the usual exclusions (miles 2000-2060, vehicles 2000-2060).

Definitions. RMSE and MAE in original units. Range = max - min of the truth in the group (as `activity/trainme.R` defines `y_range`); RMSE % of range = 100 x RMSE / range, MAE % of range likewise. R2 = 1 - SSE / total sum of squares of the truth. bias % = 100 x sum(pred - true) / sum(true). Row grain = one county-year x source type x fuel type x regulatory class x road type (road type for miles only) row of the training table. County-year total grain = the same rows summed within a county-year (per source type in the per-type tables). Median abs % error = median over county-years of 100 x |pred - true| / true.

Rows dropped for lacking a live prediction:

| target | rows | without live | share of true total |
|---|---|---|---|
| vmt | 249592 | 0 | 0.0000 |
| vehicles | 62398 | 0 | 0.0000 |

## Miles (VMT) - overall, row grain

| metric | served new | live |
|---|---|---|
| RMSE | 1.79e+07 | 8.415e+07 |
| MAE | 2.486e+06 | 9.097e+06 |
| range | 3.879e+09 | 3.879e+09 |
| RMSE_pct_of_range | 0.46 | 2.17 |
| MAE_pct_of_range | 0.06 | 0.23 |
| R2 | 0.97 | 0.32 |
| bias_pct | 8.93 | -68.14 |

## Miles (VMT) - overall, county-year total grain

| metric | served new | live |
|---|---|---|
| RMSE | 1.042e+09 | 5.496e+09 |
| MAE | 6.684e+08 | 3.46e+09 |
| range | 2.149e+10 | 2.149e+10 |
| RMSE_pct_of_range | 4.85 | 25.57 |
| MAE_pct_of_range | 3.11 | 16.10 |
| R2 | 0.96 | -0.21 |
| bias_pct | 8.93 | -68.14 |
| median_abs_pct_error | 11.23 | 58.40 |

## Miles (VMT) - by source type, row grain

| source type | n | RMSE served | RMSE live | RMSE pct of range served | RMSE pct of range live | MAE pct of range served | MAE pct of range live | R2 served | R2 live |
|---|---|---|---|---|---|---|---|---|---|
| st11 |  2556 | 2.576e+06 | 4.965e+06 | 7.56 | 14.57 | 4.67 | 8.63 | 0.83 | 0.38 |
| st21 |  9748 | 6.476e+07 | 3.232e+08 | 1.67 | 8.33 | 0.59 | 2.68 | 0.97 | 0.23 |
| st31 | 16372 | 4.761e+07 | 2.114e+08 | 1.81 | 8.02 | 0.58 | 2.16 | 0.96 | 0.27 |
| st32 | 16372 | 8.684e+06 | 2.363e+07 | 1.70 | 4.62 | 0.59 | 1.34 | 0.91 | 0.34 |
| st41 | 24252 | 5.938e+05 | 6.368e+05 | 5.25 | 5.63 | 1.65 | 1.54 | 0.42 | 0.34 |
| st42 | 24252 | 4.557e+05 | 8.475e+05 | 1.84 | 3.42 | 0.67 | 0.97 | 0.81 | 0.36 |
| st43 | 25500 | 5.054e+05 | 6.621e+05 | 3.12 | 4.08 | 0.84 | 1.00 | 0.68 | 0.45 |
| st51 | 20476 | 6.424e+05 | 8.062e+05 | 2.39 | 3.00 | 0.50 | 0.53 | 0.56 | 0.30 |
| st52 | 29932 | 2.768e+06 | 8.896e+06 | 1.78 | 5.73 | 0.82 | 1.95 | 0.91 | 0.11 |
| st53 | 29932 | 3.494e+05 | 6.553e+05 | 2.26 | 4.23 | 0.83 | 1.46 | 0.81 | 0.33 |
| st54 | 21816 | 9.812e+05 | 1.799e+06 | 1.89 | 3.46 | 0.41 | 0.50 | 0.73 | 0.09 |
| st61 | 16436 | 2.912e+06 | 5.621e+06 | 2.63 | 5.08 | 0.71 | 1.22 | 0.83 | 0.36 |
| st62 | 11948 | 5.29e+06 | 2.137e+07 | 2.13 | 8.60 | 0.70 | 2.14 | 0.95 | 0.14 |

## Miles (VMT) - by source type, county-year total grain

| source type | n | RMSE served | RMSE live | RMSE pct of range served | RMSE pct of range live | MAE pct of range served | MAE pct of range live | R2 served | R2 live | median abs pct error served | median abs pct error live |
|---|---|---|---|---|---|---|---|---|---|---|---|
| st11 | 639 | 8.938e+06 | 1.483e+07 | 11.85 | 19.65 | 8.37 | 14.65 | 0.77 | 0.38 | 22.42 | 41.46 |
| st21 | 639 | 4.649e+08 | 2.449e+09 | 5.14 | 27.06 | 3.30 | 17.14 | 0.96 | -0.25 | 12.89 | 59.48 |
| st31 | 639 | 5.471e+08 | 2.321e+09 | 6.05 | 25.66 | 4.04 | 15.87 | 0.93 | -0.21 | 16.21 | 55.46 |
| st32 | 639 | 1.097e+08 | 2.954e+08 | 6.25 | 16.83 | 3.93 | 9.53 | 0.86 | -0.02 | 22.18 | 55.29 |
| st41 | 639 | 1.068e+07 | 1.228e+07 | 19.44 | 22.37 | 11.98 | 11.40 | 0.26 | 0.02 | 60.55 | 60.68 |
| st42 | 639 | 8.526e+06 | 1.574e+07 | 10.71 | 19.76 | 6.79 | 10.40 | 0.71 | 0.00 | 38.30 | 43.73 |
| st43 | 639 | 7.899e+06 | 1.052e+07 | 10.99 | 14.64 | 6.50 | 8.31 | 0.52 | 0.15 | 35.58 | 49.22 |
| st51 | 639 | 8.987e+06 | 1.159e+07 | 8.55 | 11.03 | 3.97 | 3.99 | 0.50 | 0.17 | 46.41 | 62.57 |
| st52 | 639 | 8.179e+07 | 2.476e+08 | 7.27 | 22.01 | 4.88 | 12.40 | 0.87 | -0.19 | 30.34 | 63.86 |
| st53 | 639 | 7.039e+06 | 1.707e+07 | 6.45 | 15.65 | 4.23 | 8.62 | 0.86 | 0.15 | 32.19 | 58.52 |
| st54 | 639 | 1.939e+07 | 3.368e+07 | 6.59 | 11.46 | 2.37 | 2.91 | 0.70 | 0.10 | 43.16 | 58.93 |
| st61 | 639 | 3.147e+07 | 6.915e+07 | 7.59 | 16.68 | 4.30 | 7.77 | 0.82 | 0.14 | 26.55 | 52.95 |
| st62 | 639 | 3.91e+07 | 2.086e+08 | 4.66 | 24.88 | 3.04 | 11.43 | 0.96 | -0.09 | 29.69 | 66.42 |

## Vehicles - overall, row grain

| metric | served new | live |
|---|---|---|
| RMSE | 7060 | 2.733e+04 |
| MAE | 862 | 2803 |
| range | 9.343e+05 | 9.343e+05 |
| RMSE_pct_of_range | 0.76 | 2.93 |
| MAE_pct_of_range | 0.09 | 0.30 |
| R2 | 0.97 | 0.59 |
| bias_pct | 5.26 | -42.34 |

## Vehicles - overall, county-year total grain

| metric | served new | live |
|---|---|---|
| RMSE | 1.186e+05 | 4.784e+05 |
| MAE | 6.545e+04 | 2.468e+05 |
| range | 2.447e+06 | 2.447e+06 |
| RMSE_pct_of_range | 4.85 | 19.55 |
| MAE_pct_of_range | 2.68 | 10.09 |
| R2 | 0.96 | 0.31 |
| bias_pct | 5.26 | -42.34 |
| median_abs_pct_error | 8.47 | 21.94 |

## Vehicles - by source type, row grain

| source type | n | RMSE served | RMSE live | RMSE pct of range served | RMSE pct of range live | MAE pct of range served | MAE pct of range live | R2 served | R2 live |
|---|---|---|---|---|---|---|---|---|---|
| st11 |  639 | 3409 | 3600 | 6.29 | 6.64 | 3.70 | 4.06 | 0.92 | 0.91 |
| st21 | 2437 | 1.598e+04 | 8.906e+04 | 1.77 | 9.88 | 0.67 | 2.99 | 0.98 | 0.51 |
| st31 | 4093 | 2.448e+04 | 8.117e+04 | 2.62 | 8.69 | 0.79 | 2.29 | 0.96 | 0.56 |
| st32 | 4093 | 2446 | 6503 | 2.65 | 7.05 | 1.07 | 2.47 | 0.95 | 0.62 |
| st41 | 6063 | 106.8 | 300 | 2.67 | 7.50 | 0.92 | 1.92 | 0.92 | 0.37 |
| st42 | 6063 | 88.49 | 158.6 | 2.06 | 3.68 | 0.67 | 0.89 | 0.82 | 0.41 |
| st43 | 6375 | 123.3 | 221.4 | 2.94 | 5.27 | 0.83 | 1.38 | 0.90 | 0.68 |
| st51 | 5119 | 29.86 | 28.74 | 3.67 | 3.53 | 1.17 | 1.16 | 0.71 | 0.74 |
| st52 | 7483 | 588.2 | 4022 | 0.84 | 5.77 | 0.38 | 1.49 | 0.98 | 0.25 |
| st53 | 7483 | 37.85 | 81.57 | 3.00 | 6.47 | 1.38 | 2.45 | 0.88 | 0.44 |
| st54 | 5454 | 198.8 | 461.7 | 2.77 | 6.43 | 0.82 | 1.91 | 0.90 | 0.45 |
| st61 | 4109 | 125.9 | 469.3 | 0.85 | 3.17 | 0.29 | 0.64 | 0.96 | 0.50 |
| st62 | 2987 | 170.3 | 778 | 1.08 | 4.93 | 0.31 | 1.02 | 0.97 | 0.37 |

## Vehicles - by source type, county-year total grain

| source type | n | RMSE served | RMSE live | RMSE pct of range served | RMSE pct of range live | MAE pct of range served | MAE pct of range live | R2 served | R2 live | median abs pct error served | median abs pct error live |
|---|---|---|---|---|---|---|---|---|---|---|---|
| st11 | 639 | 3409 | 3600 | 6.29 | 6.64 | 3.70 | 4.06 | 0.92 | 0.91 | 15.46 | 21.35 |
| st21 | 639 | 3.62e+04 | 1.881e+05 | 3.98 | 20.65 | 2.42 | 11.05 | 0.97 | 0.21 | 8.05 | 34.16 |
| st31 | 639 | 8.409e+04 | 2.645e+05 | 5.57 | 17.53 | 3.01 | 8.98 | 0.93 | 0.34 | 11.59 | 35.84 |
| st32 | 639 | 8841 | 2.437e+04 | 6.07 | 16.72 | 3.92 | 9.73 | 0.93 | 0.44 | 19.46 | 48.69 |
| st41 | 639 | 515.7 | 1640 | 5.87 | 18.66 | 3.24 | 8.13 | 0.92 | 0.18 | 30.80 | 60.38 |
| st42 | 639 | 478.4 | 767.4 | 6.65 | 10.66 | 3.33 | 4.26 | 0.70 | 0.24 | 38.81 | 44.04 |
| st43 | 639 | 486.1 | 859.9 | 6.81 | 12.05 | 3.97 | 6.91 | 0.85 | 0.54 | 18.05 | 32.81 |
| st51 | 639 | 108.6 | 101.6 | 9.82 | 9.19 | 6.17 | 5.85 | 0.60 | 0.65 | 44.29 | 38.64 |
| st52 | 639 | 3685 | 2.898e+04 | 2.11 | 16.56 | 1.22 | 6.79 | 0.99 | 0.16 | 13.73 | 42.69 |
| st53 | 639 | 242.7 | 597.2 | 6.42 | 15.80 | 4.36 | 8.75 | 0.89 | 0.32 | 28.31 | 53.97 |
| st54 | 639 | 1209 | 2741 | 6.40 | 14.51 | 2.20 | 5.80 | 0.89 | 0.44 | 18.03 | 37.79 |
| st61 | 639 | 397 | 1494 | 2.19 | 8.24 | 1.29 | 3.21 | 0.95 | 0.36 | 22.54 | 35.74 |
| st62 | 639 | 381.4 | 1841 | 2.37 | 11.44 | 1.24 | 4.51 | 0.97 | 0.22 | 24.88 | 36.37 |

---
Provenance: generated by `verify/activity_v3/accuracy_served.R`; numbers in `accuracy_served.csv`. Served runs per `replication/activity/runs/light/finalists.json` key `served` (fold-1 capped Strategy 1 variant B fit; the all-county refit did not run). Served trees: stage 1 158, miles 175, vehicles 275. Run ids: dcc264c5f488, 2e27f741b23b, 0be8f4e57dbd.
