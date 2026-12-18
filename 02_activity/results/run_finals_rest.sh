#!/usr/bin/env bash
# Folds 2-5 of Strategy 1 fit 2 on the full sample, one after another (run_finals_fold.sh each), then the summary tables.
# Usage from the repo root: bash 02_activity/results/run_finals_rest.sh
set -euo pipefail; echo "rest driver bash pid $$"
for f in 2 3 4 5; do bash 02_activity/results/run_finals_fold.sh $f; done
Rscript 02_activity/results/summarize_finals_s1.R; echo "== $(date -u +%H:%M:%S) folds 2-5 done"
