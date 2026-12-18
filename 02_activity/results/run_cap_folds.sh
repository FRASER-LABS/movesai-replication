#!/usr/bin/env bash
# Five-fold confirmation of a capped Strategy 1 variant (B = S1gD / S1gvD -> s1_cap_b; A = S1gC / S1gvC -> s1_cap_a), full sample, county folds
# 2-5 (fold 1 is done by run_cap.sh): stage 1 S1ga fitted per fold when no saved one exists, then the capped miles and vehicles fits
# (6 threads, one at a time, 75 minutes per step), run ids recorded, fold scored (finals_s1_cap.R), and at the end the pooled tables
# (summarize_finals_pooled.R -> FINALS_S1_CAP.md). Usage from the repo root: bash 02_activity/results/run_cap_folds.sh B|A
set -euo pipefail; echo "cap folds driver $1 bash pid $$"; L=75m; T=02_activity/results
case "$1" in B) MV=S1gD; VH=S1gvD; KEY=s1_cap_b;; A) MV=S1gC; VH=S1gvC; KEY=s1_cap_a;; *) echo "variant A or B"; exit 1;; esac
step() { echo "== $(date -u +%H:%M:%S) $*"; timeout $L "$@"; }
export MOVESAI_REPO_ROOT=$(pwd)
for f in 2 3 4 5; do
  if ! Rscript -e "options(activity.root='02_activity'); suppressMessages(source('02_activity/R/functions.R')); find_dependency_run(list(run=list(split='county5',target='vmt',fold='$f',sample='full')), 'S1ga')" >/dev/null 2>&1; then
    step Rscript 02_activity/runme.R S1ga --target vmt --sample full --split county5 --fold $f --save-model --threads 6; fi
  step Rscript 02_activity/runme.R $MV --target vmt --sample full --split county5 --fold $f --save-model --threads 6
  step Rscript 02_activity/runme.R $VH --target vehicles --sample full --split county5 --fold $f --save-model --threads 6
  step Rscript $T/record_runs.R $KEY $MV $VH 1,2,3,4,5
  FINALS_KEY=$KEY step Rscript $T/finals_s1_cap.R --fold $f
  echo "== $(date -u +%H:%M:%S) fold $f done"; done
FINALS_KEY=$KEY FINALS_MD=FINALS_S1_CAP.md step Rscript $T/summarize_finals_pooled.R
echo "== $(date -u +%H:%M:%S) cap folds $1 done"
