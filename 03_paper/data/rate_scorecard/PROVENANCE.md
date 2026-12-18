# rate_scorecard/ — vendored source of truth

These files are the verified round-1 rate-model scorecard, vendored read-only so
`results/09_rate_model_validation.R` can regenerate the paper macros from an
auditable source on `main`.

**Origin:** branch `claude/model-lab-2026-07-16`,
`lightGBM_demo/experiments/runs/`:

| file | from run | contents |
|---|---|---|
| `scorecard-full.json` | `rate-family-round1-2026-07-17` | champion / null / RA-tweedie / RA-quantile metrics (full-corpus + screen) |
| `scorecard_range.md` | `rate-family-round1-2026-07-17` | range-normalized scorecard table + heavy-tail honesty note |
| `verify_subsets.json` | `comparator-round1-2026-07-17` | per-fueltype/-sourcetype/-regclass/-roadtype/-ft×st margins (champ vs tweedie vs quantile) |
| `verify_main.json` | `comparator-round1-2026-07-17` | probe-1..5 machine-readable verification |
| `comparator_report.md` | `comparator-round1-2026-07-17` | adversarial verification verdict (prose) |

**Verification:** every headline reproduced from the saved boosters on a fresh
full-val predict to float tolerance; leakage audit clean; split fingerprint
`0b570c8c5e33eec1`. The champion B2 (16/36 broken), `min_pred` (−22,047) and
negative-prediction count (159,923) come from
`lightGBM_demo/experiments/runs/fair-metric-rescore-2026-07-17/rescore.json`
(already on `main`).

**Round-2 refresh:** replace `scorecard-full.json` + `verify_subsets.json` with
the round-2 equivalents (same schema) and re-run `results/09_rate_model_validation.R`.
