#!/usr/bin/env python3
"""Download the replication data from the Zenodo record and check every file.

The record is https://doi.org/10.5281/zenodo.25367683 (published with the paper's submission).
data/MANIFEST.csv lists each file with its size and sha256.

    python data/fetch_data.py                          # download everything into data/raw/
    python data/fetch_data.py --only data1_v3.parquet  # one file
    python data/fetch_data.py --verify                 # check files already in data/raw/
    python data/fetch_data.py --verify --local DIR     # check files in DIR, no download

A manifest row whose sha256 is "pending" is skipped with a warning. Standard library only; the row
count of a parquet file is printed when duckdb is installed.
"""
import argparse
import csv
import hashlib
import sys
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
RECORD = "25367683"
URL = "https://zenodo.org/records/" + RECORD + "/files/{name}?download=1"
CHUNK = 1 << 20


def read_manifest(path):
    with open(path, newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            block = f.read(CHUNK)
            if not block:
                break
            h.update(block)
    return h.hexdigest()


def download(name, dest):
    """Download to dest through a .part file so an interrupted run never leaves a bad file."""
    part = dest.with_name(dest.name + ".part")
    with urllib.request.urlopen(URL.format(name=name)) as r, open(part, "wb") as out:
        total = int(r.headers.get("Content-Length") or 0)
        done = 0
        while True:
            block = r.read(CHUNK)
            if not block:
                break
            out.write(block)
            done += len(block)
            if total:
                print("\r  %s: %d of %d MB" % (name, done >> 20, total >> 20), end="", flush=True)
    print()
    part.replace(dest)


def parquet_rows(path):
    """Row count by duckdb when it is installed, else None."""
    if not str(path).endswith(".parquet"):
        return None
    try:
        import duckdb
    except ImportError:
        return None
    return duckdb.sql("select count(*) from read_parquet('%s')" % str(path).replace("'", "''")).fetchone()[0]


def check(row, path):
    """Return True when the file at path matches its manifest row (size, sha256, rows)."""
    name = row["file"]
    if row["sha256"] == "pending":
        print("WARNING %s: manifest sha256 is pending; not checked" % name)
        return True
    if not path.exists():
        print("MISSING %s (%s)" % (name, path))
        return False
    if row["bytes"] and path.stat().st_size != int(row["bytes"]):
        print("FAIL %s: %d bytes, expected %s" % (name, path.stat().st_size, row["bytes"]))
        return False
    observed = sha256_of(path)
    if observed != row["sha256"]:
        print("FAIL %s: sha256 %s, expected %s" % (name, observed, row["sha256"]))
        return False
    rows = parquet_rows(path)
    if rows is not None and row["rows"] and rows != int(row["rows"]):
        print("FAIL %s: %d rows, expected %s" % (name, rows, row["rows"]))
        return False
    extra = "" if rows is None else ", %d rows" % rows
    print("OK %s (sha256 matches%s)" % (name, extra))
    return True


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--manifest", default=str(HERE / "MANIFEST.csv"))
    ap.add_argument("--dest", default=str(HERE / "raw"), help="download folder (default data/raw)")
    ap.add_argument("--only", action="append", default=[], help="one file name; repeatable")
    ap.add_argument("--verify", action="store_true", help="check files, download nothing")
    ap.add_argument("--local", help="folder holding the files (implies --verify)")
    args = ap.parse_args(argv)

    rows = [r for r in read_manifest(args.manifest) if r["where"] == "zenodo"]
    if args.only:
        unknown = set(args.only) - {r["file"] for r in rows}
        if unknown:
            print("not in the manifest: " + ", ".join(sorted(unknown)))
            return 2
        rows = [r for r in rows if r["file"] in args.only]
    folder = Path(args.local or args.dest)
    verify_only = args.verify or args.local
    ok = True
    for row in rows:
        path = folder / row["file"]
        if not verify_only and row["sha256"] != "pending":
            if path.exists() and check(row, path):
                continue
            folder.mkdir(parents=True, exist_ok=True)
            print("downloading " + row["file"])
            try:
                download(row["file"], path)
            except OSError as e:
                print("FAIL %s: download error: %s" % (row["file"], e))
                ok = False
                continue
        ok = check(row, path) and ok
    print("fetch_data: all files OK" if ok else "fetch_data: FAILED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
