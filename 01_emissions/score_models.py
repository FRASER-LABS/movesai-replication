#!/usr/bin/env python3
"""Score the published emissions models on the test half of the corpus.

Rebuilds the seed-42 split (make_split.py), loads models/emissions/<id>/rate_v2 (partA.txt,
partB.txt, manifest.json) and computes, with the trainer's own functions, the test-set fields of
the production run's report.json:

  gates.G2_partA_prime.{n, mae, rmse, r2, totals_ratio}      Part A on test rows with vmt > 0
  gates.G2_partA_prime.two_part_all_rows                     both parts, all test rows
  gates.G3_partB_prime_rt1.partB_prime                       Part B on test road-type-1 rows
  exclude_from_training.heldout_scored_separately            partial-order test rows
  (G3.served_partB is not reproduced: it needs unpublished earlier models.)

    python 01_emissions/score_models.py --pollutant 98 --corpus data1_v3.parquet \
        --models models/emissions --out out/
    python 01_emissions/score_models.py --all --corpus data1_v3.parquet --models models/emissions \
        --out out/ --compare        # exit 1 if any field differs from production_run/<id>/report.json

Scoring only: nothing is fitted. Part B of the published models may have a different tree count
than a refit would choose (see README).
"""
import argparse
import json
import sys
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import numpy as np  # noqa: E402

import harness as H  # noqa: E402
import train_rate_v2 as T  # noqa: E402
from make_split import build_split  # noqa: E402

ALL_IDS = ["98", "3", "110", "2", "31", "33", "100", "106", "107", "116", "117"]
REL_TOL = 1e-9


def model_dir(models, code):
    d = Path(models) / str(code) / "rate_v2"
    return d if d.is_dir() else Path(models) / str(code)


def score_one(code, corpus, models, threads):
    import lightgbm as lgb
    d = model_dir(models, code)
    man = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
    parser, X_train, _, X_val, y_val, fp = build_split(corpus, code)
    tgt = H.emission_target(code)
    has = set(parser.df.columns)
    excl_tr = parser.df.loc[X_train.index, "exclude_from_training"].to_numpy() \
        if "exclude_from_training" in has else None
    excl_v = parser.df.loc[X_val.index, "exclude_from_training"].to_numpy() \
        if "exclude_from_training" in has else None
    ft9 = parser.df.loc[parser.df["fueltype"].astype(str) == "9", tgt].to_numpy(dtype=float)
    ft9_zero = bool(len(ft9) and np.all(ft9 == 0))
    hard9 = T.electric_hardzero_rule(man, ft9_zero)
    del parser, X_train
    ex = T.training_exclusion(excl_tr, excl_v)
    X_val_ex = y_val_ex = None
    if ex["present"]:
        kv = ex["keep_val"]
        X_val_ex = X_val.loc[~kv]
        y_val_ex = np.asarray(y_val, float)[~kv]
        X_val, y_val = X_val.loc[kv], y_val.loc[kv]
    yv = np.asarray(y_val, float)
    vmt = X_val["vmt"].astype(float).to_numpy()
    veh = X_val["vehicles"].astype(float).to_numpy()
    ft = X_val["fueltype"].astype(str).to_numpy()
    rt = X_val["roadtype"].astype(str).to_numpy()
    posv = vmt > 0
    b_v = (~posv) & (veh > 0)

    bA = lgb.Booster(model_file=str(d / "partA.txt"))
    nA = int(bA.num_trees())
    rA = T.apply_electric(bA.predict(T.to_matrix(X_val.loc[posv], T.FEAT_CAT), num_iteration=nA,
                                     num_threads=threads), ft[posv], hard9)
    yhatA = T.reconstruct_partA(vmt[posv], rA)
    bB, nB = None, None
    rhatB = np.zeros(int(b_v.sum()))
    if (man.get("partB") or {}).get("file"):
        bB = lgb.Booster(model_file=str(d / man["partB"]["file"]))
        nB = int(bB.num_trees())
        rhatB = T.apply_electric(bB.predict(T.to_matrix(X_val.loc[b_v], T.FEAT_CAT), num_iteration=nB,
                                            num_threads=threads), ft[b_v], hard9)
    yhatB = T.reconstruct_partB(veh[b_v], rhatB)
    full = np.zeros(len(yv))
    full[posv] = yhatA
    full[b_v] = yhatB
    rt1v = b_v & (rt == "1")
    rt1_in_b = rt[b_v] == "1"
    cand = T.score(yv[rt1v], yhatB[rt1_in_b])
    sA = T.score(yv[posv], yhatA)
    out = {
        "pollutant": str(code), "split_fingerprint": fp, "n_val_scored": int(len(yv)),
        "partA_trees": nA, "partB_trees": nB,
        "G2_partA_prime": {k: sA[k] for k in ("n", "mae", "rmse", "r2", "totals_ratio")},
        "two_part_all_rows": {k: T.score(yv, full)[k] for k in
                              ("n", "mae", "mae_pct_of_mean", "r2", "totals_ratio", "n_negative_preds")},
        "G3_partB_prime_rt1": {"partB_prime": {"trees": nB, "mae": cand.get("mae"),
                                               "totals_ratio": cand.get("totals_ratio"),
                                               "r2": cand.get("r2")}},
    }
    if X_val_ex is not None:
        vm = X_val_ex["vmt"].astype(float).to_numpy()
        vh = X_val_ex["vehicles"].astype(float).to_numpy()
        fx = X_val_ex["fueltype"].astype(str).to_numpy()
        rx = X_val_ex["roadtype"].astype(str).to_numpy()
        pe = np.zeros(len(X_val_ex))
        pa_ = vm > 0
        if pa_.any():
            pe[pa_] = T.reconstruct_partA(vm[pa_], T.apply_electric(
                bA.predict(T.to_matrix(X_val_ex.loc[pa_], T.FEAT_CAT), num_iteration=nA,
                           num_threads=threads), fx[pa_], hard9))
        pb_ = (~pa_) & (vh > 0)
        if pb_.any() and bB is not None:
            pe[pb_] = T.reconstruct_partB(vh[pb_], T.apply_electric(
                bB.predict(T.to_matrix(X_val_ex.loc[pb_], T.FEAT_CAT), num_iteration=nB,
                           num_threads=threads), fx[pb_], hard9))
        r1 = pb_ & (rx == "1")
        out["heldout_scored_separately"] = {
            "all_rows": {k: T.score(y_val_ex, pe).get(k) for k in
                         ("n", "mae", "mae_pct_of_mean", "r2", "totals_ratio", "sum_y", "sum_yhat")},
            "rt1_pop_gt0": {k: T.score(y_val_ex[r1], pe[r1]).get(k) for k in
                            ("n", "mae", "r2", "totals_ratio", "sum_y", "sum_yhat")}}
    return out


def flatten(obj, prefix=""):
    if isinstance(obj, dict):
        for k, v in obj.items():
            yield from flatten(v, f"{prefix}{k}.")
    else:
        yield prefix.rstrip("."), obj


def reference(report):
    g = report["gates"]
    return {
        "G2_partA_prime": {k: g["G2_partA_prime"].get(k) for k in ("n", "mae", "rmse", "r2", "totals_ratio")},
        "two_part_all_rows": g["G2_partA_prime"].get("two_part_all_rows"),
        "G3_partB_prime_rt1": {"partB_prime": (g.get("G3_partB_prime_rt1") or {}).get("partB_prime")},
        "heldout_scored_separately": (report.get("exclude_from_training") or {}).get("heldout_scored_separately"),
    }


def compare(got, report_path):
    ref = dict(flatten(reference(json.loads(Path(report_path).read_text(encoding="utf-8")))))
    mine = dict(flatten(got))
    bad = 0
    for k, rv in ref.items():
        if k.endswith(".note") or rv is None and k not in mine:
            continue
        gv = mine.get(k, "MISSING")
        if isinstance(rv, (int, float)) and isinstance(gv, (int, float)):
            ok = abs(gv - rv) <= REL_TOL * max(abs(rv), 1e-300) if rv != gv else True
        else:
            ok = gv == rv
        if not ok:
            bad += 1
            print(f"  DIFF {k}: scored={gv} report={rv}")
    return bad


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--pollutant")
    g.add_argument("--all", action="store_true")
    ap.add_argument("--corpus", required=True)
    ap.add_argument("--models", default="models/emissions")
    ap.add_argument("--out", default="out")
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--compare", action="store_true",
                    help="diff against production_run/<id>/report.json (relative tolerance 1e-9); exit 1 on any difference")
    ap.add_argument("--reports", default=str(HERE / "production_run"))
    a = ap.parse_args(argv)
    ids = ALL_IDS if a.all else [str(a.pollutant)]
    Path(a.out).mkdir(parents=True, exist_ok=True)
    failed = 0
    for code in ids:
        res = score_one(code, a.corpus, a.models, max(1, a.threads))
        Path(a.out, f"scores_{code}.json").write_text(json.dumps(res, indent=2), encoding="utf-8")
        print(f"{code}: wrote {Path(a.out, f'scores_{code}.json')}")
        if a.compare:
            n = compare(res, Path(a.reports) / code / "report.json")
            print(f"{code}: {'MATCH' if n == 0 else f'{n} DIFFERENCES'}")
            failed += n
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
