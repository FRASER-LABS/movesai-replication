---
name: check-the-numbers
description: Level 1 of the MOVESAI replication. Rebuild every number the paper prints (318 macros and 36 table-row files) from the frozen results, offline, and check them against the paper's copy. Use for "check the numbers", "rebuild the paper macros", "does the paper match", "run run_paper.sh".
---

# check-the-numbers: level 1

Offline, no key, no download, a few minutes. Answers: does every number in the paper come from the frozen
results in this repository?

## Steps

1. Install the R packages once: `Rscript environment/install_packages.R` (versions in
   [`environment/PACKAGES.md`](../../../environment/PACKAGES.md)). Python needs only the standard library plus
   `environment/requirements.txt`.
2. From the repository root run:

```
bash 03_paper/run_paper.sh
```

3. Read the last line. `run_paper.sh: all 7 offline steps passed` and exit code 0 means every macro and
   table-row file was rebuilt and equals the paper's copy. On a failure it prints
   `STOPPED at step N; see 03_paper/logs/...`; open that log.

## What it does

Sets `MOVESAI_OFFLINE=1`, drops any service address or key from the environment, then runs seven steps in
order: the activity-accuracy tables, `99_write_macros.R` (every `\Stat*` macro), the speed and neighbourhood
macro writers, `write_paper_stats.py`, `check_scenario_intervals.py` and `check_stats_equal.py`, which does
the comparison. Logs are in `03_paper/logs/` (not tracked).

## Know before you report

- Twelve steps of the original run called the MOVESAI service. They are records: their scripts are here, their
  outputs are frozen in `03_paper/data/`, and this run never executes them
  ([`docs/KNOWN_DIFFERENCES.md`](../../../docs/KNOWN_DIFFERENCES.md), item 3).
- The paper's training-row macro reads 29,918,082; the corpus has 29,918,081 rows (item 5).
- `check_scenario_intervals.py` skips its live re-request when offline; the other checks run.

Details of each script: [`03_paper/README.md`](../../../03_paper/README.md). A failure: open
[`troubleshoot`](../troubleshoot/SKILL.md).
