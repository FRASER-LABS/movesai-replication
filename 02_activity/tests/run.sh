#!/usr/bin/env bash
# Activity pipeline checks (about 3 minutes): runme.R test runs tests/test_core.R and tests/test_final.R.
set -euo pipefail
cd "$(dirname "$0")/../.."
Rscript 02_activity/runme.R test
