#!/usr/bin/env python3
"""Rebuild the fixed 80/20 train/test split of the emissions corpus (seed 42) and write it down.

A thin wrapper: it calls train_rate_v2.load_corpus (which uses lightgbm_dataparser's seed-42
shuffle) and harness.make_split / split_fingerprint, all unchanged. Nothing is re-implemented.

    python 01_emissions/make_split.py --corpus data1_v3.parquet --check
    python 01_emissions/make_split.py --corpus data1_v3.parquet --out split_v3_seed42.parquet

--check prints the split fingerprint, the number of test rows (n_val), and how many rows carry
exclude_from_training = 1 in the test half (excluded_val) and in the train half (excluded_train).
--out writes row_id, role (train | test), exclude (0/1). The roles do not partition the rows by
exclusion: every row has a role, and the exclude flag is separate.
--list-source-policy prints the distinct values of the corpus column source_policy.
"""
import argparse
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))

import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402

import harness as H  # noqa: E402
import train_rate_v2 as T  # noqa: E402


def build_split(corpus, code="98"):
    """Return (parser, X_train, y_train, X_val, y_val, fingerprint) exactly as the trainer does."""
    cols = T.corpus_columns(str(corpus), str(code))
    parser = T.load_corpus(str(corpus), cols)
    X_train, y_train, X_val, y_val = H.make_split(parser, str(code), T.SPLIT_RATIO, T.SEED)
    return parser, X_train, y_train, X_val, y_val, H.split_fingerprint(X_val)


def exclude_flags(parser, X_train, X_val):
    if "exclude_from_training" not in parser.df.columns:
        return None, None
    et = parser.df.loc[X_train.index, "exclude_from_training"].to_numpy()
    ev = parser.df.loc[X_val.index, "exclude_from_training"].to_numpy()
    return et, ev


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--corpus", required=True, help="data1_v3.parquet")
    ap.add_argument("--pollutant", default="98", help="target used for the split (the split is the same for all)")
    ap.add_argument("--check", action="store_true", help="print fingerprint, n_val, excluded_val, excluded_train")
    ap.add_argument("--out", help="write the split table to this parquet file")
    ap.add_argument("--list-source-policy", action="store_true", help="print distinct source_policy values")
    a = ap.parse_args(argv)
    if a.list_source_policy:
        import duckdb
        rows = duckdb.sql(f"select source_policy, count(*) n from read_parquet('{a.corpus}') "
                          "group by 1 order by 2 desc").fetchall()
        for v, n in rows:
            print(f"source_policy={v!r}\trows={n}")
    if not (a.check or a.out):
        return 0
    parser, X_train, _, X_val, _, fp = build_split(a.corpus, a.pollutant)
    et, ev = exclude_flags(parser, X_train, X_val)
    n_ex_val = int((np.asarray(ev).astype(np.int64) == 1).sum()) if ev is not None else 0
    n_ex_tr = int((np.asarray(et).astype(np.int64) == 1).sum()) if et is not None else 0
    if a.check:
        print(f"fingerprint={fp}")
        print(f"n_val={len(X_val)}")
        print(f"excluded_val={n_ex_val}")
        print(f"excluded_train={n_ex_tr}")
        print(f"expected: fingerprint={T.V2_FINGERPRINT} n_val={T.V2_N_VAL} excluded_val=18801 excluded_train=75399")
    if a.out:
        tr = pd.DataFrame({"row_id": X_train.index.to_numpy(), "role": "train",
                           "exclude": np.asarray(et).astype(np.int8) if et is not None else 0})
        te = pd.DataFrame({"row_id": X_val.index.to_numpy(), "role": "test",
                           "exclude": np.asarray(ev).astype(np.int8) if ev is not None else 0})
        out = pd.concat([tr, te], ignore_index=True).sort_values("row_id", kind="stable")
        Path(a.out).parent.mkdir(parents=True, exist_ok=True)
        out.to_parquet(a.out, index=False)
        print(f"wrote {a.out}: {len(out)} rows")
    return 0


if __name__ == "__main__":
    sys.exit(main())
