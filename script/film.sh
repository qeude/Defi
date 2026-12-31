#!/usr/bin/env bash
# Films a before/after: the same steps on a base commit and on this checkout, on this Mac while nobody uses it.
# Usage: script/dev.sh film [--base REV] [--config FILE] [--windows N] STEPS
#   STEPS is a bash file or a string, such as 'key mod-right; sleep 1.5; key mod-r; sleep 1.5'. It can call:
#     key mod-shift-left       a real key press; mod is Control-Option, the default
#     drag X Y X2 Y2 [mod]     a real drag, click X Y and doubleclick X Y, in fractions of the display from 0 to 1
#     scroll 6 80 mod          turns the wheel 6 notches to the right (-6: left), 80 ms apart, with mod held
#     defi COMMAND...          the filmed build's CLI
#     app NAME FILE...         another real app, in an instance of its own
#     mark TEXT                a caption for what key, drag and click do not say
#   Leave about 1.5 s after each step: people watch it.
# The film opens N TextEdit windows (3) named A, B, C on an empty workspace, as columns, A focused. FILE is TOML added
# to the scratch config; the base film then comes from the cache while the base commit and the steps stay the same.
# Writes before-after.mp4, and sheet-N.png with the frames of each motion to look at, in dist/prove/<run>/.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "${1:-}" != __sides ]]; then
  [[ "${1:---help}" != --help ]] || { sed -n "3,19s/^# \{0,1\}//p" "$0"; exit 2; }
  exec "$ROOT/script/prove.sh" --film "$@"
fi

# __sides OUT BASE_APP HEAD_APP CACHED_BASE: both films, under the reservation prove.sh holds.
OUT="$2" BASE_APP="$3" HEAD_APP="$4" CACHED="$5"
# shellcheck source=script/with_build.sh
source "$ROOT/script/with_build.sh"
DEV="$("$ROOT/script/dev.sh" --build)"
export DEV DEFI_FILM_PIDS=/dev/null DEFI_FILM_EVENTS=/dev/null
RECORDER=""

key() { "$DEV" film-kit key "$@"; }
drag() { "$DEV" film-kit drag "$@"; }
click() { "$DEV" film-kit click "$@"; }
doubleclick() { "$DEV" film-kit doubleclick "$@"; }
scroll() { "$DEV" film-kit scroll "$@"; }
mark() { "$DEV" film-kit mark "$*"; }
defi() { "$DEFI_CLI" "$@"; }
settle() { # wait-idle also waits seconds for the owner of windows that have none
  local status
  for _ in {1..100}; do
    status="$("$DEFI_CLI" status)"
    [[ "$status" != *axPending=false* || "$status" != *focusPending=false* || "$status" != *animating=false* ||
      "$status" != *settling=0* ]] || return 0
    sleep 0.05
  done
}
window_count() { "$DEFI_CLI" list-workspaces --json | jq '[.monitors[].workspaces[].windows[]] | length'; }
app() { # app NAME FILE...: opens each file in a new instance, and waits for its windows to land
  local before pid name="$1" count
  shift
  count=$(($(window_count) + $#))
  before=" $(pgrep -x "$name" | xargs || true) "
  open -n -F -a "$name" "$@" --args -ApplePersistenceIgnoreState YES
  for _ in {1..100}; do
    for pid in $(pgrep -x "$name"); do
      [[ "$before" == *" $pid "* ]] || grep -qx "$pid" "$DEFI_FILM_PIDS" || echo "$pid" >> "$DEFI_FILM_PIDS"
    done
    [[ "$(window_count)" -lt "$count" ]] || { settle; return; }
    sleep 0.1
  done
  echo "$name did not show $# windows" >&2
  return 1
}
close_apps() {
  local pid
  [[ -z "$RECORDER" ]] || kill "$RECORDER" 2>/dev/null || true
  RECORDER=""
  for pid in $(cat "$DEFI_FILM_PIDS" 2>/dev/null); do kill "$pid" 2>/dev/null || true; done
}

film() { # film SIDE APP
  local dir="$OUT/$1" n files=() file letters=(A B C D E F G H) workspace
  mkdir -p "$dir"
  DEFI_FILM_PIDS="$DESK_DIR/$1.pids" DEFI_FILM_EVENTS="$dir/events.tsv"
  : > "$DEFI_FILM_PIDS"; : > "$DEFI_FILM_EVENTS"
  desk_daemon "$2" "$DESK_DIR/config.toml"
  workspace="$(defi list-workspaces --json | jq -r '[.monitors[] | select(.focused).workspaces[] | select(.windowCount == 0)][0].id')"
  defi workspace "$workspace"
  for ((n = 0; n < ${DEFI_FILM_WINDOWS:-3}; n++)); do
    printf '{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica-Bold;}{\\colortbl;\\red255\\green90\\blue80;\\red60\\green200\\blue110;\\red90\\green150\\blue255;}\\f0\\fs500\\cf%s %s}' "$((n % 3 + 1))" "${letters[n]}" > "$DESK_DIR/${letters[n]}.rtf"
    files+=("$DESK_DIR/${letters[n]}.rtf")
  done
  # One at a time, so the columns keep the order of the letters.
  for file in ${files[@]+"${files[@]}"}; do app TextEdit "$file"; done
  # The overlay has no window pictures before the strip scrolls once.
  defi focus-column last; settle
  defi focus-column first; settle
  mkfifo "$DESK_DIR/$1.stdin"
  "$DEV" film-kit record "$dir/film.mov" < "$DESK_DIR/$1.stdin" > "$dir/record.log" 2>&1 & RECORDER=$!
  exec 9> "$DESK_DIR/$1.stdin"
  until grep -q ready "$dir/record.log"; do
    kill -0 "$RECORDER" 2>/dev/null || { cat "$dir/record.log" >&2; return 1; }
    sleep 0.05
  done
  sleep 0.8
  "$DEV" film-kit begin
  # A shell of its own, so set -e stops the film at the step that failed.
  ( exec 9>&-; set -e; source "$OUT/steps.sh" )
  sleep 0.5
  "$DEV" film-kit end
  exec 9>&-
  wait "$RECORDER"
  RECORDER=""
  close_apps
  touch "$dir/done"
}

desk_open
trap 'code=$?; close_apps; desk_close "$code"' EXIT
{ cat "$OUT/extra.toml"
  grep -q '^ *\[ *menu_bar *\]' "$OUT/extra.toml" || printf '\n[menu_bar]\nenabled = false\n'
  grep -q '^ *\[ *decorations *\. *borders *\]' "$OUT/extra.toml" || printf '\n[decorations.borders]\ncapture_enabled = true\n'; } > "$DESK_DIR/config.toml"
if [[ -e "$OUT/base/done" ]]; then : # filmed before an interruption
elif [[ -e "$CACHED/done" ]]; then cp -R "$CACHED/." "$OUT/base/"; else film base "$BASE_APP"; fi
film head "$HEAD_APP"
