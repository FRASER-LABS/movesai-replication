# Copied from the MOVESAI model repository: lightGBM_demo/experiments/bench/train_rate_v2.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
#!/usr/bin/env python3
"""
rate_v2 trainer: Part A' (miles x rate) + Part B' (population x rate), gates G1-G5.

    python train_rate_v2.py --pollutant 98 --corpus <csv|parquet> --threads 4 \
        --deadline-min 13 [--mpv] [--subset-frac f] [--subset smoke] [--gate-s gate_s.json] \
        [--out-dir DIR]

Plan: docs/PLAN_OFF_NETWORK_MODEL_FIX_2026-10-03.md (v5) section 2 D5-D7, section 3 task 4.
Card: .nightshift/tasks/2026-10-04-224. Playbook: docs/PLAYBOOK_RATE_MODEL.md section 12.

Recipe
  Part A'  rows vmt > 0; target rate = y / vmt; six categoricals; tweedie 1.1 (identity link
           at reconstruction); sample weight = vmt; num_leaves 63, lr 0.1, max_bin 3400,
           cat_smooth = cat_l2 = 1.0, 10 % early-stopping holdout (rate_v1 / RT-W recipe,
           manifests app/volume/params/{98,3,110}/rate_v1). yhat = vmt * max(0, rhat).
  Part B'  rows vmt == 0 and vehicles > 0 (road type 1 plus road rows with no travel);
           target rate per vehicle = y / vehicles; six categoricals (+ mpv with --mpv);
           tweedie 1.1; weight = vehicles. yhat = vehicles * max(0, rhat), so vehicles = 0
           gives exactly 0 by structure. Rows with vmt == 0, vehicles == 0 and y > 0 have no
           activity to carry a rate; they are excluded and counted. Wear codes
           (106, 107, 116, 117) get Part B' = constant_zero.
  Electric fueltype 9 is hard-zeroed in both parts when the served manifest declares
           hardcoded_fueltype_output {"9": 0} (playbook section 10).
  Budgets  exact prefix truncation (no retraining). Part A' at the playbook section-3 budgets
           {50, 100, 150, 200, 300, 500}; Part B' at {25, 50, 100, 200, 300, 500}.
           Part A' recommended = the smallest budget whose held-out R2 is within 0.001 of the
           largest trained budget's R2 (the RT-W rule, rtw_validate.py stage 6).
           Part B' recommended (card 225) = the LARGEST budget on the prefix curve passing
           BOTH G3 (rt1 vs served Part B and the lookup) and G5 (100k-row predict cost
           <= 2x Part A' at its chosen budget, timed on prefix-truncated boosters after the
           fit); if none passes both, the cheapest budget passing G3 with G5 FAIL.
  --part   A | B splits a run whose 13-minute deadline would cut Part A' short: --part A
           fits and scores Part A' only; --part B (same --out-dir) loads that partA.txt
           (for G2's two-part score and G5's ratio) and fits Part B' with its own deadline.
  --reselect-from DIR  re-applies the Part B' rule to a finished run without retraining
           (prefix truncation of DIR/partB.txt; G5 re-timed on --timing-rows).

Loading: a .csv goes through harness.load_parser (Jonathan's LightGBMDataParser). A .parquet
goes through the SAME parser code with pandas.read_csv swapped for pandas.read_parquet for
the duration of the constructor only, so the cleaning (fueltype/regclass swap, dropna,
categoricals) is identical by construction. `--verify-fingerprint CSV PARQUET` proves the
two give the same split fingerprint on the v2 corpus without materialising either frame.

Hard rules: app/volume/** is read-only (served bundles are only read); one fit at a time;
P31 guard (free physical RAM >= 12 GB at launch, polled); threads never 0; the deadline is
enforced in code by a LightGBM callback.
"""

from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import argparse
import gc
import hashlib
import json
import os
import subprocess
import time
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
import pandas as pd

BENCH_DIR = Path(__file__).resolve().parent
LGBM_DEMO = BENCH_DIR  # public layout: every module sits in 01_emissions/
REPO_ROOT = BENCH_DIR.parent
for _p in (str(BENCH_DIR), str(LGBM_DEMO)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

# ------------------------------------------------------------------ constants
VERSION = "rate_v2.0"
SEED = 42
SPLIT_RATIO = 0.8
NUM_LEAVES = 63
LEARNING_RATE = 0.1
MAX_BIN = 3400
HOLDOUT_FRAC = 0.10
EARLY_STOPPING = 50
CAT_SMOOTH = 1.0
CAT_L2 = 1.0
TWEEDIE_VP = 1.1
FEAT_CAT = ["geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"]
BUDGETS_A = [50, 100, 150, 200, 300, 500]
BUDGETS_B = [25, 50, 100, 200, 300, 500]
R2_TOL = 0.001
WEAR_CODES = {"106", "107", "116", "117"}
LOOKUP_KEYS = [["geoid", "sourcetype", "fueltype", "regclass"],
               ["sourcetype", "fueltype", "regclass"],
               ["sourcetype", "fueltype"]]
G4_LADDER = [0.0, 0.5, 1.0, 1.5, 2.0]
G4_N = 2000
G5_ROWS = 100_000
G5_REPS = 3
V2_FINGERPRINT = "0b570c8c5e33eec1"
V2_N_VAL = 5_983_617
GATE_S_COUNTY_YEARS = 61_639
OPTIONAL_COLS = ["mpv", "v2_row", "exclude_from_training", "precision_dp"]
G5_CAVEAT = ("indicative: measured on Tim's workstation while it was in use (not a quiet "
             "machine); free physical RAM at measurement is recorded; the ratio B'/A' is the "
             "gate, absolute times are not")


# =========================================================== pure functions
# (unit-tested in tests/test_train_rate_v2.py; no side effects)
def reconstruct_partB(vehicles, rate_hat) -> np.ndarray:
    """Part B' reconstruction: yhat = vehicles * max(0, rate_hat). vehicles = 0 => 0."""
    v = np.asarray(vehicles, dtype=np.float64)
    r = np.asarray(rate_hat, dtype=np.float64)
    with np.errstate(invalid="ignore"):
        out = v * np.maximum(0.0, r)
    out[v == 0] = 0.0  # exact zero even if rate_hat were inf/nan
    return out


def reconstruct_partA(vmt, rate_hat) -> np.ndarray:
    """Part A' reconstruction: yhat = vmt * max(0, rate_hat)."""
    return np.asarray(vmt, dtype=np.float64) * np.maximum(0.0, np.asarray(rate_hat, np.float64))


def partB_is_constant_zero(code: str, train_target_sum: float | None = None) -> bool:
    """Wear codes have no off-network process: Part B' is the constant 0. A Part B' target
    that sums to 0 on the train partition cannot form a tweedie fit either."""
    if str(code) in WEAR_CODES:
        return True
    return train_target_sum is not None and not (train_target_sum > 0)


def electric_hardzero_rule(manifest: dict | None, ft9_identically_zero: bool) -> bool:
    """The served manifest decides (hardcoded_fueltype_output {"9": 0}); with no served
    manifest fall back to the RT-W rule: hard-zero only when the corpus target is
    identically zero on fueltype 9."""
    if manifest is not None:
        hc = manifest.get("hardcoded_fueltype_output") or {}
        return str(9) in {str(k) for k in hc} and float(hc.get("9", hc.get(9, 1))) == 0.0
    return bool(ft9_identically_zero)


def apply_electric(pred, fueltype, hardzero: bool) -> np.ndarray:
    out = np.asarray(pred, dtype=np.float64).copy()
    if hardzero:
        out[np.asarray(fueltype).astype(str) == "9"] = 0.0
    return out


def recommend_budget(curve: list[dict], tol: float = R2_TOL) -> dict:
    """Smallest budget whose R2 is within `tol` of the largest trained budget's R2."""
    rows = sorted([r for r in curve if r.get("r2") is not None], key=lambda r: r["trees"])
    if not rows:
        return {"trees": None, "rule": "no scored budget"}
    largest = rows[-1]
    rec = next(r for r in rows if r["r2"] >= largest["r2"] - tol)
    return {"trees": int(rec["trees"]), "largest_trees": int(largest["trees"]),
            "largest_r2": largest["r2"], "r2": rec["r2"],
            "rule": f"smallest budget whose held-out R2 is within {tol} of the largest "
                    f"trained budget's R2"}


def g3_budget_verdict(mae, totals, served: dict | None, lookup: dict | None) -> dict:
    """G3 at one Part B' budget (card 225 rule; plan D7): rt1 held-out MAE < the served
    Part B's MAE on the same rows, |totals - 1| <= the served Part B's |totals - 1|,
    MAE < the lookup comparator's MAE and |totals - 1| <= the lookup's |totals - 1|.
    A missing comparator makes the verdict None (not computed), never a pass."""
    def dev(x):
        return None if x is None else abs(float(x) - 1.0)
    sv, lk = served or {}, lookup or {}
    comp = {
        "mae_lt_served": (None if mae is None or sv.get("mae") is None
                          else bool(mae < sv["mae"])),
        "totals_dev_le_served": (None if totals is None or sv.get("totals_ratio") is None
                                 else bool(dev(totals) <= dev(sv["totals_ratio"]))),
        "mae_lt_lookup": (None if mae is None or lk.get("mae") is None
                          else bool(mae < lk["mae"])),
        "totals_dev_le_lookup": (None if totals is None or lk.get("totals_ratio") is None
                                 else bool(dev(totals) <= dev(lk["totals_ratio"]))),
    }
    passed = None if any(v is None for v in comp.values()) else bool(all(comp.values()))
    return {"mae": mae, "totals_ratio": totals, "comparisons": comp, "passed": passed}


def select_partB_budget(rows: list[dict], cap: float = 2.0) -> dict:
    """Part B' budget (card 225 rule). `rows`: one dict per budget on the prefix curve with
    `trees`, `g3_passed` (bool | None) and `g5_ratio` (B' at that budget / A' at its chosen
    budget, per-row predict cost; None = not timed). Pick the LARGEST budget that passes
    both G3 and G5 (ratio <= cap). If none passes both, pick the CHEAPEST (smallest)
    budget that passes G3 and mark G5 FAIL (escalate). If none passes G3, no budget."""
    rs = sorted(rows, key=lambda r: int(r["trees"]))
    verdicts = []
    for r in rs:
        g5 = None if r.get("g5_ratio") is None else bool(r["g5_ratio"] <= cap)
        verdicts.append({"trees": int(r["trees"]), "g3_passed": r.get("g3_passed"),
                         "g5_ratio": r.get("g5_ratio"), "g5_passed": g5,
                         "both": bool(r.get("g3_passed") is True and g5 is True)})
    both = [v for v in verdicts if v["both"]]
    g3 = [v for v in verdicts if v["g3_passed"] is True]
    rule = (f"largest budget on the prefix curve passing G3 and G5 (B'/A' <= {cap}x); "
            "else the cheapest budget passing G3 with G5 FAIL (escalate)")
    if both:
        pick = both[-1]
        return {"trees": pick["trees"], "g3_passed": True, "g5_passed": True,
                "escalate": False, "basis": "largest passing G3 and G5", "rule": rule,
                "curve_verdicts": verdicts}
    if g3:
        pick = g3[0]
        return {"trees": pick["trees"], "g3_passed": True, "g5_passed": False,
                "escalate": True, "basis": "no budget passes both: cheapest passing G3, "
                                           "G5 FAIL", "rule": rule, "curve_verdicts": verdicts}
    return {"trees": None, "g3_passed": False, "g5_passed": None, "escalate": True,
            "basis": "no budget passes G3", "rule": rule, "curve_verdicts": verdicts}


def budgets_to_score(requested: list[int], trained: int) -> list[int]:
    b = sorted({int(x) for x in requested if int(x) <= trained})
    if trained not in b:
        b.append(int(trained))
    return sorted(b)


def zero_inflation_bracket(frac: float) -> str:
    """Playbook section 3B bracketing heuristic (where to search, not a rule)."""
    if frac > 0.85:
        return "tens of trees (>85 % zero-inflation)"
    if frac >= 0.50:
        return "100-300 trees (50-85 % zero-inflation)"
    if frac < 0.30:
        return "CO2e 'more is better' regime plausible (<30 %); verify"
    return "between brackets (30-50 %); verify on the curve"


def tile(M, rows: int = G5_ROWS):
    """Tile (or cut) a feature matrix to exactly `rows` rows for the G5 timing."""
    if len(M) == 0:
        return M
    reps = int(np.ceil(rows / len(M)))
    return np.tile(M, (reps, 1))[:rows]


def score(y_true, y_pred) -> dict:
    y_true = np.asarray(y_true, float)
    y_pred = np.asarray(y_pred, float)
    n = len(y_true)
    if n == 0:
        return {"n": 0}
    err = y_true - y_pred
    mu = float(y_true.mean())
    sst = float(np.sum((y_true - mu) ** 2))
    sse = float(np.sum(err * err))
    return {
        "n": int(n),
        "mae": float(np.mean(np.abs(err))),
        "mae_pct_of_mean": (100.0 * float(np.mean(np.abs(err))) / mu) if mu else None,
        "rmse": float(np.sqrt(sse / n)),
        "r2": (1.0 - sse / sst) if sst > 0 else None,
        "totals_ratio": float(y_pred.sum() / y_true.sum()) if y_true.sum() != 0 else None,
        "sum_y": float(y_true.sum()),
        "sum_yhat": float(y_pred.sum()),
        "n_negative_preds": int(np.sum(y_pred < 0)),
    }


def to_matrix(df: pd.DataFrame, feat) -> np.ndarray:
    """Numeric VALUE of each category label (never positional codes); same as rate_score."""
    M = np.zeros((len(df), len(feat)), dtype=np.float64)
    for j, c in enumerate(feat):
        col = df[c]
        if str(col.dtype) == "category":
            cats = col.cat.categories.to_numpy().astype(float)
            codes = col.cat.codes.to_numpy()
            M[:, j] = np.where(codes >= 0, cats[codes.clip(min=0)], np.nan)
        else:
            M[:, j] = col.astype(float).to_numpy()
    return M


def lookup_comparator(train: pd.DataFrame, test: pd.DataFrame) -> tuple[np.ndarray, dict]:
    """Median y/vehicles per (geoid, sourcetype, fueltype, regclass) from the train half,
    falling back to coarser keys, then the global median. Returns yhat = V * rate."""
    tr = train.copy()
    tr["_r"] = tr["_y"].astype(float) / tr["vehicles"].astype(float)
    rate = np.full(len(test), np.nan)
    used = {}
    for keys in LOOKUP_KEYS:
        med = tr.groupby([tr[k].astype(str) for k in keys], observed=True)["_r"].median()
        med.index = med.index.map(lambda t: "|".join(t) if isinstance(t, tuple) else str(t))
        k_test = test[keys[0]].astype(str)
        for k in keys[1:]:
            k_test = k_test + "|" + test[k].astype(str)
        cand = k_test.map(med).to_numpy(dtype=float)
        fill = np.isnan(rate) & ~np.isnan(cand)
        rate[fill] = cand[fill]
        used["+".join(keys)] = int(fill.sum())
    g = float(tr["_r"].median()) if len(tr) else 0.0
    fill = np.isnan(rate)
    rate[fill] = g
    used["global"] = int(fill.sum())
    return reconstruct_partB(test["vehicles"].to_numpy(float), rate), used


def emulate_fingerprint(kept_index: np.ndarray, seed: int = SEED,
                        ratio: float = SPLIT_RATIO) -> tuple[str, int]:
    """Split fingerprint from the post-cleaning index alone. DataFrame.sample(frac=1) with
    the global numpy state draws RandomState.choice(n, n, replace=False) == permutation(n);
    the parser seeds numpy with `seed` first. Proven equal to harness.split_fingerprint on
    the v2 corpus (expected 0b570c8c5e33eec1) by --verify-fingerprint."""
    kept_index = np.asarray(kept_index, dtype=np.int64)
    n = len(kept_index)
    rs = np.random.RandomState(seed)
    perm = rs.choice(n, size=n, replace=False)
    split_idx = int(n * ratio)
    val = np.sort(kept_index[perm[split_idx:]])
    return hashlib.sha256(val.tobytes()).hexdigest()[:16], int(n - split_idx)


def v2_heldout_mask(v2_rows, n_v2: int = 29_918_081, seed: int = SEED,
                    ratio: float = SPLIT_RATIO) -> np.ndarray:
    """True where a v2 corpus row (0-based CSV row) sat in the v2 held-out split
    (fingerprint 0b570c8c5e33eec1). Valid because the v2 parser drops no rows
    (fingerprint_equivalence_v2.json: kept == all 29,918,081). rate_v1 boosters never
    trained on these rows, so a comparison against them is leak-free."""
    perm = np.random.RandomState(seed).choice(n_v2, size=n_v2, replace=False)
    mask = np.zeros(n_v2, dtype=bool)
    mask[perm[int(n_v2 * ratio):]] = True
    return mask[np.asarray(v2_rows, dtype=np.int64)]


def round_half_away_1dp(y) -> np.ndarray:
    """Round to 1 decimal, half away from zero (MySQL DECIMAL(12,1) semantics: the targets
    the served rate_v1 trained on). Exact for values carried at <= 6 decimals: the value is
    first snapped to integer micro-units, then rounded in integer arithmetic, so a decimal
    tie x.x5 is a tie and never lost to binary representation."""
    y = np.asarray(y, dtype=np.float64)
    k = np.rint(y * 1e6).astype(np.int64)              # micro-units, exact for 6-dp data
    q = (np.abs(k) + 50_000) // 100_000                # tenths, half away from zero
    return np.sign(k) * q / 10.0


def training_exclusion(excl_train, excl_val) -> dict:
    """Corpus v3 `exclude_from_training` (partial MOVES orders Tim ruled out of training).
    The split is computed on ALL rows first (so the fingerprint never moves); this returns
    the masks that then drop flagged rows from the TRAINING half only and set them aside on
    the held-out half (scored separately, excluded from the gate metrics). None => no
    column, nothing excluded."""
    if excl_train is None:
        return {"present": False, "keep_train": None, "keep_val": None,
                "dropped_train_rows": 0, "excluded_val_rows": 0}
    et = np.asarray(excl_train).astype(np.int64) == 1
    ev = np.asarray(excl_val).astype(np.int64) == 1
    return {"present": True, "keep_train": ~et, "keep_val": ~ev,
            "dropped_train_rows": int(et.sum()), "excluded_val_rows": int(ev.sum())}


def gate_s_verdict(gs: dict, expected: int = GATE_S_COUNTY_YEARS) -> dict:
    """G1 from corpus v3's gate_s.json. Every county-year must be accounted for with no
    errors: Gate S pass + kept_v2 (no order reproduces v2; v2 values kept at 1 dp, Tim
    ruling) + replaced_partial (flagged partial order replaced by the latest complete
    order, Tim ruling; no Gate S by design) == the 61,639 county-years, errors == 0.
    The brief's shorter form (pass + kept_v2 == 61,639) is recorded alongside; it omits the
    replaced_partial category and so cannot equal 61,639 whenever any order was replaced."""
    s = gs.get("summary", gs)
    pas = int(s.get("gate_s_pass", -1))
    kept = int(s.get("kept_v2", (s.get("source_policy") or {}).get("kept_v2", 0)))
    repl = int(s.get("replaced_partial", (s.get("source_policy") or {}).get("replaced_partial", 0)))
    errs = int(s.get("errors", -1))
    cy = int(s.get("county_years", -1))
    total = pas + kept + repl
    passed = bool(errs == 0 and cy == expected and total == expected)
    return {"passed": passed, "gate_s_pass": pas, "kept_v2": kept, "replaced_partial": repl,
            "errors": errs, "county_years": cy, "expected_county_years": expected,
            "pass_plus_kept_v2_plus_replaced": total,
            "brief_rule_pass_plus_kept_v2": pas + kept,
            "brief_rule_passed": bool(errs == 0 and pas + kept == expected),
            "gate_s_pass_share": (pas / cy) if cy > 0 else None,
            "exclude_from_training_county_years": s.get("exclude_from_training_county_years"),
            "rule": "errors == 0 and gate_s_pass + kept_v2 + replaced_partial == "
                    f"county_years == {expected}"}


def peak_rss_gb() -> float | None:
    try:
        import psutil
        mi = psutil.Process().memory_info()
        return round(getattr(mi, "peak_wset", getattr(mi, "rss", 0)) / 2 ** 30, 2)
    except Exception:
        return None


# ================================================================ I/O helpers
def sha256_file(path: Path, chunk: int = 1 << 24) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def free_physical_gb() -> float:
    """P31 reading, exactly as the card specifies (FreePhysicalMemory in KB / 1 MB = GB)."""
    try:
        out = subprocess.run(
            ["powershell", "-NoProfile", "-Command",
             "(Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB"],
            capture_output=True, text=True, timeout=60).stdout.strip()
        return float(out.splitlines()[-1].replace(",", "."))
    except Exception:
        import psutil
        return psutil.virtual_memory().available / 2 ** 30


class _ParquetPandas:
    """pandas proxy whose read_csv reads parquet; used only inside the parser constructor.
    `columns` projects the read (memory: the full v3 file is ~26 columns x 29.9 M rows)."""

    def __init__(self, columns=None):
        self._columns = list(columns) if columns else None

    def __getattr__(self, name):
        return getattr(pd, name)

    def read_csv(self, path, *a, **k):
        return pd.read_parquet(path, columns=self._columns)


def corpus_columns(path: str, code: str) -> list[str] | None:
    """Columns the trainer needs from a parquet corpus (None = all, for a CSV). Projection
    cannot change the split: the parser's dropna over ALL columns already keeps every row
    of v3 (verify_v3.json: kept_index_equal, fingerprint 0b570c8c5e33eec1), so dropna over
    a subset keeps the same rows."""
    if str(path).lower().endswith(".csv"):
        return None
    import pyarrow.parquet as pq
    have = set(pq.ParquetFile(path).schema_arrow.names)
    want = FEAT_CAT + ["vmt", "vehicles", f"emissions_{code}"]
    want += [c for c in OPTIONAL_COLS if c in have]
    return [c for c in want if c in have]


def load_corpus(path: str, columns=None):
    import harness as H
    if str(path).lower().endswith(".csv"):
        return H.load_parser(str(path))
    import lightgbm_dataparser as LDP
    orig = LDP.pd
    LDP.pd = _ParquetPandas(columns)
    try:
        return H.load_parser(str(path))
    finally:
        LDP.pd = orig


# ============================================================ modes (no fit)
def build_smoke_corpus(src_csv: str, out_parquet: str, frac: float = 0.02,
                       full_parquet: str | None = None, mem_gb: float = 3.0) -> dict:
    """Derived smoke corpus (card 224 step 2). data1_v2.csv is read-only.
    vehicles on roadtype-1 rows := max(vehicles over the class's road rows), class key
    (geoid, year, sourcetype, fueltype, regclass), 0 if none (plan D2); mpv := class road
    VMT / population (0 when population is 0); then a deterministic `frac` subset
    stratified by (geoid, year): within each county-year the rows with the smallest
    hash(v2_row, 42), keeping round(frac * n) (at least 1). Optionally also writes the
    full v2 corpus as parquet in original row order (for --verify-fingerprint)."""
    import duckdb
    con = duckdb.connect()
    con.execute(f"SET memory_limit='{mem_gb}GB'; SET threads=4; SET preserve_insertion_order=true;")
    cols = {"geoid": "BIGINT", "year": "BIGINT", "sourcetype": "BIGINT", "fueltype": "BIGINT",
            "regclass": "BIGINT", "roadtype": "BIGINT"}
    for c in ["98", "2", "3", "31", "33", "100", "106", "107", "110", "116", "117"]:
        cols[f"emissions_{c}"] = "DOUBLE"
    cols["vehicles"] = "DOUBLE"
    cols["vmt"] = "DOUBLE"
    colspec = "{" + ", ".join(f"'{k}': '{v}'" for k, v in cols.items()) + "}"
    src = str(src_csv).replace("\\", "/")
    t0 = time.time()
    con.execute(f"""CREATE TABLE v2 AS SELECT * FROM read_csv('{src}', header=true,
        columns={colspec}, nullstr=['', 'NA', 'NaN', 'nan', 'NULL', 'null'], parallel=false)""")
    n_v2 = con.execute("SELECT count(*) FROM v2").fetchone()[0]
    if full_parquet:
        fp = str(full_parquet).replace("\\", "/")
        con.execute(f"COPY (SELECT * FROM v2 ORDER BY rowid) TO '{fp}' (FORMAT parquet)")
    con.execute("""CREATE TABLE d AS
        WITH cls AS (
            SELECT geoid, year, sourcetype, fueltype, regclass,
                   max(vehicles) FILTER (WHERE roadtype <> 1) AS vpop,
                   sum(vmt) FILTER (WHERE roadtype <> 1) AS cvmt
            FROM v2 GROUP BY ALL)
        SELECT v2.rowid AS v2_row,
               v2.* REPLACE (CASE WHEN v2.roadtype = 1 AND v2.vehicles IS NOT NULL
                                  THEN coalesce(cls.vpop, 0) ELSE v2.vehicles END AS vehicles),
               CASE WHEN coalesce(cls.vpop, 0) > 0 THEN coalesce(cls.cvmt, 0) / cls.vpop
                    ELSE 0 END AS mpv
        FROM v2 LEFT JOIN cls USING (geoid, year, sourcetype, fueltype, regclass)""")
    stats_full = con.execute("""SELECT count(*),
        sum(CASE WHEN roadtype = 1 THEN 1 ELSE 0 END),
        sum(CASE WHEN roadtype = 1 AND vehicles > 0 THEN 1 ELSE 0 END),
        sum(CASE WHEN roadtype = 1 THEN emissions_98 ELSE 0 END),
        sum(CASE WHEN roadtype = 1 AND vehicles > 0 THEN emissions_98 ELSE 0 END)
        FROM d""").fetchone()
    con.execute("DROP TABLE v2")
    op = str(out_parquet).replace("\\", "/")
    con.execute(f"""COPY (
        SELECT * FROM d
        QUALIFY row_number() OVER (PARTITION BY geoid, year ORDER BY hash(v2_row, 42), v2_row)
                <= greatest(1, CAST(round({frac} * count(*) OVER (PARTITION BY geoid, year)) AS BIGINT))
        ORDER BY v2_row) TO '{op}' (FORMAT parquet)""")
    sub = con.execute(f"""SELECT count(*), count(DISTINCT (geoid, year)), count(DISTINCT geoid),
        sum(CASE WHEN roadtype = 1 THEN 1 ELSE 0 END),
        sum(CASE WHEN roadtype = 1 AND vehicles > 0 THEN 1 ELSE 0 END)
        FROM read_parquet('{op}')""").fetchone()
    res = {
        "source_csv": str(src_csv), "source_rows": int(n_v2), "frac": frac,
        "derivation": "vehicles(rt1) := max(vehicles over class road rows) [key geoid, year, "
                      "sourcetype, fueltype, regclass], 0 if none; mpv := class road vmt / "
                      "population (0 if population 0); subset: per (geoid, year) keep "
                      "round(frac*n) (>=1) rows by smallest hash(v2_row, 42)",
        "full_rows": int(stats_full[0]), "full_rt1_rows": int(stats_full[1]),
        "full_rt1_rows_pop_gt0": int(stats_full[2]),
        "full_rt1_share_pop_gt0": stats_full[2] / max(1, stats_full[1]),
        "full_rt1_co2e_share_in_pop_gt0": (stats_full[4] / stats_full[3]) if stats_full[3] else None,
        "out_parquet": str(out_parquet), "out_rows": int(sub[0]), "out_county_years": int(sub[1]),
        "out_geoids": int(sub[2]), "out_rt1_rows": int(sub[3]), "out_rt1_pop_gt0": int(sub[4]),
        "out_sha256": sha256_file(Path(out_parquet)),
        "full_parquet": str(full_parquet) if full_parquet else None,
        "seconds": round(time.time() - t0, 1),
    }
    con.close()
    return res


def verify_fingerprint(csv_path: str, parquet_path: str) -> dict:
    """Prove the parquet loader's split equals the CSV parser's split on the v2 corpus,
    in chunks (never the full frame in memory). Both sides apply the parser's dropna rule
    to every column (after its fueltype/regclass swap, which cannot create NAs)."""
    import pyarrow.parquet as pq
    t0 = time.time()
    keep_csv = []
    off = 0
    for ch in pd.read_csv(csv_path, chunksize=2_000_000):
        m = ch.notna().all(axis=1).to_numpy()
        keep_csv.append(np.arange(off, off + len(ch), dtype=np.int64)[m])
        off += len(ch)
    keep_csv = np.concatenate(keep_csv)
    n_csv = off
    keep_pq = []
    off = 0
    pf = pq.ParquetFile(parquet_path)
    for batch in pf.iter_batches(batch_size=2_000_000):
        ch = batch.to_pandas()
        m = ch.notna().all(axis=1).to_numpy()
        keep_pq.append(np.arange(off, off + len(ch), dtype=np.int64)[m])
        off += len(ch)
    keep_pq = np.concatenate(keep_pq)
    fp_csv, nval_csv = emulate_fingerprint(keep_csv)
    fp_pq, nval_pq = emulate_fingerprint(keep_pq)
    return {
        "csv": str(csv_path), "parquet": str(parquet_path),
        "rows_csv": int(n_csv), "rows_parquet": int(off),
        "kept_csv": int(len(keep_csv)), "kept_parquet": int(len(keep_pq)),
        "kept_index_equal": bool(len(keep_csv) == len(keep_pq) and np.array_equal(keep_csv, keep_pq)),
        "fingerprint_csv": fp_csv, "n_val_csv": nval_csv,
        "fingerprint_parquet": fp_pq, "n_val_parquet": nval_pq,
        "expected_v2": {"fingerprint": V2_FINGERPRINT, "n_val": V2_N_VAL},
        "emulation_matches_recorded_v2": bool(fp_csv == V2_FINGERPRINT and nval_csv == V2_N_VAL),
        "parquet_equals_csv": bool(fp_pq == fp_csv and nval_pq == nval_csv),
        "seconds": round(time.time() - t0, 1),
    }


# ===================================================================== trainer
class Trainer:
    def __init__(self, args):
        self.a = args
        self.code = str(args.pollutant)
        self.part = getattr(args, "part", "both") or "both"
        self.partA_from = Path(args.partA_from or args.out_dir or ".")
        self.threads = max(1, int(args.threads))  # NEVER 0
        self.t0 = time.time()
        self.deadline = self.t0 + float(args.deadline_min) * 60.0
        self.fit_deadline = self.deadline - float(args.reserve_sec)
        self.cur_fit_deadline = self.fit_deadline
        if args.out_dir:
            self.out = Path(args.out_dir)
        else:
            base = REPO_ROOT / "out" / "emissions_runs"
            self.out = (base / args.subset / self.code) if args.subset else (base / self.code)
        self.out.mkdir(parents=True, exist_ok=True)
        self._logf = open(self.out / "run.log", "w", encoding="utf-8")
        self.R = {
            "card": args.card, "part": self.part, "version": VERSION, "pollutant": self.code,
            "driver": "lightGBM_demo/experiments/bench/train_rate_v2.py",
            "plan": "docs/PLAN_OFF_NETWORK_MODEL_FIX_2026-10-03.md (v5) D5-D7",
            "cli": {k: v for k, v in vars(args).items()},
            "subset": args.subset, "smoke": bool(args.subset),
            "deadline": {"minutes": args.deadline_min, "reserve_sec": args.reserve_sec,
                         "hit": False, "where": []},
            "stages": {}, "gates": {}, "errors": [],
        }

    # ------------------------------------------------------------ plumbing
    def log(self, msg):
        line = (f"[{time.strftime('%H:%M:%S')}][+{time.time() - self.t0:6.1f}s]"
                f"[left {max(0.0, self.deadline - time.time()):6.1f}s] {msg}")
        print(line, flush=True)
        self._logf.write(line + "\n")
        self._logf.flush()

    def write_report(self):
        self.R["generated_at"] = datetime.now(timezone.utc).isoformat()
        self.R["wall_seconds"] = round(time.time() - self.t0, 1)
        (self.out / "report.json").write_text(json.dumps(self.R, indent=2, default=str),
                                              encoding="utf-8")

    def deadline_cb(self, label):
        import lightgbm as lgb
        tr = self

        class DeadlineStop:
            order = 30

            def __init__(self):
                self.fired = False
                self.stopped_at = None

            def __call__(self, env):
                if time.time() >= tr.cur_fit_deadline:
                    self.fired = True
                    self.stopped_at = env.iteration + 1
                    tr.log(f"  [deadline] stopping {label} at iteration {self.stopped_at}")
                    tr.R["deadline"]["hit"] = True
                    tr.R["deadline"]["where"].append(f"fit:{label}")
                    raise lgb.callback.EarlyStopException(env.iteration, [])
        return DeadlineStop()

    def fit(self, M, target, weight, max_trees, label, cat_idx):
        import lightgbm as lgb
        n = len(M)
        rng = np.random.RandomState(SEED)
        idx = np.arange(n)
        rng.shuffle(idx)
        n_hold = max(1, int(HOLDOUT_FRAC * n))
        hold, tr = idx[:n_hold], idx[n_hold:]
        params = dict(boosting_type="gbdt", num_leaves=NUM_LEAVES, learning_rate=LEARNING_RATE,
                      n_estimators=int(max_trees), max_bin=MAX_BIN, device="cpu", max_depth=-1,
                      verbose=-1, objective="tweedie", tweedie_variance_power=TWEEDIE_VP,
                      cat_smooth=CAT_SMOOTH, cat_l2=CAT_L2, num_threads=self.threads)
        guard = self.deadline_cb(label)
        reg = lgb.LGBMRegressor(**params)
        reg.fit(M[tr], target[tr], sample_weight=weight[tr],
                eval_set=[(M[hold], target[hold])], eval_sample_weight=[weight[hold]],
                eval_metric="tweedie", categorical_feature=cat_idx,
                callbacks=[lgb.early_stopping(EARLY_STOPPING, verbose=False), guard])
        bi = int(getattr(reg, "best_iteration_", 0) or reg.booster_.num_trees())
        return reg.booster_, bi, guard

    @staticmethod
    def mib(booster, n):
        s = booster.model_to_string(num_iteration=n)
        return round(len(s.encode("utf-8")) / 1048576, 3)

    def time_predict(self, booster, M, n_iter):
        ts = []
        for _ in range(G5_REPS):
            t = time.perf_counter()
            booster.predict(M, num_iteration=n_iter, num_threads=self.threads)
            ts.append(time.perf_counter() - t)
        return float(np.median(ts)), ts

    # ---------------------------------------------------------------- run
    def run(self):
        import lightgbm as lgb
        import harness as H
        from rate_score import RateModel
        a, R = self.a, self.R
        R["lightgbm"] = lgb.__version__

        # P31 guard ---------------------------------------------------------
        waited = 0.0
        while True:
            fg = free_physical_gb()
            if fg >= a.min_free_gb or a.skip_ram_guard:
                break
            if waited >= a.ram_wait_min * 60:
                R["errors"].append(f"P31: free RAM {fg:.2f} GB < {a.min_free_gb} after "
                                   f"{waited / 60:.1f} min; not launched")
                self.write_report()
                raise SystemExit(3)
            self.log(f"P31: free physical RAM {fg:.2f} GB < {a.min_free_gb}; waiting 60 s")
            time.sleep(60)
            waited += 60
        R["p31"] = {"free_physical_gb_at_launch": round(fg, 2), "threshold_gb": a.min_free_gb,
                    "waited_s": waited, "threads": self.threads,
                    "deadline_min": a.deadline_min}
        self.t0 = time.time()
        self.deadline = self.t0 + float(a.deadline_min) * 60.0
        self.fit_deadline = self.deadline - float(a.reserve_sec)
        self.cur_fit_deadline = self.fit_deadline
        self.log(f"P31 ok: {fg:.2f} GB free; threads={self.threads}; deadline {a.deadline_min} min")

        # served bundle (read-only) ----------------------------------------
        if a.served_dir and Path(a.served_dir).is_dir():
            served_dir = Path(a.served_dir)
        else:
            served_dir = self.out / "_no_served_bundle"
            self.log("note: no served rate_v1 bundle (--served-dir absent or missing): "
                     "gate G3 served comparison skipped; the fit is unaffected")
        served_man = None
        if (served_dir / "manifest.json").exists():
            served_man = json.loads((served_dir / "manifest.json").read_text(encoding="utf-8"))
        R["served"] = {"dir": str(served_dir), "version": (served_man or {}).get("version"),
                       "partA_trees": ((served_man or {}).get("partA") or {}).get(
                           "recommended_num_iteration")}

        # corpus + split ------------------------------------------------------
        corpus = Path(a.corpus)
        t = time.perf_counter()
        cols = corpus_columns(str(corpus), self.code)
        parser = load_corpus(str(corpus), cols)
        R["corpus_columns_read"] = cols or "all (csv)"
        self.log(f"corpus {corpus.name}: {len(parser.df):,} rows after parser cleaning "
                 f"({time.perf_counter() - t:.1f}s); peak RSS {peak_rss_gb()} GB")
        R.setdefault("memory", {})["peak_rss_gb_after_load"] = peak_rss_gb()
        tgt = H.emission_target(self.code)
        X_train, y_train, X_val, y_val = H.make_split(parser, self.code, SPLIT_RATIO, SEED)
        fp = H.split_fingerprint(X_val)
        fp_emul, nval_emul = emulate_fingerprint(np.asarray(parser.df.index))
        R["split"] = {"seed": SEED, "ratio": SPLIT_RATIO, "n_train": int(len(X_train)),
                      "n_val": int(len(X_val)), "fingerprint": fp,
                      "fingerprint_emulated_from_index": fp_emul,
                      "emulation_agrees": bool(fp_emul == fp and nval_emul == len(X_val)),
                      "loader": "csv parser" if corpus.suffix.lower() == ".csv"
                      else "parquet via the same parser code (read_csv -> read_parquet)",
                      "env": H.env_versions()}
        R["corpus"] = {"path": str(corpus), "sha256": sha256_file(corpus),
                       "bytes": corpus.stat().st_size, "rows_clean": int(len(parser.df)),
                       "target": tgt}
        self.log(f"split n_train={len(X_train):,} n_val={len(X_val):,} fp={fp} "
                 f"(emulated {fp_emul})")
        extra = ["mpv"] if a.mpv else []
        if a.mpv and "mpv" not in parser.df.columns:
            raise SystemExit("--mpv given but the corpus has no mpv column")
        if extra:
            X_train = X_train.join(parser.df.loc[X_train.index, extra])
            X_val = X_val.join(parser.df.loc[X_val.index, extra])
        R["split"]["equals_v2_split"] = bool(fp == V2_FINGERPRINT and len(X_val) == V2_N_VAL)
        has = set(parser.df.columns)
        v2row_val = (parser.df.loc[X_val.index, "v2_row"].to_numpy()
                     if "v2_row" in has else None)
        pdp_val = (parser.df.loc[X_val.index, "precision_dp"].to_numpy()
                   if "precision_dp" in has else None)
        excl_tr_col = (parser.df.loc[X_train.index, "exclude_from_training"].to_numpy()
                       if "exclude_from_training" in has else None)
        excl_v_col = (parser.df.loc[X_val.index, "exclude_from_training"].to_numpy()
                      if "exclude_from_training" in has else None)
        ft_all = parser.df["fueltype"].astype(str).to_numpy()
        y_all = parser.df[tgt].astype(float).to_numpy()
        y9 = y_all[ft_all == "9"]
        ft9_zero = bool(len(y9) and np.all(y9 == 0))
        hard9 = electric_hardzero_rule(served_man, ft9_zero)
        R["electric"] = {"ft9_rows": int(len(y9)), "ft9_nonzero": int(np.sum(y9 != 0)),
                         "ft9_identically_zero": ft9_zero, "hardzero_applied": hard9,
                         "rule": "served manifest hardcoded_fueltype_output {'9': 0}"
                         if served_man is not None else "ft9 identically zero (no manifest)",
                         "conflict": bool(hard9 and not ft9_zero)}
        del y_all, ft_all, y9, parser
        gc.collect()

        # exclude_from_training: split on ALL rows above (fingerprint unchanged); drop the
        # flagged rows from the TRAINING half only; set them aside on the held-out half.
        ex = training_exclusion(excl_tr_col, excl_v_col)
        exR = {"present": ex["present"], "dropped_train_rows": ex["dropped_train_rows"],
               "excluded_val_rows": ex["excluded_val_rows"]}
        X_val_ex = y_val_ex = None
        if ex["present"]:
            kt, kv = ex["keep_train"], ex["keep_val"]
            yt_np = np.asarray(y_train, float)
            exR["dropped_train_y_sum"] = float(yt_np[~kt].sum())
            exR["dropped_train_county_years"] = int(
                X_train.loc[~kt, ["geoid", "year"]].astype(str).drop_duplicates().shape[0])
            exR["val_county_years"] = int(
                X_val.loc[~kv, ["geoid", "year"]].astype(str).drop_duplicates().shape[0])
            X_val_ex = X_val.loc[~kv]
            y_val_ex = np.asarray(y_val, float)[~kv]
            exR["excluded_val_y_sum"] = float(y_val_ex.sum())
            X_train, y_train = X_train.loc[kt], y_train.loc[kt]
            X_val, y_val = X_val.loc[kv], y_val.loc[kv]
            if v2row_val is not None:
                v2row_val = v2row_val[kv]
            if pdp_val is not None:
                pdp_val = pdp_val[kv]
            del yt_np
            gc.collect()
            self.log(f"exclude_from_training: dropped {ex['dropped_train_rows']:,} train rows "
                     f"({exR['dropped_train_county_years']} county-years); "
                     f"{ex['excluded_val_rows']:,} held-out rows scored separately")
        exR["rule"] = ("split computed on all rows (fingerprint unchanged); rows with "
                       "exclude_from_training == 1 dropped from the training half; on the "
                       "held-out half they are scored separately and excluded from the gate "
                       "metrics")
        R["exclude_from_training"] = exR

        if a.subset_frac:
            X_tr = X_train.sample(frac=float(a.subset_frac), random_state=SEED)
            y_tr = np.asarray(y_train.loc[X_tr.index], float)
        else:
            X_tr, y_tr = X_train, np.asarray(y_train, float)
        yv = np.asarray(y_val, float)
        R["corpus"]["train_rows_used"] = int(len(X_tr))
        R["corpus"]["subset_frac"] = a.subset_frac
        self.write_report()

        # =============================================== Part A' ===========
        vmt_tr = X_tr["vmt"].astype(float).to_numpy()
        pos_tr = vmt_tr > 0
        vmt_v = X_val["vmt"].astype(float).to_numpy()
        veh_v = X_val["vehicles"].astype(float).to_numpy()
        ft_v = X_val["fueltype"].astype(str).to_numpy()
        rt_v = X_val["roadtype"].astype(str).to_numpy()
        posv = vmt_v > 0
        if self.part == "B":
            # Part A' comes from the earlier --part A run (G2's two-part score, G5's ratio).
            pa_file = self.partA_from / "partA.txt"
            bA = lgb.Booster(model_file=str(pa_file))
            nA = int(bA.num_trees())
            prev = self.partA_from / "report_partA.json"
            R["partA"] = (json.loads(prev.read_text(encoding="utf-8")).get("partA", {})
                          if prev.exists() else {})
            R["partA"]["loaded_from"] = {"file": str(pa_file), "sha256": sha256_file(pa_file),
                                         "trees": nA, "report": str(prev)}
            curveA = R["partA"].get("curve", [{"trees": nA}])
            Ma_v = to_matrix(X_val.loc[posv], FEAT_CAT)
            rA_v = apply_electric(bA.predict(Ma_v, num_iteration=nA, num_threads=self.threads),
                                  ft_v[posv], hard9)
            yhatA_v = reconstruct_partA(vmt_v[posv], rA_v)
            self.log(f"=== --part B: Part A' loaded from {pa_file} ({nA} trees) ===")
        else:
            bA, nA, curveA, Ma_v, yhatA_v = self.run_partA(X_tr, y_tr, pos_tr, vmt_tr, X_val,
                                                           yv, vmt_v, ft_v, posv, hard9)
        if self.part == "A":
            self.finish_partA_only(a, corpus, fp, X_val, hard9, nA, curveA, yv, posv, yhatA_v)
            return
        self.write_report()

        # =============================================== Part B' ===========
        self.run_partB_and_gates(a, lgb, RateModel, corpus, fp, served_dir, served_man, hard9,
                                 X_tr, y_tr, pos_tr, X_val, yv, vmt_v, veh_v, ft_v, rt_v, posv,
                                 bA, nA, curveA, Ma_v, yhatA_v, v2row_val, pdp_val,
                                 X_val_ex, y_val_ex, extra)

    # ------------------------------------------------------------ Part A' fit
    def run_partA(self, X_tr, y_tr, pos_tr, vmt_tr, X_val, yv, vmt_v, ft_v, posv, hard9):
        a, R = self.a, self.R
        rate_a = y_tr[pos_tr] / vmt_tr[pos_tr]
        zi = float(np.mean(rate_a == 0)) if len(rate_a) else None
        R["partA"] = {"rows_train": int(pos_tr.sum()), "zero_inflation": zi,
                      "zero_inflation_bracket": zero_inflation_bracket(zi or 0.0),
                      "objective": "tweedie", "variance_power": TWEEDIE_VP,
                      "sample_weight": "vmt", "features": FEAT_CAT,
                      "num_leaves": NUM_LEAVES, "learning_rate": LEARNING_RATE,
                      "max_bin": MAX_BIN, "cat_smooth": CAT_SMOOTH, "cat_l2": CAT_L2,
                      "max_trees": a.partA_max_trees, "budgets": BUDGETS_A}
        self.log(f"=== Part A' fit: {pos_tr.sum():,} rows, zero-inflation {zi:.4f} ===")
        Ma = to_matrix(X_tr[pos_tr], FEAT_CAT)
        # Part A' may use PARTA_TIME_SHARE of the fit window; Part B' gets the rest.
        now = time.time()
        share = 1.0 if self.part == "A" else a.partA_time_share  # --part A: whole window
        self.cur_fit_deadline = now + share * max(0.0, self.fit_deadline - now)
        R["partA"]["fit_cutoff_s_from_start"] = round(self.cur_fit_deadline - self.t0, 1)
        t = time.perf_counter()
        bA, biA, gA = self.fit(Ma, rate_a, vmt_tr[pos_tr], a.partA_max_trees, "partA",
                               list(range(6)))
        R["partA"].update({"fit_seconds": round(time.perf_counter() - t, 1),
                           "trained_trees": int(bA.num_trees()), "best_iteration": biA,
                           "deadline_stopped": gA.fired,
                           "budgets_not_reached": [b for b in BUDGETS_A if b > bA.num_trees()],
                           "peak_rss_gb_after_fit": peak_rss_gb()})
        self.log(f"  Part A' trained {bA.num_trees()} trees in {R['partA']['fit_seconds']}s")
        del Ma, rate_a
        gc.collect()

        Ma_v = to_matrix(X_val.loc[posv], FEAT_CAT)
        curveA = []
        for n in budgets_to_score(BUDGETS_A, bA.num_trees()):
            r = apply_electric(bA.predict(Ma_v, num_iteration=n, num_threads=self.threads),
                               ft_v[posv], hard9)
            sc = score(yv[posv], reconstruct_partA(vmt_v[posv], r))
            sc.update({"trees": n, "mib": self.mib(bA, n)})
            curveA.append(sc)
            self.log(f"  A' @{n}t MAE%={sc['mae_pct_of_mean']:.4f} R2={sc['r2']:.6f} "
                     f"tot={sc['totals_ratio']:.5f} {sc['mib']} MiB")
        pd.DataFrame(curveA)[["trees", "n", "mae", "mae_pct_of_mean", "rmse", "r2",
                              "totals_ratio", "n_negative_preds", "mib"]] \
            .to_csv(self.out / "curve_A.csv", index=False)
        recA = recommend_budget(curveA)
        R["partA"]["recommended"] = recA
        R["partA"]["curve"] = curveA
        nA = recA["trees"]
        bA.save_model(str(self.out / "partA.txt"), num_iteration=nA)
        rA_v = apply_electric(bA.predict(Ma_v, num_iteration=nA, num_threads=self.threads),
                              ft_v[posv], hard9)
        yhatA_v = reconstruct_partA(vmt_v[posv], rA_v)
        self.log(f"  Part A' recommended {nA} trees")
        self.write_report()
        return bA, nA, curveA, Ma_v, yhatA_v

    # ------------------------------------------------------------ --part A
    def finish_partA_only(self, a, corpus, fp, X_val, hard9, nA, curveA, yv, posv, yhatA_v):
        R = self.R
        G = R["gates"]
        if a.gate_s:
            gs = json.loads(Path(a.gate_s).read_text(encoding="utf-8"))
            G["G1_corpus_gate_s"] = {"source": a.gate_s, **gate_s_verdict(gs)}
        else:
            G["G1_corpus_gate_s"] = {"passed": None, "value": "n/a in smoke"}
        G["G2_partA_prime"] = {
            "trees": nA, "rows": "held-out vmt > 0",
            **{k: score(yv[posv], yhatA_v)[k] for k in
               ("n", "mae", "mae_pct_of_mean", "rmse", "r2", "totals_ratio",
                "n_negative_preds")},
            "targets": "full precision (corpus v3); held-out rows with exclude_from_training == 0",
            "on_1dp_targets": {k: score(round_half_away_1dp(yv[posv]), yhatA_v)[k] for k in
                               ("mae", "mae_pct_of_mean", "r2", "totals_ratio")},
            "two_part_all_rows": "computed by the --part B run"}
        R["memory"]["peak_rss_gb_end"] = peak_rss_gb()
        G1 = G["G1_corpus_gate_s"].get("passed")
        R["gate_verdicts"] = {"G1": "n/a" if G1 is None else ("PASS" if G1 else "FAIL"),
                              "G2": "REPORTED (no threshold; plan D7)",
                              "G3": "pending --part B", "G4": "pending --part B",
                              "G5": "pending --part B"}
        R["stages"]["done"] = "OK (--part A)"
        self.write_report()
        # the --part B run (same out dir) overwrites report.json; keep this one beside it
        (self.out / "report_partA.json").write_text(
            (self.out / "report.json").read_text(encoding="utf-8"), encoding="utf-8")
        self.log(f"done (--part A) -> {self.out}")

    # ------------------------------------------------------------ G3 comparators
    def g3_baselines(self, lgb, RateModel, served_dir, served_man, hard9, X_tr, y_tr, pos_tr,
                     X_val, rt1v, y_rt1, y1_rt1, ft_v):
        """Served Part B (rate_v1, read-only) and the per-key lookup on the G3 rows.
        The served model is scored once in full at vehicles = 0 (as trained); population
        sensitivity is checked on a 200k-row draw and, only if it is NOT ignored there,
        the full rows are scored at population too (saves ~60 s of the deadline)."""
        R = self.R
        out = {"sbB": None, "p_v0": None, "p_pop": None, "served_v0": None,
               "served_v0_1dp": None}
        if (served_dir / "partB.txt").exists() and served_man is not None:
            t = time.perf_counter()
            sbA = lgb.Booster(model_file=str(served_dir / "partA.txt"))
            sbB = lgb.Booster(model_file=str(served_dir / "partB.txt"))
            rm = RateModel(sbA, sbB, n_trees=R["served"]["partA_trees"],
                           hardcode_ft9=bool(served_man.get("hardcoded_fueltype_output")),
                           num_threads=self.threads)
            df_rt1 = X_val.loc[rt1v, FEAT_CAT + ["vmt", "vehicles"]].copy()
            df0 = df_rt1.copy()
            df0["vehicles"] = 0.0
            p_v0 = rm.predict(df0)
            del df0
            n = len(df_rt1)
            pick = (np.sort(np.random.RandomState(SEED).choice(n, size=min(200_000, n),
                                                                replace=False))
                    if n else np.array([], dtype=int))
            p_pop_s = rm.predict(df_rt1.iloc[pick]) if n else np.array([])
            dpop = float(np.max(np.abs(p_pop_s - p_v0[pick]))) if n else None
            if dpop is not None and dpop != 0.0:
                p_pop, pop_basis = rm.predict(df_rt1), "all G3 rows"
            else:
                p_pop, pop_basis = p_v0, ("identical to vehicles = 0 on a 200k-row draw "
                                          "(max abs diff 0.0), so the full-row score is the "
                                          "vehicles = 0 score")
            del df_rt1
            s_v0, s_pop = score(y_rt1, p_v0), score(y_rt1, p_pop)
            out.update({"sbB": sbB, "p_v0": p_v0, "p_pop": p_pop,
                        "served_v0": {k: s_v0.get(k) for k in ("mae", "totals_ratio", "r2")},
                        "served_v0_1dp": {k: score(y1_rt1, p_v0).get(k)
                                          for k in ("mae", "totals_ratio", "r2")}})
            out["served_record"] = {
                "file": str(served_dir / "partB.txt"), "trees": int(sbB.num_trees()),
                "scored_with": "rate_score.RateModel (vmt == 0 -> Part B)",
                "as_trained_vehicles0": out["served_v0"],
                "at_population": {k: s_pop.get(k) for k in ("mae", "totals_ratio", "r2")},
                "at_population_basis": pop_basis,
                "max_abs_diff_population_vs_vehicles0": dpop,
                "population_check_rows": int(len(pick)),
                "ignores_population": (None if dpop is None else bool(dpop == 0.0)),
                "seconds": round(time.perf_counter() - t, 1)}
            self.log(f"  served Part B on G3 rows: MAE {s_v0.get('mae'):.4f} "
                     f"tot {s_v0.get('totals_ratio'):.5f} ({out['served_record']['seconds']}s)")
        else:
            out["served_record"] = {"value": "no served Part B booster (constant zero or absent)"}
        veh_tr = X_tr["vehicles"].astype(float).to_numpy()
        rt_tr = X_tr["roadtype"].astype(str).to_numpy()
        m = (~pos_tr) & (veh_tr > 0) & (rt_tr == "1")
        tr_df = X_tr.loc[m, ["geoid", "sourcetype", "fueltype", "regclass", "vehicles"]].copy()
        tr_df["_y"] = y_tr[m]
        te_df = X_val.loc[rt1v, ["geoid", "sourcetype", "fueltype", "regclass", "vehicles"]]
        p_lk, used = lookup_comparator(tr_df, te_df)
        p_lk = apply_electric(p_lk, ft_v[rt1v], hard9)
        s_lk = score(y_rt1, p_lk)
        out.update({"p_lk": p_lk, "lookup_used": used, "s_lk": s_lk,
                    "lookup": {k: s_lk.get(k) for k in ("mae", "totals_ratio", "r2")},
                    "lookup_1dp": {k: score(y1_rt1, p_lk).get(k)
                                   for k in ("mae", "totals_ratio", "r2")}})
        return out

    # ------------------------------------------------------------ G5 per budget
    def g5_curve(self, bA, nA, Ma_v, bB, Mb_v, budgets):
        """100k-row predict cost, 4 threads, median of 3: Part A' at its chosen budget, then
        each Part B' budget by prefix truncation of the fitted booster."""
        MA, MB = tile(Ma_v), tile(Mb_v)
        free = free_physical_gb()
        tA, tsA = self.time_predict(bA, MA, nA)
        res = {"rows": G5_ROWS, "threads": self.threads, "reps": G5_REPS,
               "free_physical_gb_at_measurement": round(free, 2),
               "rows_source": "held-out rows of each part's own routing, tiled to 100,000",
               "partA_trees": nA, "partA_median_s": tA, "partA_runs_s": tsA,
               "partB_median_s": {}, "partB_runs_s": {}, "ratios": {}}
        for n in budgets:
            tB, tsB = self.time_predict(bB, MB, int(n))
            res["partB_median_s"][str(n)] = tB
            res["partB_runs_s"][str(n)] = tsB
            res["ratios"][str(n)] = tB / tA if tA > 0 else None
        self.log("  G5 per budget (B'/A'@" + str(nA) + "): " + ", ".join(
            f"@{k} {v:.2f}x" for k, v in res["ratios"].items()))
        return res

    # ------------------------------------------------------------ Part B' + gates
    def run_partB_and_gates(self, a, lgb, RateModel, corpus, fp, served_dir, served_man, hard9,
                            X_tr, y_tr, pos_tr, X_val, yv, vmt_v, veh_v, ft_v, rt_v, posv,
                            bA, nA, curveA, Ma_v, yhatA_v, v2row_val, pdp_val,
                            X_val_ex, y_val_ex, extra):
        R = self.R
        veh_tr = X_tr["vehicles"].astype(float).to_numpy()
        rt_tr = X_tr["roadtype"].astype(str).to_numpy()
        b_tr = (~pos_tr) & (veh_tr > 0)
        noact_tr = (~pos_tr) & (veh_tr <= 0)
        b_v = (~posv) & (veh_v > 0)
        noact_v = (~posv) & (veh_v <= 0)
        featB = FEAT_CAT + extra
        R["partB"] = {
            "rows_train": int(b_tr.sum()),
            "rows_train_rt1": int((b_tr & (rt_tr == "1")).sum()),
            "rows_train_road_zero_vmt": int((b_tr & (rt_tr != "1")).sum()),
            "rt1_rows_with_vmt_gt0_train": int(((rt_tr == "1") & pos_tr).sum()),
            "excluded_no_activity_y_gt0": {
                "train_rows": int((noact_tr & (y_tr > 0)).sum()),
                "train_y_sum": float(y_tr[noact_tr & (y_tr > 0)].sum()),
                "val_rows": int((noact_v & (yv > 0)).sum()),
                "val_y_sum": float(yv[noact_v & (yv > 0)].sum()),
                "val_y_share_of_total": float(yv[noact_v & (yv > 0)].sum() / yv.sum())
                if yv.sum() else None,
                "note": "vmt == 0, vehicles == 0, y > 0: no activity to carry a rate; "
                        "predicted 0 by structure (plan R3)"},
            "no_activity_y0_train_rows": int((noact_tr & (y_tr <= 0)).sum()),
            "features": featB, "objective": "tweedie", "variance_power": TWEEDIE_VP,
            "sample_weight": "vehicles", "target": "y / vehicles",
            "reconstruct": "population_x_rate", "budgets": BUDGETS_B,
            "max_trees": a.partB_max_trees, "mpv": bool(a.mpv),
        }
        tgt_sum_b = float(y_tr[b_tr].sum())
        const0 = partB_is_constant_zero(self.code, tgt_sum_b)
        R["partB"]["constant_zero"] = const0
        rhatB_v = np.zeros(int(b_v.sum()))
        nB, bB = None, None
        Mb_v = to_matrix(X_val.loc[b_v], featB)
        rt1v = b_v & (rt_v == "1")
        rt1_in_b = rt_v[b_v] == "1"
        y_rt1 = yv[rt1v]
        y1_rt1 = round_half_away_1dp(y_rt1)
        if const0:
            self.log("=== Part B' = constant_zero (wear code or zero-sum target) ===")
            R["partB"]["recommended"] = {"trees": 0, "rule": "constant_zero"}
            curveB = []
        else:
            vb_tr = veh_tr[b_tr]
            rate_b = y_tr[b_tr] / vb_tr
            self.log(f"=== Part B' fit: {b_tr.sum():,} rows (rt1 "
                     f"{R['partB']['rows_train_rt1']:,}) ===")
            Mb = to_matrix(X_tr[b_tr], featB)
            # Part B' gets the time Part A' left, less the scoring reserve.
            self.cur_fit_deadline = self.fit_deadline
            R["partB"]["fit_cutoff_s_from_start"] = round(self.fit_deadline - self.t0, 1)
            t = time.perf_counter()
            bB, biB, gB = self.fit(Mb, rate_b, vb_tr, a.partB_max_trees, "partB",
                                   list(range(6)))
            R["partB"].update({"fit_seconds": round(time.perf_counter() - t, 1),
                               "trained_trees": int(bB.num_trees()), "best_iteration": biB,
                               "deadline_stopped": gB.fired,
                               "budgets_not_reached": [b for b in BUDGETS_B
                                                       if b > bB.num_trees()],
                               "peak_rss_gb_after_fit": peak_rss_gb(),
                               "zero_inflation": float(np.mean(rate_b == 0))})
            self.log(f"  Part B' trained {bB.num_trees()} trees in {R['partB']['fit_seconds']}s")
            del Mb, rate_b
            gc.collect()
            curveB = []
            rt1_b = rt1_in_b
            for n in budgets_to_score(BUDGETS_B, bB.num_trees()):
                rh = apply_electric(bB.predict(Mb_v, num_iteration=n, num_threads=self.threads),
                                    ft_v[b_v], hard9)
                yh = reconstruct_partB(veh_v[b_v], rh)
                sc = score(yv[b_v], yh)
                s1 = score(yv[b_v][rt1_b], yh[rt1_b])
                s1d = score(y1_rt1, yh[rt1_b])
                sc.update({"trees": n, "mib": self.mib(bB, n), "rt1_mae": s1.get("mae"),
                           "rt1_r2": s1.get("r2"), "rt1_totals_ratio": s1.get("totals_ratio"),
                           "rt1_mae_1dp": s1d.get("mae"),
                           "rt1_totals_ratio_1dp": s1d.get("totals_ratio")})
                curveB.append(sc)
                self.log(f"  B' @{n}t MAE%={sc['mae_pct_of_mean']:.4f} R2={sc['r2']:.6f} "
                         f"tot={sc['totals_ratio']:.5f} rt1 MAE={s1.get('mae'):.4f} "
                         f"{sc['mib']} MiB")
            pd.DataFrame(curveB)[["trees", "n", "mae", "mae_pct_of_mean", "rmse", "r2",
                                  "totals_ratio", "rt1_mae", "rt1_r2", "rt1_totals_ratio",
                                  "n_negative_preds", "mib"]] \
                .to_csv(self.out / "curve_B.csv", index=False)
            R["partB"]["rtw_rule_budget"] = recommend_budget(curveB)
        # G3 comparators (served Part B, lookup) are needed BEFORE the Part B' budget is
        # chosen: the card-225 rule selects on G3 and G5 together.
        base = self.g3_baselines(lgb, RateModel, served_dir, served_man, hard9, X_tr, y_tr,
                                 pos_tr, X_val, rt1v, y_rt1, y1_rt1, ft_v)
        if not const0:
            # G5 per budget: A' at its chosen budget vs prefix-truncated B' (after the fit).
            g5c = self.g5_curve(bA, nA, Ma_v, bB, Mb_v, [r["trees"] for r in curveB])
            for r in curveB:
                v = g3_budget_verdict(r["rt1_mae"], r["rt1_totals_ratio"],
                                      base["served_v0"], base["lookup"])
                v1 = g3_budget_verdict(r["rt1_mae_1dp"], r["rt1_totals_ratio_1dp"],
                                       base["served_v0_1dp"], base["lookup_1dp"])
                r["g3"] = v["comparisons"]
                r["g3_passed"] = v["passed"]
                r["g3_passed_1dp"] = v1["passed"]
                r["g5_ratio"] = g5c["ratios"].get(str(r["trees"]))
                r["g5_median_s"] = g5c["partB_median_s"].get(str(r["trees"]))
            sel = select_partB_budget(curveB)
            sel["g5_timing"] = g5c
            R["partB"]["selection"] = sel
            nB = sel["trees"]
            if nB is None:  # nothing passes G3: keep the cheapest budget, escalate
                nB = int(min(r["trees"] for r in curveB))
                sel["fallback_trees"] = nB
            recB = {"trees": nB, "rule": sel["rule"], "basis": sel["basis"],
                    "escalate": sel["escalate"]}
            R["partB"]["recommended"] = recB
            pd.DataFrame([{k: r.get(k) for k in
                           ("trees", "rt1_mae", "rt1_totals_ratio", "rt1_mae_1dp",
                            "g3_passed", "g3_passed_1dp", "g5_median_s", "g5_ratio")}
                          for r in curveB]).to_csv(self.out / "selection_B.csv", index=False)
            bB.save_model(str(self.out / "partB.txt"), num_iteration=nB)
            # every trained tree too, so a later rule change can re-select without a refit
            bB.save_model(str(self.out / "partB_full.txt"))
            rhatB_v = apply_electric(bB.predict(Mb_v, num_iteration=nB,
                                                num_threads=self.threads), ft_v[b_v], hard9)
            self.log(f"  Part B' recommended {nB} trees")
        R["partB"]["curve"] = curveB
        yhatB_v = reconstruct_partB(veh_v[b_v], rhatB_v)
        self.write_report()

        # =============================================== gates =============
        G = R["gates"]
        # G1 -----------------------------------------------------------------
        if a.gate_s:
            gs = json.loads(Path(a.gate_s).read_text(encoding="utf-8"))
            G["G1_corpus_gate_s"] = {"source": a.gate_s, **gate_s_verdict(gs)}
        else:
            G["G1_corpus_gate_s"] = {"passed": None, "value": "n/a in smoke"}

        # G2 -----------------------------------------------------------------
        full = np.zeros(len(yv))
        full[posv] = yhatA_v
        full[b_v] = yhatB_v
        G["G2_partA_prime"] = {
            "trees": nA, "rows": "held-out vmt > 0",
            **{k: score(yv[posv], yhatA_v)[k] for k in
               ("n", "mae", "mae_pct_of_mean", "rmse", "r2", "totals_ratio",
                "n_negative_preds")},
            "two_part_all_rows": {k: score(yv, full)[k] for k in
                                  ("n", "mae", "mae_pct_of_mean", "r2", "totals_ratio",
                                   "n_negative_preds")},
            "targets": "full precision (corpus v3); held-out rows with exclude_from_training == 0",
            "on_1dp_targets": {k: score(round_half_away_1dp(yv[posv]), yhatA_v)[k] for k in
                               ("mae", "mae_pct_of_mean", "r2", "totals_ratio")},
            "two_part_all_rows_on_1dp_targets": {
                k: score(round_half_away_1dp(yv), full)[k] for k in
                ("mae", "mae_pct_of_mean", "r2", "totals_ratio")},
        }
        rt1_all = rt_v == "1"
        R["offnetwork_share_heldout"] = {
            "rows": "held-out, exclude_from_training == 0",
            "rt1_y_sum": float(yv[rt1_all].sum()), "all_y_sum": float(yv.sum()),
            "rt1_share": float(yv[rt1_all].sum() / yv.sum()) if yv.sum() else None,
            "rt1_pop_gt0_share_of_rt1": float(yv[b_v & rt1_all].sum() / yv[rt1_all].sum())
            if yv[rt1_all].sum() else None,
            "rt1_rows": int(rt1_all.sum()), "rt1_rows_pop_gt0": int((b_v & rt1_all).sum()),
        }

        # G3 -----------------------------------------------------------------
        cand = score(y_rt1, yhatB_v[rt1_in_b])
        g3 = {"rows": "held-out roadtype 1, vehicles > 0", "n": int(rt1v.sum()),
              "rt1_vehicles0_rows_val": int(((rt_v == "1") & ~b_v).sum()),
              "partB_prime": {"trees": nB, "mae": cand.get("mae"),
                              "totals_ratio": cand.get("totals_ratio"), "r2": cand.get("r2")},
              "served_partB": base["served_record"]}
        sbB, p_v0, p_pop = base["sbB"], base["p_v0"], base["p_pop"]
        p_lk, used, s_lk = base["p_lk"], base["lookup_used"], base["s_lk"]
        g3["lookup_comparator"] = {"mae": s_lk.get("mae"), "totals_ratio": s_lk.get("totals_ratio"),
                                   "r2": s_lk.get("r2"), "rows_by_key_level": used,
                                   "source": "train-half roadtype-1 rows, median y/vehicles"}

        # Leak check: rate_v1 Part B trained on v2's train split; rows of this held-out
        # that were in v2's train split are in-sample for it. Re-score on the rows that
        # were v2 held-out too (needs a v2_row column in the corpus).
        if v2row_val is not None:
            lf = v2_heldout_mask(v2row_val[rt1v])
            sub = {"n": int(lf.sum()), "share_of_g3_rows": float(lf.mean()) if len(lf) else None,
                   "partB_prime": {k: score(y_rt1[lf], yhatB_v[rt1_in_b][lf]).get(k)
                                   for k in ("mae", "totals_ratio", "r2")},
                   "lookup_comparator": {k: score(y_rt1[lf], p_lk[lf]).get(k)
                                         for k in ("mae", "totals_ratio", "r2")}}
            if sbB is not None:
                sub["served_partB_vehicles0"] = {k: score(y_rt1[lf], p_v0[lf]).get(k)
                                                 for k in ("mae", "totals_ratio", "r2")}
            sub["note"] = ("rows that were ALSO in the v2 held-out split: rate_v1 never "
                           "trained on them; the full-row served numbers above are partly "
                           "in-sample for rate_v1")
            g3["leak_free_v2_heldout_subset"] = sub
        else:
            g3["leak_free_v2_heldout_subset"] = {
                "value": "corpus has no v2_row column; served Part B numbers are partly "
                         "in-sample (it trained on v2's train split)"}

        def _dev(x):
            return None if x is None else abs(x - 1.0)
        sv0 = (g3.get("served_partB") or {}).get("as_trained_vehicles0") or {}
        g3["comparisons"] = g3_budget_verdict(cand.get("mae"), cand.get("totals_ratio"),
                                              sv0 or None, s_lk)["comparisons"]
        g3["comparisons_basis"] = ("full-precision targets; served Part B as trained "
                                   "(vehicles = 0); rows rt1, vehicles > 0, "
                                   "exclude_from_training == 0")
        g3["passed"] = (None if any(v is None for v in g3["comparisons"].values())
                        else bool(all(g3["comparisons"].values())))
        if R["split"].get("equals_v2_split"):
            g3["fairness"] = (
                "corpus v3 reproduces the v2 split exactly (fingerprint "
                f"{V2_FINGERPRINT}, n_val {V2_N_VAL:,}), so today's served Part B (trained on "
                "v2's train half) is OUT-OF-SAMPLE on every G3 row; all models are scored on "
                "the same held-out rt1 rows")
        # Same rows against targets rounded to 1 dp half away from zero (what the served
        # model trained on), so the comparison is not confounded by the precision change.
        y1 = round_half_away_1dp(y_rt1)
        t1 = {"targets": "round_half_away_1dp(full-precision target)",
              "partB_prime": {k: score(y1, yhatB_v[rt1_in_b]).get(k)
                              for k in ("mae", "totals_ratio", "r2")},
              "lookup_comparator": {k: score(y1, p_lk).get(k)
                                    for k in ("mae", "totals_ratio", "r2")}}
        if sbB is not None:
            t1["served_partB_vehicles0"] = {k: score(y1, p_v0).get(k)
                                            for k in ("mae", "totals_ratio", "r2")}
            t1["served_partB_population"] = {k: score(y1, p_pop).get(k)
                                             for k in ("mae", "totals_ratio", "r2")}
            t1["comparisons"] = g3_budget_verdict(
                t1["partB_prime"]["mae"], t1["partB_prime"]["totals_ratio"],
                t1["served_partB_vehicles0"], t1["lookup_comparator"])["comparisons"]
            t1["passed"] = all(t1["comparisons"].values())
        g3["on_1dp_targets"] = t1
        if pdp_val is not None:
            g3["precision_dp_rows"] = {str(k): int(v) for k, v in
                                       zip(*np.unique(pdp_val[rt1v], return_counts=True))}
        G["G3_partB_prime_rt1"] = g3

        # G4 -----------------------------------------------------------------
        idx_rt1 = np.flatnonzero(rt1_in_b)
        rs = np.random.RandomState(SEED)
        pick = rs.choice(idx_rt1, size=min(G4_N, len(idx_rt1)), replace=False) \
            if len(idx_rt1) else np.array([], dtype=int)
        V = veh_v[b_v][pick]
        rh = rhatB_v[pick]
        ladder = np.vstack([reconstruct_partB(V * m, rh) for m in G4_LADDER])
        mono = np.all(np.diff(ladder, axis=0) >= 0, axis=0)
        G["G4_direction"] = {
            "n": int(len(pick)), "ladder": G4_LADDER,
            "monotone_share": float(np.mean(mono)) if len(pick) else None,
            "v0_exact_zero": bool(np.all(ladder[0] == 0.0)) if len(pick) else None,
            "v0_max_abs": float(np.max(np.abs(ladder[0]))) if len(pick) else None,
            "sum_by_multiplier": [float(x) for x in ladder.sum(axis=1)],
            "n_rhat_positive": int(np.sum(rh > 0)),
        }
        G["G4_direction"]["passed"] = (None if not len(pick) else bool(
            G["G4_direction"]["monotone_share"] == 1.0 and G["G4_direction"]["v0_exact_zero"]))

        # G5 -----------------------------------------------------------------
        if bB is not None and len(Mb_v):
            g5c = R["partB"]["selection"]["g5_timing"]
            tA = g5c["partA_median_s"]
            tB = g5c["partB_median_s"][str(nB)]
            g5 = {"rows": G5_ROWS, "threads": self.threads, "reps": G5_REPS,
                  "free_physical_gb_at_measurement": g5c["free_physical_gb_at_measurement"],
                  "caveat": G5_CAVEAT, "rows_source": g5c["rows_source"],
                  "partA_prime": {"trees": nA, "median_s": tA, "runs_s": g5c["partA_runs_s"],
                                  "us_per_row": 1e6 * tA / G5_ROWS},
                  "partB_prime": {"trees": nB, "median_s": tB,
                                  "runs_s": g5c["partB_runs_s"][str(nB)],
                                  "us_per_row": 1e6 * tB / G5_ROWS},
                  "ratio_B_over_A": tB / tA if tA > 0 else None,
                  "le_2x": bool(tB <= 2.0 * tA),
                  "per_budget_ratios": g5c["ratios"]}
            if sbB is not None:
                MBs = tile(to_matrix(X_val.loc[b_v], FEAT_CAT + ["vehicles"]))
                tS, tsS = self.time_predict(sbB, MBs, None)
                g5["served_partB_context"] = {"trees": int(sbB.num_trees()), "median_s": tS,
                                              "runs_s": tsS, "us_per_row": 1e6 * tS / G5_ROWS,
                                              "ratio_over_partA_prime": tS / tA if tA else None}
                del MBs
        else:
            g5 = {"rows": G5_ROWS, "threads": self.threads, "caveat": G5_CAVEAT,
                  "partA_prime": {"trees": nA}}
            g5["partB_prime"] = {"trees": 0, "value": "constant_zero: no booster to time"}
            g5["ratio_B_over_A"] = 0.0
            g5["le_2x"] = True
        g5["passed"] = g5["le_2x"]
        G["G5_predict_cost"] = g5
        self.write_report()

        # excluded held-out rows (exclude_from_training == 1): scored, not gated ----------
        if X_val_ex is not None and len(X_val_ex):
            vm = X_val_ex["vmt"].astype(float).to_numpy()
            vh = X_val_ex["vehicles"].astype(float).to_numpy()
            fx = X_val_ex["fueltype"].astype(str).to_numpy()
            rx = X_val_ex["roadtype"].astype(str).to_numpy()
            pe = np.zeros(len(X_val_ex))
            pa_ = vm > 0
            if pa_.any():
                pe[pa_] = reconstruct_partA(vm[pa_], apply_electric(
                    bA.predict(to_matrix(X_val_ex.loc[pa_], FEAT_CAT), num_iteration=nA,
                               num_threads=self.threads), fx[pa_], hard9))
            pb_ = (~pa_) & (vh > 0)
            if pb_.any() and bB is not None:
                pe[pb_] = reconstruct_partB(vh[pb_], apply_electric(
                    bB.predict(to_matrix(X_val_ex.loc[pb_], featB), num_iteration=nB,
                               num_threads=self.threads), fx[pb_], hard9))
            r1 = pb_ & (rx == "1")
            R["exclude_from_training"]["heldout_scored_separately"] = {
                "all_rows": {k: score(y_val_ex, pe).get(k) for k in
                             ("n", "mae", "mae_pct_of_mean", "r2", "totals_ratio", "sum_y",
                              "sum_yhat")},
                "rt1_pop_gt0": {k: score(y_val_ex[r1], pe[r1]).get(k) for k in
                                ("n", "mae", "r2", "totals_ratio", "sum_y", "sum_yhat")},
                "note": "partial MOVES orders (truth is a partial run): a totals ratio > 1 "
                        "is expected and is NOT a model error; excluded from every gate"}
        R["memory"]["peak_rss_gb_end"] = peak_rss_gb()

        def _v(x):
            return "n/a" if x is None else ("PASS" if x else "FAIL")
        R["gate_verdicts"] = {
            "G1": _v(G["G1_corpus_gate_s"].get("passed")),
            "G2": "REPORTED (no threshold; plan D7)",
            "G3": _v(g3.get("passed")),
            "G4": _v(G["G4_direction"].get("passed")),
            "G5": _v(g5.get("passed")),
        }
        self.write_report()

        # manifest ------------------------------------------------------------
        files = {"partA.txt": sha256_file(self.out / "partA.txt")}
        if bB is not None:
            files["partB.txt"] = sha256_file(self.out / "partB.txt")
        man = {
            "schema": "movesai-rate-serving/1", "version": VERSION, "kind": "two-part-rate",
            "pollutant": self.code, "source_run": str(self.out.relative_to(REPO_ROOT))
            if str(self.out).startswith(str(REPO_ROOT)) else str(self.out),
            "smoke": bool(a.subset), "subset": a.subset,
            "routing": "vmt>0 -> Part A (rate per mile); vmt==0 -> Part B (rate per vehicle)",
            "clamp_nonneg": True,
            "hardcoded_fueltype_output": {"9": 0} if hard9 else {},
            "partA": {"role": "rate", "file": "partA.txt", "features": FEAT_CAT,
                      "categorical_features": FEAT_CAT, "objective": "tweedie",
                      "variance_power": TWEEDIE_VP, "link": "identity",
                      "reconstruct": "yhat = vmt * max(0, rate_hat)",
                      "training_weight": "vmt", "cat_smooth": CAT_SMOOTH, "cat_l2": CAT_L2,
                      "target_scale": 1.0, "year_feature": "categorical",
                      "budgets_scored": [r["trees"] for r in curveA],
                      "recommended_num_iteration": nA, "file_contains_trees": nA},
            # "strategy" is the key serving reads (app/scripts/functions.R load path and
            # rate_validation_block); "constant_zero" is kept for promote_rate_v2.py.
            "partB": ({"role": "rate_per_vehicle", "strategy": "constant_zero",
                       "constant_zero": True, "file": None,
                       "reconstruct": "population_x_rate"} if bB is None else
                      {"role": "rate_per_vehicle", "constant_zero": False, "file": "partB.txt",
                       "features": featB, "categorical_features": FEAT_CAT,
                       "objective": "tweedie", "variance_power": TWEEDIE_VP, "link": "identity",
                       "reconstruct": "population_x_rate",
                       "reconstruct_formula": "yhat = vehicles * max(0, rate_hat)",
                       "training_rows": "vmt == 0 and vehicles > 0",
                       "training_weight": "vehicles", "cat_smooth": CAT_SMOOTH,
                       "cat_l2": CAT_L2, "budgets_scored": [r["trees"] for r in curveB],
                       "recommended_num_iteration": nB, "file_contains_trees": nB,
                       "selection_rule": (R["partB"].get("selection") or {}).get("rule"),
                       "full_booster_local": "partB_full.txt (all trained trees, local)"}),
            "split": {"seed": SEED, "ratio": SPLIT_RATIO, "fingerprint": fp,
                      "n_val": int(len(X_val))},
            "corpus": {"path": str(corpus), "sha256": R["corpus"]["sha256"]},
            "sha256": files,
            "gates_report": "report.json",
            "gate_verdicts": R["gate_verdicts"],
            "generated_at": datetime.now(timezone.utc).isoformat(),
        }
        (self.out / "manifest.json").write_text(json.dumps(man, indent=2), encoding="utf-8")
        R["stages"]["done"] = "OK"
        self.write_report()
        self.log(f"done -> {self.out}")


def reselect(run_dir: str, timing_rows: str, threads: int = 4) -> dict:
    """Re-apply the card-225 Part B' rule to a finished run WITHOUT retraining: G3 per
    budget from the run's own curve (its rt1 rows are exactly the G3 rows) against its
    recorded served Part B and lookup numbers; G5 re-timed on prefix truncations of the
    saved boosters (budgets above the trees partB.txt holds cannot be timed; they are
    marked FAIL only when the largest timed budget already fails, since prefix predict cost
    does not fall with more trees). Rewrites report.json and manifest.json in place;
    boosters are not touched."""
    import lightgbm as lgb
    d = Path(run_dir)
    R = json.loads((d / "report.json").read_text(encoding="utf-8"))
    man = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
    bA = lgb.Booster(model_file=str(d / "partA.txt"))
    bB = lgb.Booster(model_file=str(d / "partB.txt"))
    nA, nB_file = int(bA.num_trees()), int(bB.num_trees())
    featB = man["partB"]["features"]
    df = pd.read_parquet(timing_rows,
                         columns=sorted(set(FEAT_CAT + featB + ["vmt", "vehicles"])))
    va, vh = df["vmt"].to_numpy(float), df["vehicles"].to_numpy(float)
    MA = tile(to_matrix(df[va > 0], FEAT_CAT))
    MB = tile(to_matrix(df[(va == 0) & (vh > 0)], featB))
    thr = max(1, int(threads))

    def tp(b, M, n):
        ts = []
        for _ in range(G5_REPS):
            t = time.perf_counter()
            b.predict(M, num_iteration=n, num_threads=thr)
            ts.append(time.perf_counter() - t)
        return float(np.median(ts)), ts

    free = free_physical_gb()
    tA, tsA = tp(bA, MA, nA)
    g3 = R["gates"]["G3_partB_prime_rt1"]
    served = g3["served_partB"]["as_trained_vehicles0"]
    lookup = {k: g3["lookup_comparator"][k] for k in ("mae", "totals_ratio")}
    g5 = {"rows": G5_ROWS, "threads": thr, "reps": G5_REPS,
          "free_physical_gb_at_measurement": round(free, 2), "caveat": G5_CAVEAT,
          "rows_source": f"{Path(timing_rows).name} (v3 code-path sample), each part's own "
                         "routing, tiled to 100,000",
          "partA_trees": nA, "partA_median_s": tA, "partA_runs_s": tsA,
          "partB_median_s": {}, "partB_runs_s": {}, "ratios": {}, "not_timeable": []}
    curve = R["partB"]["curve"]
    for r in curve:
        n = int(r["trees"])
        v = g3_budget_verdict(r["rt1_mae"], r["rt1_totals_ratio"], served, lookup)
        r["g3"], r["g3_passed"] = v["comparisons"], v["passed"]
        if n <= nB_file:
            tB, tsB = tp(bB, MB, n)
            g5["partB_median_s"][str(n)], g5["partB_runs_s"][str(n)] = tB, tsB
            g5["ratios"][str(n)] = tB / tA
            r["g5_ratio"], r["g5_median_s"] = tB / tA, tB
        else:
            g5["not_timeable"].append(n)
            r["g5_ratio"] = r["g5_median_s"] = None
    sel = select_partB_budget(curve)
    timed = [v for v in sel["curve_verdicts"] if v["g5_ratio"] is not None]
    if timed and timed[-1]["g5_passed"] is False:
        for v in sel["curve_verdicts"]:
            if v["g5_ratio"] is None:
                v["g5_passed"] = False
                v["g5_note"] = (f"not timeable (partB.txt holds {nB_file} trees); FAIL by "
                                f"monotone cost: @{timed[-1]['trees']} is already "
                                f"{timed[-1]['g5_ratio']:.2f}x")
    sel["g5_timing"] = g5
    sel["reselected"] = {"at": datetime.now(timezone.utc).isoformat(), "card": "2026-10-04-225",
                         "how": "no refit: G3 from the run's curve, G5 re-timed on prefix "
                                "truncations of the saved boosters",
                         "previous_recommended": R["partB"].get("recommended")}
    nB = sel["trees"]
    if nB is None:
        raise SystemExit("no Part B' budget passes G3; nothing re-selected")
    pick = next(r for r in curve if int(r["trees"]) == nB)
    sel["g5_ratio_at_pick"] = pick["g5_ratio"]
    R["card_225_reselect"] = {"at": sel["reselected"]["at"],
                              "from_trees": (R["partB"].get("recommended") or {}).get("trees"),
                              "to_trees": nB}
    R["partB"]["rtw_rule_budget"] = R["partB"].get("recommended")
    R["partB"]["selection"] = sel
    R["partB"]["recommended"] = {"trees": nB, "rule": sel["rule"], "basis": sel["basis"],
                                 "escalate": sel["escalate"]}
    g3["partB_prime_rtw_budget"] = g3.get("partB_prime")
    g3["partB_prime"] = {"trees": nB, "mae": pick["rt1_mae"],
                         "totals_ratio": pick["rt1_totals_ratio"], "r2": pick.get("rt1_r2")}
    g3["comparisons_rtw_budget"] = g3.get("comparisons")
    g3["comparisons"] = pick["g3"]
    g3["passed"] = pick["g3_passed"]
    g3["on_1dp_targets_note"] = ("on_1dp_targets is at the RT-W budget of the original run "
                                 f"({g3['partB_prime_rtw_budget']['trees']} t); not recomputed "
                                 "at the re-selected budget (no held-out frame in --reselect)")
    G5o = R["gates"]["G5_predict_cost"]
    R["gates"]["G5_predict_cost_rtw_budget"] = G5o
    R["gates"]["G5_predict_cost"] = {
        "rows": G5_ROWS, "threads": thr, "reps": G5_REPS,
        "free_physical_gb_at_measurement": g5["free_physical_gb_at_measurement"],
        "caveat": G5_CAVEAT, "rows_source": g5["rows_source"],
        "partA_prime": {"trees": nA, "median_s": tA, "runs_s": tsA},
        "partB_prime": {"trees": nB, "median_s": pick.get("g5_median_s")},
        "ratio_B_over_A": pick["g5_ratio"],
        "le_2x": bool(pick["g5_ratio"] is not None and pick["g5_ratio"] <= 2.0),
        "per_budget_ratios": g5["ratios"],
        "served_partB_context_from_run": G5o.get("served_partB_context")}
    R["gates"]["G5_predict_cost"]["passed"] = R["gates"]["G5_predict_cost"]["le_2x"]

    def _v(x):
        return "n/a" if x is None else ("PASS" if x else "FAIL")
    R["gate_verdicts"]["G3"] = _v(g3["passed"])
    R["gate_verdicts"]["G5"] = _v(R["gates"]["G5_predict_cost"]["passed"])
    R["gate_verdicts"]["G4_note"] = ("structural: V * max(0, rhat) is monotone in V and "
                                     "exactly 0 at V = 0 at every budget")
    (d / "report.json").write_text(json.dumps(R, indent=2, default=str), encoding="utf-8")
    man["partB"]["recommended_num_iteration"] = nB
    man["partB"]["file_contains_trees"] = nB_file
    man["partB"]["serve_with"] = f"num_iteration={nB} (exact prefix of the {nB_file}-tree file)"
    man["partB"]["selection_rule"] = sel["rule"]
    man["gate_verdicts"] = R["gate_verdicts"]
    man["reselected_at"] = sel["reselected"]["at"]
    (d / "manifest.json").write_text(json.dumps(man, indent=2), encoding="utf-8")
    pd.DataFrame([{k: r.get(k) for k in ("trees", "rt1_mae", "rt1_totals_ratio",
                                         "g3_passed", "g5_median_s", "g5_ratio")}
                  for r in curve]).to_csv(d / "selection_B.csv", index=False)
    return sel


# ======================================================= Part B2 (two drivers)
# Card 2026-10-04-243, plan docs/PLAN_OFF_NETWORK_DRIVERS_2026-10-04.md task 3.
# Off-network (road type 1): y = V * max(0, r1(x)) + M * max(0, r2(x)), V = class vehicle
# population (vehicles on the rt1 row), M = class road VMT (sum of vmt over the class's road
# rows 2-5, same county-year), x = the six categoricals. Everything below is additive: the
# --part both|A|B paths above never call it.
B2_VERSION = "rate_v2.1"
B2_BUDGETS = [10, 25, 50]
B2_CLASS = ["sourcetype", "fueltype", "regclass"]
B2_DIR_SCALES = [0.5, 1.0, 1.5, 2.0]
B2_CONV_TOL = 0.005   # held-out MAE change < 0.5 % over the last 3 rounds
B2_CONV_WINDOW = 3


def reconstruct_partB2(V, r1, M, r2) -> np.ndarray:
    """Part B2 reconstruction: yhat = V * max(0, r1) + M * max(0, r2). A driver that is 0
    contributes exactly 0 (even if its rate were inf/nan), so V = M = 0 gives exactly 0."""
    V = np.asarray(V, dtype=np.float64)
    M = np.asarray(M, dtype=np.float64)
    with np.errstate(invalid="ignore"):
        tV = V * np.maximum(0.0, np.asarray(r1, dtype=np.float64))
        tM = M * np.maximum(0.0, np.asarray(r2, dtype=np.float64))
    tV[V == 0] = 0.0
    tM[M == 0] = 0.0
    return tV + tM


def weighted_l2_grad_hess(pred, target, weight):
    """Gradient / hessian of 0.5 * sum w (pred - target)^2 (the alternating method's
    per-driver objective on a signed residual rate; no clamping of targets)."""
    w = np.asarray(weight, dtype=np.float64)
    return w * (np.asarray(pred, dtype=np.float64) - np.asarray(target, dtype=np.float64)), w


def stacked_tweedie_grad_hess(raw, mult, y, p: float = TWEEDIE_VP):
    """Stacked-copy objective (spike method A). raw has 2n entries: copy d=0 of row i at i,
    copy d=1 at i+n; rate_d = exp(raw) (log link on each rate), mult = [V; M].
    yhat_i = V_i exp(raw_i) + M_i exp(raw_{i+n}); loss = Tweedie(p) deviance of y vs yhat.
    With c_d = mult_d exp(raw_d), L'(mu) = mu^-p (mu - y), L''(mu) = mu^-p-1 (p y + (1-p) mu):
      grad_d = L'(mu) c_d;
      hess_d = max(c_d^2 L''(mu) + c_d L'(mu)  [exact; equals LightGBM's tweedie hessian when
               c_d = mu],  c_d^2 mu^-p  [Fisher; keeps it > 0 for a minority copy, where the
               exact hessian can be negative]).
    Rows with mult 0 get grad = hess = 0."""
    raw = np.asarray(raw, dtype=np.float64)
    mult = np.asarray(mult, dtype=np.float64)
    y = np.maximum(np.asarray(y, dtype=np.float64), 0.0)
    n = len(y)
    c = mult * np.exp(np.minimum(raw, 50.0))
    mu = np.maximum(c[:n] + c[n:], 1e-300)
    mup = mu ** (-p)
    l1 = mup * (mu - y)
    l2 = mup / mu * (p * y + (1.0 - p) * mu)
    l1s = np.concatenate([l1, l1])
    g = l1s * c
    h_exact = np.concatenate([l2, l2]) * c * c + g
    h_fisher = np.concatenate([mup, mup]) * c * c
    return g, np.maximum(h_exact, h_fisher)


def b2_converged(maes, tol: float = B2_CONV_TOL, window: int = B2_CONV_WINDOW) -> bool:
    """True when each of the last `window` round-to-round relative changes of the held-out
    MAE is below `tol` (needs window + 1 recorded rounds)."""
    if len(maes) < window + 1:
        return False
    m = np.asarray(maes[-(window + 1):], dtype=np.float64)
    rel = np.abs(np.diff(m)) / np.maximum(np.abs(m[:-1]), 1e-300)
    return bool(np.all(rel < tol))


def b2_params(threads: int, seed: int = SEED) -> dict:
    return dict(objective="none", boosting_type="gbdt", num_leaves=NUM_LEAVES,
                learning_rate=LEARNING_RATE, max_bin=MAX_BIN, cat_smooth=CAT_SMOOTH,
                cat_l2=CAT_L2, num_threads=max(1, int(threads)), verbose=-1, seed=seed,
                deterministic=True, force_col_wise=True, metric="None")


def b2_booster_with_offset(booster, offset: float):
    """Copy of `booster` with the constant init `offset` folded into every leaf of tree 0,
    so the saved model's predict() is the full rate (no external offset to serve)."""
    import lightgbm as lgb
    b = lgb.Booster(model_str=booster.model_to_string())
    if offset != 0.0 and b.num_trees() > 0:
        nl = b.dump_model(num_iteration=1)["tree_info"][0]["num_leaves"]
        for leaf in range(int(nl)):
            b.set_leaf_output(0, leaf, b.get_leaf_output(0, leaf) + float(offset))
    return b


def load_offnet_rows(corpus: str, code: str, mem_gb: float = 3.0, threads: int = 4):
    """Road-type-1 rows of the corpus with V (vehicles) and M (class road VMT, rt 2-5, same
    county-year and class), read-only via duckdb. Adds `ho` (v2 = v3 held-out split,
    fingerprint 0b570c8c5e33eec1, via v2_row) and `excl`."""
    import duckdb
    src = str(corpus).replace("\\", "/")
    con = duckdb.connect()
    con.execute(f"SET memory_limit='{mem_gb}GB'; SET threads={max(1, int(threads))}; "
                "SET preserve_insertion_order=false")
    q = f"""
    WITH m AS (
      SELECT geoid, year, sourcetype, fueltype, regclass, SUM(vmt) AS M
      FROM read_parquet('{src}') WHERE roadtype BETWEEN 2 AND 5 GROUP BY ALL)
    SELECT CAST(r.geoid AS BIGINT) AS geoid, r.year, r.sourcetype, r.fueltype, r.regclass,
           r.roadtype, r.vehicles AS V, COALESCE(m.M, 0) AS M, r.vmt, r.v2_row,
           r.exclude_from_training AS excl, r.emissions_{code} AS y,
           CAST(substr(r.geoid, 1, 2) AS BIGINT) AS state
    FROM read_parquet('{src}') r
    LEFT JOIN m USING (geoid, year, sourcetype, fueltype, regclass)
    WHERE r.roadtype = 1"""
    df = con.execute(q).df()
    con.close()
    for c in FEAT_CAT + ["state"]:
        df[c] = df[c].astype(np.int64)
    for c in ["V", "M", "vmt", "y"]:
        df[c] = df[c].astype(np.float64)
    df["excl"] = df["excl"].fillna(0).astype(np.int64)
    df["ho"] = v2_heldout_mask(df["v2_row"].to_numpy())
    return df


B2_R1_FEAT = ["year", "sourcetype", "fueltype", "regclass", "state"]
B2_R1_FEAT_NOSTATE = ["year", "sourcetype", "fueltype", "regclass"]
B2_R2_FEAT = list(FEAT_CAT)
B2_STACK_FEAT = ["geoid", "year", "sourcetype", "fueltype", "regclass", "state", "d"]


def b2_r1_features(r1_state: bool = True) -> list:
    """Identifying constraint (coordinator, 2026-10-04): the per-vehicle rate r1 (starts,
    evaporative) never sees geoid; it sees year x class and, optionally, state (= geoid[:2],
    where MOVES's climate / fuel inputs vary). The per-mile rate r2 keeps all six."""
    return list(B2_R1_FEAT if r1_state else B2_R1_FEAT_NOSTATE)


def b2_stacked_matrix(df: pd.DataFrame, d: int, r1_state: bool = True) -> np.ndarray:
    """Stacked-copy layout B2_STACK_FEAT. Copy d = 0 (r1) gets geoid = NaN (and state = NaN
    without r1_state), so every split on geoid sends all r1 copies the same way: r1 cannot
    depend on geoid. Copy d = 1 (r2) carries everything."""
    M = to_matrix(df, B2_STACK_FEAT[:-1])
    if d == 0:
        M[:, 0] = np.nan
        if not r1_state:
            M[:, 5] = np.nan
    return np.c_[M, np.full(len(df), float(d))]


class AlternatingTwoDriver:
    """Method B: two boosters, r1 on X1 (rows V > 0, weight V) and r2 on X2 (rows M > 0,
    weight M), weighted L2 on the signed residual rate, warm-started block-coordinate
    boosting. Round 1 adds k trees to the FIRST driver on max(y, 0)/mult (the other = 0);
    every later round adds k trees to the other driver on its residual rate, then k trees to
    the first. first = "r1" or "r2" (the two ends of the identifiability gate). Boosters
    persist across rounds (Booster.update with the round's targets) = warm starting from the
    previous booster (init_model) without re-predicting the training rows. Constant init
    sum(y)/sum(mult) for the first driver, 0 for the other; folded into tree 0 on save."""

    def __init__(self, X1, X2, V, M, y, threads, k, first="r1"):
        import lightgbm as lgb
        self.k, self.first = int(k), first
        self.y = np.maximum(np.asarray(y, np.float64), 0.0)
        self.V, self.M = np.asarray(V, np.float64), np.asarray(M, np.float64)
        self.i1 = np.flatnonzero(self.V > 0)
        self.i2 = np.flatnonzero(self.M > 0)
        sy1 = self.y[self.i1].sum() / self.V[self.i1].sum()
        sy2 = self.y[self.i2].sum() / self.M[self.i2].sum() if len(self.i2) else 0.0
        self.init1 = float(sy1) if first == "r1" else 0.0
        self.init2 = float(sy2) if first == "r2" else 0.0
        prm = b2_params(threads)

        def mk(X, idx, init):
            return lgb.Dataset(X[idx], label=np.zeros(len(idx)),
                               init_score=np.full(len(idx), init),
                               categorical_feature=list(range(X.shape[1])),
                               free_raw_data=False, params={"max_bin": MAX_BIN, "verbose": -1})
        self.b1 = lgb.Booster(params=prm, train_set=mk(X1, self.i1, self.init1))
        self.b2 = lgb.Booster(params=prm, train_set=mk(X2, self.i2, self.init2))
        self.r1 = np.zeros(len(self.y))   # current max(0, r1hat) on all training rows
        self.r2 = np.zeros(len(self.y))
        self.r1[self.i1] = max(self.init1, 0.0)
        self.r2[self.i2] = max(self.init2, 0.0)
        self.rounds = 0
        self.fit_s = 0.0

    @staticmethod
    def _train_pred(b):
        box = {}

        def fe(p, d):
            box["p"] = np.array(p, dtype=np.float64)
            return ("none", 0.0, False)
        b.eval_train(feval=fe)
        return box["p"]

    def _add(self, which):
        if which == 1:
            idx, b = self.i1, self.b1
            w = self.V[idx]
            t = (self.y[idx] - self.M[idx] * self.r2[idx]) / w
        else:
            idx, b = self.i2, self.b2
            w = self.M[idx]
            t = (self.y[idx] - self.V[idx] * self.r1[idx]) / w
        t0 = time.perf_counter()
        for _ in range(self.k):
            b.update(fobj=lambda p, d: weighted_l2_grad_hess(p, t, w))
        self.fit_s += time.perf_counter() - t0
        p = np.maximum(0.0, self._train_pred(b))
        if which == 1:
            self.r1[idx] = p
        else:
            self.r2[idx] = p

    def round(self):
        self.rounds += 1
        a, b = (1, 2) if self.first == "r1" else (2, 1)
        if self.rounds > 1:
            self._add(b)
        self._add(a)

    def trees(self):
        return int(self.b1.num_trees()), int(self.b2.num_trees())

    def final_boosters(self):
        return (b2_booster_with_offset(self.b1, self.init1),
                b2_booster_with_offset(self.b2, self.init2))


class StackedTwoDriver:
    """Method A: one booster on stacked row copies (b2_stacked_matrix), d = 0 (multiplier
    V, geoid masked) and d = 1 (multiplier M); custom Tweedie(1.1) objective on
    yhat = V exp(f(x,0)) + M exp(f(x,1)) (log link on each rate); pairs are rows i and i + n.
    Inits are per-copy constants log(s sum y / sum V) and log((1 - s) sum y / sum M), kept
    as raw offsets; s = v_share_init sets the "end" (0.9 ~ r1 first, 0.1 ~ r2 first)."""

    def __init__(self, X0, X1, V, M, y, threads, v_share_init=0.5):
        import lightgbm as lgb
        self.y = np.maximum(np.asarray(y, np.float64), 0.0)
        self.V, self.M = np.asarray(V, np.float64), np.asarray(M, np.float64)
        n = len(self.y)
        self.n = n
        X2 = np.vstack([X0, X1])
        self.mult = np.concatenate([self.V, self.M])
        sy = float(self.y.sum())
        s = float(v_share_init)
        self.off0 = float(np.log(s * sy / self.V.sum()))
        self.off1 = float(np.log((1 - s) * sy / self.M.sum())) if self.M.sum() > 0 else -50.0
        init = np.concatenate([np.full(n, self.off0), np.full(n, self.off1)])
        ds = lgb.Dataset(X2, label=np.zeros(2 * n), init_score=init,
                         categorical_feature=list(range(X2.shape[1])), free_raw_data=False,
                         params={"max_bin": MAX_BIN, "verbose": -1})
        self.b = lgb.Booster(params=dict(b2_params(threads), max_delta_step=0.7), train_set=ds)
        self.fit_s = 0.0

    def add(self, k):
        t0 = time.perf_counter()
        for _ in range(int(k)):
            self.b.update(fobj=lambda p, d: stacked_tweedie_grad_hess(p, self.mult, self.y))
        self.fit_s += time.perf_counter() - t0

    def predict_raw(self, X0, X1, num_iteration=None, start_iteration=0, threads=4):
        raw0 = self.b.predict(X0, start_iteration=start_iteration, num_iteration=num_iteration,
                              raw_score=True, num_threads=threads)
        raw1 = self.b.predict(X1, start_iteration=start_iteration, num_iteration=num_iteration,
                              raw_score=True, num_threads=threads)
        return raw0, raw1

    def predict_rates(self, X0, X1, num_iteration=None, threads=4):
        raw0, raw1 = self.predict_raw(X0, X1, num_iteration=num_iteration, threads=threads)
        return np.exp(self.off0 + raw0), np.exp(self.off1 + raw1)


def b2_g6_verdict(end_a: dict, end_b: dict, share_tol: float = 0.05,
                  mae_tol: float = 0.02) -> dict:
    """G6' identifiability: the two ends (r1-first, r2-first) at the same budget must agree
    on the held-out population (V-term) share within `share_tol` absolute and on MAE within
    `mae_tol` relative (to the smaller MAE)."""
    ds = abs(float(end_a["V_share"]) - float(end_b["V_share"]))
    lo = min(float(end_a["mae"]), float(end_b["mae"]))
    dm = abs(float(end_a["mae"]) - float(end_b["mae"])) / lo if lo > 0 else 0.0
    return {"V_share_r1first": end_a["V_share"], "V_share_r2first": end_b["V_share"],
            "abs_V_share_diff": ds, "mae_r1first": end_a["mae"], "mae_r2first": end_b["mae"],
            "rel_mae_diff": dm, "share_tol": share_tol, "mae_tol": mae_tol,
            "passed": bool(ds <= share_tol and dm <= mae_tol)}


def b2_g3_verdict(mae, totals, simple_mae, served_mae, tol: float = 0.005) -> dict:
    """G3' at one budget: rt1 held-out MAE <= the simple V x r model's (at its chosen
    budget) and <= served Part B's, and |totals - 1| <= tol (full-precision targets)."""
    comp = {"mae_le_simple": bool(mae <= simple_mae), "mae_le_served": bool(mae <= served_mae),
            "abs_totals_minus_1_le_tol": bool(abs(totals - 1.0) <= tol)}
    return {"mae": mae, "totals_ratio": totals, "simple_mae": simple_mae,
            "served_mae": served_mae, "totals_tol": tol, "comparisons": comp,
            "passed": bool(all(comp.values()))}


def _p31_wait(a, log):
    waited = 0.0
    while True:
        fg = free_physical_gb()
        if fg >= a.min_free_gb or a.skip_ram_guard:
            return fg, waited
        if waited >= a.ram_wait_min * 60:
            raise SystemExit(f"P31: free RAM {fg:.2f} GB < {a.min_free_gb} after "
                             f"{waited / 60:.1f} min; not launched")
        log(f"P31: free physical RAM {fg:.2f} GB < {a.min_free_gb}; waiting 60 s")
        time.sleep(60)
        waited += 60


def run_partB2(a) -> dict:
    """--part B2: the two-driver off-network model for road type 1 (card 243). Part A' is
    taken unchanged from --reselect-from / --partA-from (a finished rate_v2 run dir, e.g.
    full/98); the simple Part B' of that run is the G3' comparator (scored in-run on the same
    rows at its recommended budget). Method B (alternating warm-start boosting, the spike's
    choice) is fitted from both ends for G6'; the end with the lower held-out MAE at the
    selected budget is saved."""
    import lightgbm as lgb
    code = str(a.pollutant)
    out = Path(a.out_dir).resolve()
    out.mkdir(parents=True, exist_ok=True)
    src = Path(a.reselect_from or a.partA_from).resolve()
    logf = open(out / "run.log", "w", encoding="utf-8")
    t_start = time.time()

    def log(m):
        line = f"[{time.strftime('%H:%M:%S')}][+{time.time() - t_start:6.1f}s] {m}"
        print(line, flush=True)
        logf.write(line + "\n")
        logf.flush()

    thr = max(1, int(a.threads))
    R = {"card": "2026-10-04-243", "part": "B2", "version": B2_VERSION, "pollutant": code,
         "driver": "lightGBM_demo/experiments/bench/train_rate_v2.py --part B2",
         "plan": "docs/PLAN_OFF_NETWORK_DRIVERS_2026-10-04.md task 3",
         "cli": {k: v for k, v in vars(a).items()}, "errors": [], "gates": {},
         "deadline": {"minutes": a.deadline_min, "hit": False}}

    def save():
        R["generated_at"] = datetime.now(timezone.utc).isoformat()
        R["wall_seconds"] = round(time.time() - t_start, 1)
        (out / "report.json").write_text(json.dumps(R, indent=2, default=float),
                                         encoding="utf-8")

    fg, waited = _p31_wait(a, log)
    t_start = time.time()
    deadline = t_start + 60.0 * float(a.deadline_min)
    R["p31"] = {"free_physical_gb_at_launch": round(fg, 2), "threshold_gb": a.min_free_gb,
                "waited_s": waited, "threads": thr}
    log(f"P31 ok: {fg:.2f} GB free; threads {thr}; deadline {a.deadline_min} min")

    # source run (Part A' + simple Part B', unchanged) ---------------------------------
    sman = json.loads((src / "manifest.json").read_text(encoding="utf-8"))
    srep = json.loads((src / "report.json").read_text(encoding="utf-8"))
    nA = int(sman["partA"]["recommended_num_iteration"])
    nS = int(sman["partB"]["recommended_num_iteration"])
    hard9 = bool(sman.get("hardcoded_fueltype_output"))
    g3s = srep["gates"]["G3_partB_prime_rt1"]
    served = g3s["served_partB"]["as_trained_vehicles0"]
    lookup = {k: g3s["lookup_comparator"][k] for k in ("mae", "totals_ratio", "r2")}
    R["source_run"] = {"dir": str(src), "partA_trees": nA, "simple_partB_trees": nS,
                       "partA_sha256": sha256_file(src / "partA.txt"),
                       "simple_partB_sha256": sha256_file(src / "partB.txt"),
                       "served_partB_on_same_rows": served, "lookup_on_same_rows": lookup,
                       "g3_rows_n_in_source": g3s["n"], "hardzero_fueltype9": hard9}

    # data -----------------------------------------------------------------------------
    t = time.perf_counter()
    df = load_offnet_rows(a.corpus, code, threads=thr)
    keep = df.excl == 0
    trm = (~df.ho) & keep & ((df.V > 0) | (df.M > 0))
    tem = df.ho & keep & (df.V > 0)
    tr, te = df[trm], df[tem]
    R["data"] = {"corpus": str(a.corpus), "corpus_sha256": sha256_file(Path(a.corpus)),
                 "rt1_rows": int(len(df)), "rt1_rows_vmt_gt0": int((df.vmt > 0).sum()),
                 "train_rows": int(len(tr)), "train_rows_V0_Mpos": int(
                     ((df.V[trm] == 0) & (df.M[trm] > 0)).sum()),
                 "train_rows_excluded_flag": int(((~df.ho) & (df.excl == 1)).sum()),
                 "heldout_rows_g3": int(len(te)),
                 "heldout_V0_Mpos_not_scored": int((df.ho & keep & (df.V == 0)
                                                    & (df.M > 0)).sum()),
                 "split": "v2 = v3 held-out split via v2_row (fingerprint 0b570c8c5e33eec1)",
                 "M_definition": "sum of vmt over the class's road rows (roadtype 2-5), same "
                                 "geoid, year, sourcetype, fueltype, regclass",
                 "load_seconds": round(time.perf_counter() - t, 1)}
    if len(te) != int(g3s["n"]):
        R["errors"].append(f"G3 rows {len(te)} != source run's {g3s['n']}")
    log(f"data: {R['data']}")
    del df
    gc.collect()
    f1 = b2_r1_features(not a.b2_r1_nostate)
    f2 = list(B2_R1_FEAT) if a.b2_r2_nogeoid else list(B2_R2_FEAT)
    X1, X2 = to_matrix(tr, f1), to_matrix(tr, f2)
    V, M, Y = tr.V.to_numpy(), tr.M.to_numpy(), tr.y.to_numpy()
    X1h, X2h = to_matrix(te, f1), to_matrix(te, f2)
    Vh, Mh, Yh = te.V.to_numpy(), te.M.to_numpy(), te.y.to_numpy()
    ft9 = (te.fueltype.to_numpy() == 9) if hard9 else np.zeros(len(te), bool)
    cls_h = te[B2_CLASS].to_numpy()

    def hz(x):
        x = np.array(x, dtype=np.float64)
        x[ft9] = 0.0
        return x

    # simple model on the same rows ----------------------------------------------------
    bS = lgb.Booster(model_file=str(src / "partB.txt"))
    XSh = to_matrix(te, FEAT_CAT)
    yS = hz(reconstruct_partB(Vh, bS.predict(XSh, num_iteration=nS, num_threads=thr)))
    sS = score(Yh, yS)
    simple = {k: sS[k] for k in ("mae", "mae_pct_of_mean", "r2", "totals_ratio")}
    R["simple_partB_same_rows"] = dict(simple, trees=nS)
    log(f"simple Part B' @{nS} on the same rows: {simple}")

    # fit both ends ----------------------------------------------------------------------
    k = int(a.b2_k)
    maxb = max(B2_BUDGETS)
    R["method"] = {
        "name": "alternating warm-start boosting (spike method B)",
        "k_trees_per_driver_per_round": k, "objective": "weighted L2 on the signed residual "
        "rate (no clamping of targets); predictions clamped max(0, .) as served",
        "r1": {"role": "rate per vehicle", "features": f1, "rows": "V > 0", "weight": "V",
               "target": "(y - M max(0, r2hat)) / V"},
        "r2": {"role": "rate per class road mile", "features": f2, "rows": "M > 0",
               "weight": "M", "target": "(y - V max(0, r1hat)) / M"},
        "identifying_constraint": "r1 never sees geoid (coordinator 2026-10-04)",
        "hyper": {"num_leaves": NUM_LEAVES, "learning_rate": LEARNING_RATE,
                  "max_bin": MAX_BIN, "cat_smooth": CAT_SMOOTH, "cat_l2": CAT_L2,
                  "early_stopping": "none (budgets <= 50 trees per driver)"},
        "stop": f"held-out MAE change < {B2_CONV_TOL:.1%} over {B2_CONV_WINDOW} rounds, or "
                f"both drivers at {maxb} trees, or 30 rounds"}
    ends, fits = {}, {}
    for first in ("r1", "r2"):
        log(f"=== fit {first}-first (k = {k}) ===")
        B = AlternatingTwoDriver(X1, X2, V, M, Y, thr, k, first=first)
        raw1, raw2 = np.zeros(len(Yh)), np.zeros(len(Yh))
        curve, maes, conv = [], [], None
        while B.rounds < 30:
            n1, n2 = B.trees()
            if min(n1, n2) >= maxb:
                break
            if time.time() > deadline - a.reserve_sec:
                R["deadline"]["hit"] = True
                R["deadline"].setdefault("where", []).append(f"{first}-first round {B.rounds}")
                log("  [deadline] stopping")
                break
            B.round()
            m1, m2 = B.trees()
            if m1 > n1:
                raw1 += B.b1.predict(X1h, start_iteration=n1, num_iteration=m1 - n1,
                                     raw_score=True, num_threads=thr)
            if m2 > n2:
                raw2 += B.b2.predict(X2h, start_iteration=n2, num_iteration=m2 - n2,
                                     raw_score=True, num_threads=thr)
            r1, r2 = B.init1 + raw1, B.init2 + raw2
            yh = hz(reconstruct_partB2(Vh, r1, Mh, r2))
            s = score(Yh, yh)
            vt = hz(Vh * np.maximum(0.0, r1))
            row = {"round": B.rounds, "trees_r1": m1, "trees_r2": m2, "mae": s["mae"],
                   "mae_pct_of_mean": s["mae_pct_of_mean"], "r2": s["r2"],
                   "totals_ratio": s["totals_ratio"],
                   "V_share": float(vt.sum() / yh.sum()) if yh.sum() > 0 else None,
                   "fit_s_cum": round(B.fit_s, 1)}
            curve.append(row)
            maes.append(row["mae"])
            log(f"  {first}-first round {B.rounds} ({m1}/{m2} t): MAE {row['mae']:.3f} "
                f"tot {row['totals_ratio']:.5f} R2 {row['r2']:.5f} Vsh {row['V_share']:.3f}")
            if conv is None and b2_converged(maes):
                conv = B.rounds
        b1f, b2f = B.final_boosters()
        ends[first] = {"curve": curve, "converged_round": conv, "fit_s": round(B.fit_s, 1),
                       "trees": list(B.trees()), "inits": [B.init1, B.init2]}
        fits[first] = (b1f, b2f)
        pd.DataFrame(curve).assign(end=f"{first}_first").to_csv(
            out / f"curve_B2_{first}_first.csv", index=False)
        del B
        gc.collect()
        save()
    R["ends"] = ends

    # per-budget evaluation (prefix truncation of each booster) --------------------------
    def evalb(first, n):
        b1, b2 = fits[first]
        n1, n2 = min(n, b1.num_trees()), min(n, b2.num_trees())
        r1 = b1.predict(X1h, num_iteration=n1, num_threads=thr)
        r2 = b2.predict(X2h, num_iteration=n2, num_threads=thr)
        yh = hz(reconstruct_partB2(Vh, r1, Mh, r2))
        vt = hz(Vh * np.maximum(0.0, r1))
        return r1, r2, yh, vt, (n1, n2)

    pa = pd.read_parquet(a.timing_rows, columns=FEAT_CAT + ["vmt"])
    MA = tile(to_matrix(pa[pa.vmt > 0], FEAT_CAT))
    bA = lgb.Booster(model_file=str(src / "partA.txt"))
    sel_rows = np.resize(np.arange(len(Yh)), G5_ROWS)
    X1c, X2c, XSc = X1h[sel_rows], X2h[sel_rows], XSh[sel_rows]

    def tp(fn):
        ts = []
        for _ in range(G5_REPS):
            t0 = time.perf_counter()
            fn()
            ts.append(time.perf_counter() - t0)
        return float(np.median(ts)), ts

    free = free_physical_gb()
    tA, tsA = tp(lambda: bA.predict(MA, num_iteration=nA, num_threads=thr))
    tS, _ = tp(lambda: bS.predict(XSc, num_iteration=nS, num_threads=thr))
    budgets = []
    for n in B2_BUDGETS:
        row = {"trees_per_driver": n}
        for first in ("r1", "r2"):
            r1, r2, yh, vt, nn = evalb(first, n)
            s = score(Yh, yh)
            s1 = score(round_half_away_1dp(Yh), yh)
            b1, b2 = fits[first]
            tB, tsB = tp(lambda: (b1.predict(X1c, num_iteration=nn[0], num_threads=thr),
                                  b2.predict(X2c, num_iteration=nn[1], num_threads=thr)))
            row[first] = {"trees": list(nn), "mae": s["mae"], "mae_pct_of_mean":
                          s["mae_pct_of_mean"], "r2": s["r2"], "totals_ratio": s["totals_ratio"],
                          "V_share": float(vt.sum() / yh.sum()), "mae_1dp": s1["mae"],
                          "totals_ratio_1dp": s1["totals_ratio"], "g5_median_s": tB,
                          "g5_runs_s": tsB, "g5_ratio": tB / tA,
                          "neg_r1_share": float(np.mean(r1 < 0)),
                          "neg_r2_share": float(np.mean(r2 < 0))}
            row[first]["g3"] = b2_g3_verdict(s["mae"], s["totals_ratio"], simple["mae"],
                                             served["mae"])
            row[first]["g5_passed"] = bool(tB <= 3.0 * tA)
        row["g6"] = b2_g6_verdict(row["r1"], row["r2"])
        budgets.append(row)
        log(f"  @{n}/driver: r1-first MAE {row['r1']['mae']:.3f} tot "
            f"{row['r1']['totals_ratio']:.5f} Vsh {row['r1']['V_share']:.3f} "
            f"{row['r1']['g5_ratio']:.2f}x | r2-first MAE {row['r2']['mae']:.3f} tot "
            f"{row['r2']['totals_ratio']:.5f} Vsh {row['r2']['V_share']:.3f} "
            f"{row['r2']['g5_ratio']:.2f}x | G6 {row['g6']['passed']}")
    R["budgets"] = budgets
    R["g5_timing"] = {"rows": G5_ROWS, "threads": thr, "reps": G5_REPS,
                      "free_physical_gb_at_measurement": round(free, 2), "caveat": G5_CAVEAT,
                      "partA_prime": {"trees": nA, "median_s": tA, "runs_s": tsA},
                      "simple_partB": {"trees": nS, "median_s": tS, "ratio": tS / tA},
                      "rows_source": "Part A': v3 code-path sample (vmt > 0) tiled to 100k; "
                                     "B2: held-out rt1 rows tiled to 100k"}

    # selection: the largest budget passing G3', G5' and G6' (end = lower MAE) -----------
    def ok(row, first):
        return row[first]["g3"]["passed"] and row[first]["g5_passed"] and row["g6"]["passed"]
    pick = None
    for row in budgets:
        cands = [f for f in ("r1", "r2") if ok(row, f)]
        if cands:
            f = min(cands, key=lambda e: row[e]["mae"])
            pick = (row["trees_per_driver"], f)
    if pick is None:   # report the best-MAE candidate at the largest budget anyway
        row = budgets[-1]
        pick = (row["trees_per_driver"], min(("r1", "r2"), key=lambda e: row[e]["mae"]))
        sel_basis = "no budget passes G3', G5' and G6': largest budget, lower-MAE end (FAIL)"
    else:
        sel_basis = "largest budget passing G3', G5' and G6'; end with the lower MAE"
    nsel, esel = pick
    rsel = next(r for r in budgets if r["trees_per_driver"] == nsel)
    R["selection"] = {"trees_per_driver": nsel, "end": f"{esel}-first", "basis": sel_basis}
    log(f"selected: {nsel} trees per driver, {esel}-first ({sel_basis})")

    # gates at the selection --------------------------------------------------------------
    G = R["gates"]
    S = rsel[esel]
    G["G3prime_rt1"] = dict(S["g3"], trees_per_driver=nsel, end=f"{esel}-first",
                            n=int(len(Yh)), r2=S["r2"], mae_1dp=S["mae_1dp"],
                            lookup=lookup, targets="full precision (corpus v3)")
    r1s, r2s, yhs, vts, nn = evalb(esel, nsel)
    rng = np.random.default_rng(SEED)
    idx = np.sort(rng.choice(np.flatnonzero(Mh > 0), size=min(G4_N, int((Mh > 0).sum())),
                             replace=False))
    f9 = ft9[idx]
    Vd, Md, r1d, r2d = Vh[idx], Mh[idx], r1s[idx], r2s[idx]

    def pf(v, m):
        p = reconstruct_partB2(v, r1d, m, r2d)
        p[f9] = 0.0
        return p
    dirn = {}
    for cname, (sv, sm) in {"i_joint": (1, 1), "ii_vehicles_only": (1, 0),
                            "iii_vmt_only": (0, 1), "iv_vehicles_at_zero_vmt": (1, None)}.items():
        P = np.vstack([pf(Vd * (s if sv else 1.0),
                          (0 * Md) if sm is None else Md * (s if sm else 1.0))
                       for s in B2_DIR_SCALES])
        tol = 1e-9 * np.maximum(1.0, np.abs(P).max(axis=0))
        mono = np.all(np.diff(P, axis=0) >= -tol, axis=0)
        base = P[B2_DIR_SCALES.index(1.0)]
        rr = P[B2_DIR_SCALES.index(2.0)][base > 0] / base[base > 0]
        dirn[cname] = {"share_monotone": float(mono.mean()), "n_violating": int((~mono).sum()),
                       "median_ratio_2x": float(np.median(rr)) if len(rr) else None,
                       "p10_ratio_2x": float(np.quantile(rr, .1)) if len(rr) else None,
                       "p90_ratio_2x": float(np.quantile(rr, .9)) if len(rr) else None}
    z = pf(0 * Vd, 0 * Md)
    G["G4prime_direction"] = {"n": int(len(idx)), "scales": B2_DIR_SCALES, "cases": dirn,
                              "v0_m0_exact_zero": bool(np.all(z == 0.0)),
                              "method": "diagnostic section C (2,000 held-out rt1 records with "
                                        "M > 0) + case iv (M = 0)",
                              "passed": bool(all(c["share_monotone"] == 1.0
                                                 for c in dirn.values()) and np.all(z == 0.0))}
    G["G5prime_predict_cost"] = {"trees_per_driver": nsel, "ratio_vs_partA_prime":
                                 S["g5_ratio"], "median_s": S["g5_median_s"],
                                 "partA_prime_median_s": tA, "cap": 3.0,
                                 "passed": S["g5_passed"], "caveat": G5_CAVEAT}
    G["G6prime_identifiability"] = dict(rsel["g6"], trees_per_driver=nsel)
    conv_e = ends[esel]["converged_round"]
    G["convergence"] = {"rule": R["method"]["stop"], "r1_first_converged_round":
                        ends["r1"]["converged_round"], "r2_first_converged_round":
                        ends["r2"]["converged_round"], "selected_end_converged":
                        conv_e is not None, "passed": bool(conv_e is not None)}

    # V-term share and per-class split vs the diagnostic's NNLS --------------------------
    R["V_term_share_selected"] = float(vts.sum() / yhs.sum())
    diag = {}
    dj = REPO_ROOT / "results" / "data" / "offnet_driver_diagnostic.json"
    if dj.exists():
        dd = json.loads(dj.read_text(encoding="utf-8"))
        for c in dd["pollutants"].get(code, {}).get("mechanism", {}).get("top_classes", []):
            diag[(c["sourcetype"], c["fueltype"], c["regclass"])] = c
    cl = pd.DataFrame(cls_h, columns=B2_CLASS)
    cl["y"], cl["yh"], cl["vt"] = Yh, yhs, vts
    g = cl.groupby(B2_CLASS).sum().sort_values("y", ascending=False).head(15)
    rows = []
    for key, r in g.iterrows():
        dk = diag.get(tuple(int(x) for x in key), {})
        rows.append({"sourcetype": int(key[0]), "fueltype": int(key[1]),
                     "regclass": int(key[2]), "mass_share": float(r.y / Yh.sum()),
                     "model_V_share": float(r.vt / r.yh) if r.yh > 0 else None,
                     "class_totals_ratio": float(r.yh / r.y) if r.y > 0 else None,
                     "nnls_pooled_V_share": (dk.get("inv_V") or {}).get("V_share"),
                     "nnls_by_year_median_V_share": (dk.get("by_year_inv_V") or {}).get(
                         "median_V_share")})
    R["per_class_top15"] = rows
    R["simple_vs_two_driver_vs_served_vs_lookup"] = {
        "simple": simple, "two_driver": {k: S[k] for k in ("mae", "mae_pct_of_mean", "r2",
                                                           "totals_ratio")},
        "served": served, "lookup": lookup}

    # boosters + manifest ---------------------------------------------------------------
    b1, b2 = fits[esel]
    b1.save_model(str(out / "partB1.txt"))
    b2.save_model(str(out / "partB2.txt"))
    other = "r2" if esel == "r1" else "r1"
    fits[other][0].save_model(str(out / f"partB1_{other}_first.txt"))
    fits[other][1].save_model(str(out / f"partB2_{other}_first.txt"))

    def _v(x):
        return "n/a" if x is None else ("PASS" if x else "FAIL")
    R["gate_verdicts"] = {"G3prime": _v(G["G3prime_rt1"]["passed"]),
                          "G4prime": _v(G["G4prime_direction"]["passed"]),
                          "G5prime": _v(G["G5prime_predict_cost"]["passed"]),
                          "G6prime": _v(G["G6prime_identifiability"]["passed"]),
                          "convergence": _v(G["convergence"]["passed"]),
                          "G4prime_battery_v2": "pending (card 242 harness.directional_bench_v2)"}
    man = {
        "schema": "movesai-rate-serving/1", "version": B2_VERSION, "kind": "two-part-rate",
        "pollutant": code, "source_run": (out.relative_to(REPO_ROOT).as_posix()
                                          if out.is_relative_to(REPO_ROOT) else str(out)),
        "routing": "vmt>0 -> Part A (rate per mile); roadtype 1 (vmt==0) -> Part B2 "
                   "(two drivers)",
        "clamp_nonneg": True, "hardcoded_fueltype_output": {"9": 0} if hard9 else {},
        "partA": dict(sman["partA"], file="partA.txt",
                      from_run=(src.relative_to(REPO_ROOT).as_posix()
                                if src.is_relative_to(REPO_ROOT) else str(src)),
                      unchanged=True),
        "partB": {"role": "two_driver", "reconstruct": "population_x_rate_plus_vmt_x_rate",
                  "reconstruct_formula": "yhat = V * max(0, r1_hat) + M * max(0, r2_hat)",
                  "V": "vehicles on the roadtype-1 row (class population)",
                  "M": "sum of vmt over the same class's road rows (roadtype 2-5) in the same "
                       "geoid-year, computed from the request",
                  "files": {"vehicles": "partB1.txt", "vmt": "partB2.txt"},
                  "file_vehicles": "partB1.txt", "file_vmt": "partB2.txt",
                  "features": f1, "features_vmt": f2,
                  "categorical_features": {"vehicles": f1, "vmt": f2},
                  "derived_features": {"state": "int(geoid[:2]) (first two digits of the "
                                                "5-digit FIPS)"},
                  "link": "identity", "objective": "custom weighted L2 (alternating)",
                  "method": f"alternating warm-start boosting, k = {k}, {esel}-first",
                  "budgets": B2_BUDGETS, "recommended_num_iteration": nsel,
                  "file_contains_trees": {"r1": int(b1.num_trees()), "r2": int(b2.num_trees())},
                  "serve_with": f"num_iteration={nsel} on each file (exact prefixes)",
                  "init_offsets_folded_into_tree0": True,
                  "training_rows": "roadtype 1, (V > 0 or M > 0), exclude_from_training == 0, "
                                   "train half",
                  "note_zero_vmt_road_rows": "non-rt1 rows with vmt == 0 (about 0.01 % of "
                                             "rows) are outside this fit; serving keeps the "
                                             "simple Part B' for them or routes them here "
                                             "with M = class road VMT (task 5 decides)"},
        "sha256": {"partA.txt": R["source_run"]["partA_sha256"],
                   "partB1.txt": sha256_file(out / "partB1.txt"),
                   "partB2.txt": sha256_file(out / "partB2.txt")},
        "gates_report": "report.json", "gate_verdicts": R["gate_verdicts"],
        "generated_at": datetime.now(timezone.utc).isoformat()}
    (out / "manifest.json").write_text(json.dumps(man, indent=2), encoding="utf-8")
    R["stages"] = {"done": "OK"}
    save()
    write_b2_summary(out, R)
    log(f"done -> {out}")
    return R


def write_b2_summary(out: Path, R: dict):
    """SUMMARY.md generated from report.json (numbers only; interpretation added by hand
    under '## Read')."""
    f = lambda x, d=3: "-" if x is None else (f"{x:.{d}f}" if isinstance(x, float)  # noqa
                                              else str(x))
    S = R["simple_vs_two_driver_vs_served_vs_lookup"]
    G = R["gates"]
    L = [f"# rate_v2.1 Part B2 (two drivers), pollutant {R['pollutant']}: card 2026-10-04-243",
         "", f"Generated {R['generated_at']} by `train_rate_v2.py --part B2`. Method: "
         f"{R['method']['name']}, k = {R['method']['k_trees_per_driver_per_round']}; r1 "
         f"features {R['method']['r1']['features']}, r2 features "
         f"{R['method']['r2']['features']}. Selected: {R['selection']['trees_per_driver']} "
         f"trees per driver, {R['selection']['end']} ({R['selection']['basis']}).", "",
         "## Gates", "", "| gate | value | verdict |", "|---|---|---|",
         f"| G3' rt1 held-out (n {G['G3prime_rt1']['n']:,}) | MAE {f(G['G3prime_rt1']['mae'])} "
         f"vs simple {f(S['simple']['mae'])} / served {f(S['served']['mae'])}; totals "
         f"{f(G['G3prime_rt1']['totals_ratio'], 5)} | {R['gate_verdicts']['G3prime']} |",
         f"| G4' direction (3 cases + iv) | " + ", ".join(
             f"{k} {v['share_monotone']:.3f}" for k, v in G["G4prime_direction"]["cases"].items())
         + f"; V=M=0 exact 0 {G['G4prime_direction']['v0_m0_exact_zero']} | "
         f"{R['gate_verdicts']['G4prime']} |",
         f"| G5' cost (both boosters / Part A' @{R['g5_timing']['partA_prime']['trees']}) | "
         f"{f(G['G5prime_predict_cost']['ratio_vs_partA_prime'], 2)}x (cap 3x) | "
         f"{R['gate_verdicts']['G5prime']} |",
         f"| G6' identifiability (r1-first vs r2-first) | V-share "
         f"{f(G['G6prime_identifiability']['V_share_r1first'])} vs "
         f"{f(G['G6prime_identifiability']['V_share_r2first'])} (diff "
         f"{f(G['G6prime_identifiability']['abs_V_share_diff'])} <= 0.05); MAE diff "
         f"{100 * G['G6prime_identifiability']['rel_mae_diff']:.1f} % (<= 2 %) | "
         f"{R['gate_verdicts']['G6prime']} |",
         f"| convergence | r1-first round {G['convergence']['r1_first_converged_round']}, "
         f"r2-first round {G['convergence']['r2_first_converged_round']} | "
         f"{R['gate_verdicts']['convergence']} |", "",
         "## Comparison on the same held-out rt1 rows (full-precision targets)", "",
         "| model | MAE | MAE % mean | R2 | totals |", "|---|---|---|---|---|"]
    for k, lab in (("simple", f"simple V x r @{R['source_run']['simple_partB_trees']}"),
                   ("two_driver", "two-driver (selected)"), ("served", "served Part B"),
                   ("lookup", "per-key lookup")):
        d = S[k]
        L.append(f"| {lab} | {f(d.get('mae'))} | {f(d.get('mae_pct_of_mean'), 2)} | "
                 f"{f(d.get('r2'), 5)} | {f(d.get('totals_ratio'), 5)} |")
    L += ["", "## Budgets (prefix truncation; both ends)", "",
          "| trees/driver | end | MAE | totals | V-share | cost x A' | G3' | G5' | G6' |",
          "|---|---|---|---|---|---|---|---|---|"]
    for row in R["budgets"]:
        for e in ("r1", "r2"):
            d = row[e]
            L.append(f"| {row['trees_per_driver']} | {e}-first | {f(d['mae'])} | "
                     f"{f(d['totals_ratio'], 5)} | {f(d['V_share'])} | {f(d['g5_ratio'], 2)} | "
                     f"{'PASS' if d['g3']['passed'] else 'FAIL'} | "
                     f"{'PASS' if d['g5_passed'] else 'FAIL'} | "
                     f"{'PASS' if row['g6']['passed'] else 'FAIL'} |")
    L += ["", "## Convergence (held-out MAE by round)", ""]
    for e in ("r1", "r2"):
        L.append(f"{e}-first: " + ", ".join(
            f"r{c['round']} {c['mae']:.2f} (Vsh {c['V_share']:.3f})"
            for c in R["ends"][e]["curve"]))
        L.append("")
    L += ["## Direction (selected model)", "", "| case | share monotone | median ratio at 2x "
          "| p10 | p90 |", "|---|---|---|---|---|"]
    for c, d in G["G4prime_direction"]["cases"].items():
        L.append(f"| {c} | {d['share_monotone']:.3f} | {f(d['median_ratio_2x'])} | "
                 f"{f(d['p10_ratio_2x'])} | {f(d['p90_ratio_2x'])} |")
    L += ["", f"V-term share of held-out predictions (selected): "
          f"{R['V_term_share_selected']:.3f}", "",
          "## Per-class split, top 15 classes by held-out rt1 mass", "",
          "| st | ft | rc | mass % | model V-share | class totals | NNLS pooled V-share | "
          "NNLS by-year median |", "|---|---|---|---|---|---|---|---|"]
    for r in R["per_class_top15"]:
        L.append(f"| {r['sourcetype']} | {r['fueltype']} | {r['regclass']} | "
                 f"{100 * r['mass_share']:.1f} | {f(r['model_V_share'])} | "
                 f"{f(r['class_totals_ratio'], 4)} | {f(r['nnls_pooled_V_share'], 2)} | "
                 f"{f(r['nnls_by_year_median_V_share'], 2)} |")
    L += ["", f"Wall {R['wall_seconds']} s; deadline hit: {R['deadline']['hit']}; errors: "
          f"{R['errors'] or 'none'}.", ""]
    (out / "SUMMARY.md").write_text("\n".join(L), encoding="utf-8")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    ap.add_argument("--pollutant")
    ap.add_argument("--corpus")
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--deadline-min", type=float, default=13.0)
    ap.add_argument("--reserve-sec", type=float, default=150.0,
                    help="seconds before the deadline at which boosting stops (scoring + gates)")
    ap.add_argument("--mpv", action="store_true")
    ap.add_argument("--subset-frac", type=float, default=None,
                    help="row fraction of the TRAIN partition to fit on (held-out stays whole)")
    ap.add_argument("--subset", default=None, help="run label, e.g. smoke (out dir <label>/<code>)")
    ap.add_argument("--gate-s", default=None, help="corpus Gate S report (gate_s.json)")
    ap.add_argument("--out-dir", default=None)
    ap.add_argument("--served-dir", default=None,
                    help="folder with a served rate_v1 bundle (read-only); absent = G3 served comparison skipped")
    ap.add_argument("--partA-max-trees", type=int, default=500)
    ap.add_argument("--partB-max-trees", type=int, default=500)
    ap.add_argument("--partA-time-share", type=float, default=0.55,
                    help="share of the fit window Part A' may use before Part B' starts")
    ap.add_argument("--min-free-gb", type=float, default=12.0)
    ap.add_argument("--ram-wait-min", type=float, default=30.0)
    ap.add_argument("--skip-ram-guard", action="store_true")
    ap.add_argument("--build-smoke-corpus", nargs=2, metavar=("SRC_CSV", "OUT_PARQUET"))
    ap.add_argument("--smoke-frac", type=float, default=0.02)
    ap.add_argument("--full-parquet", default=None,
                    help="with --build-smoke-corpus: also write the full v2 corpus as parquet")
    ap.add_argument("--verify-fingerprint", nargs=2, metavar=("CSV", "PARQUET"))
    ap.add_argument("--json-out", default=None, help="where the mode's JSON result goes")
    ap.add_argument("--card", default="2026-10-04-225")
    ap.add_argument("--part", choices=["both", "A", "B", "B2"], default="both",
                    help="A: Part A' only; B: Part B' + gates, Part A' loaded from --partA-from; "
                         "B2: two-driver off-network model (card 243), Part A' and the simple "
                         "Part B' read from --reselect-from / --partA-from")
    ap.add_argument("--b2-k", type=int, default=5,
                    help="--part B2: trees added per driver per alternating round")
    ap.add_argument("--b2-r1-nostate", action="store_true",
                    help="--part B2: r1 without state (year x class only)")
    ap.add_argument("--b2-r2-nogeoid", action="store_true",
                    help="--part B2: r2 without geoid too (year x class x state)")
    ap.add_argument("--partA-from", default=None,
                    help="with --part B: dir holding partA.txt + report_partA.json "
                         "(default --out-dir)")
    ap.add_argument("--reselect-from", default=None,
                    help="re-apply the Part B' budget rule to a finished run dir (no refit)")
    ap.add_argument("--timing-rows", default=str(REPO_ROOT / "data" / "corpus_v3_sample.parquet"),
                    help="with --reselect-from: rows to tile to 100k for the G5 timing")
    a = ap.parse_args(argv)

    if a.part == "B2":
        if not (a.pollutant and a.corpus and a.out_dir and (a.reselect_from or a.partA_from)):
            ap.error("--part B2 needs --pollutant, --corpus, --out-dir and --reselect-from "
                     "(or --partA-from)")
        os.environ["OMP_NUM_THREADS"] = str(max(1, a.threads))
        run_partB2(a)
        return 0
    if a.reselect_from:
        res = reselect(a.reselect_from, a.timing_rows, a.threads)
        print(json.dumps({k: res.get(k) for k in ("trees", "basis", "g5_ratio_at_pick")},
                         indent=1))
        return 0
    if a.build_smoke_corpus or a.verify_fingerprint:
        if a.build_smoke_corpus:
            res = build_smoke_corpus(*a.build_smoke_corpus, frac=a.smoke_frac,
                                     full_parquet=a.full_parquet)
        else:
            res = verify_fingerprint(*a.verify_fingerprint)
        txt = json.dumps(res, indent=2)
        print(txt)
        if a.json_out:
            Path(a.json_out).parent.mkdir(parents=True, exist_ok=True)
            Path(a.json_out).write_text(txt, encoding="utf-8")
        return 0
    if not a.pollutant or not a.corpus:
        ap.error("--pollutant and --corpus are required")
    os.environ["OMP_NUM_THREADS"] = str(max(1, a.threads))
    tr = Trainer(a)
    try:
        tr.run()
    except SystemExit:
        raise
    except Exception as e:  # always leave a report behind
        import traceback
        tr.R["errors"].append(f"{type(e).__name__}: {e}")
        tr.R["traceback"] = traceback.format_exc()
        tr.write_report()
        tr.log(f"ERROR {e}")
        raise
    return 0


if __name__ == "__main__":
    sys.exit(main())
