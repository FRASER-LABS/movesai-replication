#!/usr/bin/env bash
# One full-sample county fold of Strategy 1 fit 2: three fits (S1ga -> S1g miles, S1gv vehicles), record the run ids, then finals_s1.R --fold N.
# Usage from the repo root: bash 02_activity/results/run_finals_fold.sh N   (each step limited to 75 minutes, 4 threads)
set -euo pipefail; N=$1; L=75m; echo "driver bash pid $$"
step() { echo "== $(date -u +%H:%M:%S) $*"; timeout $L "$@"; }
step Rscript 02_activity/runme.R S1ga --target vmt --sample full --split county5 --fold $N --save-model --threads 4
step Rscript 02_activity/runme.R S1g --target vmt --sample full --split county5 --fold $N --save-model --threads 4
step Rscript 02_activity/runme.R S1gv --target vehicles --sample full --split county5 --fold $N --save-model --threads 4
step Rscript 02_activity/results/record_s1_full.R
MOVESAI_REPO_ROOT=$(pwd) step Rscript 02_activity/results/finals_s1.R --fold $N
echo "== $(date -u +%H:%M:%S) fold $N done"
