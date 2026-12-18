#!/usr/bin/env python3
"""Compare a regenerated _stats.tex (and its _*_rows.tex files) with a reference.

Usage:
  python 03_paper/scripts/check_stats_equal.py [GENERATED_DIR] [REFERENCE_DIR]

Defaults: GENERATED_DIR = 03_paper/out/block (written by 99_write_macros.R with
MOVESAI_OFFLINE=1), REFERENCE_DIR = 03_paper/block (the frozen copy of the
paper's results/block). Pass the paper checkout's results/block as the second
argument to compare with the paper itself.

Exit 0 when
  * every \\newcommand line of _stats.tex (macro and value) matches, in any order, and
  * every _*_rows.tex file the generator wrote equals the reference file byte
    for byte (ignoring line endings).
Comment lines (starting with %) are compared separately and only printed: the
"% Generated:" time stamp and the URL comment lines may differ.
Exit 1 on any difference, 2 on bad usage.
"""
import sys
from pathlib import Path


def lines(path):
    return path.read_bytes().decode("utf-8").replace("\r\n", "\n").split("\n")


def main(argv):
    here = Path(__file__).resolve().parent.parent  # 03_paper
    gen_dir = Path(argv[1]) if len(argv) > 1 else here / "out" / "block"
    ref_dir = Path(argv[2]) if len(argv) > 2 else here / "block"
    for d in (gen_dir, ref_dir):
        if not (d / "_stats.tex").is_file():
            print("missing %s" % (d / "_stats.tex"), file=sys.stderr)
            return 2
    bad = 0

    gen = lines(gen_dir / "_stats.tex")
    ref = lines(ref_dir / "_stats.tex")
    g_cmd = [l for l in gen if l.startswith("\\newcommand")]
    r_cmd = [l for l in ref if l.startswith("\\newcommand")]
    print("newcommand lines: generated %d, reference %d" % (len(g_cmd), len(r_cmd)))
    # The test is the set of definition lines: every macro, with its value, must be
    # identical. Order inside the file does not change the paper; it is reported only.
    # (On 2026-12-15, 18_write_nbhd_macros.R appended two macros after the robustness
    # block of the paper's file; 99 now writes them a few lines earlier.)
    g_set, r_set = set(g_cmd), set(r_cmd)
    only_g = [l for l in g_cmd if l not in r_set]
    only_r = [l for l in r_cmd if l not in g_set]
    for l in only_g:
        print("DIFF generated only: %s" % l)
    for l in only_r:
        print("DIFF reference only: %s" % l)
    if only_g or only_r or len(g_cmd) != len(r_cmd):
        bad = 1
    else:
        moved = sum(1 for a, b in zip(g_cmd, r_cmd) if a != b)
        print("OK: all %d \\newcommand lines identical (%d sit at a different position)" % (len(g_cmd), moved))

    g_com = [l for l in gen if l.startswith("%")]
    r_com = [l for l in ref if l.startswith("%")]
    cdiff = [(a, b) for a, b in zip(g_com, r_com) if a != b]
    if len(g_com) != len(r_com):
        print("comment lines: generated %d, reference %d" % (len(g_com), len(r_com)))
    for a, b in cdiff:
        print("comment differs (not an error)\n  generated: %s\n  reference: %s" % (a, b))

    rows = sorted(p.name for p in gen_dir.glob("_*_rows.tex"))
    n_rows_bad = 0
    for name in rows:
        ref_p = ref_dir / name
        if not ref_p.is_file():
            print("DIFF %s: no reference file" % name)
            n_rows_bad += 1
        elif lines(gen_dir / name) != lines(ref_p):
            print("DIFF %s: contents differ" % name)
            n_rows_bad += 1
    if n_rows_bad:
        bad = 1
    else:
        print("OK: %d _*_rows.tex files identical" % len(rows))

    # paper_stats.json (what the figures read): every macro entry must equal the frozen copy.
    import json
    g_js = gen_dir.parent / "data" / "paper_stats.json"
    r_js = here / "data" / "paper_stats.json"
    if g_js.is_file() and r_js.is_file():
        g = json.loads(g_js.read_text(encoding="utf-8"))
        r = json.loads(r_js.read_text(encoding="utf-8"))
        g.pop("_meta", None); r.pop("_meta", None)
        if g == r:
            print("OK: paper_stats.json identical to the frozen copy (apart from _meta)")
        else:
            gm, rm = g.get("macros", {}), r.get("macros", {})
            diff = sorted(k for k in set(gm) | set(rm) if gm.get(k) != rm.get(k))
            print("DIFF paper_stats.json: %d macro entries differ, e.g. %s" % (len(diff), ", ".join(diff[:8])))
            bad = 1
    return bad


if __name__ == "__main__":
    sys.exit(main(sys.argv))
