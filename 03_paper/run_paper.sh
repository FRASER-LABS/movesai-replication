#!/usr/bin/env bash
# Offline paper run: the steps of the 2026-12-15 run that need no MOVESAI service, in the same order as
# RUN_ORDER.md, then the equality check against the frozen paper numbers. Stops at the first failure.
# The steps that called the service on 2026-12-15 are records and are not run here (see RUN_ORDER.md).
# usage: bash 03_paper/run_paper.sh          (from anywhere; it moves to the repository root)
set -u
cd "$(dirname "$0")/.."
export MOVESAI_OFFLINE=1
# The 2026-12-15 run wrote the neighbourhood macros with the role-rank check overridden (Tim reviewed the role
# sentences in the paper); 99 and 18 need the same setting to reproduce them.
export NBHD_ALLOW_ROLE_MISMATCH=1
export MOVESAI_REPO_ROOT="$PWD"
export PYTHONUTF8=1
# nothing in this run may reach a service: drop any address or key left in the environment
unset MOVESAI_API_BASE MOVESAI_API_KEY MOVESAI_ML_API_KEY MOVESAI_SNAPSHOT_BASE MOVESAI_SNAPSHOT_FP
PY=${PYTHON:-python}
LOG=03_paper/logs
mkdir -p "$LOG"
: > "$LOG/_order.txt"
STEPS=(
  "Rscript 03_paper/scripts/15_activity_accuracy.R"
  "Rscript 03_paper/scripts/99_write_macros.R"
  "Rscript 03_paper/scripts/17_write_speed_macros.R"
  "Rscript 03_paper/scripts/18_write_nbhd_macros.R"
  "$PY 03_paper/scripts/write_paper_stats.py"
  "$PY 03_paper/scripts/check_scenario_intervals.py"
  "$PY 03_paper/scripts/check_stats_equal.py"
)
for i in "${!STEPS[@]}"; do
  n=$((i + 1)); cmd=${STEPS[$i]}; name=$(basename "${cmd##* }"); name=${name%.*}
  echo "=== step $n $cmd" | tee -a "$LOG/_order.txt"
  $cmd > "$LOG/$(printf '%02d' "$n")_${name}.log" 2>&1
  rc=$?
  echo "    exit=$rc" | tee -a "$LOG/_order.txt"
  if [ "$rc" -ne 0 ]; then
    echo "STOPPED at step $n; see $LOG/$(printf '%02d' "$n")_${name}.log" | tee -a "$LOG/_order.txt"
    exit "$rc"
  fi
done
echo "run_paper.sh: all ${#STEPS[@]} offline steps passed" | tee -a "$LOG/_order.txt"
