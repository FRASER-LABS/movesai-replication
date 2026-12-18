# Interval design: the evidence (card 170, data half)

Generated 2026-10-02T22:30:26Z by `results/interval_design.py`. Every number below is in `results/data/interval_design.json` with its source. Runtime 20 s.

## Held-out rows

Reproduction: **exact**. Training table 29,918,081 rows, 0 with nulls; seed 42, ratio 0.8; n_val 5,983,617 (expected 5,983,617); fingerprint `0b570c8c5e33eec1` (expected `0b570c8c5e33eec1`).

Samples (seed 20261002): (a) 20,000 held-out rows per pollutant, 2,000 per MOVES-size decile; (b) 300 county-years (28,838 held-out rows; 61,639 of 61,639 county-years had at least 50 held-out rows); (c) 5,000 row pairs, same key in two consecutive held-out years (gaps: {1: 966, 2: 761, 3: 605, 4: 478, 5: 378, 6: 337, 7: 223, 8: 192, 9: 152, 10: 134, 11: 126, 12: 71, 13: 64, 14: 74, 15: 54, 16: 57, 17: 34, 18: 38, 19: 33, 20: 26, 21: 18, 22: 19, 23: 16, 24: 12, 25: 11, 26: 10, 27: 11, 28: 6, 29: 7, 30: 8, 31: 9, 32: 8, 33: 8, 34: 6, 35: 7, 36: 9, 37: 5, 39: 4, 40: 4, 41: 9, 42: 1, 43: 1, 44: 2, 45: 3, 46: 1, 48: 1, 56: 1}); (d) 1,000 draws.

Design pairs for rho: CO2e 5,000 of 2,638,215, NOx 5,000 of 458,178, PM2.5 exhaust 5,000 of 37,266 pairs with both MOVES values >= 1.0 US ton.

Three candidate row errors: **flat** = API `se` (group held-out RMSE); **rate** = API `se_rate_scaled` (group rate RMSE x row miles; the API returns NA where the group has no rate RMSE, counted here as 0); **hybrid** = rate where defined and miles > 0, else flat.

## (a) Row coverage of prediction +/- 1.96 se (target 0.95)

Rounding-aware coverage widens each interval by 0.05 US ton, because the training table stores MOVES to 0.1 US ton.

| Pollutant | flat | rate (NA->0) | rate, where defined | hybrid | flat, rounding-aware | hybrid, rounding-aware | share rate NA | share MOVES = 0 |
|---|---|---|---|---|---|---|---|---|
| CO2e | 0.984 | 0.787 | 0.930 | 0.958 | 0.985 | 0.992 | 0.195 | 0.302 |
| NOx | 0.988 | 0.772 | 0.906 | 0.941 | 0.993 | 0.998 | 0.197 | 0.674 |
| PM2.5 exhaust | 0.947 | 0.771 | 0.887 | 0.917 | 0.996 | 0.999 | 0.201 | 0.915 |

By MOVES-size decile: coverage flat / hybrid (rounding-aware flat / hybrid); median MOVES; median |error|/prediction. Ties at zero are split at random across the lower deciles.

| Decile | CO2e | NOx | PM2.5 exhaust |
|---|---|---|---|
| 1 | 1.00 / 0.92 (1.00 / 1.00); 0; 1 | 1.00 / 0.94 (1.00 / 1.00); 0; 1 | 0.95 / 0.92 (1.00 / 1.00); 0; 1 |
| 2 | 1.00 / 0.91 (1.00 / 1.00); 0; 1 | 1.00 / 0.92 (1.00 / 1.00); 0; 1 | 0.96 / 0.91 (1.00 / 1.00); 0; 1 |
| 3 | 1.00 / 0.90 (1.00 / 1.00); 0; 1 | 1.00 / 0.93 (1.00 / 1.00); 0; 1 | 0.96 / 0.92 (1.00 / 1.00); 0; 1 |
| 4 | 1.00 / 0.94 (1.00 / 1.00); 0.2; 0.19 | 1.00 / 0.93 (1.00 / 1.00); 0; 1 | 0.95 / 0.92 (1.00 / 1.00); 0; 1 |
| 5 | 1.00 / 0.99 (1.00 / 0.99); 2.1; 0.049 | 1.00 / 0.93 (1.00 / 1.00); 0; 1 | 0.96 / 0.92 (1.00 / 1.00); 0; 1 |
| 6 | 1.00 / 0.99 (1.00 / 1.00); 8.3; 0.029 | 1.00 / 0.91 (1.00 / 1.00); 0; 1 | 0.96 / 0.92 (1.00 / 1.00); 0; 1 |
| 7 | 0.99 / 0.99 (0.99 / 0.99); 27; 0.019 | 0.99 / 0.92 (1.00 / 1.00); 0; 1 | 0.94 / 0.91 (1.00 / 1.00); 0; 1 |
| 8 | 0.99 / 0.99 (0.99 / 0.99); 79; 0.016 | 0.97 / 0.95 (1.00 / 1.00); 0.1; 0.23 | 0.95 / 0.91 (1.00 / 1.00); 0; 1 |
| 9 | 0.96 / 0.97 (0.96 / 0.98); 264.5; 0.011 | 0.98 / 0.99 (0.99 / 0.99); 0.6; 0.07 | 0.96 / 0.92 (1.00 / 1.00); 0; 1 |
| 10 | 0.92 / 0.98 (0.92 / 0.98); 1,959; 0.0052 | 0.94 / 0.99 (0.95 / 0.99); 4.8; 0.026 | 0.87 / 0.92 (0.96 / 0.99); 0.1; 0.19 |

## (b) Coverage of 95% intervals on county-year pseudo-totals

Coverage, rounding-aware coverage in brackets, then median full width as a share of the total.

| Pollutant | Row error | independent | group shared | fully shared | median abs rel error of total |
|---|---|---|---|---|---|
| CO2e | se_flat | 0.983 (0.983); 0.19 | 0.983 (0.983); 0.2 | 0.993 (0.993); 0.492 | 0.00336 |
| CO2e | se_rate_scaled | 0.970 (0.970); 0.101 | 0.970 (0.970); 0.102 | 0.993 (0.993); 0.218 | 0.00336 |
| CO2e | se_hybrid | 1.000 (1.000); 0.235 | 1.000 (1.000); 0.238 | 1.000 (1.000); 0.55 | 0.00336 |
| NOx | se_flat | 0.977 (0.977); 1.12 | 0.980 (0.980); 1.14 | 0.990 (0.990); 3.48 | 0.0165 |
| NOx | se_rate_scaled | 0.990 (0.990); 0.879 | 0.990 (0.990); 0.884 | 0.997 (0.997); 1.75 | 0.0165 |
| NOx | se_hybrid | 0.997 (0.997); 1.65 | 0.997 (0.997); 1.78 | 1.000 (1.000); 4.1 | 0.0165 |
| PM2.5 exhaust | se_flat | 0.963 (0.975); 1.12 | 0.975 (0.975); 1.27 | 0.992 (0.992); 4.9 | 0.0622 |
| PM2.5 exhaust | se_rate_scaled | 0.975 (1.000); 1.72 | 0.979 (1.000); 1.73 | 1.000 (1.000); 3.44 | 0.0622 |
| PM2.5 exhaust | se_hybrid | 1.000 (1.000); 2.29 | 1.000 (1.000); 2.42 | 1.000 (1.000); 5.8 | 0.0622 |

300 / 300 / 243 totals (CO2e / NOx / PM2.5; county-years with a positive MOVES total), median 95 held-out rows each.

## (c) Correlation of a row's errors in two held-out years

| Pollutant | rho (design) | Spearman | gap <= 5 y | gap > 5 y | raw error | error / hybrid se | general sample, MOVES > 0 | n design pairs | median gap (y) |
|---|---|---|---|---|---|---|---|---|---|
| CO2e | 0.827 | 0.695 | 0.909 | 0.694 | 0.411 | 0.622 | 0.785 | 5,000 | 4 |
| NOx | 0.669 | 0.559 | 0.778 | 0.414 | 0.507 | 0.536 | 0.567 | 5,000 | 3 |
| PM2.5 exhaust | 0.534 | 0.453 | 0.645 | 0.195 | 0.507 | 0.487 | 0.560 | 5,000 | 3 |

rho (design) = Pearson correlation of relative errors (pred/MOVES - 1), winsorized at 1%/99%, on pairs of the same row (geoid, sourcetype, fueltype, regclass, roadtype) in two consecutive held-out years, both MOVES values >= 1.0 US tons.

## (d) Scenario changes: today vs row-level intervals (US tons)

Row-level columns are simulated 2.5th-97.5th percentiles (1,000 draws); the closed form agrees (JSON). rho = measured value from (c). Change recomputed through the API on the rows 12_scenarios_api.R builds; today's estimate in brackets.

| Scenario | Pollutant | Change (today) | Today's 95% | hybrid, indep, rho meas. | hybrid, group, rho meas. | hybrid, indep, rho=0 | hybrid, indep, rho=1 | flat, indep, rho meas. | flat, group, rho meas. | prop, indep, rho meas. | prop, indep, rho=1 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Texas cars -5% | CO2e | -81,186 (-81,186) | [-86,854, -75,518] | [-83,480, -79,177] | [-85,748, -76,651] | [-86,353, -75,968] | [-81,388, -81,004] | [-84,529, -78,126] | [-88,500, -73,785] | [-83,317, -79,062] | [-81,379, -80,995] |
| Texas cars -10% | CO2e | -162,372 (-162,372) | [-168,039, -156,704] | [-164,621, -160,234] | [-167,252, -157,522] | [-167,322, -157,412] | [-162,749, -161,991] | [-165,777, -159,151] | [-169,704, -154,967] | [-164,534, -160,405] | [-162,766, -162,010] |
| Texas cars -5% | NOx | -23.3 (-23.3) | [-75.6, 29] | [-69.3, 21.7] | [-125.5, 79.5] | [-99.6, 60.9] | [-26.1, -20.2] | [-66, 17.2] | [-111.8, 73.8] | [-67.5, 24.7] | [-26.1, -20.6] |
| Texas cars -10% | NOx | -46.7 (-46.7) | [-99, 5.66] | [-91.2, -5.12] | [-155.0, 50.7] | [-127.2, 34.6] | [-52.4, -41.2] | [-90.4, -4.13] | [-131.1, 49.1] | [-91.8, -4.61] | [-52.6, -40.7] |
| Texas cars -5% | PM2.5 exhaust | -0.624 (-0.624) | [-1.5, 0.255] | [-6.02, 4.42] | [-12, 10.5] | [-7.82, 7.12] | [-0.884, -0.342] | [-1.44, 0.27] | [-2.49, 1.26] | [-5.68, 4.13] | [-0.905, -0.351] |
| Texas cars -10% | PM2.5 exhaust | -1.25 (-1.25) | [-2.13, -0.369] | [-6.45, 3.62] | [-12.2, 8.92] | [-8.24, 5.87] | [-1.81, -0.722] | [-2.03, -0.364] | [-3.18, 0.619] | [-6.2, 3.76] | [-1.78, -0.688] |
| Bus 1% | CO2e | -7,128 (-7,128) | [-7,729, -6,528] | [-12,868, -1,226] | [-46,090, 35,368] | [-22,502, 7,663] | [-7,228, -7,034] | [-7,484, -6,791] | [-11,465, -2,777] | [-13,048, -1,043] | [-7,232, -7,025] |
| Bus 5% | CO2e | -35,642 (-35,642) | [-36,243, -35,042] | [-42,180, -30,068] | [-74,554, 5,323] | [-50,626, -21,371] | [-36,170, -35,108] | [-35,968, -35,265] | [-39,959, -31,092] | [-42,003, -29,397] | [-36,204, -35,133] |
| Bus 10% | CO2e | -71,285 (-71,285) | [-71,885, -70,685] | [-77,422, -65,354] | [-108,675, -31,236] | [-84,338, -58,246] | [-72,274, -70,210] | [-71,634, -70,941] | [-75,379, -66,801] | [-77,492, -65,737] | [-72,306, -70,254] |
| Bus 25% | CO2e | -178,212 (-178,212) | [-178,813, -177,612] | [-184,310, -172,167] | [-219,288, -136,283] | [-189,837, -166,244] | [-180,633, -175,696] | [-178,588, -177,862] | [-182,630, -173,981] | [-184,065, -172,682] | [-180,763, -175,685] |
| Bus 50% | CO2e | -356,425 (-356,425) | [-357,025, -355,824] | [-363,083, -349,727] | [-399,871, -311,560] | [-368,658, -345,053] | [-361,789, -350,860] | [-356,769, -356,080] | [-360,649, -352,128] | [-362,882, -350,054] | [-361,941, -351,188] |
| Bus 100% | CO2e | -710,945 (-710,945) | [-711,546, -710,345] | [-721,202, -700,841] | [-780,639, -642,499] | [-721,158, -700,759] | [-720,870, -701,148] | [-711,283, -710,600] | [-715,387, -706,647] | [-720,967, -700,860] | [-721,108, -700,673] |
| Bus 1% | NOx | -17.3 (-17.3) | [-37.6, 3.01] | [-174.6, 140.3] | [-1,047, 973.4] | [-293.7, 260.6] | [-19.1, -15.2] | [-34, -0.616] | [-207.5, 186.6] | [-169.4, 139.8] | [-19.3, -15.4] |
| Bus 5% | NOx | -86.5 (-86.5) | [-106.8, -66.2] | [-240.8, 72.9] | [-1,086, 985.2] | [-344.0, 187.8] | [-95.8, -76.5] | [-103.3, -69.9] | [-280.0, 123.4] | [-245.6, 66] | [-96.4, -77] |
| Bus 10% | NOx | -173.0 (-173.0) | [-193.4, -152.7] | [-326.3, -24.6] | [-1,194, 873.1] | [-432.6, 84.9] | [-192.9, -152.9] | [-189.0, -156.3] | [-373.7, 36.9] | [-326.6, -24.3] | [-192.9, -154.4] |
| Bus 25% | NOx | -432.6 (-432.6) | [-452.9, -412.3] | [-567.0, -286.8] | [-1,386, 527.6] | [-671.2, -196.7] | [-482.0, -384.1] | [-448.5, -416.1] | [-632.5, -233.7] | [-586.3, -288.7] | [-480.0, -383.4] |
| Bus 50% | NOx | -865.2 (-865.2) | [-885.5, -844.9] | [-1,020, -720.8] | [-1,851, 127.2] | [-1,095, -651.7] | [-955.3, -768.0] | [-881.6, -849.5] | [-1,070, -664.6] | [-1,011, -721.1] | [-962.0, -770.4] |
| Bus 100% | NOx | -1,724 (-1,724) | [-1,744, -1,704] | [-1,906, -1,538] | [-2,830, -610.9] | [-1,919, -1,534] | [-1,919, -1,543] | [-1,742, -1,707] | [-1,919, -1,522] | [-1,910, -1,539] | [-1,925, -1,535] |
| Bus 1% | PM2.5 exhaust | -0.276 (-0.276) | [-2.35, 1.8] | [-11.9, 12.5] | [-83.9, 76.9] | [-17.8, 17.3] | [-0.396, -0.147] | [-2.19, 1.72] | [-25.6, 24.6] | [-12.8, 11.8] | [-0.405, -0.139] |
| Bus 5% | PM2.5 exhaust | -1.37 (-1.37) | [-3.45, 0.703] | [-14.3, 10.3] | [-82, 84] | [-19.7, 16.5] | [-2.03, -0.757] | [-3.41, 0.668] | [-28.2, 23.3] | [-13.2, 10.9] | [-1.97, -0.758] |
| Bus 10% | PM2.5 exhaust | -2.75 (-2.75) | [-4.83, -0.673] | [-15.1, 8.6] | [-78.2, 75.8] | [-20.7, 14.1] | [-4.07, -1.47] | [-4.78, -0.823] | [-27.3, 21.5] | [-14.9, 8.8] | [-3.93, -1.62] |
| Bus 25% | PM2.5 exhaust | -6.88 (-6.88) | [-8.96, -4.8] | [-17.2, 3.58] | [-83.6, 64.6] | [-22.4, 10.7] | [-9.92, -3.66] | [-8.91, -4.8] | [-30.5, 18.8] | [-18.2, 4.41] | [-10.1, -3.82] |
| Bus 50% | PM2.5 exhaust | -13.8 (-13.8) | [-15.8, -11.7] | [-24.8, -2.75] | [-89.6, 60.4] | [-27.6, -0.17] | [-20.2, -7.72] | [-15.7, -11.7] | [-38.2, 10.3] | [-24.2, -3.71] | [-20, -7.16] |
| Bus 100% | PM2.5 exhaust | -25.6 (-25.6) | [-27.7, -23.5] | [-37.8, -13.2] | [-103.2, 50.3] | [-37.6, -12.6] | [-37.3, -13.8] | [-27.5, -23.6] | [-51.9, -1.31] | [-38.4, -13.1] | [-38.7, -14.1] |

**prop** = hybrid baseline error, scenario error = baseline error x (scenario prediction / baseline prediction), so each row keeps its relative error; with rho = 1 the interval of a change scales with the change.


The strict rate variant, the fully shared rule, the remaining rho bounds and the closed-form values are in the JSON under `d_scenarios`.

## Caveats

- Pseudo-totals sum the held-out rows of a county-year (about a fifth of its rows), not a full county total.
- rho is measured across years for the same row; a scenario changes miles and vehicles within one year, so rho is a proxy, bounded here by 0 and 1.
- The API returns `se_rate_scaled` = NA for groups without a rate RMSE (mostly rows with no miles); the strict rate variant counts them as 0, the hybrid uses the flat error there.
- The training table stores MOVES emissions to 0.1 US ton, so most small NOx and PM2.5 rows read 0; plain coverage on those rows tests the rounding, not the model. Rounding-aware columns allow for it.
- API calls this run: {'network': 0, 'cache': 150}.
