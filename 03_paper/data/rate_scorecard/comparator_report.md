# Comparator — Round 1 verification verdict + Round 2 design (pollutant 98 / CO2e)

**Date:** 2026-07-17 · **Role:** adversarial comparator · **Split fp:** `0b570c8c5e33eec1` (verified before any scoring)
**Subject:** round-1 rate-family winner `2026-07-17-RA-tweedie-full-98` (claimed 9× MAE win)
**Env:** python 3.12.10, lightgbm 4.6.0, pandas 2.3.3, numpy 2.3.5, sklearn 1.8.0 (matches the night's runs)
**Scripts:** `verify_main.py` (probes 1–5, single parser load), `verify_hardsplit.py` (probe 2c). Machine-readable: `verify_main.json`, `verify_hardsplit.json`.

---

## VERDICT: **VERIFIED — the 9× MAE win is real on the fixed split**, with one honest caveat about what that split measures.

Every claimed number reproduced from the **saved boosters** on a fresh full-val
predict, to float tolerance. The champion baseline reproduced exactly too. The
improvement is a genuine consequence of the two-part **rate reparametrization**
(predict emissions/VMT from the categorical cell, multiply back by the known VMT
input) — not a metric bug, not a leak of validation targets, and not exact-key
memorization. The nuance the reader must hold: the fixed 80/20 split is a **random
row-level split**, so the headline measures **interpolation within seen
(geoid, year) strata**. The hard-split probe (2c) shows this generalizes cleanly to
unseen counties and degrades gracefully (still 4× better than champion) on unseen
years — and neither regime even occurs in production, where all counties and years
are enumerated in the corpus.

| model | MAE | RMSE | R² | n_neg | Σŷ/Σy | reproduced? |
|---|---|---|---|---|---|---|
| **RA-tweedie-full (winner)** | **43.68488** | 1079.973 | 0.99607 | 0 | 1.00956 | reproduced exact |
| champion (`app/volume/params/98`) | 389.81623 | 10644.539 | 0.61813 | 159 923 | 1.10333 | reproduced exact |
| null V3-median (driver reference) | 246.398 | 4608.5 | 0.92842 | 0 | 0.99447 | reproduced exact |

MAE improvement **389.816 → 43.685 = 8.92×** vs champion; **5.64×** vs the best untrained null. **Confirmed, not inflated.**

**Subset-quality gate (Tim mandate) — PASS.** Across fueltype / sourcetype / regclass /
roadtype / fueltype×sourcetype, the winner regresses **zero non-electric subsets**. Every
flagged regression is **fueltype-9 (electric, CO2e ≡ 0)**, where the champion emits exact 0
(MAE 0.000) and the rate model emits a **sub-gram epsilon** (≤ 0.286 g). On **every**
non-electric subset the winner improves MAE by **84–93%**, and it turns the champion's
**negative R²** on roadtype 1 (−0.068) into 0.986. Round-2 **E3** (ft9 rate ≡ 0 hard-code)
removes even the electric epsilons. See Probe 6.

---

## Probe 1 — Metric reproduction from saved `models/` — VERIFIED
Loaded `model_partA.txt` + `model_partB.txt` via `lgb.Booster(model_file=…)`, rebuilt
the two-part reconstruction (`vmt>0 → vmt·max(0,r̂)`, `vmt==0 → max(0,ĝ)`) on the full
5,983,617-row val split. Matched `benchmark.json` to float tolerance (MAE 43.68488,
RMSE 1079.973, R² 0.99607, n_neg 0, Σŷ/Σy 1.00956). Decomposition: **Part A** (vmt>0,
4.58M val rows) reconstructed MAE = **45.137**; **Part B** (vmt==0, 1.40M val rows)
MAE = **38.872**. Both parts carry weight; n_neg=0 is structural (the `max(0,·)` clamp).

## Probe 2 — Leakage audit
**(a) Early-stop holdout — clean.** `fit_part()` shuffles `RandomState(42)` over the
Part-A / Part-B **train** matrices only, carves 10% as the early-stop eval set, fits on
the remaining 90%. The val split is never in any `eval_set`. **No val leakage in early
stopping.**

**(b) No statistic fitted on val.** Null-model medians come from `train` only; the
categorical encoding is a fixed code→**numeric-label-value** map (serving-faithful,
identical to `harness.MultiBoosterStr._numeric_matrix`), not a target-derived encoding.
Nothing touches `y_val`/`X_val` before scoring.

**(c) Split geometry — the load-bearing nuance.** `LightGBMDataParser.split_data` does
`df.sample(frac=1)` then a positional 80/20 cut → a **pure random row-level split**,
NOT grouped by geoid or year. Measured on the real split:

| overlap metric | value | meaning |
|---|---|---|
| **exact 6-tuple val-in-train** | **0.000000** | the 6-tuple is a **globally unique row key** (29,918,081 unique = row count) so **no literal memorization is possible** |
| **(geoid, year) stratum val-in-train** | **1.000000** | every val county-year has sibling rows in train |
| geoid val-in-train | 1.000000 | all 3,145 county categories seen |
| year val-in-train | 1.000000 | all 63 years seen (1990, 1999–2060 — a projection corpus) |

**What 43.685 does and doesn't mean:** the model never sees a val row's exact key, so this
is **not** memorization. But because the split is row-level and the corpus enumerates all
counties × years, **every val (geoid,year) stratum has siblings in train** — so the number
measures **interpolation of the per-cell rate surface within seen county-years**, not
extrapolation to unseen counties/years. **The champion faced the identical split**, so the
head-to-head is **fair**. Because the app only ever serves counties/years that exist in the
corpus (re-applying learned rates to user-supplied activity), this interpolation regime is
close to the production task. The generalization ceiling to *novel* strata is probe 2c.

## Probe 2c — Honest generalization (leave-geoid-out / leave-year-out)
Part A only (vmt>0), screen scale ≤4M train rows, tweedie vp=1.1, 500 trees, same
hyperparams as the winner. Each regime trains ONE model, scored on an in-sample (IS,
seen stratum) control and an out-of-sample (OOS, unseen stratum) set; a per-cell-median-rate
**null** on each set controls for eval difficulty (tree/null is the composition-robust
number, since absolute MAE is scale-driven by which counties land in each set).

| regime | IS tree MAE | IS tree/null | **OOS tree MAE** | **OOS tree/null** | reading |
|---|---|---|---|---|---|
| **RAND** (random split, screen anchor) | 56.96 | 0.247 | 56.96 | 0.247 | screen-scale baseline (full-corpus Part-A MAE is 45.1 — data helps ~20%) |
| **LGO** (unseen counties, 629 held out) | 53.00 | 0.238 | **32.74** | **0.138** | **no penalty** — OOS tree/null *better* than IS, so **no geoid memorization** |
| **LYO** (unseen year 2029) | 54.07 | 0.231 | **95.27** | **0.424** | **real but bounded penalty** — MAE ~doubles, tree/null 0.23→0.42, still **2.4× better than null and 4× better than champion** |

**Honest-generalization answer:** the rate model **does not lean on county memorization** —
hold out 20% of counties and it generalizes as well or better (it predicts rate from the
cell/regclass/roadtype structure, exactly as the rate-analysis predicted: geoid contributes
little to rate). It **does** extract genuine **year-specific** signal (fleet-turnover
emission-rate decline): holding out a whole year roughly doubles Part-A MAE (54→95), but even
then it beats the null 2.4× and the champion 4×. **Neither regime occurs in production** (all
counties and all 63 years are in the corpus), so the 43.685 headline is fair and
representative; the worst-case generalization ceiling to truly-novel strata is ~33 (county)
to ~95 (year) at screen scale — both crushing the champion's 389.8.

## Probe 3 — Residual structure (no hidden catastrophic pocket)
- **Per-cell:** the global MAE is dominated by two high-volume light-duty **gasoline** cells —
  **21|1 Passenger Car MAE 1708.6** (n_val 61,646) and **31|1 Passenger Truck MAE 612.5**
  (n_val 123,450) — the cells the rate-analysis already flagged as weakest (lowest
  through-origin R²). Both still have **R² > 0.993** and per-cell Σŷ/Σy within ±3%. Large,
  high-variance cells, not broken ones.
- **Per-year:** only two years are hot — **1990 (MAE 2184, n=341)** and **1999 (MAE 1740, n=792)**
  — sparse boundary years totalling <0.02% of val. Every modern/projection year (2000–2060) is
  MAE 22–121 and **declining over time**. Not an operational concern.
- **Per-state:** worst are high-VMT states — 04 AZ (266), 06 CA (264), 09 CT (176), 25 MA (174).
  MAE tracks emission volume (Σy) — pure scale effect, no anomalous state.
- **Top-20 single-row errors:** all in 21|1 / 31|1 on the largest-VMT rows (vmt up to 1.7e10,
  y up to 7.9M g); errors 4–45% of enormous true values; worst is 8.9% under on the single
  largest val row. **No sign flips, no scale blow-ups — clean heavy-tail**, consistent with
  RMSE (1080) ≫ MAE (43.7).

## Probe 4 — B2 directional at **vmt = 0** (exercises Part B, which the standard probe never does)
Standard B2 seeds all have vmt>0 so they route to Part A and never touch Part B. Additional
probe at vmt=0: for each cell, take a representative vmt==0 val row and sweep **vehicles**
over the ladder (0.01…2.0×) with vmt held at 0. Result: **36/36 non-electric cells monotonic,
0 violations**; 12 electric cells present; 0 cells lacked a vmt==0 row. **Part B's `+1`-on-vehicles
monotone constraint holds empirically** (the tweedie winner kept the constraint; the quantile
runner-up dropped it — so the winner's Part B is directionally sound where the runner-up's is
unverified).

## Probe 5 — Champion sum-calibration 1.1033 — CONFIRMED
Re-derived from a fresh champion predict on the full val split (all 5 fueltype boosters loaded,
none excluded on this host): **Σŷ = 7.0926e9, Σy = 6.4283e9 → Σŷ/Σy = 1.10333**. The champion
**over-predicts aggregate CO2e totals by +10.33%**; the rate winner is **+0.96%**. Safe to
repeat. (Champion also emits **159,923 negative predictions** = 2.67% of val rows; the rate
model emits **0**.)

## Probe 6 — Subset-quality gate (Tim mandate: good predictions in EVERY subset)
Computed with Jonathan's read-only `lightGBM_demo/metrics_utils.py :: metrics_per_category`
(imported `sys.dont_write_bytecode`, never edited) so it matches his method exactly. Champion
vs RA-tweedie-full (winner) vs RA-quantile-full (runner-up), same fixed val split, all
5,983,617 rows (champion emitted **0 NaN** — even comparison). A subset "regresses" if
winner MAE > champion MAE.

**Regressed-subset count per margin (tweedie winner):**

| margin | #subsets | tweedie regressed | quantile regressed | regressed cells |
|---|---|---|---|---|
| fueltype | 5 | **1** | 1 | only **ft9** (electric) |
| sourcetype | 13 | **0** | 0 | — |
| regclass | 9 | **0** | 0 | — |
| roadtype | 5 | **0** | 0 | — |
| fueltype×sourcetype | 48 | **12** | 12 | only **9\|·** (electric × every sourcetype) |

**Every regression is fueltype-9 (electric).** Electric CO2e ≡ 0; the champion has a dedicated
ft9 booster that predicts exact 0 (MAE 0.000), while the rate model's tweedie floor is a hair
above 0 → sub-gram predictions. Largest single regression across ALL margins: **9|21 = 0.286 g**,
9|31 = 0.192 g, ft9-overall = 0.033 g — against emissions of hundreds to millions of grams.
**No material regression on any subset.** (The quantile runner-up regresses the same ft9 cells,
with max abs delta rounding to 0.000 g — its median rate is exactly 0 more often.)

**Per-fueltype MAE (champ | tweedie | quantile):**

| fueltype | n | champ MAE | tweedie MAE | quantile MAE |
|---|---|---|---|---|
| 1 gasoline | 1,968,030 | 953.545 | **106.876** | 134.916 |
| 2 diesel | 2,168,076 | 204.389 | **22.686** | 26.325 |
| 3 CNG | 473,053 | 23.181 | **3.330** | 4.815 |
| 5 (E85/other) | 161,417 | 11.221 | **1.603** | 1.930 |
| 9 electric | 1,213,041 | **0.000** | 0.033 | 0.000 |
| overall | 5,983,617 | 389.816 | **43.685** | 54.345 |

**Per-roadtype MAE + R² (champ vs tweedie)** — note the champion's **negative R² on roadtype 1**:

| roadtype | n | champ MAE | tweedie MAE | Δ% | champ R² | tweedie R² |
|---|---|---|---|---|---|---|
| 5 | 1,195,737 | 475.714 | 74.367 | −84.4 | 0.574 | 0.996 |
| 1 | 1,195,842 | 680.843 | 45.048 | −93.4 | **−0.068** | 0.986 |
| 3 | 1,197,318 | 267.689 | 41.763 | −84.4 | 0.792 | 0.996 |
| 4 | 1,197,678 | 265.115 | 39.538 | −85.1 | 0.708 | 0.996 |
| 2 | 1,197,042 | 260.200 | 17.745 | −93.2 | 0.754 | 0.998 |

**Worst 3 subsets by winner MAE (fueltype×sourcetype, regardless of regression)** — all are
huge *improvements*, not regressions:

| ft\|st | label | n | champ MAE | tweedie MAE | Δ% |
|---|---|---|---|---|---|
| 1\|21 | Passenger Car / Gasoline | 61,646 | 11,802.35 | **1,708.55** | −85.5 |
| 1\|31 | Passenger Truck / Gasoline | 123,450 | 6,590.93 | **612.48** | −90.7 |
| 1\|32 | Light Commercial / Gasoline | 123,199 | 1,310.12 | **139.93** | −89.3 |

Machine-readable: `verify_subsets.json`; saved prediction vectors: `subset_preds.npz`.

---

## ROUND 2 DESIGN — ≤4 experiments, sequential, each ~≤40 min at full scale

Levers ranked by expected impact. **E1 first** (the cap was provably binding — best_iter=500=cap
on every part of every full run), then cheap screen sweeps E2/E3, then targeted E4.

| # | run_id | change vs winner | why (evidence) | config delta | scale / budget |
|---|---|---|---|---|---|
| **E1** | `2026-07-18-R2-capacity-98` | **Unbind the tree cap**: n_estimators 500→**1500**, lr 0.1→**0.05**, early_stop 50→**100**, **max_bin 3400→1024** | `best_iter A=B=500` = the 500 cap was **binding** (early stop never fired) so the model was still improving. max_bin↓ buys the wall-time back. | Part A & B tweedie(vp=1.1); num_leaves 63; else identical | full corpus; max_bin↓ keeps it ≈20–25 min |
| **E2** | `2026-07-18-R2-vpsweep-98` | **tweedie variance_power sweep** on Part A: vp ∈ {**1.05, 1.2, 1.3**} (winner=1.1) | 21\|1/31\|1 heavy right tail may prefer a different vp; RMSE≫MAE says tail-fit is the lever | screen 4M each (~3 min ×3), then **full-train the best vp** | 3×screen + 1×full ≈ 30 min |
| **E3** | `2026-07-18-R2-perft-partA-98` | **Per-fueltype Part A submodels** + **ft9 rate ≡ 0 hard-coded** (skip training) | 26.5% of Part-A rows are rate==0 (≈all ft9/electric); isolating ft1 gasoline focuses capacity on the pain cells; **also aligns Part A with the serving MultiLightGBM per-fueltype interface** (promotion win) | Part A = {ft1,ft2,ft3,ft5} separate tweedie models at E1 capacity; ft9→0 | full corpus; ~30 min |
| **E4** | `2026-07-18-R2-ldv-focus-98` **or** `…-reg-98` | **Conditional on 2c:** generalization was strong on geoid so **targeted capacity on ft1** (num_leaves 63→**255**, min_data_in_leaf tuned) to carve finer geoid×regclass×roadtype structure in 21\|1/31\|1. (If a future harder split shows OOS≫IS, swap to a **regularized** config: min_data_in_leaf↑, feature_fraction 0.8, lambda_l2.) | 21\|1+31\|1 carry the residual and 2c says it's *signal*, not overfit, so add capacity | ft1-only submodel (from E3) with the chosen config | full corpus; ~25 min |

Gate each E on the SAME fixed split + fingerprint check, the FIRM MAE-≤-champion gate, B2
monotonic (incl. the vmt=0 Part-B probe from probe 4), n_neg=0, and Σŷ/Σy. Full-train only
screen winners.

## PROMOTION CHECKLIST — before this two-part model replaces the champion in the R serving path
The champion is a per-fueltype `MultiLightGBM` predicting **y directly** from
`{geoid,year,st,ft,rc,rt,vmt,vehicles}`. The rate model is a different animal; promotion
requires **all** of:

1. **Serving-path rewrite (R / `app/scripts/functions.R` + loader).** Add vmt-routing
   (`vmt>0`→Part A, `vmt==0`→Part B), rate reconstruction (`ŷ=vmt·max(0,r̂)`), and a
   two-booster-per-pollutant loader (`model_partA.txt`, `model_partB.txt`, `model_params.json`
   describing links/features/routing) replacing the per-fueltype `model_<ft>.txt` set. If E3
   wins, Part A becomes per-fueltype and can reuse the MultiLightGBM loader + a rate wrapper.
2. **Feature-matrix correctness in R.** Part A feeds **6 categoricals, NO vmt/vehicles**; Part B
   feeds 6 + vehicles. Reuse the numeric-**label-value** encoding (NOT `data.matrix` level codes
   — the documented footgun) and the pre-allocated single-row matrix path (the `nrow==1` vapply bug).
3. **Non-negativity + monotonicity in R.** Confirm the `max(0,·)` clamp yields n_neg=0 and the
   vmt=0 Part-B vehicles-monotonicity holds in the R path, not just Python.
4. **Re-validate on the other served pollutants (110, 3, 2)** with the same fixed split (MAE, B2,
   n_neg, Σŷ/Σy). Round 1 is 98-only. (Bonus: the rate retrain likely fixes the `110/model_5`
   load-failure the champion has.)
5. **Snapshot regeneration + cache invalidation.** All precomputed baseline snapshots
   (country/area tiers, every year; on-disk `cache/baseline_detail/` parquet + GCS) are
   champion-derived. Regenerate under the new model, refresh `inputs_fingerprint`, clear in-memory
   AND on-disk caches.
6. **App API contract.** React/Vitest live suite green against the new model (StatusPanel,
   `/predict` single-row, fuel-type listing, `unboxScalars`). Verify calculator + area×years flows.
7. **Model-file loadability.** New lgb-4.6 boosters must load in the R serving lightgbm (apply the
   blank-line tree-separator repair if needed; prescreen load+2-row predict).
8. **Fuel-type coverage parity.** Cover champion's {1,2,3,5,9}; ft9 electric → rate/y ≡ 0.
9. **Latency / size budget.** Winner is **107 MB** (Part A 49 + Part B 59) vs champion ~6 MB, plus
   two-booster predict. Re-benchmark on AWS App Runner (`aws-api-speed-gauge`) against the
   country-tier warm target; confirm memory headroom (country-tier response ~235 MB).
10. **Vintage / CT boundary.** Preserve `activity_county_boundary_ref_year()` (CT year<2022 → 2020
    ref) for historical-year predictions; the rate model uses geoid+year so historical rows must
    still route correctly.
11. **Calibration win holds on served aggregates.** Confirm Σŷ/Σy≈1.01 (vs champion +10.3%) on the
    actual country/area **totals** the app serves, not just row-wise val.
12. **Subset non-regression (formal gate, Tim 2026-07-17).** Re-run `metrics_per_category` on the
    promoted model for fueltype / sourcetype / regclass / roadtype / fueltype×sourcetype: **no
    material MAE regression vs champion on any non-electric subset**. Round 1 already passes (only
    sub-gram ft9 electric epsilons regress); the E3 ft9-hard-zero must land so even those go to 0.
    Re-verify this gate on pollutants 110/3/2 too, not just 98.
