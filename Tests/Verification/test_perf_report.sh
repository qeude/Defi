#!/usr/bin/env bash
# Offline checks for script/tools/perf_report: status parsing, the noise rule, and the report verdicts.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
FAILURES=0
CURRENT=""
DEV="$("$ROOT/script/dev.sh" --build)" || exit 1
TOOL() { "$DEV" perf-report "$@"; }

check() { # check DESCRIPTION COMMAND...: record a failed expectation without stopping
  local description=$1
  shift
  "$@" && return 0
  echo "FAIL [$CURRENT] $description" >&2
  FAILURES=$((FAILURES + 1))
}
equal() { [[ "$1" == "$2" ]] || { echo "  expected: $2" >&2; echo "  actual:   $1" >&2; return 1; }; }
contains() { [[ "$1" == *"$2"* ]] || { echo "  missing '$2' in: $1" >&2; return 1; }; }
not() { ! "$@"; }

status() { # status [KEY=P95...] [EXTRA...]: a daemon status line, P95 2.00 unless given
  local plan=2 write=2 observed=2 converged=2 focus=2 extra="" line="running x=1" pair key
  for arg in "$@"; do
    case $arg in plan=* | write=* | observed=* | converged=* | focus=*) local "$arg" ;; *) extra+=" $arg" ;; esac
  done
  for pair in plan:inputPlan write:inputWrite observed:inputObserved converged:inputConverged focus:inputFocus; do
    key=${pair%%:*}
    line+=" ${pair#*:}N/P50/P95/P99=120/1.00/$(printf %.2f "${!key}")/9.00"
  done
  echo "$line$extra focusMs=1"
}
run_dir() { # run_dir NAME: a fresh run with builds a and b
  CURRENT=$1
  dir="$SCRATCH/$1"
  mkdir -p "$dir/out"
  printf '%s\n' '{"builds": {"a": {"ref": "x"}, "b": {"ref": "y"}}, "vm": "vm", "host": "h", "guest": "g",' \
    '"measured_at": "t", "rounds": 3, "navigations": 120, "windows": 6}' > "$dir/meta.json"
}
rounds() { # rounds LABEL ARG...: one round per ARG, each a status argument such as converged=20
  local label=$1 i=0
  shift
  for arg in "$@"; do i=$((i + 1)); status $arg > "$dir/out/$label-$i.status"; done
}
report() { TOOL "$dir" "${1:-a}" "${2:-b}" > "$dir/stdout" 2> "$dir/stderr"; }
json() { jq -c "$1" "$dir/results.json"; }

run_dir parses-status
rounds a plan=3.5 converged=20
rounds b converged=20
report
check "plan percentiles" equal "$(json '.builds.a.rounds[0].plan')" '{"n":120,"p50":1.0,"p95":3.5,"p99":9.0}'
check "stdout is the report" equal "$(cat "$dir/stdout")" "$(cat "$dir/report.md")"

run_dir flags-separated-shift
rounds a converged=20 converged=21 converged=22
rounds b converged=30 converged=31 converged=29
report
check "regression" equal "$(json '.regressions')" \
  '[{"metric":"converged","percentile":"p95","base_ms":21.0,"candidate_ms":30.0}]'
check "verdict" contains "$(cat "$dir/report.md")" $'**Regression beyond noise** (blocks promotion until explained):\n- input to converged frame P95: 21.00 → 30.00 ms'

run_dir overlapping-rounds-are-noise
rounds a converged=20 converged=21 converged=35
rounds b converged=30 converged=31 converged=29
report
check "no regression" equal "$(json '.regressions')" '[]'
check "verdict" contains "$(cat "$dir/report.md")" 'No regression beyond noise.'

# 2.0 → 2.6 ms is 30 % but under the absolute floor; 20 → 24 ms is under the relative floor.
run_dir small-absolute-shift
rounds a converged=2.0 converged=2.0
rounds b converged=2.6 converged=2.6
report
check "no regression" equal "$(json '.regressions')" '[]'
run_dir small-relative-shift
rounds a converged=20 converged=20
rounds b converged=24 converged=24
report
check "no regression" equal "$(json '.regressions')" '[]'

run_dir rounds-without-samples
rounds a converged=20 converged=21
status converged=0 | sed 's#inputConvergedN/P50/P95/P99=120#inputConvergedN/P50/P95/P99=0#' > "$dir/out/a-3.status"
rounds b converged=20
report
check "median skips the empty round" contains "$(cat "$dir/report.md")" '| 1.00 / 20.50 / 9.00 | 1.00 / 20.00 / 9.00 | 20.00–21.00 → 20.00–20.00 |'
rm "$dir"/out/a-[12].status
check "no samples at all fails" not report
check "names the metric" contains "$(cat "$dir/stderr")" 'no converged samples in any round'

run_dir improvements-read-base-to-candidate
rounds a converged=20 converged=21 converged=22
rounds b converged=10 converged=11 converged=9
report
check "no regression" equal "$(json '.regressions')" '[]'
check "improvement" contains "$(cat "$dir/report.md")" 'input to converged frame P95: 21.00 → 10.00 ms'

run_dir label-excludes-longer-label
printf '%s\n' '{"builds": {"v0.8.0": {}, "v0.8.0-3-gabc": {}}, "vm": "", "host": "", "guest": "",' \
  '"measured_at": "", "rounds": "", "navigations": "", "windows": ""}' > "$dir/meta.json"
for name in v0.8.0-1 v0.8.0-2 v0.8.0-3-gabc-1; do status > "$dir/out/$name.status"; done
report v0.8.0 v0.8.0-3-gabc
check "base rounds" equal "$(json '.builds["v0.8.0"].rounds | length')" 2
check "candidate rounds" equal "$(json '.builds["v0.8.0-3-gabc"].rounds | length')" 1

run_dir idle-cpu-is-a-percentage-of-ten-seconds
rounds a converged=20
rounds b converged=20
echo '1.50 1.60 20480' > "$dir/out/a-1.idle"
report
check "idle" equal "$(json '.builds.a.rounds[0] | [.idle_cpu_percent, .rss_mib]')" '[1.0,20.0]'
check "idle row" contains "$(cat "$dir/report.md")" '| a | 1.00 | 20.0 |'

run_dir parses-work-counts
rounds a 'posWrites=343 stalePos=0 sizeWrites=8 axReads=1403/2 displayHz=120'
rounds b converged=2
report
check "counts" equal "$(json '.builds.a.rounds[0] | [.posWrites, .sizeWrites, .axReads, .display_hz]')" '[343,8,1405,"120"]'

run_dir counts-flag-a-separated-shift
rounds a posWrites=292 posWrites=294
rounds b posWrites=334 posWrites=343
report
check "work shift" equal "$(json '.work_shifts')" '[{"metric":"posWrites","base":293.0,"candidate":338.5}]'
check "verdict" contains "$(cat "$dir/report.md")" $'(blocks promotion until explained):\n- AX position writes: 293 → 338.5'

run_dir overlapping-counts-are-noise
rounds a posWrites=300 posWrites=400
rounds b posWrites=334 posWrites=343
report
check "no work shift" equal "$(json '.work_shifts')" '[]'

run_dir small-count-shifts-are-noise
rounds a posWrites=300 posWrites=302
rounds b posWrites=315 posWrites=320
report
check "no work shift" equal "$(json '.work_shifts')" '[]'

run_dir budgets
rounds a converged=20
rounds b 'converged=50.125 observed=16.7'
report
check "over budget" contains "$(cat "$dir/report.md")" $'Over budget for the candidate:\n- input to converged frame P95 50.12 ms > 50 ms'
check "at budget passes" not grep -q 'first observed movement P95 16.70 ms >' "$dir/report.md"

if [[ $FAILURES -gt 0 ]]; then
  echo "$FAILURES perf report check(s) failed" >&2
  exit 1
fi
echo "perf report checks passed"
