#!/usr/bin/env bash
# Runs the glitch bench (script/tools/glitch_bench) on this Mac, while nobody uses it, for one or more staged bundles.
# Usage: script/glitch.sh [--wait] OUT LABEL=BUNDLE... [-- BENCH ARGS]
#        script/glitch.sh --build   builds the bench tools only, as a caller holding the reservation needs
# BENCH ARGS choose scenarios: name only those the change reaches, the desktop stays reserved meanwhile.
# DEFI_SECOND_DISPLAY=1 adds a virtual display; DEFI_DISPLAY_HZ=120 with it makes that a 120 Hz one, filmed at 120 Hz.
# DEFI_GLITCH_FILM=1 films each bundle to OUT/LABEL/film.mov.
# DEFI_GLITCH_WIDTH sets default_column_width (0.6); DEFI_GLITCH_CONFIG appends TOML, e.g. "[animation]\nenabled = false\n".
# DEFI_GLITCH_CACHE=LABEL:COMMIT keeps LABEL's results in ~/Library/Caches/defi-dev/glitch/COMMIT-SETTINGS, shared by
# every worktree, and reuses them instead of running LABEL again with the same commit, settings and bench arguments:
#   DEFI_GLITCH_CACHE=main:$(git rev-parse main) script/glitch.sh OUT main=MAIN cand=CAND -- --scenarios columns
# MAIN need not exist once cached. Each label's OUT/LABEL/hostload.txt samples the 1-minute load every 5 s.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
# shellcheck source=script/with_build.sh
source "$ROOT_DIR/script/with_build.sh"

TOOLS="$ROOT_DIR/.build/glitch"
build_tools() {
  local fixture camera
  mkdir -p "$TOOLS"
  swiftc -O -parse-as-library Tests/Fixtures/PerformanceFixture.swift -o "$TOOLS/PerformanceFixture" & fixture=$!
  swiftc -O Tests/Fixtures/GlitchCamera.swift -o "$TOOLS/GlitchCamera" & camera=$!
  script/dev.sh --build >/dev/null
  wait "$fixture"
  wait "$camera"
  desk_build
}
[[ "${1:-}" != --build ]] || { build_tools; exit 0; }

WAIT=()
[[ "${1:-}" != --wait ]] || { WAIT=(--retry); shift; }
OUT="${1:-}"
shift || true
BUNDLES=()
while [[ $# -gt 0 && "$1" != -- ]]; do BUNDLES+=("$1"); shift; done
[[ "${1:-}" != -- ]] || shift
BENCH_ARGS=("$@")
[[ ${#BUNDLES[@]} -gt 0 ]] || { echo "usage: $0 [--wait] OUT LABEL=BUNDLE... [-- BENCH ARGS]" >&2; exit 2; }
for entry in "${BUNDLES[@]}"; do # the label names a directory that is replaced
  [[ "$entry" =~ ^[A-Za-z0-9_-]+=. ]] || { echo "Expected LABEL=BUNDLE, got $entry" >&2; exit 2; }
done

CACHE_LABEL="" CACHE_DIR=""
if [[ -n "${DEFI_GLITCH_CACHE:-}" ]]; then
  [[ "$DEFI_GLITCH_CACHE" =~ ^[A-Za-z0-9_-]+:[0-9a-f]{7,40}$ ]] || { echo "DEFI_GLITCH_CACHE must be LABEL:SHA" >&2; exit 2; }
  CACHE_LABEL="${DEFI_GLITCH_CACHE%%:*}"
  settings="$(printf '%s|' desktop "${DEFI_GLITCH_WIDTH:-0.6}" "${DEFI_GLITCH_CONFIG:-}" "${DEFI_SECOND_DISPLAY:-0}@${DEFI_DISPLAY_HZ:-0}" "${DEFI_GLITCH_FILM:-0}" "${BENCH_ARGS[*]:-}" \
    "$(cat script/tools/glitch_bench/*.swift Tests/Fixtures/PerformanceFixture.swift Tests/Fixtures/GlitchCamera.swift | shasum)" | shasum | cut -c1-8)"
  CACHE_DIR="$HOME/Library/Caches/defi-dev/glitch/${DEFI_GLITCH_CACHE#*:}-$settings"
  if [[ -f "$CACHE_DIR/summary.json" ]]; then
    echo "== $CACHE_LABEL: cached $CACHE_DIR"
    mkdir -p "$OUT" && rm -rf "${OUT:?}/$CACHE_LABEL" && cp -R "$CACHE_DIR" "$OUT/$CACHE_LABEL"
    KEPT=()
    for entry in "${BUNDLES[@]}"; do [[ "${entry%%=*}" == "$CACHE_LABEL" ]] || KEPT+=("$entry"); done
    [[ ${#KEPT[@]} -gt 0 ]] || exit 0
    BUNDLES=("${KEPT[@]}")
  fi
fi

if ! script/desktop_lock.sh --check; then
  build_tools
  exec script/desktop_lock.sh --idle ${WAIT[@]+"${WAIT[@]}"} "$ROOT_DIR/script/glitch.sh" "$OUT" "${BUNDLES[@]}" -- ${BENCH_ARGS[@]+"${BENCH_ARGS[@]}"}
fi

DEV="$(script/dev.sh --build)"
mkdir -p "$OUT"
desk_open
CONFIG="$DESK_DIR/config.toml"
printf '[layout]\ndefault_column_width = %s\n\n[menu_bar]\nenabled = false\n%b' "${DEFI_GLITCH_WIDTH:-0.6}" "${DEFI_GLITCH_CONFIG:-}" > "$CONFIG"

failed=0 # a stopped bench still has logs to keep; the run fails once every bundle ran
for entry in "${BUNDLES[@]}"; do
  label="${entry%%=*}" result="$OUT/${entry%%=*}" label_failed=0
  echo "== $label"
  rm -rf "$result"
  mkdir -p "$result"
  started="$(date '+%Y-%m-%d %H:%M:%S')"
  touch "$result/.started"
  desk_daemon "${entry#*=}" "$CONFIG" || { failed=1; continue; }
  "$DEFI_CLI" status | tr ' ' '\n' | grep -E '^(running|windows|overviewPermission|displayHz|accessibility)'
  ( while :; do sysctl -n vm.loadavg | awk '{print $2}'; sleep 5; done ) > "$result/hostload.txt" & sampler=$!
  film=""
  if [[ "${DEFI_GLITCH_FILM:-0}" == 1 ]]; then screencapture -v -x "$result/film.mov" < /dev/null & film=$!; fi
  "$DEV" glitch-bench "${DEFI_CLI%/Contents/*}" "$result" --config "$CONFIG" --tools "$TOOLS" \
    ${BENCH_ARGS[@]+"${BENCH_ARGS[@]}"} 2>&1 | tee "$OUT/$label.log" || label_failed=1
  kill "$sampler" 2>/dev/null || true
  [[ -z "$film" ]] || { kill -INT "$film" 2>/dev/null || true; wait "$film" || true; }
  /usr/bin/log show --start "$started" --style compact --predicate 'process == "defi-daemon" and messageType == fault' 2>/dev/null |
    tail -20 > "$result/faults.txt"
  find ~/Library/Logs/DiagnosticReports -name '*efi*' -newer "$result/.started" > "$result/crashes.txt" 2>/dev/null || true
  rm -rf "$result/fixtures" "$result/.started"
  if [[ $label_failed == 1 ]]; then failed=1
  elif [[ "$label" == "$CACHE_LABEL" ]]; then
    rm -rf "$CACHE_DIR" && mkdir -p "$(dirname "$CACHE_DIR")" && cp -R "$result" "$CACHE_DIR"
    echo "== $label: cached $CACHE_DIR"
  fi
done
exit "$failed"
