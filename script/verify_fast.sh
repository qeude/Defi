#!/usr/bin/env bash
# Builds, then runs the unit tests without the desktop and without the slow lane, and fails when
# the test run exceeds its ceiling. `script/dev.sh verify` still runs every non-desktop test.
#   verify_fast.sh   ceiling: DEFI_VERIFY_FAST_CEILING seconds, default 30
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CEILING="${DEFI_VERIFY_FAST_CEILING:-30}"
# Seconds each, and covered again by every full verify: a 600-drag statistical simulation and
# Settings hosted in SwiftUI.
SLOW_LANE=(HumanDragSimulationTests SettingsSearchViewTests)

kill_tree() { # kill_tree PID: stop a process and every descendant
  local child
  for child in $(pgrep -P "$1"); do kill_tree "$child"; done
  kill -TERM "$1" 2>/dev/null
}

cd "$ROOT"
swift build --build-tests -q || exit
skips=(--skip DesktopE2ETests)
for suite in "${SLOW_LANE[@]}"; do skips+=(--skip "$suite"); done
start=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
DEFI_E2E=0 swift test --skip-build "${skips[@]}" &
tests=$!
( sleep "$CEILING" && kill_tree "$tests" ) &
watchdog=$!
wait "$tests"
code=$?
kill_tree "$watchdog"
elapsed=$(perl -MTime::HiRes=time -e "printf '%.1f', time - $start")
if perl -e "exit !($elapsed >= $CEILING)"; then
  echo "verify-fast: tests stopped at the ${CEILING}s ceiling; a test got slow, find it with swift test --no-parallel" >&2
  exit 1
fi
[[ "$code" -eq 0 ]] || { echo "verify-fast: tests failed after ${elapsed}s" >&2; exit "$code"; }
echo "verify-fast: tests passed in ${elapsed}s (ceiling ${CEILING}s)"
