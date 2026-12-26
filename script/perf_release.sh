#!/usr/bin/env bash
# Release performance check: runs the daemon of a candidate and of the previous release on this Mac, while
# nobody uses it, in alternating rounds, then reports the PERFORMANCE.md budgets and any regression beyond
# noise. The installed app and its config stay untouched.
# Usage: script/perf_release.sh [BASE_REF [CANDIDATE_REF]]  (default: the latest tag before HEAD, and HEAD)
# DEFI_PERF_ROUNDS (5) rounds per build and DEFI_PERF_NAVIGATIONS (120) commands per round.
# Results land in dist/perf/<run>/; a candidate with a new version is also stored as perf/releases/v<version>.*
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
# shellcheck source=script/with_build.sh
source "$ROOT_DIR/script/with_build.sh"
ROUNDS="${DEFI_PERF_ROUNDS:-5}"
NAVIGATIONS="${DEFI_PERF_NAVIGATIONS:-120}" # the daemon keeps the latest 120 samples per metric
WINDOWS=6

# Build both refs from clean worktrees before reserving the desktop.
if [[ "${1:-}" != --locked ]]; then
  base_ref="${1:-$(git describe --tags --abbrev=0 HEAD^)}"
  candidate_ref="${2:-HEAD}"
  run="$ROOT_DIR/dist/perf/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$run/out"
  builds='{}'
  labels=()
  for ref in "$base_ref" "$candidate_ref"; do
    label="$(git describe --tags --always "$ref")"
    source="$run/src/$label"
    git worktree add -q --detach "$source" "$ref"
    DEFI_STAGING_ROOT="$run/$label" "$ROOT_DIR/script/build_slot.sh" "$source/script/build_and_run.sh" --stage
    git worktree remove --force "$source"
    version="$(plutil -extract CFBundleShortVersionString raw -o - "$run/$label/Defi.app/Contents/Info.plist")"
    builds="$(jq --arg l "$label" --arg r "$ref" --arg c "$(git rev-parse "$ref^{commit}")" --arg v "$version" \
      '.[$l] = {ref: $r, commit: $c, version: $v}' <<<"$builds")"
    labels+=("$label")
  done
  [[ "${labels[0]}" != "${labels[1]}" ]] || { echo "Base and candidate are the same commit" >&2; exit 2; }
  rmdir "$run/src"

  fixture="$run/Fixture.app/Contents"
  mkdir -p "$fixture/MacOS"
  swiftc -O -swift-version 6 -parse-as-library Tests/Fixtures/PerformanceFixture.swift -o "$fixture/MacOS/PerformanceFixture"
  plutil -create xml1 "$fixture/Info.plist"
  plutil -insert CFBundleIdentifier -string com.qeude.defi.performancefixture "$fixture/Info.plist"
  plutil -insert CFBundleExecutable -string PerformanceFixture "$fixture/Info.plist"
  plutil -insert CFBundlePackageType -string APPL "$fixture/Info.plist"

  jq -n --argjson builds "$builds" --arg host "$(sysctl -n hw.model) macOS $(sw_vers -productVersion)" \
    --argjson rounds "$ROUNDS" --argjson navigations "$NAVIGATIONS" --argjson windows "$WINDOWS" \
    '{builds: $builds, host: $host, rounds: $rounds, navigations: $navigations, windows: $windows}' \
    > "$run/meta.json"
  script/dev.sh --build >/dev/null
  desk_build
  script/desktop_lock.sh --idle --retry "$ROOT_DIR/script/perf_release.sh" --locked "$run" "${labels[@]}"
  meta="$(jq --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {measured_at: $at}' "$run/meta.json")"
  printf '%s\n' "$meta" > "$run/meta.json"

  base="${labels[0]}" candidate="${labels[1]}"
  script/dev.sh perf-report "$run" "$base" "$candidate"
  base_version="$(jq -r --arg l "$base" '.builds[$l].version' "$run/results.json")"
  candidate_version="$(jq -r --arg l "$candidate" '.builds[$l].version' "$run/results.json")"
  if [[ "$candidate_version" != "$base_version" ]]; then
    mkdir -p perf/releases
    cp "$run/results.json" "perf/releases/v$candidate_version.json"
    cp "$run/report.md" "perf/releases/v$candidate_version.md"
    echo "Stored perf/releases/v$candidate_version.{json,md}; commit them with the release."
  fi
  echo "Report: $run/report.md"
  exit
fi

run="$2" base="$3" candidate="$4"
wait_for() { # wait_for SECONDS COMMAND...
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    ((SECONDS < deadline)) || return 1
    sleep 0.2
  done
}
windows() { "$DEFI_CLI" list-workspaces --json | jq '[.monitors[] | select(.focused).workspaces[] | select(.active).windowCount] | add'; }
settled() {
  local status
  status="$("$DEFI_CLI" status 2>/dev/null)" || return 1
  [[ "$status" == running* && "$status" == *axPending=false* &&
    "$status" == *focusPending=false* && "$status" == *animating=false* && "$status" == *"drift=0["* &&
    "$status" == *"settling=0 "* && "$(windows)" -eq "$WINDOWS" ]]
}
cpu_seconds() { # ps TIME is [[DD-]HH:]MM:SS.ss
  ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'
}

fixture=""
desk_open
# The fixture windows must be gone before the session is restored.
trap 'code=$?; [[ -z "$fixture" ]] || kill "$fixture" 2>/dev/null || true; desk_close "$code"' EXIT
CONFIG="$DESK_DIR/config.toml"
printf '[layout]\ndefault_column_width = 0.6\n\n[menu_bar]\nenabled = false\n' > "$CONFIG"

for round in $(seq 1 "$ROUNDS"); do
  # Rounds alternate which build goes first, so drift and warm caches hit both builds alike.
  order=("$base" "$candidate")
  ((round % 2)) || order=("$candidate" "$base")
  for label in "${order[@]}"; do
    [[ ! -e "$run/out/$label-$round.commands" ]] || continue # measured before someone came back
    echo "round $round/$ROUNDS: $label"
    desk_daemon "$run/$label/Defi.app" "$CONFIG"
    # The user's own windows stay on their workspaces: the fixtures open on an empty one.
    empty="$("$DEFI_CLI" list-workspaces --json | jq -r '[.monitors[] | select(.focused).workspaces[] | select(.windowCount == 0)][0].id')"
    "$DEFI_CLI" workspace "$empty" >/dev/null
    since="$(perl -MTime::HiRes=clock_gettime -e 'printf "%.3f", clock_gettime(8)')" # CLOCK_UPTIME_RAW, as Defi logs

    rm -f "$DESK_DIR/fixture.in"
    mkfifo "$DESK_DIR/fixture.in"
    "$run/Fixture.app/Contents/MacOS/PerformanceFixture" < "$DESK_DIR/fixture.in" > "$run/out/fixture.log" 2>&1 &
    fixture=$!
    exec 3> "$DESK_DIR/fixture.in"
    for i in $(seq 1 "$WINDOWS"); do
      printf '{"seq":%d,"command":"create","id":"w%d"}\n' "$i" "$i" >&3
    done
    wait_for 30 settled || { echo "$label did not settle with $WINDOWS fixture windows: $("$DEFI_CLI" status)" >&2; exit 1; }

    # Ordinary navigation: sweeps across the strip at a human pace; the first sweep may start at an edge.
    for n in $(seq 1 "$NAVIGATIONS"); do
      if (( (n - 1) / (WINDOWS - 1) % 2 == 0 )); then direction=right; else direction=left; fi
      "$DEFI_CLI" focus-column "$direction" >/dev/null
      sleep 0.25
    done
    wait_for 15 settled || echo "$label round $round did not settle; recording anyway" >&2
    "$DEFI_CLI" status > "$run/out/$label-$round.status"
    daemon="$(pgrep -u "$(id -u)" -x defi-daemon | head -1)"
    before="$(cpu_seconds "$daemon")"
    sleep 10
    printf '%s %s %s\n' "$before" "$(cpu_seconds "$daemon")" "$(ps -o rss= -p "$daemon" | tr -d ' ')" \
      > "$run/out/$label-$round.idle"

    # The fixture's last report carries its windowDidMove times; perf-report pairs them with command input times.
    printf '{"seq":%d,"command":"report"}\n' $((WINDOWS + 1)) >&3
    exec 3>&-
    wait "$fixture" 2>/dev/null || true
    tail -1 "$run/out/fixture.log" > "$run/out/$label-$round.fixture"
    # Other daemons and unit tests log here too, and can cut a line short: keep the commands that moved this fixture.
    cat ~/Library/Logs/Defi/Diagnostics/diagnostics*.jsonl |
      jq -Rc --argjson since "$since" --argjson pid "$fixture" '
        fromjson? | select(.uptimeSeconds? >= $since and .processID == $pid)' > "$run/out/commands"
    mv "$run/out/commands" "$run/out/$label-$round.commands"
    fixture=""
  done
done
