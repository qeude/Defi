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
  local plan=2 write=2 focus=2 extra="" line="running x=1" pair key arg
  for arg in "$@"; do
    case $arg in plan=* | write=* | focus=*) local "$arg" ;; first=* | last=*) ;; *) extra+=" $arg" ;; esac
  done
  for pair in plan:inputPlan write:inputWrite focus:inputFocus; do
    key=${pair%%:*}
    line+=" ${pair#*:}N/P50/P95/P99=120/1.00/$(printf %.2f "${!key}")/9.00"
  done
  echo "$line$extra focusMs=1"
}
run_dir() { # run_dir NAME: a fresh run with builds a and b
  CURRENT=$1
  dir="$SCRATCH/$1"
  mkdir -p "$dir/out"
  printf '%s\n' '{"builds": {"a": {"ref": "x"}, "b": {"ref": "y"}}, "host": "h",' \
    '"measured_at": "t", "rounds": 3, "navigations": 120, "windows": 6}' > "$dir/meta.json"
}
moves() { # moves STEM [first=MS] [last=MS] [EXTRA...]: one command whose windows move FIRST and LAST ms later, 2 unless given; last=- moves nothing
  local stem=$1 first=2 last=2 arg
  shift
  for arg in "$@"; do case $arg in first=* | last=*) local "$arg" ;; esac; done
  echo '{"kind":"command","command":"focus-column right","uptimeSeconds":7}' > "$dir/out/$stem.commands"
  if [[ $last == - ]]; then echo '{"events":[]}'; else
    awk -v f="$first" -v l="$last" 'BEGIN { printf "{\"events\":[{\"kind\":\"key\",\"at\":7.001},{\"kind\":\"move\",\"at\":%.6f},{\"kind\":\"move\",\"at\":%.6f}]}\n", 7 + f / 1000, 7 + l / 1000 }'
  fi > "$dir/out/$stem.fixture"
}
rounds() { # rounds LABEL ARG...: one round per ARG, each status and moves arguments such as last=20
  local label=$1 i=0
  shift
  for arg in "$@"; do
    i=$((i + 1))
    status $arg > "$dir/out/$label-$i.status"
    moves "$label-$i" $arg
  done
}
report() { TOOL "$dir" "${1:-a}" "${2:-b}" > "$dir/stdout" 2> "$dir/stderr"; }
json() { jq -c "$1" "$dir/results.json"; }

run_dir parses-status
rounds a plan=3.5 last=20
rounds b last=20
report
check "plan percentiles" equal "$(json '.builds.a.rounds[0].plan')" '{"n":120,"p50":1.0,"p95":3.5,"p99":9.0}'
check "stdout is the report" equal "$(cat "$dir/stdout")" "$(cat "$dir/report.md")"

run_dir flags-separated-shift
rounds a last=20 last=21 last=22
rounds b last=30 last=31 last=29
report
check "regression" equal "$(json '.regressions')" \
  '[{"metric":"last_move","percentile":"p50","base_ms":21.0,"candidate_ms":30.0},{"metric":"last_move","percentile":"p95","base_ms":21.0,"candidate_ms":30.0}]'
check "verdict" contains "$(cat "$dir/report.md")" $'**Regression beyond noise** (blocks promotion until explained):\n- input to last window move P50: 21.00 → 30.00 ms\n- input to last window move P95: 21.00 → 30.00 ms'

run_dir overlapping-rounds-are-noise
rounds a last=20 last=21 last=35
rounds b last=30 last=31 last=29
report
check "no regression" equal "$(json '.regressions')" '[]'
check "verdict" contains "$(cat "$dir/report.md")" 'No regression beyond noise.'

# 2.0 → 2.6 ms is 30 % but under the absolute floor; 20 → 24 ms is under the relative floor.
run_dir small-absolute-shift
rounds a last=2.0 last=2.0
rounds b last=2.6 last=2.6
report
check "no regression" equal "$(json '.regressions')" '[]'
run_dir small-relative-shift
rounds a last=20 last=20
rounds b last=24 last=24
report
check "no regression" equal "$(json '.regressions')" '[]'

run_dir rounds-without-samples
rounds a last=20 last=21 last=-
rounds b last=20
report
check "median skips the empty round" contains "$(cat "$dir/report.md")" '| 20.50 / 20.50 / 20.50 | 20.00 / 20.00 / 20.00 | 20.00–21.00 → 20.00–20.00 |'
rm "$dir"/out/a-[12].status
check "no samples at all fails" not report
check "names the metric" contains "$(cat "$dir/stderr")" 'no first_move samples in any round'

run_dir improvements-read-base-to-candidate
rounds a last=20 last=21 last=22
rounds b last=10 last=11 last=9
report
check "no regression" equal "$(json '.regressions')" '[]'
check "improvement" contains "$(cat "$dir/report.md")" 'input to last window move P95: 21.00 → 10.00 ms'

run_dir label-excludes-longer-label
printf '%s\n' '{"builds": {"v0.8.0": {}, "v0.8.0-3-gabc": {}}, "host": "",' \
  '"measured_at": "", "rounds": "", "navigations": "", "windows": ""}' > "$dir/meta.json"
for name in v0.8.0-1 v0.8.0-2 v0.8.0-3-gabc-1; do status > "$dir/out/$name.status"; moves "$name"; done
report v0.8.0 v0.8.0-3-gabc
check "base rounds" equal "$(json '.builds["v0.8.0"].rounds | length')" 2
check "candidate rounds" equal "$(json '.builds["v0.8.0-3-gabc"].rounds | length')" 1

# A round whose daemon planned nothing measured nothing; it must not count as a fast round.
run_dir leaves-out-rounds-without-commands
rounds a last=20 last=21 'plan=0'
sed -i '' 's#inputPlanN/P50/P95/P99=120#inputPlanN/P50/P95/P99=0#' "$dir/out/a-3.status"
rounds b last=20
report
check "two base rounds" equal "$(json '.builds.a.rounds | length')" 2
check "named" equal "$(json '.empty_rounds')" '["a-3"]'
check "reported" contains "$(cat "$dir/report.md")" 'Left out, because the daemon planned no command in them: a-3.'

# Moves before the next command belong to the earlier one; a command that moves nothing gives no sample.
run_dir pairs-moves-with-commands
rounds a last=20
rounds b last=20
printf '%s\n' '{"kind":"command","command":"focus-column right","uptimeSeconds":1}' '{"kind":"anomaly","uptimeSeconds":1.5}' \
  '{"kind":"command","command":"focus-column left","uptimeSeconds":2}' '{"kind":"command","command":"focus-column left","uptimeSeconds":3}' \
  > "$dir/out/a-1.commands"
echo '{"events":[{"kind":"move","at":0.9},{"kind":"move","at":1.004},{"kind":"move","at":1.03},{"kind":"move","at":3.006}]}' > "$dir/out/a-1.fixture"
report
check "first moves" equal "$(json '.builds.a.rounds[0].first_move')" '{"n":2,"p50":6.0,"p95":6.0,"p99":6.0}'
check "last moves" equal "$(json '.builds.a.rounds[0].last_move')" '{"n":2,"p50":30.0,"p95":30.0,"p99":30.0}'

run_dir idle-cpu-is-a-percentage-of-ten-seconds
rounds a last=20
rounds b last=20
echo '1.50 1.60 20480' > "$dir/out/a-1.idle"
report
check "idle" equal "$(json '.builds.a.rounds[0] | [.idle_cpu_percent, .rss_mib]')" '[1.0,20.0]'
check "idle row" contains "$(cat "$dir/report.md")" '| a | 1.00 | 20.0 |'

run_dir parses-work-counts
rounds a 'posWrites=343 stalePos=0 sizeWrites=8 axReads=1403/2 displayHz=120'
rounds b last=2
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

run_dir ungated-rises-are-named-beside-a-clean-verdict
rounds a axReads=300/0 axReads=310/0
rounds b axReads=450/0 axReads=460/0
echo '1.00 1.01 20480' > "$dir/out/a-1.idle"
echo '1.00 1.05 20480' > "$dir/out/b-1.idle"
report
check "clean verdict" contains "$(cat "$dir/report.md")" 'No regression beyond noise.'
check "idle CPU" contains "$(cat "$dir/report.md")" '- Idle CPU: 0.1 → 0.5 % (every candidate round is above every base round)'
check "reads" contains "$(cat "$dir/report.md")" '- AX attribute reads: 305 → 455 (every candidate round is above every base round)'

run_dir budgets
rounds a last=20
rounds b 'last=50.125 first=16.7'
report
check "over budget" contains "$(cat "$dir/report.md")" $'Over budget for the candidate:\n- input to last window move P95 50.12 ms > 50 ms'
check "at budget passes" not grep -q 'first window move P95 16.70 ms >' "$dir/report.md"

if [[ $FAILURES -gt 0 ]]; then
  echo "$FAILURES perf report check(s) failed" >&2
  exit 1
fi
echo "perf report checks passed"
