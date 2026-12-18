### Range-normalized scorecard — pollutant 98 (grams (MOVES convention for pollutant 98 = CO2 Equivalent; NOT stated in repo docs — unconfirmed))

y_val (n=5983617): min=0, **max=7.906e+06**, **range=7.906e+06**, mean=1074. Gate = MAE < 5% of range = **395323.5**.

> Honesty note: emissions_98 is extremely heavy-tailed (max 7.91e+06 ≫ mean 1.07e+03), so the range is fixed by one extreme row and **5%-of-range is a trivially easy bar every model clears by 3+ orders of magnitude** (champion MAE 389.8 = 0.0049% of range). **MAE/mean% is the meaningful column.**

| model | scale | raw MAE | MAE% range | MAE/mean% | RMSE | RMSE% range | R² | n_neg | sumΣ | B2 | gate<5%range |
|---|---|---|---|---|---|---|---|---|---|---|---|
| champion (params/98) | pretrained | 389.816 | 0.0049% | 36.28% | 10644.5 | 0.1346% | 0.6181 | 159923 | 1.1033 | broken 16/36 | fail |
| null V3-median (lookup) | untrained | 246.398 | 0.0031% | 22.94% | 4608.5 | 0.0583% | 0.9284 | 0 | 0.9945 | monotonic_by_construction 0/36 | PASS |
| RA-quantile | screen-4M | 58.692 | 0.0007% | 5.46% | 2263.4 | 0.0286% | 0.9827 | 0 | 0.9663 | monotonic 0/36 | PASS |
| RA-lograte | screen-4M | 146.925 | 0.0019% | 13.68% | 3259.0 | 0.0412% | 0.9642 | 0 | 1.0732 | monotonic 0/36 | PASS |
| RA-tweedie | screen-4M | 58.172 | 0.0007% | 5.41% | 1479.0 | 0.0187% | 0.9926 | 0 | 1.0117 | monotonic 0/36 | PASS |
| RA-tweedie | full-corpus | 43.685 | 0.0006% | 4.07% | 1080.0 | 0.0137% | 0.9961 | 0 | 1.0096 | monotonic 0/36 | PASS |
| RA-quantile | full-corpus | 54.345 | 0.0007% | 5.06% | 2234.8 | 0.0283% | 0.9832 | 0 | 0.9645 | monotonic 0/36 | PASS |
