# Copied from the MOVESAI model repository: lightGBM_demo/metrics_utils.py
# at commit d2b849c (emissions files unchanged since 2229689). Only paths, imports and
# comments were edited for this folder; see PROVENANCE.csv and 01_emissions/tests/.
# ⟡ Metrics utilities for Multi-LightGBM evaluation — per-category MAE, R2, RMSE

import pandas as pd
import numpy as np
from sklearn.metrics import mean_absolute_error, r2_score, mean_squared_error


def metrics_per_category(
    y_true: pd.Series,
    y_pred: np.ndarray,
    split_series: pd.Series,
    include_overall: bool = True,
) -> pd.DataFrame:
    """
    Compute MAE, R2, and RMSE per category (and optionally overall).

    Parameters
    ----------
    y_true : pd.Series
        Ground truth target values.
    y_pred : np.ndarray
        Predicted values (same length as y_true).
    split_series : pd.Series
        Column used for splitting (e.g. X_val['fueltype']). Must align with y_true by index.
    include_overall : bool, default True
        If True, add a row with category='overall' for aggregate metrics.

    Returns
    -------
    pd.DataFrame
        One row per category (and optionally 'overall') with columns:
        category, n_samples, MAE, R2, RMSE.
    """
    # Align by index: y_pred is assumed same order as y_true
    index = y_true.index.intersection(split_series.index)
    y_t = y_true.loc[index]
    y_p = pd.Series(np.asarray(y_pred).ravel(), index=y_t.index)
    split = split_series.loc[index]

    rows = []
    for cat in split.unique():
        mask = split == cat
        if mask.sum() == 0:
            continue
        y_c_true = y_t.loc[mask]
        y_c_pred = y_p.loc[mask].values
        n = mask.sum()
        # R2 can be undefined for single sample or constant y
        r2 = r2_score(y_c_true, y_c_pred) if n > 1 and y_c_true.nunique() > 1 else np.nan
        rows.append({
            "category": cat,
            "n_samples": n,
            "MAE": mean_absolute_error(y_c_true, y_c_pred),
            "R2": r2,
            "RMSE": np.sqrt(mean_squared_error(y_c_true, y_c_pred)),
        })

    if include_overall:
        rows.append({
            "category": "overall",
            "n_samples": len(y_t),
            "MAE": mean_absolute_error(y_t, y_p.values),
            "R2": r2_score(y_t, y_p.values),
            "RMSE": np.sqrt(mean_squared_error(y_t, y_p.values)),
        })

    return pd.DataFrame(rows)
