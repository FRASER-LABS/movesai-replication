# Copied from the MOVESAI model repository: lightGBM_demo/experiments/bench/rate_score.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
#!/usr/bin/env python3
"""
Reusable two-part rate-model SCORING primitives.

These definitions are COPIED verbatim-in-behaviour out of
``lightGBM_demo/experiments/runs/rtw-validate-2026-09-04/rtw_validate.py``
(``TwoPartRateModel``, ``to_matrix``, ``FEAT_A``/``FEAT_B``, ``subset_metrics``).
That script runs ``argparse`` at import time, so it cannot be imported; it is
also a DATED EXPERIMENT RECORD and must not be edited. Hence this module.

The only intentional deviation from the original: ``num_threads`` is an explicit
constructor argument instead of a module global (the original read the driver's
``NUM_THREADS``). It is NEVER 0 — 0 means "OpenMP default" and measured 8.3x
slower inside a cgroup (see CLAUDE.md).

Repo rule honoured by ``to_matrix``: do NOT use ``data.matrix``-style factor-code
conversion. A pandas ``category`` column's *codes* are positional (alphabetical
sort: "1","11","2","21" -> 0,1,2,3); the trained boosters expect the NUMERIC
VALUE OF THE LABEL (1, 11, 2, 21). ``to_matrix`` maps codes back through
``cat.categories`` before casting to float.

Nothing here writes anything. ``app/volume/params/**`` and ``data/data1_v2.csv``
are read-only to every caller.
"""

from __future__ import annotations

import sys

sys.dont_write_bytecode = True

from pathlib import Path

import numpy as np
import pandas as pd

# metrics_per_category lives in lightGBM_demo/ (Jonathan's read-only module).
_LGBM_DEMO = Path(__file__).resolve().parent  # public layout: modules sit in 01_emissions/
if str(_LGBM_DEMO) not in sys.path:
    sys.path.insert(0, str(_LGBM_DEMO))
from metrics_utils import metrics_per_category  # noqa: E402  READ-ONLY import

# ---------------------------------------------------------------- constants
# (copied from rtw_validate.py)
FEAT_A = ["geoid", "year", "sourcetype", "fueltype", "regclass", "roadtype"]
FEAT_B = FEAT_A + ["vehicles"]
SUBSET_COLS = ["fueltype", "sourcetype", "regclass", "roadtype"]
ELECTRIC_FT = {"9"}

SPLIT_SEED = 42
SPLIT_RATIO = 0.8
EXPECTED_FP = "0b570c8c5e33eec1"
EXPECTED_N_VAL = 5_983_617


# ----------------------------------------------------------------- helpers
def to_matrix(df: pd.DataFrame, feat) -> np.ndarray:
    """Feature frame -> float64 matrix in the boosters' own column order.

    Categorical columns are decoded through ``cat.categories`` so the matrix
    carries the numeric VALUE of each label, not its positional code.
    """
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


def is_electric(cat: str) -> bool:
    return cat in ELECTRIC_FT or cat.startswith("9x")


class RateModel:
    """Two-part predictor:  vmt > 0 -> Part A rate booster, ``yhat = vmt * max(0, rate)``
    vmt == 0 -> Part B emissions booster (or the sentinel string ``"ZERO"`` for the
    wear codes whose manifest declares a constant-zero Part B).

    ``hardcode_ft9`` zeroes fueltype 9 (electric) in BOTH parts; the served
    manifests carry it as ``hardcoded_fueltype_output: {"9": 0}``.
    """

    def __init__(self, booster_a, booster_b, n_trees=None, hardcode_ft9=True,
                 partb_trees=None, num_threads=4):
        self.booster_a = booster_a
        self.booster_b = booster_b
        self.n_trees = n_trees
        self.partb_trees = partb_trees
        self.hardcode_ft9 = bool(hardcode_ft9)
        self.num_threads = max(1, int(num_threads))  # NEVER 0
        self.models = {"partA": booster_a, "partB": booster_b}

    # -- Part A's own target: the emissions RATE per mile, on vmt > 0 rows only.
    def predict_rate(self, df: pd.DataFrame) -> np.ndarray:
        """max(0, Part A) with the ft9 hard-code applied. Caller passes ONLY
        rows with vmt > 0 (rows with no travel have no rate at all)."""
        r = np.maximum(0.0, self.booster_a.predict(
            to_matrix(df, FEAT_A),
            num_iteration=self.n_trees, num_threads=self.num_threads))
        if self.hardcode_ft9:
            ft = df["fueltype"].astype(str).to_numpy()
            r[ft == "9"] = 0.0
        return r

    def predict(self, df: pd.DataFrame) -> np.ndarray:
        out = np.zeros(len(df), dtype=np.float64)
        vmt = df["vmt"].astype(float).to_numpy()
        ft = df["fueltype"].astype(str).to_numpy()
        pos = vmt > 0
        if pos.any():
            r = np.maximum(0.0, self.booster_a.predict(
                to_matrix(df.loc[pos], FEAT_A),
                num_iteration=self.n_trees, num_threads=self.num_threads))
            if self.hardcode_ft9:
                r[ft[pos] == "9"] = 0.0
            out[pos] = vmt[pos] * r
        z = ~pos
        if z.any() and isinstance(self.booster_b, str) and self.booster_b == "ZERO":
            out[z] = 0.0
        elif z.any():
            g = np.maximum(0.0, self.booster_b.predict(
                to_matrix(df.loc[z], FEAT_B),
                num_iteration=self.partb_trees, num_threads=self.num_threads))
            if self.hardcode_ft9:
                g[ft[z] == "9"] = 0.0
            out[z] = g
        return out


# Original name kept as an alias so a reader of rtw_validate.py finds it here.
TwoPartRateModel = RateModel


def subset_metrics(y_val, y_pred, X_val) -> dict:
    """The four lab grains: fueltype / sourcetype / regclass / roadtype plus
    fueltype_x_sourcetype, via metrics_per_category. Copied from rtw_validate.py."""
    out = {}
    for col in SUBSET_COLS:
        df = metrics_per_category(y_val, y_pred, X_val[col].astype(str),
                                  include_overall=False)
        out[col] = {str(r["category"]): {"mae": float(r["MAE"]), "rmse": float(r["RMSE"]),
                                         "r2": (None if pd.isna(r["R2"]) else float(r["R2"])),
                                         "n_val": int(r["n_samples"])}
                    for _, r in df.iterrows()}
    cross = X_val["fueltype"].astype(str) + "x" + X_val["sourcetype"].astype(str)
    df = metrics_per_category(y_val, y_pred, cross, include_overall=False)
    out["fueltype_x_sourcetype"] = {
        str(r["category"]): {"mae": float(r["MAE"]), "rmse": float(r["RMSE"]),
                             "r2": (None if pd.isna(r["R2"]) else float(r["R2"])),
                             "n_val": int(r["n_samples"])}
        for _, r in df.iterrows()}
    return out


# ------------------------------------------------------- vectorised grain stats
def group_stats(key: pd.Series, y: np.ndarray, yhat: np.ndarray,
                rate_mask: np.ndarray, rate_true: np.ndarray,
                rate_pred: np.ndarray) -> pd.DataFrame:
    """Per-stratum metrics for ONE grain, vectorised.

    Semantics match ``metrics_per_category`` exactly (verified by
    ``test_rate_score.py`` and by the driver's ``impl_check``):
      * MAE  = mean(|y - yhat|)
      * RMSE = sqrt(mean((y - yhat)^2))
      * R2   = 1 - SSE/SST, NaN when n <= 1 or y is constant in the stratum
    plus the v2 additions: ``val_mean``, ``y_min``, ``y_max``, and the
    rate-scale ``rmse_rate`` / ``n_rate`` over the stratum's vmt > 0 rows.

    ``rate_true``/``rate_pred`` are the COMPACT arrays over ``rate_mask`` rows.
    """
    key = pd.Series(np.asarray(key, dtype=object), copy=False)
    err = y - yhat
    frame = pd.DataFrame({
        "key": key.to_numpy(),
        "y": y,
        "abs_err": np.abs(err),
        "sq_err": err * err,
    })
    g = frame.groupby("key", sort=True, observed=True)
    agg = g.agg(n=("y", "size"), sum_y=("y", "sum"), y_min=("y", "min"),
                y_max=("y", "max"), sum_abs=("abs_err", "sum"),
                sum_sq=("sq_err", "sum"), nuniq=("y", "nunique"))
    agg["val_mean"] = agg["sum_y"] / agg["n"]
    agg["mae"] = agg["sum_abs"] / agg["n"]
    agg["rmse"] = np.sqrt(agg["sum_sq"] / agg["n"])

    # SST in a second pass (same summation form sklearn uses) so R2 lands
    # within floating noise of r2_score.
    mean_map = frame["key"].map(agg["val_mean"])
    dev = frame["y"].to_numpy() - mean_map.to_numpy()
    sst = pd.DataFrame({"key": frame["key"], "d2": dev * dev}) \
        .groupby("key", sort=True, observed=True)["d2"].sum()
    agg["r2"] = np.where((agg["n"] > 1) & (agg["nuniq"] > 1) & (sst.to_numpy() > 0),
                         1.0 - agg["sum_sq"].to_numpy() / np.where(sst.to_numpy() > 0,
                                                                   sst.to_numpy(), 1.0),
                         np.nan)

    # rate scale — only over the stratum's vmt > 0 rows
    rerr = rate_true - rate_pred
    rframe = pd.DataFrame({"key": frame["key"].to_numpy()[rate_mask],
                           "rsq": rerr * rerr})
    rg = rframe.groupby("key", sort=True, observed=True)["rsq"].agg(["size", "sum"])
    agg["n_rate"] = rg["size"].reindex(agg.index).fillna(0).astype("int64")
    with np.errstate(invalid="ignore", divide="ignore"):
        rmse_rate = np.sqrt(rg["sum"].reindex(agg.index).to_numpy()
                            / np.where(agg["n_rate"].to_numpy() > 0,
                                       agg["n_rate"].to_numpy(), np.nan))
    agg["rmse_rate"] = rmse_rate

    agg["rmse_pct_of_mean"] = np.where(agg["val_mean"].to_numpy() != 0,
                                       100.0 * agg["rmse"].to_numpy()
                                       / np.where(agg["val_mean"].to_numpy() != 0,
                                                  agg["val_mean"].to_numpy(), np.nan),
                                       np.nan)
    return agg.reset_index()[["key", "n", "rmse", "mae", "r2", "rmse_rate", "n_rate",
                              "val_mean", "rmse_pct_of_mean", "y_min", "y_max"]]
