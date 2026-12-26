#!/usr/bin/env bash
# Offline checks for script/tools/glitch_bench and glitch_table: counters summed per scenario, A/A noise
# floors, and verdicts from one trial per build.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
FAILURES=0
CURRENT=""
DEV="$("$ROOT/script/dev.sh" --build)" || exit 1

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

run() { # run NAME COLUMNS_JUMPS COLUMNS_POS_WRITES [LOAD]: a summary with two scenarios
  mkdir -p "$SCRATCH/$1"
  printf '{"scenarios": {"columns": {"checks": 9, "jump": %s, "defects": %s}, "restart": {"checks": 3, "defects": 0}},
    "counters": {"columns": {"posWrites": %s, "sizeWrites": 4}, "restart": {"posWrites": 6}},
    "blind_actions": 0, "start_fraction": {"p50": 0.1, "p90": 0.2}}\n' "$2" "$2" "$3" > "$SCRATCH/$1/summary.json"
  [[ -z "${4:-}" ]] || printf '1.5\n%s\n2\n' "$4" > "$SCRATCH/$1/hostload.txt"
}

CURRENT=settled-counter-deltas-sum-per-scenario-and-setup-is-left-out
mkdir -p "$SCRATCH/bench"
printf '%s\n' '{"t": 1, "scenario": "setup", "action": "settled", "counters": {"posWrites": 50}}' \
  '{"t": 2, "scenario": "columns", "action": "settled", "counters": {"posWrites": 3, "sizeWrites": 0}}' \
  '{"t": 3, "scenario": "columns", "action": "settled", "counters": {"posWrites": 4, "sizeWrites": 2}}' \
  '{"t": 4, "scenario": "restart", "action": "settled", "counters": {"posWrites": 1}}' > "$SCRATCH/bench/events.jsonl"
touch "$SCRATCH/bench/checks.jsonl" "$SCRATCH/bench/camera.jsonl"
"$DEV" glitch-bench --analyze "$SCRATCH/bench" > /dev/null
check "counters" equal "$(jq -c .counters "$SCRATCH/bench/summary.json")" \
  '{"columns":{"posWrites":7,"sizeWrites":2},"restart":{"posWrites":1}}'

CURRENT=an-action-that-writes-nothing-is-not-blind
mkdir -p "$SCRATCH/still"
printf '%s\n' '{"t": 1, "scenario": "columns", "action": "column", "args": ["focus-column", "left"]}' \
  '{"t": 1.5, "scenario": "columns", "action": "settled", "counters": {"posWrites": 0, "sizeWrites": 0}}' \
  '{"t": 2, "scenario": "columns", "action": "column", "args": ["focus-column", "right"]}' \
  '{"t": 2.5, "scenario": "columns", "action": "settled", "counters": {"posWrites": 3, "sizeWrites": 0}}' \
  > "$SCRATCH/still/events.jsonl"
touch "$SCRATCH/still/checks.jsonl" "$SCRATCH/still/camera.jsonl"
"$DEV" glitch-bench --analyze "$SCRATCH/still" > /dev/null
check "blind" equal "$(jq .blind_actions "$SCRATCH/still/summary.json")" 1

CURRENT=noise-writes-the-spread-of-each-defect-kind-and-counter
run a1 30 100 4
run a2 35 100
run a3 25 102
noise="$("$DEV" glitch-table noise --out "$SCRATCH/floors.json" "$SCRATCH/a1" "$SCRATCH/a2" "$SCRATCH/a3")"
check "jump floor" equal "$(jq -c '.scenarios.columns.jump' "$SCRATCH/floors.json")" '[25,35]'
check "counter floor" equal "$(jq -c '.scenarios.columns["counter posWrites"]' "$SCRATCH/floors.json")" '[100,102]'
check "steady counter" equal "$(jq -c '.scenarios.restart["counter posWrites"]' "$SCRATCH/floors.json")" '[6,6]'
check "runs" equal "$(jq .runs "$SCRATCH/floors.json")" 3
check "table" contains "$noise" "| columns | jump | 30 | 35 | 25 | 10 |"

CURRENT=one-trial-each-is-judged-against-the-floors
run base 30 100
run within 38 102
table="$("$DEV" glitch-table --floors "$SCRATCH/floors.json" base="$SCRATCH/base" cand="$SCRATCH/within")"
check "noise is no regression" contains "$table" "cand vs base: no regression beyond the floors"
run worse 41 103 25
table="$("$DEV" glitch-table --floors "$SCRATCH/floors.json" base="$SCRATCH/base" cand="$SCRATCH/worse")"
check "beyond the floors" contains "$table" "REGRESSION columns jump +11, columns counter posWrites +3"
check "row verdict" contains "$table" "| columns | counter posWrites | 100 | 103 | 2 | cand worse |"
check "host load" contains "$table" "warning: cand ran with a host load up to 25.0"
run fewer 30 96
table="$("$DEV" glitch-table --floors "$SCRATCH/floors.json" base="$SCRATCH/base" cand="$SCRATCH/fewer")"
check "fewer writes" contains "$table" "| columns | counter posWrites | 100 | 96 | 2 | cand better |"

CURRENT=a-candidate-inside-the-a-a-range-is-not-worse-than-an-outlying-base
run low 10 100
table="$("$DEV" glitch-table --floors "$SCRATCH/floors.json" base="$SCRATCH/low" cand="$SCRATCH/a2")"
check "outlying base" contains "$table" "cand vs base: no regression beyond the floors"

CURRENT=a-kind-the-floors-never-saw-has-a-floor-of-zero
jq '.scenarios.restart.blink = 1 | .scenarios.restart.defects = 1' "$SCRATCH/base/summary.json" > "$SCRATCH/blink.json"
mkdir -p "$SCRATCH/blink" && mv "$SCRATCH/blink.json" "$SCRATCH/blink/summary.json"
table="$("$DEV" glitch-table --floors "$SCRATCH/floors.json" base="$SCRATCH/base" cand="$SCRATCH/blink")"
check "new kind" contains "$table" "REGRESSION restart blink +1"

CURRENT=unreadable-floors-fail
"$DEV" glitch-table --floors /dev/null base="$SCRATCH/base" cand="$SCRATCH/worse" >/dev/null 2>&1; code=$?
check "unreadable floors fail" test "$code" -ne 0

if [[ $FAILURES -gt 0 ]]; then
  echo "$FAILURES glitch table check(s) failed" >&2
  exit 1
fi
echo "glitch table checks passed"
