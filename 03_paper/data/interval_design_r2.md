# R2 measured: split-conformal bands on the held-out split (card 201)

Generated 2026-10-03T04:10:47Z by `python results/interval_design.py --r2`. Every number is in `results/data/interval_design_r2.json`. Runtime 280 s; API calls {'network': 0, 'cache': 103} (cache only).

Bands: CO2e `verify/perf_regen_2026-10-02/98/performance.csv` (sha256 f6bcd02557e64203); NOx `verify/perf_regen_2026-10-02/3/performance.csv` (sha256 1d5c2b13b7b192a3); PM2.5 exhaust `verify/perf_regen_2026-10-02/110/performance.csv` (sha256 5fabf54f7452416d). Recomputing the bands from the held-out predictions reproduces the CSVs: mismatches CO2e 0, NOx 0, PM2.5 exhaust 0.

## (a) Row coverage, ladder-resolved h (all held-out rows)

| Pollutant | rows | overall | vmt > 0 | vmt = 0 | largest decile | share rows vmt = 0 |
|---|---|---|---|---|---|---|
| CO2e | 5,983,617 | 0.9609 | 0.9595 | 0.9654 | 0.9536 | 0.232 |
| NOx | 5,983,617 | 0.9613 | 0.9602 | 0.9651 | 0.9563 | 0.232 |
| PM2.5 exhaust | 5,983,617 | 0.9623 | 0.9617 | 0.9642 | 0.9162 | 0.232 |

By MOVES-size decile (coverage):

| Decile | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 0.9500 | 0.9639 | 0.9672 |
| 2 | 0.9504 | 0.9635 | 0.9673 |
| 3 | 0.9493 | 0.9640 | 0.9673 |
| 4 | 0.9360 | 0.9637 | 0.9673 |
| 5 | 0.9766 | 0.9637 | 0.9678 |
| 6 | 0.9822 | 0.9638 | 0.9672 |
| 7 | 0.9779 | 0.9552 | 0.9674 |
| 8 | 0.9715 | 0.9446 | 0.9677 |
| 9 | 0.9612 | 0.9747 | 0.9673 |
| 10 | 0.9536 | 0.9563 | 0.9162 |

Share of rows by ladder rung used (coverage on those rows):

| Rung | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| fueltype_x_sourcetype_x_roadtype | 0.962 (0.9595) | 0.962 (0.9599) | 0.962 (0.9611) |
| fueltype_x_sourcetype | 0.037 (0.9964) | 0.037 (0.9968) | 0.037 (0.9906) |
| sourcetype | 0.001 (1.0000) | 0.001 (1.0000) | 0.001 (1.0000) |
| fueltype | 0.000 | 0.000 | 0.000 |
| heldout_cell | 0.000 | 0.000 | 0.000 |

## (b) Two-fold out-of-sample row coverage (A5)

| Pollutant | A -> B | B -> A | A -> B largest decile | B -> A largest decile |
|---|---|---|---|---|
| CO2e | 0.9618 | 0.9616 | 0.9517 | 0.9514 |
| NOx | 0.9619 | 0.9619 | 0.9543 | 0.9542 |
| PM2.5 exhaust | 0.9637 | 0.9636 | 0.9147 | 0.9145 |

## (c) County-year totals, independent pooling

| Pollutant | totals | coverage | median miss / half-width | median half-width / total | median full width / MOVES total | RMSE hybrid full width (note) | 2-fold A->B | 2-fold B->A |
|---|---|---|---|---|---|---|---|---|
| CO2e | 61,616 | 0.9916 | 0.049 | 7.2% | 14.3% | 23.5% | 0.9917 (n=27,363) | 0.9891 (n=27,601) |
| NOx | 61,567 | 0.9982 | 0.022 | 73.7% | 146.8% | 164.8% | 0.9976 (n=27,289) | 0.9984 (n=27,518) |
| PM2.5 exhaust | 49,021 | 0.9983 | 0.040 | 119.2% | 264.7% | 228.6% | 0.9991 (n=17,980) | 0.9983 (n=18,168) |

By total-size decile (coverage):

| Decile | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 0.9995 | 1.0000 | 0.9969 |
| 2 | 0.9998 | 0.9998 | 0.9976 |
| 3 | 0.9994 | 1.0000 | 0.9976 |
| 4 | 0.9990 | 0.9998 | 0.9971 |
| 5 | 0.9989 | 0.9997 | 0.9990 |
| 6 | 0.9984 | 0.9998 | 0.9984 |
| 7 | 0.9959 | 0.9994 | 0.9996 |
| 8 | 0.9927 | 0.9981 | 0.9994 |
| 9 | 0.9812 | 0.9953 | 0.9996 |
| 10 | 0.9516 | 0.9901 | 0.9982 |

## (d) Scenario changes (US tons)

| Scenario | Pollutant | Change | Today | RMSE version (note) | R2 | R2 percent of baseline rows | R2 percent of reference total |
|---|---|---|---|---|---|---|---|
| Texas, cars cut 5% | CO2e | -81,186 | [-86,854, -75,518] | [-81,379, -80,995] | [-81,368, -81,004] | -5.00% +/- 0.01% | -1.445% +/- 0.003% |
| Texas, cars cut 5% | NOx | -23.3 | [-75.6, 29] | [-26.1, -20.6] | [-25.2, -21.5] | -5.00% +/- 0.40% | -0.544% +/- 0.044% |
| Texas, cars cut 5% | PM2.5 exhaust | -0.624 | [-1.5, 0.255] | [-0.905, -0.351] | [-0.91, -0.338] | -5.00% +/- 2.29% | -0.774% +/- 0.354% |
| Texas, cars cut 10% | NOx | -46.7 | [-99, 5.66] | [-52.6, -40.7] | [-50.4, -42.9] | -10.00% +/- 0.80% | -1.088% +/- 0.088% |
| Buses 10% electric | NOx | -173.0 | [-193.4, -152.7] | [-192.9, -154.4] | [-194.7, -151.4] | -10.00% +/- 1.25% | -0.400% +/- 0.050% |
| Buses 10% electric | PM2.5 exhaust | -2.75 | [-4.83, -0.673] | [-3.93, -1.62] | [-4.1, -1.4] | -9.99% +/- 4.91% | -0.344% +/- 0.169% |
| Buses 100% electric | CO2e | -710,945 | [-711,546, -710,345] | [-721,108, -700,673] | [-719,362, -702,529] | -99.73% +/- 1.18% | -1.304% +/- 0.015% |

## (e) Width, R2 vs 1.96 x RMSE hybrid (served se, card-170 samples)

| Pollutant | rows: median ratio | vmt > 0 | vmt = 0 | largest decile | county-year totals: median ratio |
|---|---|---|---|---|---|
| CO2e | 0.824 | 0.877 | 0.527 | 0.824 | 0.525 |
| NOx | 1.086 | 1.134 | 0.378 | 0.900 | 0.996 |
| PM2.5 exhaust | 1.058 | 1.114 | 0.412 | 1.152 | 1.175 |

## Asymmetry (global row, signed miss y - yhat)

| Pollutant | q025_rate | q975_rate | q95_abs_rate | q025_zero | q975_zero | q95_abs_zero |
|---|---|---|---|---|---|---|
| CO2e | -0.001447 | 0.0003022 | 0.001179 | -75.81 | 111.8 | 91.6 |
| NOx | -8.088e-06 | 2.086e-06 | 6.228e-06 | -0.4489 | 0.6514 | 0.5368 |
| PM2.5 exhaust | -4.033e-07 | 4.694e-08 | 2.796e-07 | -0.02317 | 0.04883 | 0.03306 |

## Gate (plan 5)

- By construction: rows >= 0.95 overall {'98': True, '3': True, '110': True}, largest decile {'98': True, '3': True, '110': False}.
- Two-fold rows >= 0.94: {'98': True, '3': True, '110': True}.
- County-year totals >= 0.95: {'98': True, '3': True, '110': True}.
- **Gate PASSES.**
