# Server speed of the live service (generated; do not edit by hand)

Measured: 2026-12-15T18:49:57Z to 2026-12-15T18:54:33Z UTC. Host: https:. Threads: .
Every number is a median of the genuine rows of `speed_v3.csv` (`snapshot_taken == FALSE`); 0 row(s) answered from a stored result or cache are excluded.
Bar: whole-country median under 15 s for each of CO2e, NOx and PM2.5. **FAIL.**

| request | pollutant | n | median ms | min-max ms | bar | ratio to baseline |
|---|---|---|---|---|---|---|
| country | PM2.5 (110) | 5 | 17721 | 16696-19258 | FAIL | 1.17 |
| country | NOx (3) | 5 | 23199 | 22592-23808 | FAIL | 1.11 |
| country | CO2e (98) | 5 | 15833 | 15422-16939 | FAIL | 1.06 |
| county | activity | 1 | 311 | 311-311 |  | 1.25 |
| tracts | activity | 1 | 896 | 896-896 |  | n/a |

Ratio = this run's median / baseline median (verify/activity_v3/speed_legacy/speed_v3.csv); under 1 is faster.
server_ms is the response's own `_timing$total_ms` where the route returns one, else the client wall time (see `speed_v3_meta.csv`, column timing_source).

Failed requests: 0 (HTTP error or the 120 s client timeout; a timeout is counted in the csv at 120000 ms).

Whole-country /activity/predict (snapshot=false, not part of the bar): 20976 ms (n=1, snapshot_taken=FALSE).
