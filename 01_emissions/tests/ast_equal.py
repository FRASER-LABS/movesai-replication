#!/usr/bin/env python3
"""Check that a cleaned Python file differs from the original only where an allow file says so.

    python 01_emissions/tests/ast_equal.py <original> <cleaned> --allow <allowfile> [--write-allow]

Both files are parsed, docstrings are dropped (comments never reach the syntax tree), and each
tree is printed back to source with ast.unparse, one statement per line. The two listings are
compared line by line. Every line only in the original must appear in the allow file as
"- <line>", and every line only in the cleaned file as "+ <line>". Anything else is a
difference and the script exits 1. Indentation counts. Lines starting with "#" in the allow file are notes.
--write-allow prints the differences in that format (to review, then save as the allow file).
"""
import argparse
import ast
import difflib
import sys


def strip_docstrings(tree):
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            body = node.body
            if (body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant)
                    and isinstance(body[0].value.value, str)):
                node.body = body[1:] or [ast.Pass()]
    return tree


def listing(path):
    with open(path, encoding="utf-8") as f:
        tree = strip_docstrings(ast.parse(f.read(), filename=path))
    return ast.unparse(tree).splitlines()


def differences(a, b):
    out = []
    for line in difflib.unified_diff(a, b, lineterm="", n=0):
        if line.startswith(("---", "+++", "@@")):
            continue
        out.append(line[0] + " " + line[1:].rstrip())
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("original")
    ap.add_argument("cleaned")
    ap.add_argument("--allow", help="allow file (lines '- text' / '+ text')")
    ap.add_argument("--write-allow", action="store_true", help="print the differences and exit 0")
    args = ap.parse_args()
    diffs = differences(listing(args.original), listing(args.cleaned))
    if args.write_allow:
        print("\n".join(diffs))
        return 0
    allowed = set()
    if args.allow:
        with open(args.allow, encoding="utf-8") as f:
            for raw in f:
                raw = raw.rstrip("\n")
                if raw.strip() and not raw.lstrip().startswith("#"):
                    allowed.add(raw[0] + " " + raw[2:].rstrip())
    bad = [d for d in diffs if d not in allowed]
    unused = sorted(allowed - set(diffs))
    for d in bad:
        print("NOT ALLOWED:", d)
    for d in unused:
        print("allow entry not used:", d)
    print(f"{len(diffs)} differing lines, {len(diffs) - len(bad)} allowed, {len(bad)} not allowed")
    return 1 if bad or unused else 0


if __name__ == "__main__":
    sys.exit(main())
