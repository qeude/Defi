#!/usr/bin/env bash
# Runs the Swift tests without the desktop next to the workflow tests, from a finished
# `swift build --build-tests`, and fails when they outlast their ceiling: a test that pushes the run
# over gets faster, not a higher ceiling.
# A test bundle whose binary and inputs match its last passing run, or workflow tests whose scripts
# do, pass again without running; delete dist/verification/passed to run everything.
#   unit_tests.sh   ceiling: DEFI_TEST_CEILING seconds, else 30 times the load per CPU above 1
set -uo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CEILING="${DEFI_TEST_CEILING:-30}"
PASSED="$ROOT/dist/verification/passed"

kill_tree() { # kill_tree PID: stop a process and every descendant
  local child
  for child in $(pgrep -P "$1"); do kill_tree "$child"; done
  kill -TERM "$1" 2>/dev/null
}

digest() { shasum -a 256 | cut -c1-64; }
files_digest() { find "$@" -type f -print0 | sort -z | xargs -0 shasum -a 256 | digest; }

# stale NAME KEY: whether NAME last passed with another KEY; stages KEY for record_passed.
stale() {
  echo "$2" > "$PASSED/$1.next.$$"
  [[ "$(cat "$PASSED/$1" 2>/dev/null)" != "$2" ]]
}
record_passed() { local name; for name in "$@"; do mv "$PASSED/$name.next.$$" "$PASSED/$name"; done; }

cd "$ROOT"
mkdir -p "$PASSED"
# Other agents' builds and tests share this Mac: the default ceiling stretches with the load they add.
# A ceiling set on purpose, as CI does, stays fixed.
if [[ -z "${DEFI_TEST_CEILING:-}" ]]; then
  load_factor="$(sysctl -n vm.loadavg | awk -v cpus="$(sysctl -n hw.ncpu)" '{ f = $2 / cpus; printf "%.2f", (f > 1 ? f : 1) }')"
  CEILING="$(perl -e "printf '%.0f', $CEILING * $load_factor")"
fi
# Beyond their binary, tests read fixtures and the example config from the tree, and the system.
inputs="$( { sw_vers -buildVersion; find Tests config.example.toml -type f ! -name '*.swift' \
  ! -path 'Tests/Verification/*' -print0 2>/dev/null | sort -z | xargs -0 shasum -a 256; } | digest)"
bundles=()
all=(.build/debug/*Tests.xctest)
for bundle in ${all[@]+"${all[@]}"}; do
  name="$(basename "$bundle" .xctest)"
  stale "$name" "$( { echo "$inputs"; digest < "$bundle/Contents/MacOS/$name"; } | digest)" && bundles+=("$name")
done
"$ROOT/script/check_test_waits.sh" || exit 1
workflow=()
stale workflow "$(files_digest script Tests/Verification Sources Support)" && workflow=(workflow)

workflow_log="$(mktemp)" settings_log="$(mktemp)"
trap 'rm -f "$workflow_log" "$settings_log" "$PASSED"/*.next.$$' EXIT
start=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
swift="" settings=""
if [[ ${#bundles[@]} -gt 0 ]]; then
  # Some toolchains build one package bundle, whose name matches no test: filter only to skip.
  filter=(); [[ ${#bundles[@]} -eq ${#all[@]} ]] || filter=(--filter "^($(IFS='|'; echo "${bundles[*]}"))\.")
  DEFI_E2E=0 swift test --skip-build --ignore-lock --disable-xctest --skip DesktopE2ETests --skip SettingsSearchViewTests \
    ${filter[@]+"${filter[@]}"} &
  swift=$!
  # These tests lay out the whole Settings window on the main thread, which every other AppKit test needs
  # too. In a process of their own they run at the same time; neither writes to the build, so neither
  # waits for SwiftPM's lock.
  if [[ ${#all[@]} -eq 1 || " ${bundles[*]} " == *" DefiMacOSTests "* ]]; then
    DEFI_E2E=0 swift test --skip-build --ignore-lock --disable-xctest --filter SettingsSearchViewTests > "$settings_log" 2>&1 &
    settings=$!
  fi
fi
workflow_pid=""
if [[ ${#workflow[@]} -gt 0 ]]; then
  bash Tests/Verification/test_verification.sh > "$workflow_log" 2>&1 &
  workflow_pid=$!
fi
( sleep "$CEILING"; for pid in $swift $settings $workflow_pid; do kill_tree "$pid"; done ) &
watchdog=$!
swift_code=0 workflow_code=0
[[ -z "$swift" ]] || { wait "$swift"; swift_code=$?; }
[[ -z "$settings" ]] || wait "$settings" || swift_code=1
[[ -z "$workflow_pid" ]] || { wait "$workflow_pid"; workflow_code=$?; }
{ kill_tree "$watchdog"; wait "$watchdog"; } 2>/dev/null
cat "$settings_log" "$workflow_log"
elapsed=$(perl -MTime::HiRes=time -e "printf '%.1f', time - $start")
if perl -e "exit !($elapsed >= $CEILING)"; then
  echo "tests stopped at the ${CEILING}s ceiling; find the slow one with swift test --no-parallel" >&2
  exit 1
fi
[[ "$swift_code" -ne 0 || ${#bundles[@]} -eq 0 ]] || record_passed "${bundles[@]}"
[[ "$workflow_code" -ne 0 || ${#workflow[@]} -eq 0 ]] || record_passed workflow
[[ "$swift_code" -eq 0 && "$workflow_code" -eq 0 ]] \
  || { echo "tests failed after ${elapsed}s (swift $swift_code, workflow $workflow_code)" >&2; exit 1; }
echo "tests passed in ${elapsed}s (ceiling ${CEILING}s); ran: ${bundles[*]:-} ${workflow[*]:-}"
