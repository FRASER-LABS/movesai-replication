#!/usr/bin/env python3
# Source: results/check_scenario_intervals.py in the model repository, commit d2b849c.
"""03_paper/scripts/check_scenario_intervals.py -- card 207 (P51, P53).

Re-requests every printed total and scenario change from the ML API and
compares the served interval with the macros in results/block/_stats.tex at
printed precision. 99_write_macros.R records each served response in
results/data/paper_intervals.json; the live re-request
(check_scenario_intervals_rerequest.R) rebuilds the same rows from the same
inputs and asks the API again.

Checks (exit 0 only if all pass):
  1. every printed interval macro equals estimate +/- served half-width,
     formatted at the macro's printed precision;
  2. Texas h95_delta(10%) == 2 x h95_delta(5%) to 1e-9 relative (served);
  3. bus-ladder half-width strictly increases with the step (served);
  4. band_method == split_conformal_abs_q95 in every served record;
  5. a live re-request of every scenario change returns the same served
     half-width (to 1e-9 relative) -- MOVESAI_API_BASE, key from
     MOVESAI_ML_API_KEY (never printed);
  6. no local interval arithmetic left in results/*.R.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
RES = Path(__file__).resolve().parent            # 03_paper/scripts (the scripts scanned by check 6)
PAPER = ROOT / "03_paper"
STATS = PAPER / "block" / "_stats.tex"
INTERVALS = PAPER / "data" / "paper_intervals.json"
BAND = "split_conformal_abs_q95"
FAIL = []


def fail(msg):
    FAIL.append(msg)
    print("FAIL:", msg)


def ok(msg):
    print("ok:  ", msg)


# ---- 6. banned local interval arithmetic --------------------------------
BANNED = [
    (re.compile(r"1\.96"), "1.96"),
    (re.compile(r"1\.959964"), "1.959964"),
    (re.compile(r"sqrt\(\s*sum\(.*\^\s*2"), "sqrt(sum(..^2))"),
    (re.compile(r"\bmvs_ci95\b"), "mvs_ci95"),
    (re.compile(r"\bdisplay_ci\s*\("), "display_ci("),
    (re.compile(r"\bmvs_total_se\b|\bmvs_rss_se\b|\bmvs_compose_se_sum\b|\bMVS_Z95\b"),
     "retired helper"),
]
# The one sanctioned pooling line: RSS of served chunk h95_sum (exact).
SANCTIONED = "# served-chunk-pool:"
# One sanctioned CHECK line: neighborhood_lib.R nb_rss_matches() asserts that the served per-row h95 values
# pool to the served h95_sum (a test of the API, never a printed interval).
SANCTIONED_CHECK = "# served-rss-check:"


def grep_banned():
    n_sanctioned = 0
    for f in sorted(RES.glob("*.R")):
        for i, line in enumerate(f.read_text(encoding="utf-8").splitlines(), 1):
            code = line.split("#", 1)[0] if SANCTIONED not in line else line
            if SANCTIONED_CHECK in line:
                if f.name != "neighborhood_lib.R" or "nb_rel_diff(" not in line:
                    fail(f"{f.name}:{i}: served-rss-check tag outside nb_rss_matches")
                continue
            if SANCTIONED in line:
                n_sanctioned += 1
                if f.name != "00_setup.R" or "ch^2" not in line:
                    fail(f"{f.name}:{i}: sanctioned tag outside mvs_served_total")
                continue
            for rx, lab in BANNED:
                if rx.search(code):
                    fail(f"{f.name}:{i}: banned local interval pattern {lab}: {line.strip()}")
    if n_sanctioned != 1:
        fail(f"expected exactly one sanctioned served-chunk-pool line, found {n_sanctioned}")
    else:
        ok("no local interval arithmetic in results/*.R (one sanctioned chunk pool)")


# ---- macro parsing and formatting (mirrors mvs_fx / mvs_honest_dp) --------
def read_macros():
    tex = STATS.read_text(encoding="utf-8")
    out = {}
    for m in re.finditer(r"\\expandafter\\def\\csname (\S+?)\\endcsname\{(.*)\}\s*$", tex, re.M):
        out[m.group(1)] = m.group(2)
    for m in re.finditer(r"\\newcommand\{\\(\w+)\}\{(.*)\}\s*$", tex, re.M):
        out[m.group(1)] = m.group(2)
    return out


def fx(v, dp):
    s = f"{abs(v):,.{dp}f}".replace(",", "\\,")
    return ("$-$" + s) if (v < 0 and re.search(r"[1-9]", s)) else s


def honest_dp(lo, hi, base):
    for dp in range(base, base + 6):
        if lo <= 0 <= hi:
            return dp
        rlo, rhi = round(lo, dp), round(hi, dp)
        sign_ok = rhi < 0 if hi < 0 else rlo > 0
        if sign_ok and (rlo != rhi or lo == hi):
            return dp
    return base + 5


SPEC = {"98": (1e3, 1, "thousand~US~tons"), "3": (1.0, 0, "US~tons"), "110": (1.0, 1, "US~tons")}


def prose_ci(lo, hi, p, div=None):
    d, base, unit = SPEC[p]
    if div == 1e6:
        d, unit = 1e6, "million~US~tons"
    dp = honest_dp(lo / d, hi / d, base)
    return f"[{fx(lo / d, dp)}, {fx(hi / d, dp)}]~{unit}"


def pct_ci(lo, hi, base=1):
    dp = honest_dp(lo * 100, hi * 100, base)
    return f"[{fx(lo * 100, dp)}, {fx(hi * 100, dp)}]"


def same(a, b, tol=1e-9):
    return abs(a - b) <= tol * max(abs(a), abs(b), 1e-300)


def main():
    grep_banned()
    if not INTERVALS.exists() or not STATS.exists():
        fail("paper_intervals.json or _stats.tex missing -- run 99_write_macros.R")
        return
    pi = json.loads(INTERVALS.read_text(encoding="utf-8"))
    mac = read_macros()
    claims = {c["id"]: c for c in pi.get("claims", [])}

    # 4. band_method everywhere
    bad = [cid for cid, c in claims.items()
           if c.get("served") and c["served"].get("band_method") != BAND]
    ex = pi.get("predict_batch_se", {})
    if ex.get("band_method") != BAND:
        bad.append("predict_batch_se")
    for k, d in (pi.get("served_deltas") or {}).items():
        if d.get("band_method") != BAND:
            bad.append(k)
    if bad:
        fail(f"band_method not {BAND}: {bad}")
    else:
        ok(f"band_method {BAND} on every served record ({len(claims)} claims)")

    # 1. printed macros == est +/- served half-width at printed precision
    n_cmp = 0
    def cmp(macro, want):
        nonlocal n_cmp
        got = mac.get(macro)
        n_cmp += 1
        if got is None:
            fail(f"macro {macro} missing from _stats.tex")
        # Thousands separators: prose macros print "1,013.8", fx() renders "1\,013.8"; the
        # digits are compared exactly, only the separator glyph is normalised.
        elif got.replace("\\,", ",") != want.replace("\\,", ","):
            fail(f"{macro}: printed {got!r} != served {want!r}")
    for p in ("98", "3", "110"):
        c = claims.get(f"tompkins_total_{p}")
        if c:
            cmp(f"StatCaseOneCi@{p}", prose_ci(c["ci_lo_tons"], c["ci_hi_tons"], p))
            if not same(c["ci_hi_tons"] - c["estimate_tons"], c["served"]["h95_sum"]):
                fail(f"tompkins_total_{p}: half-width is not the served h95_sum")
        for cut in ("5", "10"):
            c = claims.get(f"texas_pc_{cut}_{p}")
            if not c:
                continue
            cmp(f"StatTxDiffCi@{p}@{cut}", prose_ci(c["ci_lo_tons"], c["ci_hi_tons"], p))
            cmp(f"StatTxPctCi@{p}@{cut}", pct_ci(c["pct_ci_lo"], c["pct_ci_hi"]))
            if not same(c["h95_tons"], c["served"]["h95_delta_sum"]) or \
               not same(c["h95_pct"], c["served"]["h95_pct"]):
                fail(f"texas_pc_{cut}_{p}: half-width is not the served delta half-width")
    for cid, c in claims.items():
        m = re.match(r"national_co2e_(\d{4})$", cid)
        if m and c.get("served"):
            cmp(f"StatCoTwoEYearCi@{m.group(1)}",
                prose_ci(c["ci_lo_tons"], c["ci_hi_tons"], "98", div=1e6))
        m = re.match(r"ladder_(\d+)_(\d+)$", cid)
        if m and m.group(1) == "98":
            cmp(f"StatRateLadderDiffCi@{m.group(2)}",
                prose_ci(c["ci_lo_tons"], c["ci_hi_tons"], "98"))
            cmp(f"StatRateLadderPctCi@{m.group(2)}", pct_ci(c["pct_ci_lo"], c["pct_ci_hi"]))
        if m and m.group(2) == "10":
            p = m.group(1)
            cmp(f"StatRateBusPolDiffCi@{p}", prose_ci(c["ci_lo_tons"], c["ci_hi_tons"], p))
            cmp(f"StatRateBusPolPctCi@{p}", pct_ci(c["pct_ci_lo"], c["pct_ci_hi"]) + "\\%")
    if not any(f.startswith("FAIL") for f in FAIL):
        ok(f"{n_cmp} printed interval macros equal estimate +/- served half-width")

    # 2. Texas 10% = 2 x 5% ; 3. bus ladder monotone
    sd = pi.get("served_deltas") or {}
    for p in ("98", "3", "110"):
        a, b = sd.get(f"tx_{p}_5"), sd.get(f"tx_{p}_10")
        if a and b:
            r = b["h95_delta_sum"] / a["h95_delta_sum"]
            if abs(r - 2) > 2e-9:
                fail(f"Texas {p}: h95_delta(10%)/h95_delta(5%) = {r!r} (need 2 to 1e-9)")
            else:
                ok(f"Texas {p}: h95_delta 10% = 2 x 5% (ratio {r:.12f})")
        steps = sorted((int(k.split("_")[2]), v["h95_delta_sum"])
                       for k, v in sd.items() if k.startswith(f"bus_{p}_"))
        hs = [h for _, h in steps]
        if len(hs) >= 2:
            if all(x < y for x, y in zip(hs, hs[1:])):
                ok(f"bus ladder {p}: half-width rises with the step {[s for s, _ in steps]}")
            else:
                fail(f"bus ladder {p}: half-width not monotone: {steps}")

    # 5. live re-request of every scenario change and total (R, same helpers).
    # The public package never calls the service: with MOVESAI_OFFLINE=1 this check is skipped and says so.
    if os.environ.get("MOVESAI_OFFLINE") == "1":
        print("skip: check 5 (live re-request) needs the MOVESAI service; recorded 2026-12-15")
        return
    rer = RES / "check_scenario_intervals_rerequest.R"
    env = dict(os.environ)
    proc = subprocess.run(["Rscript", str(rer)], cwd=str(ROOT), env=env,
                          capture_output=True, text=True)
    if proc.returncode != 0:
        fail("live re-request failed: " + (proc.stderr or proc.stdout)[-800:])
    else:
        live = json.loads(proc.stdout.strip().splitlines()[-1])
        n = 0
        for k, h in live.items():
            want = (sd.get(k) or {}).get("h95_delta_sum")
            if want is None:
                c = claims.get(k)
                want = c and c.get("h95_tons")
            if want is None:
                fail(f"live {k}: no printed record")
            elif not same(h, want):
                fail(f"live {k}: re-requested half-width {h!r} != printed record {want!r}")
            n += 1
        ok(f"live re-request: {n} served half-widths match the printed records")


if __name__ == "__main__":
    main()
    print("\n%d failure(s)" % len(FAIL))
    sys.exit(1 if FAIL else 0)
