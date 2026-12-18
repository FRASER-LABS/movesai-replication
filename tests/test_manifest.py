"""Check every emissions booster against the sha256 recorded in its manifest.json.

The manifests record a sha256 per booster file but no byte size, so size is
printed for information only. Exit 0 when all files match, 1 otherwise.
"""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPECTED_IDS = {"98", "3", "110", "2", "31", "33", "100", "106", "107", "116", "117"}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    bad = 0
    checked = 0
    manifests = sorted((ROOT / "models" / "emissions").glob("*/rate_v2/manifest.json"))
    found = {m.parent.parent.name for m in manifests}
    if found != EXPECTED_IDS:
        print(f"FAIL pollutant folders: missing {sorted(EXPECTED_IDS - found)}, extra {sorted(found - EXPECTED_IDS)}")
        bad += 1
    for m in manifests:
        folder = m.parent
        rec = json.loads(m.read_text(encoding="utf-8")).get("sha256", {})
        on_disk = {p.name for p in folder.glob("*.txt")}
        if on_disk != set(rec):
            print(f"FAIL {folder.relative_to(ROOT)}: booster files {sorted(on_disk)} but manifest lists {sorted(rec)}")
            bad += 1
        for name, want in rec.items():
            p = folder / name
            if not p.is_file():
                print(f"FAIL {p.relative_to(ROOT)}: missing")
                bad += 1
                continue
            got = sha256(p)
            checked += 1
            if got != want:
                print(f"FAIL {p.relative_to(ROOT)}: sha256 {got[:12]} != manifest {want[:12]}")
                bad += 1
            else:
                print(f"ok   {p.relative_to(ROOT)}  {p.stat().st_size} bytes")
    print(f"{checked} booster files checked, {bad} problem(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
