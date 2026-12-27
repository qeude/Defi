#!/usr/bin/env bash
# Runs the Swift tests without the desktop next to the workflow tests, from a finished
# `swift build --build-tests`, and fails when they outlast their ceiling: a test that pushes the run
# over gets faster, not a higher ceiling.
# A test bundle whose binary and inputs match its last passing run, or workflow tests whose scripts
# do, pass again without running; delete dist/verification/passed to run everything.
#   unit_tests.sh   ceiling: DEFI_TEST_CEILING seconds, else 30 times the load per CPU above 1
#   DEFI_TEST_TARGET: seconds past which a passing run warns on GitHub instead of failing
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

# A stuck run names no failing test: its call stacks show what it waits for.
print_stacks() { # print_stacks PID: every thread of the test processes under PID
  local child
  for child in $(pgrep -P "$1"); do
    if [[ "$(ps -o comm= -p "$child")" == *testing-helper ]]; then
      sample "$child" 1 -mayDie -file "$logs/stacks-$child" > /dev/null 2>&1
      [[ ! -e "$logs/stacks-$child" ]] || sed -i '' '/^Total number in stack/,$d' "$logs/stacks-$child"
    else
      print_stacks "$child"
    fi
  done
}

digest() { shasum -a 256 | cut -c1-64; }
# Build products differ on every machine: with them, script/tools/.build made every digest new.
files_digest() { find "$@" -name .build -prune -o -type f -print0 | sort -z | xargs -0 shasum -a 256 | digest; }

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
# Defi works with System Integrity Protection on and injects no code: neither may appear in what ships.
if grep -rniIE 'csrutil|csr_check|csr_get|TCC\.db|DYLD_|task_for_pid|mach_inject|scripting.?addition|com\.apple\.private\.|com\.apple\.security\.(cs\.disable|get-task-allow)' \
  Sources blood Support script/install.sh script/package_release.sh 2>/dev/null; then
  echo "Shipped code must not depend on disabled SIP or code injection" >&2
  exit 1
fi
workflow=()
stale workflow "$(files_digest script Tests/Verification Support .agents AGENTS.md)" && workflow=(workflow)

logs="$(mktemp -d)"
trap 'rm -rf "$logs" "$PASSED"/*.next.$$' EXIT
start=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
lanes=()
# `swift test` plans the whole build again before the first test, 3 to 14 s on a hosted runner: start its
# helper on each bundle instead, as it would. A toolchain without the helper goes through `swift test`.
developer="$(xcode-select -p)"
helper="$developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"
platform="$developer/Platforms/MacOSX.platform/Developer"
run_bundles() { # run_bundles ARGUMENTS...: every bundle in turn; a bundle the filters leave empty exits with 69
  local bundle binary code=0 ran=0
  for bundle in "${all[@]}"; do
    binary="$ROOT/$bundle/Contents/MacOS/$(basename "$bundle" .xctest)"
    DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib" \
      "$helper" --test-bundle-path "$binary" "$@" "$binary" --testing-library swift-testing
    case $? in 0) ran=1 ;; 69) ;; *) code=1 ;; esac
  done
  [[ "$ran" -eq 1 ]] || { echo "no test matched: $*"; code=1; }
  return "$code"
}
lane() { # lane NAME ARGUMENTS...: a test process of its own; none writes to the build, so none waits for SwiftPM's lock
  if [[ -x "$helper" ]]; then
    DEFI_E2E=0 run_bundles --skip DesktopE2ETests "${@:2}" > "$logs/$1" 2>&1 &
  else
    DEFI_E2E=0 swift test --skip-build --ignore-lock --disable-xctest --skip DesktopE2ETests "${@:2}" > "$logs/$1" 2>&1 &
  fi
  lanes+=($!)
}
# AppKit tests queue for their process's main thread, so the slowest of DefiMacOSTests get processes of their own.
settings='DefiMacOSTests\.SettingsSearchViewTests' models='DefiMacOSTests\.(DefiSettingsModelTests|SettingsSearchTests|KeyboardLayoutResolverTests)'
if [[ ${#bundles[@]} -gt 0 ]] && [[ ${#all[@]} -eq 1 || "$(sysctl -n hw.ncpu)" -lt 8 ]]; then
  # Few cores, as on CI, slow down when more than two processes share them: split the work evenly in two.
  # Some toolchains build one package bundle, whose name matches no test: run every target then.
  if [[ ${#all[@]} -eq 1 ]]; then names=(Tests/*Tests); else names=("${bundles[@]}"); fi
  first=() second=()
  for name in "${names[@]##*/}"; do
    case "$name" in
      DefiMacOSTests) first+=("^$name\\."); second+=("$settings") ;;
      DefiDaemonTests) first+=("^$name\\.") ;;
      *) second+=("^$name\\.") ;;
    esac
  done
  [[ ${#first[@]} -eq 0 ]] || lane first --filter "$(IFS='|'; echo "${first[*]}")" --skip "$settings"
  [[ ${#second[@]} -eq 0 ]] || lane second --filter "$(IFS='|'; echo "${second[*]}")"
else
  for name in ${bundles[@]+"${bundles[@]}"}; do
    if [[ "$name" == DefiMacOSTests ]]; then
      lane "$name" --filter "^$name\." --skip "$settings" --skip "$models"
      lane settings --filter "$settings"
      lane models --filter "$models"
    else
      lane "$name" --filter "^$name\."
    fi
  done
fi

workflow_pid=""
if [[ ${#workflow[@]} -gt 0 ]]; then
  bash Tests/Verification/test_verification.sh > "$logs/workflow" 2>&1 &
  workflow_pid=$!
fi
( sleep "$CEILING"; for pid in ${lanes[@]+"${lanes[@]}"}; do print_stacks "$pid"; done; for pid in ${lanes[@]+"${lanes[@]}"} $workflow_pid; do kill_tree "$pid"; done ) &
watchdog=$!
swift_code=0 workflow_code=0
for pid in ${lanes[@]+"${lanes[@]}"}; do wait "$pid" || swift_code=1; done
[[ -z "$workflow_pid" ]] || { wait "$workflow_pid"; workflow_code=$?; }
{ kill_tree "$watchdog"; wait "$watchdog"; } 2>/dev/null
cat "$logs"/* < /dev/null # with nothing to run there is no log, and cat would wait on the terminal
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
if [[ -n "${DEFI_TEST_TARGET:-}" ]] && perl -e "exit !($elapsed >= $DEFI_TEST_TARGET)"; then
  echo "::warning::tests took ${elapsed}s, over their ${DEFI_TEST_TARGET}s target; find the slow one with swift test --no-parallel"
fi
