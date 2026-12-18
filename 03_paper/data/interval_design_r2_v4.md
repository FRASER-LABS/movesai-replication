# R2 v4 measured: rate_v2 bundles, v4 bands, road-type-1 rows included (card 228)

Generated 2026-10-05T22:26:51Z by `python results/interval_design.py --r2 --bundle rate_v2`. Every number is in `results/data/interval_design_r2_v4.json`. Runtime 277 s; API calls {'network': 0, 'cache': 14} (cache only).

Bands: CO2e `verify/rate_v2_cloud_2026-10/bands/98/performance.csv` (sha256 c55ca2fa8c2dfd0d); NOx `verify/rate_v2_cloud_2026-10/bands/3/performance.csv` (sha256 230655adde955892); PM2.5 exhaust `verify/rate_v2_cloud_2026-10/bands/110/performance.csv` (sha256 43d7c64ee2b77d78). Band recompute mismatches vs CSV: CO2e {'rate': 0, 'pop': 0, 'zero': 0}, NOx {'rate': 0, 'pop': 0, 'zero': 0}, PM2.5 exhaust {'rate': 0, 'pop': 0, 'zero': 0}.

## Global bands (heldout_cell) and self-check

| Pollutant | q95_abs_rate (t/mile) | q95_abs_rate_pop (t/vehicle) | q95_abs_zero (t) | travel rows covered | per-vehicle rows covered | no-vehicle rows covered (zero band) | no-vehicle rows with 0 miss |
|---|---|---|---|---|---|---|---|
| CO2e | 0.0002234 | 4.482 | 91.34 | 0.9500 | 0.9500 | 0.9964 | 0.9567 |
| NOx | 4.018e-06 | 0.01412 | 0.354 | 0.9500 | 0.9500 | 0.9943 | 0.9568 |
| PM2.5 exhaust | 1.338e-07 | 0.0007331 | 0.01857 | 0.9500 | 0.9500 | 0.9939 | 0.9568 |

## (a) Row coverage, ladder-resolved h

| Pollutant | rows | overall | travel | per-vehicle | no-vehicle | road type 1 | largest decile | largest decile within rt1 | overall, V = 0 strict |
|---|---|---|---|---|---|---|---|---|---|
| CO2e | 5,964,816 | 0.9612 | 0.9602 | 0.9600 | 0.9887 | 0.9614 | 0.9735 | 0.9551 | 0.9600 |
| NOx | 5,964,816 | 0.9610 | 0.9600 | 0.9600 | 0.9866 | 0.9614 | 0.9419 | 0.9348 | 0.9599 |
| PM2.5 exhaust | 5,964,816 | 0.9611 | 0.9603 | 0.9600 | 0.9863 | 0.9614 | 0.9298 | 0.9172 | 0.9601 |

Share of rows per component (share of MOVES total): CO2e 0.772 (0.933), 0.193 (0.067), 0.036 (0.000); NOx 0.772 (0.895), 0.193 (0.105), 0.036 (0.000); PM2.5 exhaust 0.772 (0.860), 0.193 (0.139), 0.036 (0.000) (travel, per-vehicle, no-vehicle).

By MOVES-size decile (coverage):

| Decile | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 0.9997 | 0.9985 | 0.9992 |
| 2 | 0.9997 | 0.9985 | 0.9991 |
| 3 | 0.8969 | 0.9337 | 0.9471 |
| 4 | 0.9313 | 0.9254 | 0.9400 |
| 5 | 0.9471 | 0.9477 | 0.9454 |
| 6 | 0.9630 | 0.9605 | 0.9557 |
| 7 | 0.9669 | 0.9705 | 0.9654 |
| 8 | 0.9662 | 0.9719 | 0.9699 |
| 9 | 0.9674 | 0.9612 | 0.9596 |
| 10 | 0.9735 | 0.9419 | 0.9298 |

By road type (coverage):

| Road type | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 0.9614 | 0.9614 | 0.9614 |
| 2 | 0.9609 | 0.9608 | 0.9609 |
| 3 | 0.9609 | 0.9609 | 0.9608 |
| 4 | 0.9613 | 0.9612 | 0.9613 |
| 5 | 0.9613 | 0.9607 | 0.9613 |

## (b) Two-fold out-of-sample row coverage

| Pollutant | A -> B | B -> A | rt1 A -> B | rt1 B -> A | largest decile A -> B | largest decile B -> A |
|---|---|---|---|---|---|---|
| CO2e | 0.9578 | 0.9580 | 0.9454 | 0.9459 | 0.9732 | 0.9740 |
| NOx | 0.9615 | 0.9613 | 0.9635 | 0.9633 | 0.9432 | 0.9418 |
| PM2.5 exhaust | 0.9620 | 0.9621 | 0.9664 | 0.9669 | 0.9314 | 0.9318 |

## (c) County-year totals, independent pooling, road type 1 included

| Pollutant | totals | coverage | V = 0 strict | roads only | rt1 only (>= 10 rows) | median miss / half-width | median half-width / total | median full width / MOVES total | 2-fold A->B | 2-fold B->A |
|---|---|---|---|---|---|---|---|---|---|---|
| CO2e | 61,421 | 0.9905 | 0.9895 | 0.9937 | 0.9688 (n=61,041) | 0.117 | 4.2% | 8.4% | 0.9945 | 0.9951 |
| NOx | 61,421 | 0.9945 | 0.9941 | 0.9938 | 0.9759 (n=61,041) | 0.037 | 31.5% | 62.8% | 0.9971 | 0.9970 |
| PM2.5 exhaust | 61,411 | 0.9934 | 0.9931 | 0.9945 | 0.9726 (n=61,006) | 0.030 | 55.7% | 111.1% | 0.9970 | 0.9969 |

By total-size decile (coverage):

| Decile | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 0.9793 | 0.9980 | 0.9995 |
| 2 | 0.9886 | 0.9914 | 0.9972 |
| 3 | 0.9912 | 0.9904 | 0.9915 |
| 4 | 0.9920 | 0.9945 | 0.9855 |
| 5 | 0.9940 | 0.9954 | 0.9919 |
| 6 | 0.9922 | 0.9966 | 0.9922 |
| 7 | 0.9932 | 0.9977 | 0.9948 |
| 8 | 0.9925 | 0.9984 | 0.9954 |
| 9 | 0.9925 | 0.9953 | 0.9940 |
| 10 | 0.9894 | 0.9870 | 0.9922 |

## (d) Scenario changes (US tons), rate_v2 + v4 bands vs v3 bands on rate_v1

| Scenario | Pollutant | v3 change | v3 interval | v4 change | of which off-network | v4 interval | v4 % of baseline rows |
|---|---|---|---|---|---|---|---|
| Texas, cars cut 5% | CO2e | -81,186 | [-81,368, -81,004] | -95,909 | -15,074 | [-97,494, -94,324] | -5.00% +/- 0.08% |
| Texas, cars cut 5% | NOx | -23.3 | [-25.2, -21.5] | -43.2 | -19.6 | [-46, -40.4] | -5.00% +/- 0.32% |
| Texas, cars cut 5% | PM2.5 exhaust | -0.624 | [-0.91, -0.338] | -1.55 | -0.9 | [-1.86, -1.23] | -5.00% +/- 1.01% |
| Texas, cars cut 10% | NOx | -46.7 | [-50.4, -42.9] | -86.4 | -39.2 | [-92, -80.8] | -10.00% +/- 0.65% |
| Buses 10% electric | NOx | -173.0 | [-194.7, -151.4] | -229.3 | -53.1 | [-255.7, -202.8] | -10.00% +/- 1.15% |
| Buses 10% electric | PM2.5 exhaust | -2.75 | [-4.1, -1.4] | -4.39 | -0.73 | [-6.68, -2.11] | -10.00% +/- 5.20% |
| Buses 100% electric | CO2e | -710,945 | [-719,362, -702,529] | -779,726 | -73,003 | [-810,483, -748,970] | -100.00% +/- 3.94% |

## Asymmetry (global, signed miss)

| Pollutant | q025_rate | q975_rate | q025_rate_pop | q975_rate_pop | q025_zero | q975_zero |
|---|---|---|---|---|---|---|
| CO2e | -0.0001101 | 0.0002934 | -2.577 | 6.715 | -88.87 | 93.81 |
| NOx | -1.389e-06 | 6.094e-06 | -0.00888 | 0.02053 | -0.3372 | 0.3729 |
| PM2.5 exhaust | -4.33e-08 | 2.644e-07 | -0.0003419 | 0.001315 | -0.01695 | 0.02042 |

## Gate

- Gate 1 (rescore == trainer report): {'98': True, '3': True, '110': True}.
- Rows >= 0.95 overall {'98': True, '3': True, '110': True}; largest decile {'98': True, '3': False, '110': False}.
- Two-fold rows >= 0.94: {'98': True, '3': True, '110': True}.
- County-year totals >= 0.95 (rt1 included): {'98': True, '3': True, '110': True}; with V = 0 strict: {'98': True, '3': True, '110': True}.
- **Gate PASSES.**
