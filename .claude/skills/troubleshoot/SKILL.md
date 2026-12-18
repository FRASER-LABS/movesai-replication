---
name: troubleshoot
description: Fixes for the failures a reader meets while replicating MOVESAI: a download that fails or has the wrong hash, a Python or R package error, out of memory while scoring or training, a step that stops at a service address, a numbers mismatch, a path or line-ending problem on Windows. Use for "it failed", "hash mismatch", "out of memory", "file not found", "numbers differ".
---

# troubleshoot

Find the symptom, apply the fix, go back to the skill you came from. Ask the reader for the last 20 lines of
the log if the symptom is not here.

| Symptom | Cause and fix |
|---|---|
| `FAIL <file>: sha256 ...` from `fetch_data.py` | The download is incomplete or changed. Delete the file in `data/raw/` and run `python data/fetch_data.py --only <file>` again. A second failure: stop and report the file name and both hashes. |
| `WARNING <file>: manifest sha256 is pending` | The file is in the record but its hash is not in `data/MANIFEST.csv` yet. It is skipped, not failed. Do not guess a hash. |
| `MISSING <file>` with `--verify --local` | The file is not in that folder. Run the command without `--verify`, or point `--local` at the right folder. |
| `ModuleNotFoundError` in `01_emissions/` | `pip install -r environment/requirements.txt` (Python 3.12.10; versions are pinned). |
| An R package is missing | `Rscript environment/install_packages.R`; the versions are in `environment/PACKAGES.md`. |
| Out of memory or killed while scoring or training | The corpus needs several GB, a fit about 12 GB. Close other jobs, score one pollutant (`--pollutant 98`) instead of `--all`, use `--threads 4`. The activity refit on all counties also ran out of memory on the build machine ([`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 2). |
| `run_paper.sh` stops at step N | Open the log named on the `STOPPED` line in `03_paper/logs/`. A missing file usually means `02_activity/` or `models/activity/` is not checked out; pull the branch again. |
| A script asks for an address or key (`MOVESAI_API_BASE`) | It is a record of a step that called the service on 2026-12-15. Do not supply a key. Its output is frozen in `03_paper/data/`; read that instead. |
| `score_models.py --compare` exits 1 | Read which field differs. A difference in the last digits on another CPU or library version is worth reporting; a large one means the wrong corpus or split (re-run `make_split.py --check`). |
| A refit picks another Part B tree count | Expected on other hardware; the timing gate decides ([`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 1). |
| Paper says 29,918,082 rows, corpus has 29,918,081 | Expected: the paper's number counts the header line of the original CSV (item 5). |
| `bash` cannot find a path on Windows | Use Git Bash, run from the repository root, and use forward slashes. |
| `tests/test_repo_guard.sh` fails | It names the file and rule. Remove the private host, absolute path or secret it found; never add an allow-list entry without a reason. |

Back to the front door: [`movesai-replication`](../movesai-replication/SKILL.md).
