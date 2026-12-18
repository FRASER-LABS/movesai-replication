# Copied from the MOVESAI model repository: lightGBM_demo/experiments/bench/harness.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
#!/usr/bin/env python3
"""
Model Lab benchmark harness (plan docs/PLAN_MODEL_LAB.md §3).

WRAPS — never edits — Jonathan's read-only loaders:
    lightGBM_demo/lightgbm_dataparser.py  (LightGBMDataParser)
    lightGBM_demo/multi_lightgbm.py       (MultiLightGBM)

Provides three benchmarks, each emitting machine-readable dicts (JSON in §6):
  B1  accuracy_bench   — global + per-(sourcetype,fueltype)-cell MAE/RMSE/R2,
                         each cell tagged with its TRAINING row count.
  B2  directional_bench— directional grid probe: sweep (vmt, vehicles) jointly
                         over a multiplier ladder, assert predictions are
                         monotone non-decreasing for NON-ELECTRIC fuel types,
                         report violation rate per cell.
  B3  speed_bench      — train wall-time (caller-supplied; None for a
                         pre-trained champion), predict rows/sec, model MB.

The validation split is the SAME deterministic 80/20 split used by
monotone_v1/compare_to_baseline.py: LightGBMDataParser.split_data(
    split_ratio=0.8, random_seed=42, target_columns_subset=[target]).

This module edits nothing under app/volume/** (READ-ONLY champions) and
nothing in the parent lightGBM_demo scripts; all writes are the caller's.
"""

from __future__ import annotations

import sys
# Do NOT emit .pyc for Jonathan's read-only modules — writing into
# lightGBM_demo/__pycache__/ lands outside the experiments sandbox and trips
# gate_training.sh's candidate_isolated check. Must be set before importing them.
sys.dont_write_bytecode = True

import hashlib
import json
import os
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
import pandas as pd
import lightgbm as lgb
from sklearn.metrics import mean_absolute_error, mean_squared_error, r2_score

# --- import Jonathan's read-only loaders (same strategy as compare_to_baseline.py)
_LGBM_DEMO = Path(__file__).resolve().parent  # public layout: modules sit in 01_emissions/
sys.path.insert(0, str(_LGBM_DEMO))
from lightgbm_dataparser import LightGBMDataParser  # noqa: E402
from multi_lightgbm import MultiLightGBM            # noqa: E402


import re


def _fix_leaf_line(line: str) -> str:
    if line.startswith("leaf_weight=") or line.startswith("leaf_count="):
        prefix, _, rest = line.partition("=")
        parts = [p for p in rest.strip().split() if p]
        out = [str(int(round(float(p)))) for p in parts]
        return prefix + "=" + " ".join(out)
    return line


def repair_lgb_model_text(text: str, drop_num_cat_zero: bool = False,
                          insert_blank_between_trees: bool = True) -> str:
    """Python port of activity/repair_lgb_model_txt.R::repair_lgb_model_text.

    The champion boosters (app/volume/params/**) were saved without a blank
    line between consecutive `Tree=N` blocks. LightGBM 4.6's Tree constructor
    reads up to 22 key=value lines and stops on a blank line; with no
    separator it over-reads into the next `Tree=N` header, corrupting parsing
    and either aborting at load (`strs.size()==n`) or SEGFAULTING at predict.
    This re-inserts the separator, normalizes float leaf_weight/leaf_count
    tokens to ints, and recomputes tree_sizes. No trees are removed. Identical
    logic to the R serving path's runtime repair, so predictions match serving.
    """
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    lines = text.split("\n")
    ti = next((i for i, l in enumerate(lines) if l.startswith("tree_sizes=")), None)
    if ti is None:
        raise ValueError("tree_sizes= line not found")
    header = "\n".join(lines[:ti])
    rest = "\n".join(lines[ti + 1:])
    rest = re.sub(r"^\n+", "", rest)
    rest_lines = rest.split("\n")
    tre = re.compile(r"^Tree=[0-9]+\s*$")
    first_tree = next((i for i, l in enumerate(rest_lines) if tre.match(l)), None)
    if first_tree is None:
        raise ValueError("No Tree= block found after tree_sizes")
    blk_lines = rest_lines[first_tree:]
    tree_idx = [i for i, l in enumerate(blk_lines) if tre.match(l)]

    blocks = []
    for j, start in enumerate(tree_idx):
        end = tree_idx[j + 1] if j + 1 < len(tree_idx) else len(blk_lines)
        piece = "\n".join(blk_lines[start:end])
        if not piece.endswith("\n"):
            piece += "\n"
        blocks.append(piece)

    if drop_num_cat_zero and blocks:
        blocks = [b for b in blocks
                  if "num_cat=0" not in b.split("\n")]

    fixed = []
    for j, block in enumerate(blocks):
        bl = block.split("\n")
        bl[0] = f"Tree={j}"
        bl = [_fix_leaf_line(x) for x in bl]
        piece = "\n".join(bl)
        if not piece.endswith("\n"):
            piece += "\n"
        fixed.append(piece)

    if insert_blank_between_trees and len(fixed) > 1:
        for j in range(len(fixed) - 1):
            if not fixed[j].endswith("\n\n"):
                fixed[j] = fixed[j] + "\n"

    sizes = [len(b.encode("utf-8")) for b in fixed]
    tree_sizes_line = "tree_sizes=" + " ".join(str(s) for s in sizes)
    rebuilt = "".join(fixed)
    return header + "\n" + tree_sizes_line + "\n\n" + rebuilt


# Subprocess prescreen: repair in-memory, then require BOTH load AND a 2-row
# predict to succeed (predict is where the missing-separator bug segfaults).
_PRESCREEN_SRC = (
    "import sys,lightgbm as lgb,numpy as np;"
    "sys.path.insert(0, sys.argv[2]);"
    "import harness as H;"
    "t=H.repair_lgb_model_text(open(sys.argv[1],encoding='utf-8').read());"
    "m=lgb.Booster(model_str=t);"
    "n=m.num_feature();"
    "p=m.predict(np.zeros((2,n)));"
    "print('PRESCREEN_OK') if (len(p)==2 and np.all(np.isfinite(p))) else None"
)


def _booster_predictable(path: str) -> bool:
    """Pre-screen a booster in a SUBPROCESS: repair -> load -> 2-row predict.
    A LightGBM C++ abort/segfault is fatal and uncatchable in-process, so the
    probe must run out-of-process before we import the booster here."""
    import subprocess
    r = subprocess.run(
        [sys.executable, "-c", _PRESCREEN_SRC, str(path), str(Path(__file__).resolve().parent)],
        capture_output=True, text=True,
    )
    return "PRESCREEN_OK" in r.stdout


class MultiBoosterStr:
    """Serving-faithful loader for a per-fueltype MultiLightGBM model dir.

    Jonathan's `MultiLightGBM.load_model` loads each booster with
    `lgb.Booster(model_file=...)`. On this platform the LightGBM 4.6.0 C++
    reader aborts (`Check failed: strs.size()==n`) on some of these serving
    models. Two independent causes were observed:
      1. the file reader chokes on the very long categorical `feature_infos`
         lines — fixed by reading the text in Python and passing `model_str=`;
      2. one specific champion (params/110/model_5.txt) fails to parse even
         via `model_str=` — a genuine per-file incompatibility with 4.6.0
         (all structural array counts validate; the other 14/15 boosters
         across pollutants 110/3/2 load cleanly).

    So each booster is pre-screened out-of-process; only loadable ones are
    imported. `excluded_fueltypes` records the rest. `predict` returns NaN for
    rows whose fueltype was excluded; the bench functions drop those rows and
    report the exclusion, keeping the baseline honest rather than silently
    partial.
    """

    def __init__(self, model_dir: str, prescreen: bool = True):
        self.model_dir = str(model_dir)
        with open(os.path.join(self.model_dir, "model_params.json")) as f:
            params = json.load(f)
        self.split_column = params["split_column"]          # "fueltype"
        self.feature_names = params["feature_names"]
        self.split_unique_values = params["split_unique_values"]
        self.boosters: Dict[str, lgb.Booster] = {}
        self.excluded_fueltypes: List[str] = []
        self.repaired_fueltypes: List[str] = []
        for f in sorted(Path(self.model_dir).glob("model_*.txt")):
            value = f.stem.replace("model_", "")
            if prescreen and not _booster_predictable(str(f)):
                self.excluded_fueltypes.append(value)
                continue
            # Repair in-memory (champions on disk stay READ-ONLY) so LightGBM
            # 4.6 can predict without segfaulting on the missing tree separator.
            text = repair_lgb_model_text(f.read_text(encoding="utf-8"))
            self.repaired_fueltypes.append(value)
            self.boosters[value] = lgb.Booster(model_str=text)
        self.models = self.boosters  # bench code only needs .predict / .models keys

    @property
    def loadable_fueltypes(self) -> List[str]:
        return sorted(self.boosters.keys())

    def _numeric_matrix(self, df: pd.DataFrame, feat: List[str]) -> np.ndarray:
        """Serving-faithful matrix (§7): fixed feature order, all numeric,
        factor labels passed as the numeric VALUE of the label (not the
        data.matrix level code)."""
        M = np.zeros((len(df), len(feat)))
        for j, c in enumerate(feat):
            col = df[c]
            if str(col.dtype) == "category":
                # map category code -> the label's numeric VALUE, vectorized
                cats = col.cat.categories.to_numpy().astype(float)
                codes = col.cat.codes.to_numpy()
                vals = np.where(codes >= 0, cats[codes.clip(min=0)], np.nan)
                M[:, j] = vals
            else:
                M[:, j] = col.astype(float).to_numpy()
        return M

    def predict(self, X: pd.DataFrame) -> np.ndarray:
        preds = np.full(len(X), np.nan)
        for value in X[self.split_column].unique():
            mask = (X[self.split_column] == value).to_numpy()
            key = str(value)
            if key not in self.boosters:
                continue  # excluded fueltype -> leave NaN
            booster = self.boosters[key]
            feat = booster.feature_name()
            M = self._numeric_matrix(X[mask], feat)
            preds[mask] = booster.predict(M)
        return preds


def load_multi_model(model_dir: str) -> MultiBoosterStr:
    return MultiBoosterStr(model_dir)

# MOVES fuel-type codes. 9 = Electricity — physically exempt from the
# "more activity => more emissions" monotonicity requirement.
ELECTRIC_FUELTYPES = {"9", 9}

DEFAULT_CATEGORICAL = ["geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"]
DEFAULT_CONTINUOUS = ["vmt", "vehicles"]

# Default joint multiplier ladder for the directional probe (increasing activity).
# Strictly positive: aligned to the plan's 1/5/10/25/50/100% perturbation ladder
# (PLAN_MODEL_LAB §3.B2) plus upscale points. The original 0.0 rung was removed
# 2026-07-16 (review finding F1): zero activity is out-of-training-support, the
# unconstrained champions extrapolate to a constant there, and the 0.0->0.25 pair
# alone inflated NOx's violating-cell count 18/36 -> 23/36.
DEFAULT_SWEEP = [0.01, 0.05, 0.10, 0.25, 0.50, 0.75, 1.0, 1.5, 2.0]


# ----------------------------------------------------------------------------
# data / split
# ----------------------------------------------------------------------------
def emission_target(pollutant: str) -> str:
    return f"emissions_{pollutant}"


def load_parser(csv_file: str) -> LightGBMDataParser:
    """Instantiate Jonathan's parser (loads + cleans the full corpus once)."""
    return LightGBMDataParser(
        csv_file=csv_file,
        categorical_input_columns=list(DEFAULT_CATEGORICAL),
        continuous_input_columns=list(DEFAULT_CONTINUOUS),
    )


def make_split(parser: LightGBMDataParser, pollutant: str,
               split_ratio: float = 0.8, seed: int = 42):
    """The fixed split for one pollutant target. Deterministic across
    pollutants because split_data reseeds numpy to `seed` each call and
    parser.df is not mutated here (no filter/drop_columns)."""
    target = emission_target(pollutant)
    X_train, y_train, X_val, y_val = parser.split_data(
        split_ratio=split_ratio, random_seed=seed,
        target_columns_subset=[target],
    )
    if isinstance(y_train, pd.DataFrame):
        y_train = y_train.squeeze()
    if isinstance(y_val, pd.DataFrame):
        y_val = y_val.squeeze()
    return X_train, y_train, X_val, y_val


def _cell_key(sourcetype, fueltype) -> str:
    return f"{sourcetype}|{fueltype}"


# ----------------------------------------------------------------------------
# B1 — accuracy, global + per (sourcetype, fueltype) cell
# ----------------------------------------------------------------------------
def _metrics(y_true: np.ndarray, y_pred: np.ndarray) -> Dict:
    y_true = np.asarray(y_true, dtype=float)
    y_pred = np.asarray(y_pred, dtype=float)
    n = int(len(y_true))
    out = {
        "mae": float(mean_absolute_error(y_true, y_pred)) if n else None,
        "rmse": float(np.sqrt(mean_squared_error(y_true, y_pred))) if n else None,
        "r2": float(r2_score(y_true, y_pred)) if n > 1 and np.ptp(y_true) > 0 else None,
        "n": n,
    }
    return out


def accuracy_bench(model: MultiLightGBM, X_val: pd.DataFrame, y_val: pd.Series,
                   X_train: pd.DataFrame, worst_k: int = 20) -> Dict:
    """B1: global metrics + per-cell metrics with training-row counts.
    Worst cells ranked by MAE among cells with n_val >= 1."""
    y_pred = np.asarray(model.predict(X_val), dtype=float)
    excluded = getattr(model, "excluded_fueltypes", [])
    # Rows predicted NaN belong to excluded (unloadable) fueltypes; drop them
    # from every metric and record how many were excluded.
    keep = ~np.isnan(y_pred)
    n_excluded = int((~keep).sum())
    glob = _metrics(y_val.to_numpy()[keep], y_pred[keep])

    # training-row count per (sourcetype, fueltype) cell
    train_counts = (
        X_train.groupby(["sourcetype", "fueltype"], observed=True)
        .size()
        .to_dict()
    )

    df = pd.DataFrame({
        "sourcetype": X_val["sourcetype"].to_numpy()[keep],
        "fueltype": X_val["fueltype"].to_numpy()[keep],
        "y": np.asarray(y_val, dtype=float)[keep],
        "yhat": y_pred[keep],
    })

    cells = []
    for (st, ft), g in df.groupby(["sourcetype", "fueltype"], observed=True):
        m = _metrics(g["y"].to_numpy(), g["yhat"].to_numpy())
        cells.append({
            "cell": _cell_key(st, ft),
            "sourcetype": str(st),
            "fueltype": str(ft),
            "n_val": m["n"],
            "n_train": int(train_counts.get((st, ft), 0)),
            "mae": m["mae"],
            "rmse": m["rmse"],
            "r2": m["r2"],
        })

    worst = sorted(
        [c for c in cells if c["mae"] is not None],
        key=lambda c: c["mae"], reverse=True,
    )[:worst_k]

    return {
        "global": glob,
        "n_cells": len(cells),
        "excluded_fueltypes": list(excluded),
        "n_val_excluded": n_excluded,
        "cells": cells,
        "worst_cells": worst,
    }


# ----------------------------------------------------------------------------
# B2 — directional grid probe
# ----------------------------------------------------------------------------
def build_probe_tuples(X_val: pd.DataFrame, X_train: pd.DataFrame,
                       seed: int = 42) -> List[Dict]:
    """One representative validation row per (sourcetype, fueltype) cell:
    the row whose vmt is closest to the cell's median vmt (a realistic,
    non-degenerate seed). Each tuple carries the cell's train-row count so
    the caller can see dense-vs-sparse coverage."""
    train_counts = (
        X_train.groupby(["sourcetype", "fueltype"], observed=True)
        .size().to_dict()
    )
    tuples = []
    for (st, ft), g in X_val.groupby(["sourcetype", "fueltype"], observed=True):
        gg = g[g["vmt"] > 0]
        if gg.empty:
            gg = g
        med = gg["vmt"].median()
        idx = (gg["vmt"] - med).abs().idxmin()
        seed_row = X_val.loc[[idx]].copy()
        tuples.append({
            "cell": _cell_key(st, ft),
            "sourcetype": str(st),
            "fueltype": str(ft),
            "n_train": int(train_counts.get((st, ft), 0)),
            "row": seed_row,
            "vmt_seed": float(seed_row["vmt"].iloc[0]),
            "vehicles_seed": float(seed_row["vehicles"].iloc[0]),
        })
    return tuples


def directional_bench(model: MultiLightGBM, X_val: pd.DataFrame,
                      X_train: pd.DataFrame,
                      sweep: Optional[List[float]] = None,
                      seed: int = 42) -> Dict:
    """B2: for each representative cell tuple, scale (vmt, vehicles) jointly
    across the ladder and require predictions to be monotone non-decreasing
    for NON-ELECTRIC fuel types. Violation = an adjacent step that decreases
    beyond a small relative slack.

    Reports per-cell violation rate (violating adjacent pairs / total pairs),
    overall violation rate across all non-electric cells, and a sweep_class
    ('monotonic' if zero cells violate, else 'broken')."""
    sweep = list(sweep if sweep is not None else DEFAULT_SWEEP)
    tuples = build_probe_tuples(X_val, X_train, seed=seed)
    excluded = set(getattr(model, "excluded_fueltypes", []))

    per_cell = []
    skipped_cells = 0
    total_pairs = 0
    total_violations = 0
    violating_cells = 0
    checked_cells = 0
    # Fixed cell universe (review finding F2): the denominator for the headline
    # rate must be the FULL non-electric cell set, independent of which boosters
    # happened to survive the environment-sensitive load prescreen — otherwise
    # a LightGBM version drift silently changes the universe and night-over-night
    # violation rates stop being comparable. skipped (excluded-booster) cells are
    # counted here and surfaced via universe_complete.
    n_nonelectric_expected = sum(
        1 for t in tuples if t["fueltype"] not in ELECTRIC_FUELTYPES
    )

    for t in tuples:
        ft = t["fueltype"]
        if ft in excluded:
            skipped_cells += 1
            continue
        electric = ft in ELECTRIC_FUELTYPES
        base = t["row"]
        # Build the swept matrix: copy the seed row, scale vmt & vehicles.
        rows = []
        for s in sweep:
            r = base.copy()
            r["vmt"] = t["vmt_seed"] * s
            r["vehicles"] = t["vehicles_seed"] * s
            rows.append(r)
        probe_df = pd.concat(rows, ignore_index=True)
        preds = np.asarray(model.predict(probe_df), dtype=float).tolist()

        # relative slack against the largest |pred| in the ladder
        slack = max(1e-6, 1e-3 * max((abs(p) for p in preds), default=0.0))
        pair_violations = 0
        n_pairs = len(preds) - 1
        for i in range(n_pairs):
            if preds[i + 1] + slack < preds[i]:
                pair_violations += 1

        cell_vr = (pair_violations / n_pairs) if n_pairs else 0.0
        rec = {
            "cell": t["cell"],
            "sourcetype": t["sourcetype"],
            "fueltype": ft,
            "electric": electric,
            "n_train": t["n_train"],
            "vmt_seed": t["vmt_seed"],
            "vehicles_seed": t["vehicles_seed"],
            "sweep": sweep,
            "predictions": preds,
            "violating_pairs": pair_violations,
            "n_pairs": n_pairs,
            "violation_rate": cell_vr,
            "monotone": pair_violations == 0,
        }
        per_cell.append(rec)

        # Only NON-ELECTRIC cells count toward the headline violation rate.
        if not electric:
            checked_cells += 1
            total_pairs += n_pairs
            total_violations += pair_violations
            if pair_violations > 0:
                violating_cells += 1

    overall_vr = (total_violations / total_pairs) if total_pairs else 0.0
    universe_complete = skipped_cells == 0
    return {
        "sweep": sweep,
        "excluded_fueltypes": sorted(excluded),
        "skipped_cells_excluded": skipped_cells,
        "n_cells_probed": len(per_cell),
        "n_nonelectric_cells": checked_cells,
        "n_nonelectric_expected": n_nonelectric_expected,
        "universe_complete": universe_complete,
        "violating_cells": violating_cells,
        "violation_rate": overall_vr,               # over non-electric adjacent pairs
        "cell_violation_fraction": (violating_cells / checked_cells) if checked_cells else 0.0,
        # denominator = full expected universe: comparable across nights even if
        # a booster fails the load prescreen in some future environment
        "cell_violation_fraction_universe": (
            (violating_cells / n_nonelectric_expected) if n_nonelectric_expected else 0.0
        ),
        # an incomplete universe is NOT comparable to a complete-universe run
        "sweep_class": (
            ("monotonic" if violating_cells == 0 else "broken")
            if universe_complete else
            ("monotonic_incomplete" if violating_cells == 0 else "broken")
        ),
        "cells": per_cell,
    }


# ----------------------------------------------------------------------------
# reproducibility guards (review findings F2/F3, 2026-07-16)
# ----------------------------------------------------------------------------
def split_fingerprint(X_val: pd.DataFrame) -> str:
    """sha256 over the validation-row index set. The 80/20 split's determinism
    rests on pandas' sample() implementation staying stable across versions
    (np.random.seed is stream-guaranteed; DataFrame.sample is not). Record this
    with every run: if it ever changes between nights, the runs are NOT
    comparable and the ledger must say so."""
    idx = np.sort(np.asarray(X_val.index, dtype=np.int64))
    return hashlib.sha256(idx.tobytes()).hexdigest()[:16]


def env_versions() -> Dict[str, str]:
    """Library versions that can silently repartition the split or change
    booster behavior. Recorded with every benchmark for drift detection."""
    import platform
    import lightgbm
    import sklearn
    return {
        "python": platform.python_version(),
        "lightgbm": lightgbm.__version__,
        "pandas": pd.__version__,
        "numpy": np.__version__,
        "sklearn": sklearn.__version__,
    }


# ----------------------------------------------------------------------------
# B3 — speed
# ----------------------------------------------------------------------------
def _dir_mb(path: str) -> float:
    total = 0
    for f in Path(path).glob("model_*.txt"):
        total += f.stat().st_size
    return round(total / (1024 * 1024), 4)


def speed_bench(model: MultiLightGBM, X_val: pd.DataFrame, model_dir: str,
                train_s: Optional[float] = None,
                n_predict_sample: int = 500_000, seed: int = 42) -> Dict:
    """B3: predict throughput (rows/sec) on a capped deterministic sample of
    the validation matrix, model size (MB). train_s is caller-supplied
    (None for a pre-trained champion — no training happened)."""
    n = len(X_val)
    if n > n_predict_sample:
        Xs = X_val.sample(n=n_predict_sample, random_state=seed)
    else:
        Xs = X_val
    t0 = time.perf_counter()
    _ = model.predict(Xs)
    dt = time.perf_counter() - t0
    rows_s = (len(Xs) / dt) if dt > 0 else None
    return {
        "train_s": train_s,
        "predict_rows": int(len(Xs)),
        "predict_s": round(dt, 4),
        "pred_rows_s": round(rows_s, 1) if rows_s else None,
        "model_mb": _dir_mb(model_dir),
    }


# ----------------------------------------------------------------------------
# B2 v2 — the four-case direction battery (criterion P58, card 2026-10-04-242;
# plan docs/PLAN_OFF_NETWORK_DRIVERS_2026-10-04.md task 2). ADDED; the 2026-07
# battery above (build_probe_tuples / directional_bench) is unchanged and is
# case (i) of this one.
# ----------------------------------------------------------------------------
DIRECTION_V2_CASES = ("joint", "vmt_only", "veh_only", "veh_at_zero_vmt")
ROAD_ROADTYPES = {2, 3, 4, 5}
_V2_CLASS = ["sourcetype", "fueltype", "regclass"]


def _is_electric_ft(ft) -> bool:
    return ft in ELECTRIC_FUELTYPES or str(ft) in {str(x) for x in ELECTRIC_FUELTYPES}


def _class_key(st, ft, rc) -> str:
    return f"{st}|{ft}|{rc}"


def build_probe_classes_v2(X_val: pd.DataFrame, prefer_rt1: bool = True) -> List[Dict]:
    """P58 probe set: one probe per NON-ELECTRIC (sourcetype, fueltype, regclass) class
    present in X_val with >= 1 road row (roadtype 2-5).

    Representative county-year = the (geoid, year) whose class road VMT (sum of the class's
    road-row vmt in that county-year) is closest to the class median over county-years
    with road VMT > 0 (all county-years if none is positive). With ``prefer_rt1`` the pick is
    made among county-years that also carry the class's roadtype-1 row in X_val, when any
    do (a held-out set is a row sample, so most county-years lack the rt1 row; without the
    preference most classes would probe no off-network row at all). The median itself is
    always over every county-year. Ties break on the first (geoid, year) in sort order.

    Each probe carries ALL its road rows and its roadtype-1 row (if present)."""
    rt = X_val["roadtype"].astype(int).to_numpy()
    road_mask = np.isin(rt, list(ROAD_ROADTYPES))
    ft_str = X_val["fueltype"].astype(str)
    nonelec = ~ft_str.isin({str(x) for x in ELECTRIC_FUELTYPES}).to_numpy()

    keys = ["geoid", "year"] + _V2_CLASS
    road = X_val.loc[road_mask & nonelec, keys + ["vmt"]]
    cy = road.groupby(keys, observed=True, sort=True)["vmt"].sum().rename("M").reset_index()
    rt1 = X_val.loc[(rt == 1) & nonelec, keys]
    rt1_keys = set(map(tuple, rt1[keys].astype(str).to_numpy().tolist()))

    probes = []
    for (st, ft, rc), g in cy.groupby(_V2_CLASS, observed=True, sort=True):
        pos = g[g["M"] > 0]
        base = pos if len(pos) else g
        med = float(base["M"].median())
        cand = base
        if prefer_rt1:
            has = np.array([tuple(map(str, (r.geoid, r.year, st, ft, rc))) in rt1_keys
                            for r in base.itertuples(index=False)], dtype=bool)
            if has.any():
                cand = base[has]
        i = int(np.argmin(np.abs(cand["M"].to_numpy(float) - med)))
        geoid, year = cand["geoid"].iloc[i], cand["year"].iloc[i]
        sel = ((X_val["geoid"] == geoid) & (X_val["year"] == year)
               & (X_val["sourcetype"] == st) & (X_val["fueltype"] == ft)
               & (X_val["regclass"] == rc)).to_numpy()
        rows = X_val.loc[sel & (road_mask | (rt == 1))].copy()
        rows = rows.sort_values("roadtype", kind="stable").reset_index(drop=True)
        is_rt1 = rows["roadtype"].astype(int).to_numpy() == 1
        probes.append({
            "class": _class_key(st, ft, rc),
            "sourcetype": str(st), "fueltype": str(ft), "regclass": str(rc),
            "geoid": str(geoid), "year": str(year),
            "rows": rows,
            "n_road_rows": int((~is_rt1).sum()),
            "has_rt1": bool(is_rt1.any()),
            "class_road_vmt_seed": float(rows.loc[~is_rt1, "vmt"].astype(float).sum()),
            "class_road_vmt_median": med,
            "n_county_years": int(len(g)),
        })
    return probes


def direction_v2_case_frame(rows: pd.DataFrame, case: str, s: float) -> Tuple[pd.DataFrame, np.ndarray]:
    """The class's rows under case ``case`` at multiplier ``s`` and the M vector (class road
    VMT after scaling, one value per row; road rows get it too, only vmt == 0 rows use it).

      joint            road vmt x s, vehicles x s (road and rt1)
      vmt_only         road vmt x s, vehicles fixed
      veh_only         vehicles x s (road and rt1), road vmt fixed
      veh_at_zero_vmt  road vmt = 0, vehicles x s
    rt1 rows keep vmt as given (0 in the corpus)."""
    if case not in DIRECTION_V2_CASES:
        raise ValueError(f"unknown case {case!r}")
    df = rows.copy()
    is_rt1 = df["roadtype"].astype(int).to_numpy() == 1
    road = ~is_rt1
    vmt = df["vmt"].astype(float).to_numpy().copy()
    veh = df["vehicles"].astype(float).to_numpy().copy()
    if case in ("joint", "vmt_only"):
        vmt[road] = vmt[road] * s
    elif case == "veh_at_zero_vmt":
        vmt[road] = 0.0
    if case in ("joint", "veh_only", "veh_at_zero_vmt"):
        veh = veh * s
    df["vmt"] = vmt
    df["vehicles"] = veh
    M = float(vmt[road].sum())
    return df, np.full(len(df), M, dtype=np.float64)


def direction_v2_verdict(levels, slack: float = 1e-9) -> Dict:
    """monotone | violation | no_response for one ladder of levels. Tolerance is
    ``slack x level`` with level = max |prediction| over the ladder. no_response = every
    level equal within that tolerance (incl. all zero); violation = >= 1 adjacent pair
    that decreases by more than it."""
    p = np.asarray(levels, dtype=float)
    level = float(np.max(np.abs(p))) if len(p) else 0.0
    tol = slack * level
    n_pairs = max(0, len(p) - 1)
    if len(p) == 0 or (float(p.max() - p.min()) <= tol):
        return {"verdict": "no_response", "violating_pairs": 0, "n_pairs": n_pairs,
                "tolerance": tol}
    viol = int(np.sum(p[1:] < p[:-1] - tol))
    return {"verdict": "violation" if viol else "monotone", "violating_pairs": viol,
            "n_pairs": n_pairs, "tolerance": tol}


def _adapter_predict(adapter, df: pd.DataFrame, M: np.ndarray) -> np.ndarray:
    try:
        return np.asarray(adapter.predict(df, M=M), dtype=float)
    except TypeError:
        return np.asarray(adapter.predict(df), dtype=float)


def directional_bench_v2(model_adapter, X_val: pd.DataFrame,
                         cases=DIRECTION_V2_CASES,
                         sweep: Optional[List[float]] = None,
                         slack: float = 1e-9, prefer_rt1: bool = True,
                         probes: Optional[List[Dict]] = None) -> Dict:
    """P58 four-case battery. ``model_adapter.predict(df, M=...)`` returns the served
    prediction per row (routing vmt > 0 -> Part A, vmt == 0 -> Part B as the bundle
    declares); ``M`` is the class road VMT after scaling, aligned to the rows, for
    two-driver bundles. Adapters without an M argument are called as predict(df).

    Per class x case: the class total (road + rt1), the road-only and the rt1-only totals
    on the ladder, each with a verdict. Headline per case = on the class TOTAL: share of
    classes monotone or no_response, violating pairs, violating classes; the same for the
    road and rt1 components. P58 passes a case when no class violates in the total, the
    road component or the rt1 component."""
    sweep = list(sweep if sweep is not None else DEFAULT_SWEEP)
    if probes is None:
        probes = build_probe_classes_v2(X_val, prefer_rt1=prefer_rt1)

    per_class = []
    for pr in probes:
        rows = pr["rows"]
        is_rt1 = rows["roadtype"].astype(int).to_numpy() == 1
        # one predict call per class: stack every case x multiplier
        frames, Ms, tags = [], [], []
        for c in cases:
            for s in sweep:
                f, m = direction_v2_case_frame(rows, c, s)
                frames.append(f)
                Ms.append(m)
                tags.append((c, s))
        big = pd.concat(frames, ignore_index=True)
        pred = _adapter_predict(model_adapter, big, np.concatenate(Ms))
        n = len(rows)
        rec = {k: pr[k] for k in ("class", "sourcetype", "fueltype", "regclass", "geoid",
                                  "year", "n_road_rows", "has_rt1", "class_road_vmt_seed")}
        rec["cases"] = {}
        for c in cases:
            tot, road, r1 = [], [], []
            for j, (cc, s) in enumerate(tags):
                if cc != c:
                    continue
                p = pred[j * n:(j + 1) * n]
                road.append(float(p[~is_rt1].sum()))
                r1.append(float(p[is_rt1].sum()))
                tot.append(road[-1] + r1[-1])
            rec["cases"][c] = {
                "total": tot, "road": road, "rt1": (r1 if pr["has_rt1"] else None),
                "verdict_total": direction_v2_verdict(tot, slack),
                "verdict_road": direction_v2_verdict(road, slack),
                "verdict_rt1": (direction_v2_verdict(r1, slack) if pr["has_rt1"] else None),
            }
        per_class.append(rec)

    def _headline(component: str, c: str) -> Dict:
        key = f"verdict_{component}"
        vs = [(r["class"], r["cases"][c][key]) for r in per_class
              if r["cases"][c][key] is not None]
        n_cls = len(vs)
        counts = {k: sum(1 for _, v in vs if v["verdict"] == k)
                  for k in ("monotone", "no_response", "violation")}
        bad = [k for k, v in vs if v["verdict"] == "violation"]
        return {"n_classes": n_cls, **counts,
                "share_ok": ((counts["monotone"] + counts["no_response"]) / n_cls) if n_cls else None,
                "violating_pairs": int(sum(v["violating_pairs"] for _, v in vs)),
                "violating_classes": bad}

    headline = {c: {comp: _headline(comp, c) for comp in ("total", "road", "rt1")}
                for c in cases}
    return {
        "battery": "directional_bench_v2 (P58)",
        "cases": list(cases), "sweep": sweep, "slack": slack, "prefer_rt1": prefer_rt1,
        "n_classes": len(per_class),
        "n_classes_with_rt1": int(sum(1 for r in per_class if r["has_rt1"])),
        "headline": headline,
        # a case passes only when no class violates in the total OR either component
        "p58_pass_per_case": {c: all(headline[c][k]["violation"] == 0
                                     for k in ("total", "road", "rt1")) for c in cases},
        "classes": per_class,
    }


# ------------------------------------------------------------ v2 model adapters
def _clamped_rate(booster, df: pd.DataFrame, feat, n_iter, num_threads) -> np.ndarray:
    """max(0, booster(df)) with categorical labels mapped to their numeric value (the
    rate_score.to_matrix rule, inlined so harness does not import the bench modules)."""
    M = np.zeros((len(df), len(feat)), dtype=np.float64)
    for j, c in enumerate(feat):
        col = df[c]
        if str(col.dtype) == "category":
            cats = col.cat.categories.to_numpy().astype(float)
            codes = col.cat.codes.to_numpy()
            M[:, j] = np.where(codes >= 0, cats[codes.clip(min=0)], np.nan)
        else:
            M[:, j] = col.astype(float).to_numpy()
    return np.maximum(0.0, booster.predict(M, num_iteration=n_iter,
                                           num_threads=max(1, int(num_threads))))


_FEAT_A_V2 = ["geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"]


class RateV1Adapter:
    """Served rate_v1 bundle (app/volume/params/<code>/rate_v1/, READ-ONLY) through
    rate_score.RateModel: vmt > 0 -> vmt x max(0, Part A rate); vmt == 0 -> max(0, Part B
    emissions(features + vehicles)). Ignores M (rate_v1 has no VMT driver off-network)."""

    def __init__(self, bundle_dir, num_threads: int = 4):
        import rate_score as RS  # noqa: E402  (same directory)
        d = Path(bundle_dir)
        self.manifest = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
        pa, pb = self.manifest["partA"], self.manifest["partB"]
        bA = lgb.Booster(model_file=str(d / pa.get("file", "partA.txt")))
        if pb.get("constant_zero"):
            bB = "ZERO"
        else:
            bB = lgb.Booster(model_file=str(d / pb.get("file", "partB.txt")))
        self.model = RS.RateModel(bA, bB, n_trees=pa.get("recommended_num_iteration"),
                                  hardcode_ft9=bool(self.manifest.get("hardcoded_fueltype_output")),
                                  partb_trees=pb.get("recommended_num_iteration"),
                                  num_threads=num_threads)
        self.models = self.model.models
        self.excluded_fueltypes: List[str] = []

    def predict(self, df: pd.DataFrame, M: Optional[np.ndarray] = None) -> np.ndarray:
        return self.model.predict(df)


class TwoDriverAdapter:
    """Generic rate_v2 adapter (simple or two-driver Part B'):
        vmt > 0   -> vmt x max(0, rA(x))
        vmt == 0  -> V x max(0, r1(x)) [+ M x max(0, r2(x)) when booster_b2 is given]
    with x = (geoid, year, sourcetype, fueltype, regclass, roadtype), V = vehicles, M = the
    class road VMT (aligned per row; None => 0). booster_b may be "ZERO" (wear codes).
    Fueltype 9 hard-zero when ``hardcode_ft9``. Boosters are anything with
    ``.predict(matrix, num_iteration=, num_threads=)`` (lgb.Booster or a test stub)."""

    def __init__(self, booster_a, booster_b, booster_b2=None, n_a=None, n_b=None, n_b2=None,
                 feat_a=None, feat_b=None, feat_b2=None, hardcode_ft9=True, num_threads=4):
        self.booster_a, self.booster_b, self.booster_b2 = booster_a, booster_b, booster_b2
        self.n_a, self.n_b, self.n_b2 = n_a, n_b, n_b2
        self.feat_a = list(feat_a or _FEAT_A_V2)
        self.feat_b = list(feat_b or _FEAT_A_V2)
        self.feat_b2 = list(feat_b2 or _FEAT_A_V2)
        self.hardcode_ft9 = bool(hardcode_ft9)
        self.num_threads = max(1, int(num_threads))
        self.models = {"partA": booster_a, "partB": booster_b, "partB2": booster_b2}
        self.excluded_fueltypes: List[str] = []

    @classmethod
    def from_rate_v2_dir(cls, run_dir, num_threads: int = 4) -> "TwoDriverAdapter":
        """Load a rate_v2 bundle dir (manifest.json + partA.txt + partB.txt [+ partB1/2]):
        serves each part at its manifest recommended_num_iteration (an exact prefix of the
        file). Two-driver bundles declare partB.reconstruct ==
        'population_x_rate_plus_vmt_x_rate' with files partB1.txt / partB2.txt."""
        d = Path(run_dir)
        man = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
        pa, pb = man["partA"], man["partB"]
        bA = lgb.Booster(model_file=str(d / pa.get("file", "partA.txt")))
        recon = pb.get("reconstruct", "population_x_rate")
        b2 = None
        n_b2 = None
        f2 = None
        if pb.get("constant_zero"):
            bB = "ZERO"
        elif recon == "population_x_rate_plus_vmt_x_rate":
            b1f = pb.get("file_vehicles", pb.get("files", {}).get("vehicles", "partB1.txt"))
            b2f = pb.get("file_vmt", pb.get("files", {}).get("vmt", "partB2.txt"))
            bB = lgb.Booster(model_file=str(d / b1f))
            b2 = lgb.Booster(model_file=str(d / b2f))
            n_b2 = pb.get("recommended_num_iteration_vmt", pb.get("recommended_num_iteration"))
            f2 = pb.get("features_vmt", pb.get("features"))
        elif recon == "population_x_rate":
            bB = lgb.Booster(model_file=str(d / pb.get("file", "partB.txt")))
        else:
            raise ValueError(f"unsupported partB.reconstruct {recon!r}")
        n_b = pb.get("recommended_num_iteration_vehicles", pb.get("recommended_num_iteration"))
        ad = cls(bA, bB, b2, n_a=pa.get("recommended_num_iteration"), n_b=n_b, n_b2=n_b2,
                 feat_a=pa.get("features"), feat_b=pb.get("features"), feat_b2=f2,
                 hardcode_ft9=bool(man.get("hardcoded_fueltype_output")),
                 num_threads=num_threads)
        ad.manifest = man
        return ad

    def predict(self, df: pd.DataFrame, M: Optional[np.ndarray] = None) -> np.ndarray:
        out = np.zeros(len(df), dtype=np.float64)
        vmt = df["vmt"].astype(float).to_numpy()
        veh = df["vehicles"].astype(float).to_numpy()
        ft = df["fueltype"].astype(str).to_numpy()
        Mv = np.zeros(len(df)) if M is None else np.asarray(M, dtype=np.float64)
        pos = vmt > 0
        if pos.any():
            out[pos] = vmt[pos] * _clamped_rate(self.booster_a, df.loc[pos], self.feat_a,
                                                self.n_a, self.num_threads)
        z = ~pos
        if z.any() and not (isinstance(self.booster_b, str) and self.booster_b == "ZERO"):
            dz = df.loc[z]
            with np.errstate(invalid="ignore"):
                y = veh[z] * _clamped_rate(self.booster_b, dz, self.feat_b, self.n_b,
                                           self.num_threads)
            y[veh[z] == 0] = 0.0
            if self.booster_b2 is not None:
                mz = Mv[z]
                with np.errstate(invalid="ignore"):
                    y2 = mz * _clamped_rate(self.booster_b2, dz, self.feat_b2, self.n_b2,
                                            self.num_threads)
                y2[mz == 0] = 0.0
                y = y + y2
            out[z] = y
        if self.hardcode_ft9:
            out[ft == "9"] = 0.0
        return out


def load_direction_adapter(kind_or_dir: str, code: str, repo_root=None,
                           num_threads: int = 4):
    """'rate_v1' -> app/volume/params/<code>/rate_v1 (read-only); 'rate_v2_simple' ->
    lightGBM_demo/experiments/runs/rate-v2-2026-10/full/<code>; any other value = a bundle
    directory (rate_v2 manifest; simple or two-driver)."""
    root = Path(repo_root) if repo_root else _LGBM_DEMO.parent
    if kind_or_dir == "rate_v1":
        return RateV1Adapter(root / "app/volume/params" / str(code) / "rate_v1", num_threads)
    if kind_or_dir == "rate_v2_simple":
        return TwoDriverAdapter.from_rate_v2_dir(
            root / "lightGBM_demo/experiments/runs/rate-v2-2026-10/full" / str(code), num_threads)
    d = Path(kind_or_dir)
    man = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
    if str(man.get("version", "")).startswith("rate_v1"):
        return RateV1Adapter(d, num_threads)
    return TwoDriverAdapter.from_rate_v2_dir(d, num_threads)
