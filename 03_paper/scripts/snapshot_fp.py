# Source: results/snapshot_fp.py in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
"""snapshot_fp.py -- the one place Python results scripts learn which stored-results
set is current. Never hard-code a stored-results id in a script.

current_fingerprint(): env MOVESAI_SNAPSHOT_FP wins (pin a run to one set); otherwise the
published pointer snapshots/current.json is read. Standard library only.
"""
import functools, json, os, urllib.request

BASE = os.environ.get("MOVESAI_SNAPSHOT_BASE", "")
if not BASE and not os.environ.get("MOVESAI_SNAPSHOT_FP", "").strip():
    raise SystemExit("Record script: set MOVESAI_SNAPSHOT_BASE (stored-results address) or MOVESAI_SNAPSHOT_FP to rerun it.")


@functools.lru_cache(maxsize=1)
def current_fingerprint():
    pinned = os.environ.get("MOVESAI_SNAPSHOT_FP", "").strip()
    if pinned:
        return pinned
    with urllib.request.urlopen(f"{BASE}/current.json", timeout=60) as r:
        return json.load(r)["fingerprint"]
