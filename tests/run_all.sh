#!/usr/bin/env bash
# Run every test in the repository: tests/*.sh, tests/*.py and <folder>/tests/run.sh.
# Prints PASS/FAIL per test and exits non-zero if any failed.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
cd "$REPO" || exit 2
PY="$(command -v python3 || command -v python)"
fail=0
run() {
  local label="$1"; shift
  local log; log="$(mktemp)"
  if "$@" > "$log" 2>&1; then echo "PASS $label"; else echo "FAIL $label"; tail -n 20 "$log"; fail=1; fi
  rm -f "$log"
}
for t in tests/*.sh; do
  [ "$t" = "tests/run_all.sh" ] && continue
  run "$t" bash "$t"
  [ "$t" = "tests/test_repo_guard.sh" ] && run "$t --self-test" bash "$t" --self-test
done
for t in tests/*.py; do
  [ -f "$t" ] && run "$t" "$PY" "$t"
done
for t in */tests/run.sh; do
  [ -f "$t" ] && run "$t" bash "$t"
done
[ "$fail" -eq 0 ] && echo "ALL PASS" || echo "SOME TESTS FAILED"
exit "$fail"
