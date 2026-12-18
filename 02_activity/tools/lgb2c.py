#!/usr/bin/env python3
"""Compile a single-output LightGBM model.txt to C (nested if/else) with an R .Call entry point.

usage: python lgb2c.py model.txt out.c SYMBOL [num_iteration]
Entry: SEXP SYMBOL(SEXP X, SEXP nthreads)  -- X: double matrix (n x p), column-major, returns double vector n
Raw score = sum of leaf values of first num_iteration trees (same order as LightGBM), no objective transform.
Handles numeric (all missing types), categorical (bitset) splits. Not for multiclass / linear trees.
"""
import sys, re

def parse(path):
    head, trees, cur = {}, [], None
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if line.startswith("Tree="):
            cur = {}; trees.append(cur); continue
        if line.startswith("end of trees"):
            cur = None; break
        if "=" in line:
            k, v = line.split("=", 1)
            (cur if cur is not None else head)[k] = v
    return head, trees

def ints(s): return [int(x) for x in s.split()] if s.strip() else []
def flts(s): return [x for x in s.split()]

def gen_tree(t, k, out):
    nl = int(t["num_leaves"])
    if nl == 1:
        out.append("static inline double tree%d(const double*f){(void)f;return %s;}" % (k, repr(float(t["leaf_value"]))))
        return
    assert t.get("is_linear", "0") == "0"
    sf = ints(t["split_feature"]); thr = flts(t["threshold"]); dt = ints(t["decision_type"])
    lc = ints(t["left_child"]); rc = ints(t["right_child"]); lv = flts(t["leaf_value"])
    cb = ints(t.get("cat_boundaries", "")); ct = ints(t.get("cat_threshold", ""))
    lines = []
    # static bitsets for this tree
    if ct:
        lines.append("static const uint32_t cat%d[] = {%s};" % (k, ",".join("%du" % x for x in ct)))
    lines.append("static inline double tree%d(const double*f){" % k)
    def node(i, ind):
        if i < 0:
            lines.append("%sreturn %s;" % (ind, lv[~i])); return
        d = dt[i]; f = "f[%d]" % sf[i]
        if d & 1:
            c = int(float(thr[i])); lo, hi = cb[c], cb[c + 1]
            nanmiss = 1 if ((d >> 2) & 3) == 2 else 0
            cond = "cat_left(%s,cat%d+%d,%d,%d)" % (f, k, lo, hi - lo, nanmiss)
        else:
            mt = (d >> 2) & 3; dl = 1 if (d & 2) else 0
            th = {'inf':'INFINITY','-inf':'-INFINITY','nan':'NAN'}.get(thr[i].lower(), thr[i])
            if mt == 2: cond = "(%s!=%s?%d:%s<=%s)" % (f, f, dl, f, th)
            elif mt == 1: cond = "((%s!=%s||(%s>-1e-35&&%s<=1e-35))?%d:%s<=%s)" % (f, f, f, f, dl, f, th)
            else: cond = "((%s!=%s?0.0:%s)<=%s)" % (f, f, f, th)
        lines.append("%sif(%s){" % (ind, cond)); node(lc[i], ind + " ")
        lines.append("%s}else{" % ind); node(rc[i], ind + " ")
        lines.append("%s}" % ind)
    node(0, " ")
    lines.append("}")
    out.extend(lines)

def main():
    path, outp, sym = sys.argv[1:4]
    head, trees = parse(path)
    assert head.get("num_class", "1") == "1", "single-output only"
    k = int(sys.argv[4]) if len(sys.argv) > 4 else len(trees)
    p = int(head["max_feature_idx"]) + 1
    o = ['#include <stdint.h>', '#include <math.h>', '#include <R.h>', '#include <Rinternals.h>', '#ifdef _OPENMP', '#include <omp.h>', '#endif',
         'static inline int cat_left(double v,const uint32_t*w,int n,int nanmiss){',
         ' int i; if(v!=v){ if(nanmiss) return 0; i=0; } else { i=(int)v; if(i<0) return 0; }',
         ' return (i>>5)<n && ((w[i>>5]>>(i&31))&1u); }']
    for i in range(k): gen_tree(trees[i], i, o)
    o.append("SEXP %s(SEXP X, SEXP nthr){" % sym)
    o.append(" R_xlen_t n = nrows(X); const double*x=REAL(X); int p=ncols(X); if(p!=%d) error(\"expected %d columns\");" % (p, p))
    o.append(" SEXP res=PROTECT(allocVector(REALSXP,n)); double*r=REAL(res); int nt=asInteger(nthr);")
    o.append(" #pragma omp parallel for num_threads(nt) schedule(static)")
    o.append(" for(R_xlen_t i=0;i<n;i++){ double f[%d]; for(int j=0;j<%d;j++) f[j]=x[i+(R_xlen_t)n*j]; double s=0.0;" % (p, p))
    o.append("  " + " ".join("s+=tree%d(f);" % i for i in range(k)))
    o.append("  r[i]=s; }")
    o.append(" UNPROTECT(1); return res; }")
    open(outp, "w").write("\n".join(o) + "\n")
    print("trees", k, "features", p, "lines", len(o))

main()
