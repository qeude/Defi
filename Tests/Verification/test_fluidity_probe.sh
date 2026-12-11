#!/usr/bin/env bash
# Offline checks for script/tools/fluidity_probe: motion windows, and render gaps, hitches and first
# renders attributed to actions. Also fluidity_report's pooled verdicts.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FAILURES=0
CURRENT=""
DEV="$("$ROOT/script/dev.sh" --build)" || exit 1
TOOL() { "$DEV" fluidity-probe "$@"; }

check() { # check DESCRIPTION COMMAND...: record a failed expectation without stopping
  local description=$1
  shift
  "$@" && return 0
  echo "FAIL [$CURRENT] $description" >&2
  FAILURES=$((FAILURES + 1))
}
equal() { [[ "$1" == "$2" ]] || { echo "  expected: $2" >&2; echo "  actual:   $1" >&2; return 1; }; }
attribute() { result="$(echo "$1" | TOOL --attribute)"; }
field() { jq -c "$1" <<<"$result"; }

CURRENT=overlapping-motions-merge-and-unmatched-ends-are-ignored
check "windows" equal "$(echo '[[1, "begin", "ribbon 1"], [1.1, "begin", "overview 0"], [1.2, "end", "ribbon 1"],
  [1.3, "end", "overview 0"], [2, "end", "ribbon 1"], [3, "begin", "ribbon 1"], [3.2, "end", "ribbon 1"]]' |
  TOOL --motion-windows)" '[[1.0, 1.3], [3.0, 3.2]]'

CURRENT=gaps-count-inside-motions-for-the-action-before-them
attribute '{"marks": [[9.99, "open"], [10.9, "close"]], "windows": [[10, 10.05], [11, 11.06]],
  "renders": [10.008, 10.0085, 10.016, 10.036, 10.044, 10.1, 11.008, 11.05], "hitches": [[10.02, 20], [11.01, 45]]}'
# open: 8, 8, 20, 8, then 6 ms to the motion's end (the duplicate render merges);
# close: 8 ms, a 42 ms spike, then 10 ms to the end.
check "open gaps and smooth" equal "$(field '[.open.gaps, .open.smooth]')" '[5,4]'
check "open worst" equal "$(field '.open.worst_ms == 20')" true
check "open hitches" equal "$(field '.open.hitches')" '1'
check "close gaps and spikes" equal "$(field '[.close.gaps, .close.spikes]')" '[2,1]'
check "close hitches" equal "$(field '.close.hitches')" '0'
# First render, from the mark: 10 ms before the motion plus its first 8 ms gap; 100 + 8 ms.
check "first renders" equal "$(field '[.open.first_ms, .close.first_ms] == [[18], [108]]')" true

CURRENT=late-gaps-measure-against-the-rendered-rate-and-defi-spikes-are-severe
# Same motions; the median gap reads 8 ms, so late means over 16 ms: open's 20 and close's 42.
# Only close's spike overlaps Defi work.
attribute '{"marks": [[9.99, "open"], [10.9, "close"]], "windows": [[10, 10.05], [11, 11.06]],
  "renders": [10.008, 10.0085, 10.016, 10.036, 10.044, 10.1, 11.008, 11.05], "hitches": [],
  "causes": [["menubar", 11.015, 11.02], ["ax", 10.02, 10.03]]}'
check "hitch time" equal "$(field '[.open.hitch_time_ms, .close.hitch_time_ms] == [12, 34]')" true
check "severe gaps" equal "$(field '[.open.severe_gaps, .close.severe_gaps, .close.spikes]')" '[0,1,1]'

CURRENT=a-motion-without-renders-is-one-gap-and-teardown-belongs-to-no-action
attribute '{"marks": [[9.99, "open"], [10.5, null]], "windows": [[10, 10.02], [10.6, 10.7]], "renders": [],
  "hitches": [[10.01, 10], [10.65, 12]]}'
check "one gap" equal "$(field '[.open.gaps, .open.worst_ms] == [1, 20]')" true
check "no render, no first render" equal "$(field '.open | has("first_ms")')" 'false'
check "hitches" equal "$(field '.open.hitches')" '1'
check "only open" equal "$(field 'keys')" '["open"]'

CURRENT=first-render-comes-from-the-merged-series-the-cadence-uses
# The render 0.5 ms after the start merges into the one before it: the first is at +16 ms.
attribute '{"marks": [[9.99, "open"]], "windows": [[10, 10.05]], "renders": [9.9995, 10.0005, 10.016], "hitches": []}'
check "first render" equal "$(field '.open.first_ms == [26]')" true

CURRENT=a-run-without-its-base-is-judged-against-the-pool-alone
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
trial() { printf '{"build": "%s", "actions": {"open": {"gaps": 10, "smooth": %s, "worst_ms": 20, "spikes": 0}}}' "$1" "$2"; }
mkdir -p "$SCRATCH/pool/a" "$SCRATCH/pool/b" "$SCRATCH/pool/own" "$SCRATCH/run"
echo "[$(trial base 9), $(trial other 1)]" > "$SCRATCH/pool/a/results.json"
echo "[$(trial base 8)]" > "$SCRATCH/pool/b/results.json"
echo "[$(trial cand 5), $(trial cand 6)]" > "$SCRATCH/run/results.json"
report="$("$DEV" fluidity-report "$SCRATCH/run" --pool "$SCRATCH/pool/*/results.json")"
check "pooled base only" equal "$(grep "| open | smooth_pct" <<<"$report")" \
  "| open | smooth_pct | 85.00 [80.00–90.00], 2 | — | 55.00 [50.00–60.00] | LOSS |"
check "note" equal "$(head -1 <<<"$report")" "No base build in this run: verdicts rest on the pooled base trials alone."

CURRENT=the-run-s-own-copy-in-the-pool-is-skipped
echo "[$(trial base 7), $(trial cand 5)]" > "$SCRATCH/run/results.json"
cp "$SCRATCH/run/results.json" "$SCRATCH/pool/own/results.json"
report="$("$DEV" fluidity-report "$SCRATCH/run" --pool "$SCRATCH/pool/*/results.json")"
check "pooled twice" equal "$(grep "| open | smooth_pct" <<<"$report")" \
  "| open | smooth_pct | 85.00 [80.00–90.00], 2 | 70.00 [70.00–70.00] | 50.00 [50.00–50.00] | LOSS |"

if [[ $FAILURES -gt 0 ]]; then
  echo "$FAILURES fluidity probe check(s) failed" >&2
  exit 1
fi
echo "fluidity probe checks passed"
