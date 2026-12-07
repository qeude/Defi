#!/usr/bin/env bash
# Proves a fix: runs one desktop test or glitch-bench scenario on a base commit and on this checkout, both in
# one defi-e2e VM session. Proven when it fails on base and passes on head.
# Usage: script/dev.sh prove --test DesktopE2ETests/testName[,DesktopE2ETests/other] [--base REV]
#        script/dev.sh prove --scenario NAME [--kind DEFECT] [--base REV]
# --base defaults to main. Head is this checkout as it is, uncommitted changes included (labelled SHA-dirty).
# --test builds head's Tests/ against base's sources too, so a new regression test runs on both sides; it fails
# when the test does not compile on base. --scenario fails on base when the scenario shows defects (of DEFECT
# only, with --kind, such as parking_leak, two_step or bare_desk) and passes when head shows none.
# Products are cached per commit in ~/Library/Caches/defi-dev/bundles/SHA (the newest DEFI_PROVE_KEEP, 4 by
# default); a commit not cached builds in a temporary worktree that reuses one build directory.
# Writes dist/prove/<run>/prove.json and summary.md. Exit 0 proven, 1 not proven, 2 a build or the app
# failed, 3 the test or scenario stopped before its verdict (no match, skipped, crashed, bench error).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE="${DEFI_PROVE_CACHE:-$HOME/Library/Caches/defi-dev}"
KEEP="${DEFI_PROVE_KEEP:-4}"

usage() { sed -n '4,5p' "$0" | sed 's/^# //' >&2; exit 2; }
now() { perl -MTime::HiRes=time -e 'printf "%.1f", time'; }
since() { perl -e "printf '%.1f', $(now) - $1"; }

build_app() { # build_app SRC DEST: stage SRC's signed Defi.app as DEST
  local stage="$DEST_TMP"
  DEFI_CODESIGN_IDENTITY="Defi Release" DEFI_STAGING_ROOT="$stage" "$1/script/build_and_run.sh" --stage &&
    mv "$stage/Defi.app" "$2" && rm -rf "$stage"
}

build_tests() { # build_tests SRC DEST: the products script/test_vm.sh copies, from SRC
  # Chained: set -e does not apply inside a function called with ||.
  mkdir -p "$2" && (
    cd "$1" &&
    swift build --build-tests &&
    swiftc -swift-version 6 -parse-as-library Tests/Fixtures/DesktopFocusFixture.swift -o "$2/DefiDesktopFocusFixture" &&
    swiftc -swift-version 6 -parse-as-library Tests/Fixtures/ClampFixture.swift -o "$2/ClampFixture" &&
    clang -fobjc-arc -w -framework Foundation -framework AppKit -framework CoreGraphics \
      Tests/Fixtures/VirtualDisplayFixture.m -o "$2/DefiVirtualDisplay" &&
    cp -cR .build/debug/DefiMacOSTests.xctest .build/debug/defi-daemon $(ls -d .build/debug/*.bundle 2>/dev/null) "$2/"
  )
}

build() { # build SRC DEST: MODE's products into DEST, whole or not at all
  rm -rf "$2.partial"
  DEST_TMP="$2.stage"
  if [[ "$MODE" == test ]]; then build_tests "$1" "$2.partial"; else build_app "$1" "$2.partial"; fi || {
    rm -rf "$2.partial" "$DEST_TMP"
    return 1
  }
  rm -rf "$2" && mv "$2.partial" "$2"
}

# Runs under $CACHE/build.lock: one temporary worktree whose .build survives it, so a new base builds incrementally.
build_base() { # build_base SHA DEST
  local wt="$CACHE/worktree" code=0
  rm -rf "$wt"
  git -C "$ROOT" worktree prune
  git -C "$ROOT" worktree add --detach -q "$wt" "$1"
  [[ ! -d "$CACHE/build" ]] || mv "$CACHE/build" "$wt/.build"
  if [[ "$MODE" == test ]]; then rm -rf "$wt/Tests" && cp -R "$ROOT/Tests" "$wt/Tests"; fi
  build "$wt" "$2" || code=$?
  [[ ! -d "$wt/.build" ]] || mv "$wt/.build" "$CACHE/build"
  git -C "$ROOT" worktree remove --force "$wt"
  return "$code"
}

side_status() { # side_status SIDE: the side's outcome as JSON
  local side=$1 dir="$OUT/$1" log section summary traces
  if [[ -e "$dir/build.failed" ]]; then
    jq -n --arg log "$dir/build.log" '{status: "build-failed", artifacts: {build_log: $log}}'
  elif [[ "$MODE" == test ]]; then
    log="$dir/test.log"
    [[ -e "$log" ]] || : > "$log"
    sed -nE "s/^Test Case '-\[[^ ]+ ([^]]+)\]' (passed|failed|skipped) .*/\1 \2/p" "$log" |
      jq -R -s --arg log "$log" --argjson started "$(grep -c "^Test Case '.*' started\.$" "$log" || true)" '
        split("\n") | map(select(length > 0) | split(" ") | {name: .[0], state: .[1]}) as $cases
        | {status: (if ($cases | length) == 0 or ($cases | length) != $started
                       or any($cases[]; .state == "skipped") then "error"
                    elif any($cases[]; .state == "failed") then "failed" else "passed" end),
           cases: $cases, artifacts: {log: $log}}'
  else
    summary="$OUT/bench/$side/summary.json"
    section="$(awk -v l="== $side" '$0 == l {on = 1; next} /^== / {on = 0} on' "$OUT/bench.log" 2>/dev/null || true)"
    if ! grep -qx running <<< "$section"; then
      jq -n --arg log "$OUT/bench.log" '{status: "app-failed", artifacts: {log: $log}}'
    elif [[ ! -f "$summary" ]]; then
      jq -n --arg log "$OUT/bench/$side.log" '{status: "error", artifacts: {log: $log}}'
    else
      traces="$(cd "$OUT/bench/$side" && ls -- *-trace.txt 2>/dev/null | jq -R -s 'split("\n") | map(select(length > 0))')"
      jq --arg s "$SCENARIO" --arg k "$KIND" --arg dir "$OUT/bench/$side" --arg log "$OUT/bench/$side.log" \
        --argjson traces "$traces" '
        def at: (capture("-(?<t>[0-9]+\\.[0-9]+)-trace\\.txt$").t | tonumber)? // null;
        ($traces | map({f: ., t: at}) | map(select(.t != null)) | sort_by(.t)) as $timed
        | .scenarios[$s] as $c
        | if $c == null or ($c.scenario_error // 0) > 0 or (.blind_actions // 0) > 0 or (.camera_errors // [] | length) > 0
          then {status: "error", artifacts: {log: $log}} else
          ($c[if $k == "" then "defects" else $k end] // 0) as $n
          | {status: (if $n > 0 then "failed" else "passed" end), defects: $n, counts: $c,
             examples: [.examples | to_entries[] | select($k == "" or .key == $k) | .key as $kind | .value[]
               | select(.scenario == $s) | del(.scenario) + {kind: $kind}
               | (.t // 0) as $t
               | . + {trace: ((([$timed[] | select(.t >= $t)][0].f) // ($timed[-1].f) // null)
                              | if . then "\($dir)/\(.)" else null end)}],
             artifacts: {log: $log, summary: "\($dir)/summary.json", camera: "\($dir)/camera.jsonl", dir: $dir}} end' \
        "$summary"
    fi
  fi
}

report() { # report: prove.json and summary.md from OUT; returns the exit code
  local base head code
  base="$(side_status base)"
  head="$(side_status head)"
  jq -n --argjson meta "$(cat "$OUT/meta.json")" --argjson base "$base" --argjson head "$head" \
    --argjson vm_failed "$([[ -e "$OUT/vm.failed" ]] && echo true || echo false)" \
    --argjson timing "$(jq -R -s 'split("\n") | map(select(length > 0) | split(" ") | {(.[0]): (.[1] | fromjson)}) | add // {}' "$OUT/times" 2>/dev/null || echo {})" '
    def broken: . == "build-failed" or . == "app-failed";
    $meta + {base: ($meta.base + $base), head: ($meta.head + $head), timing: $timing,
      failsOnBase: ($base.status == "failed"), passesOnHead: ($head.status == "passed")}
    | .exit = (if $vm_failed then 3
               elif (.base.status | broken) or (.head.status | broken) then 2
               elif .base.status == "error" or .head.status == "error" then 3
               elif .failsOnBase and .passesOnHead then 0 else 1 end)
    | .verdict = ["proven", "not proven", "build or app failed", "stopped before its verdict"][.exit]' \
    > "$OUT/prove.json"
  jq -r --arg table "$(cat "$OUT/table.md" 2>/dev/null || true)" '
    def row($name; f): [(.base | f // ""), (.head | f // "")] as $v
      | if $v == ["", ""] then empty else "| \($name) | \($v[0]) | \($v[1]) |" end;
    "# \(.mode) \(.target)\(if .kind then " (\(.kind))" else "" end): \(.verdict)", "",
    "Exit \(.exit). Fails on base: \(.failsOnBase). Passes on head: \(.passesOnHead).", "",
    "| | base | head |", "|---|---|---|",
    row("commit"; "`\(.label)`"), row("result"; .status),
    (if .mode == "test" then row("cases"; .cases // [] | map("\(.name) \(.state)") | join("<br>"))
     else row("defects"; .defects), row("examples"; .examples // [] | length) end),
    row("log"; .artifacts.log), row("build log"; .artifacts.build_log),
    (if .mode == "scenario" then row("camera"; .artifacts.camera), row("summary"; .artifacts.summary) else empty end),
    row("build"; if .build_seconds then "\(.build_seconds) s\(if .cached then " (cached)" else "" end)" else null end),
    "", "VM lock wait \(.timing.vm_wait // "-") s, boot \(.timing.vm_boot // "-") s, run \(.timing.run // "-") s, total \(.timing.total // "-") s.",
    (if .mode == "scenario" then
      "", "## Defect examples", "", "| side | kind | action | t | trace |", "|---|---|---|---|---|",
      (["base", "head"][] as $side | .[$side].examples // [] | .[:5][]
       | "| \($side) | \(.kind) | \(.action // "") | \(.t // "") | \(.trace // "") |")
     else empty end),
    (if $table != "" then "", "## All scenario defects", "", $table else empty end)' \
    "$OUT/prove.json" > "$OUT/summary.md"
  code="$(jq .exit "$OUT/prove.json")"
  echo "$(jq -r .verdict "$OUT/prove.json") (exit $code): $OUT/summary.md"
  return "$code"
}

vm_phase() { # vm_phase BASE_PRODUCT HEAD_PRODUCT: both sides in one VM session, under the VM lock
  # shellcheck source=script/vm.sh
  source "$ROOT/script/vm.sh"
  local start side product
  echo "vm_wait $(since "$LOCK_START")" >> "$OUT/times"
  start="$(now)"
  vm_start
  echo "vm_boot $(since "$start")" >> "$OUT/times"
  start="$(now)"
  if [[ "$MODE" == test ]]; then
    for side in base head; do
      product="$1"; [[ "$side" == base ]] || product="$2"
      echo "== $side"
      DEFI_VM_RUNNING=1 DEFI_VM_PRODUCTS="$product" "$ROOT/script/test_vm.sh" "$FILTER" > "$OUT/$side/test.log" 2>&1 || true
      grep -aE "^Test Case .*(passed|failed|skipped)|Executed" "$OUT/$side/test.log" || true
    done
  else
    DEFI_VM_RUNNING=1 "$ROOT/script/glitch_vm.sh" "$OUT/bench" "base=$1" "head=$2" -- --scenarios "$SCENARIO" \
      > "$OUT/bench.log" 2>&1 || true
    [[ ! -f "$OUT/bench/base/summary.json" || ! -f "$OUT/bench/head/summary.json" ]] ||
      "$ROOT/script/dev.sh" glitch-table "base=$OUT/bench/base" "head=$OUT/bench/head" > "$OUT/table.md" || true
  fi
  echo "run $(since "$start")" >> "$OUT/times"
}

# Hidden entry points: the locked phases, and report for Tests/Verification.
case "${1:-}" in
  __build_base) MODE=$2; build_base "$3" "$4"; exit ;;
  __vm) OUT=$2 MODE=$3 FILTER=$4 SCENARIO=$5; shift 5; vm_phase "$@"; exit ;;
  __report) OUT=$2; MODE="$(jq -r .mode "$OUT/meta.json")"; FILTER="$(jq -r .target "$OUT/meta.json")"
    SCENARIO=$FILTER KIND="$(jq -r '.kind // ""' "$OUT/meta.json")"; report; exit ;;
esac

MODE="" FILTER="" SCENARIO="" KIND="" BASE=main
while [[ $# -gt 0 ]]; do
  case "$1" in
    --test) [[ $# -gt 1 ]] || usage; MODE=test FILTER="${2%\$}"; shift 2 ;;
    --scenario) [[ $# -gt 1 ]] || usage; MODE=scenario SCENARIO=$2; shift 2 ;;
    --kind) [[ $# -gt 1 ]] || usage; KIND=$2; shift 2 ;;
    --base) [[ $# -gt 1 ]] || usage; BASE=$2; shift 2 ;;
    *) usage ;;
  esac
done
[[ -n "$MODE" ]] || usage
[[ "$MODE" != test || "$FILTER" == DesktopE2ETests* ]] || { echo "--test must start with DesktopE2ETests" >&2; exit 2; }
[[ "$MODE" == scenario || -z "$KIND" ]] || usage
cd "$ROOT"
START="$(now)"
BASE_SHA="$(git rev-parse --verify "$BASE^{commit}")" || exit 2
HEAD_SHA="$(git rev-parse HEAD)"
HEAD_LABEL="$HEAD_SHA"
[[ -z "$(git status --porcelain)" ]] || HEAD_LABEL="$HEAD_SHA-dirty"
OUT="$ROOT/dist/prove/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$OUT/base" "$OUT/head" "$CACHE/bundles"
TARGET="$FILTER"; [[ "$MODE" == test ]] || TARGET="$SCENARIO"
jq -n --arg mode "$MODE" --arg target "$TARGET" --arg kind "$KIND" --arg base "$BASE" --arg base_sha "$BASE_SHA" \
  --arg head_sha "$HEAD_SHA" --arg head_label "$HEAD_LABEL" \
  '{mode: $mode, target: $target, kind: (if $kind == "" then null else $kind end),
    base: {rev: $base, sha: $base_sha, label: $base_sha}, head: {sha: $head_sha, label: $head_label}}' > "$OUT/meta.json"
echo "Proving $MODE $TARGET: base $BASE_SHA ($BASE), head $HEAD_LABEL -> $OUT"

# The test products depend on the Tests/ tree both sides build.
PRODUCT=Defi.app
[[ "$MODE" != test ]] || PRODUCT="tests-$(git ls-files -z -co --exclude-standard Tests | LC_ALL=C sort -z | xargs -0 shasum 2>&1 | shasum | cut -c1-12)"
HEAD_PRODUCT="$CACHE/bundles/$HEAD_SHA/$PRODUCT"
[[ "$HEAD_LABEL" == "$HEAD_SHA" ]] || HEAD_PRODUCT="$OUT/head/$PRODUCT"
BASE_PRODUCT="$CACHE/bundles/$BASE_SHA/$PRODUCT"
# Staged bundles of a dirty head are not cached.
trap '[[ "$HEAD_LABEL" == "$HEAD_SHA" ]] || rm -rf "$OUT/head/$PRODUCT"' EXIT

for side in base head; do
  product="$BASE_PRODUCT" sha="$BASE_SHA"
  [[ "$side" == base ]] || product="$HEAD_PRODUCT" sha="$HEAD_LABEL"
  start="$(now)"
  if [[ -e "$product" ]]; then
    echo "$side: cached $product"
  else
    echo "$side: building $sha (log $OUT/$side/build.log)"
    mkdir -p "$(dirname "$product")"
    if [[ "$side" == base && "$BASE_SHA" != "$HEAD_LABEL" ]]; then
      lockf -k "$CACHE/build.lock" "$0" __build_base "$MODE" "$BASE_SHA" "$product" > "$OUT/$side/build.log" 2>&1
    else
      build "$ROOT" "$product" > "$OUT/$side/build.log" 2>&1
    fi || touch "$OUT/$side/build.failed"
  fi
  [[ ! -e "$product" ]] || touch "$product" "$(dirname "$product")"
  echo "build_$side $(since "$start")" >> "$OUT/times"
  jq --arg side "$side" --argjson s "$(since "$start")" --argjson cached "$([[ -e "$OUT/$side/build.log" ]] && echo false || echo true)" \
    '.[$side] += {build_seconds: $s, cached: $cached}' "$OUT/meta.json" > "$OUT/meta.tmp" &&
    mv "$OUT/meta.tmp" "$OUT/meta.json"
done
# Keep the newest cached commits, but never a product used in the last two hours: other runs wait on the VM lock.
(cd "$CACHE/bundles" && ls -t | tail -n "+$((KEEP + 1))" | while read -r old; do
  find "$old" -maxdepth 0 -mmin +120 -exec rm -rf {} +
done)
find "$CACHE/bundles" -mindepth 2 -maxdepth 2 -name 'tests-*' ! -name "$PRODUCT" -mmin +120 -exec rm -rf {} +

if [[ ! -e "$OUT/base/build.failed" && ! -e "$OUT/head/build.failed" ]]; then
  { [[ "$MODE" == test ]] || "$ROOT/script/glitch_vm.sh" --build; } &&
    echo "Waiting for the VM lock…" &&
    LOCK_START="$(now)" DEFI_VM_LOCKED=1 lockf -k "$HOME/.tart/${DEFI_VM:-defi-e2e}.lock" \
      "$0" __vm "$OUT" "$MODE" "$FILTER" "$SCENARIO" "$BASE_PRODUCT" "$HEAD_PRODUCT" ||
    touch "$OUT/vm.failed"
fi
echo "total $(since "$START")" >> "$OUT/times"
report
