#!/usr/bin/env bash
# Capped Strategy 1 (tree ceiling set during fitting), full sample, county fold 1, one variant per call:
#   B = S1gD miles (on stage 1 S1ga) + S1gvD vehicles (175 / 275 trees, learning rate 0.2) -> finalists.json s1_cap_b
#   A = S1gC + S1gvC (280 / 420 trees, learning rate 0.15) -> s1_cap_a
# Fits (6 threads, the only heavy job), records run ids, scores (finals_s1_cap.R), times compiled vs live at 4 threads on the quiet
# machine (speed_cap.R; SPEED_TAG names the CSV, empty = speed_cap.csv) and writes FINALS_S1_CAP.md.
# Usage from the repo root: CAP_LIB=<scratch dir> [SPEED_TAG=_b] bash 02_activity/results/run_cap.sh B|A  (writes FINALS_S1_CAP_VARIANTS.md; FINALS_S1_CAP.md is the pooled five-fold table of the winner, run_cap_folds.sh)
set -euo pipefail; echo "cap driver $1 bash pid $$"; L=75m; T=02_activity/results
case "$1" in B) MV=S1gD; VH=S1gvD; KEY=s1_cap_b;; A) MV=S1gC; VH=S1gvC; KEY=s1_cap_a;; *) echo "variant A or B"; exit 1;; esac
step() { echo "== $(date -u +%H:%M:%S) $*"; timeout $L "$@"; }
step Rscript 02_activity/runme.R $MV --target vmt --sample full --split county5 --fold 1 --save-model --threads 6
step Rscript 02_activity/runme.R $VH --target vehicles --sample full --split county5 --fold 1 --save-model --threads 6
step Rscript $T/record_runs.R $KEY $MV $VH
export MOVESAI_REPO_ROOT=$(pwd)
FINALS_KEY=$KEY step Rscript $T/finals_s1_cap.R --fold 1
step Rscript $T/speed_cap.R; step Rscript $T/summarize_finals_s1_cap.R
echo "== $(date -u +%H:%M:%S) cap $1 done"
