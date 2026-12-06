#!/usr/bin/env bash
# Runs the Swift tests without the desktop next to the workflow tests, from a finished
# `swift build --build-tests`, and fails when they outlast their ceiling: a test that pushes the run
# over gets faster, not a higher ceiling.
#   unit_tests.sh   ceiling: DEFI_TEST_CEILING seconds, default 30
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CEILING="${DEFI_TEST_CEILING:-30}"

kill_tree() { # kill_tree PID: stop a process and every descendant
  local child
  for child in $(pgrep -P "$1"); do kill_tree "$child"; done
  kill -TERM "$1" 2>/dev/null
}

cd "$ROOT"
workflow_log="$(mktemp)"
trap 'rm -f "$workflow_log"' EXIT
start=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
DEFI_E2E=0 swift test --skip-build --skip DesktopE2ETests &
swift=$!
bash Tests/Verification/test_verification.sh > "$workflow_log" 2>&1 &
workflow=$!
( sleep "$CEILING"; kill_tree "$swift"; kill_tree "$workflow" ) &
watchdog=$!
wait "$swift"
swift_code=$?
wait "$workflow"
workflow_code=$?
{ kill_tree "$watchdog"; wait "$watchdog"; } 2>/dev/null
cat "$workflow_log"
elapsed=$(perl -MTime::HiRes=time -e "printf '%.1f', time - $start")
if perl -e "exit !($elapsed >= $CEILING)"; then
  echo "tests stopped at the ${CEILING}s ceiling; find the slow one with swift test --no-parallel" >&2
  exit 1
fi
[[ "$swift_code" -eq 0 && "$workflow_code" -eq 0 ]] \
  || { echo "tests failed after ${elapsed}s (swift $swift_code, workflow $workflow_code)" >&2; exit 1; }
echo "tests passed in ${elapsed}s (ceiling ${CEILING}s)"
