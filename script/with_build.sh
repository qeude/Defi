#!/usr/bin/env bash
# Runs a command on this Mac with a staged build as the only daemon, then restores the session.
# Usage: script/dev.sh with-build [--wait] [--config FILE] BUNDLE COMMAND...
#   COMMAND finds the build's CLI in $DEFI_CLI. DEFI_SECOND_DISPLAY=1 adds a virtual display,
#   auto only when the Mac has a single one.
# The build runs with a scratch config: the installed app and the user's config stay untouched, and macOS
# applies the installed app's permissions because the signature is the same.
# glitch.sh, perf_release.sh, prove.sh and test_desktop.sh source it for the desk_* functions.
DESK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DESK_DIR="" DESK_DISPLAY="" DESK_VERSION="" DESK_OPEN=""
# macOS asks to allow direct screen capture once a month for each app path: every build runs from this one.
DESK_APP="$HOME/Library/Caches/Defi/bench/Defi.app"
DESK_STORE="${DEFI_STATE_DIR:-$HOME/Library/Application Support/Defi}/workspace-topology.json"
DESK_DISPLAY_BINARY="$DESK_ROOT/.build/desktop-fixtures/DefiVirtualDisplay"

# desk_build: what desk_open needs, built before the desktop is reserved.
desk_build() {
  [[ "${DEFI_SECOND_DISPLAY:-0}" != 0 ]] || return 0
  mkdir -p "$(dirname "$DESK_DISPLAY_BINARY")"
  clang -fobjc-arc -w -framework Foundation -framework AppKit -framework CoreGraphics \
    "$DESK_ROOT/Tests/Fixtures/VirtualDisplayFixture.m" -o "$DESK_DISPLAY_BINARY"
}

# desk_open: checkpoint the session and stop the installed daemon, if it runs; desk_close runs when the script exits.
desk_open() {
  DESK_DIR="$(mktemp -d)"
  trap desk_close EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  DESK_VERSION="$(defaults read com.qeude.defi lastLaunchedVersion 2>/dev/null || true)"
  if [[ "$("$DESK_ROOT/script/desktop_session.sh" daemons)" -gt 0 ]]; then
    "$DESK_ROOT/script/desktop_session.sh" checkpoint "$DESK_DIR/session" || return 1
  elif [[ -e "$DESK_STORE" ]]; then
    cp "$DESK_STORE" "$DESK_DIR/store.json" || return 1
  fi
  DESK_OPEN=1
  if [[ "${DEFI_SECOND_DISPLAY:-0}" != 0 ]]; then
    "$DESK_DISPLAY_BINARY" "$DEFI_SECOND_DISPLAY" > "$DESK_DIR/display" & DESK_DISPLAY=$!
    until [[ -s "$DESK_DIR/display" ]]; do
      kill -0 "$DESK_DISPLAY" 2>/dev/null || [[ -s "$DESK_DIR/display" ]] || { echo "The virtual display did not start" >&2; return 1; }
      sleep 0.05
    done
    [[ "$(cat "$DESK_DIR/display")" == ready ]] || DESK_DISPLAY=""
  fi
}

desk_stop() {
  local bundle quiet=0
  for _ in {1..50}; do
    bundle="$(ps -o comm= -p "$(pgrep -u "$(id -u)" -x defi-daemon | head -1)" 2>/dev/null)" || bundle=""
    # macOS's menu bar relaunches an app that quits a second after its launch: wait until it stays gone.
    if [[ -z "$bundle" ]]; then
      (( ++quiet < 3 )) || return 0
    else
      quiet=0
      "${bundle%/defi-daemon}/defi" service stop >/dev/null 2>&1 || true
    fi
    sleep 0.1
  done
  echo "The running daemon did not stop: $bundle" >&2
  return 1
}

# desk_daemon BUNDLE [CONFIG]: BUNDLE's daemon replaces the running one, ready for commands.
desk_daemon() {
  local bundle="$1" config="${2:-$DESK_DIR/config.toml}" status
  export DEFI_CLI="$DESK_APP/Contents/MacOS/defi"
  [[ -e "$config" ]] || printf '[menu_bar]\nenabled = false\n' > "$config"
  "$DESK_ROOT/script/check_signing.sh" "$HOME/Applications/Defi.app" "$bundle" >/dev/null 2>&1 ||
    { echo "$bundle is not signed like the installed app: stage it with the same identity" >&2; return 1; }
  desk_stop || return 1
  rm -rf "$DESK_APP"
  mkdir -p "$(dirname "$DESK_APP")"
  cp -cR "$bundle" "$DESK_APP"
  # A build newer than the last launched one opens its support panel over the windows.
  defaults write com.qeude.defi lastLaunchedVersion -string \
    "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")"
  for _ in {1..100}; do
    # LaunchServices can refuse an open (-600) just after the previous daemon quits.
    pgrep -u "$(id -u)" -x defi-daemon >/dev/null || open "$DESK_APP" --args --config "$config" 2>/dev/null || true
    status="$("$DEFI_CLI" status 2>/dev/null)" || status=""
    [[ "$status" != running* || "$status" == *"monitors=0["* || "$status" != *accessibility=granted* ]] || return 0
    sleep 0.1
  done
  echo "$bundle did not start with Accessibility: ${status:0:80}" >&2
  return 1
}

desk_close() { # desk_close [CODE]
  local code="${1:-$?}"
  trap - EXIT
  # The session comes back even when a second signal arrives. A handler, not '': children inherit ignored
  # signals, and desktop_session.sh ends its watchdogs with TERM.
  trap : INT TERM
  # A failed checkpoint has already started the installed daemon again.
  [[ -n "$DESK_OPEN" || -e "$DESK_DIR/session/ready" ]] || exit "$code"
  desk_stop || true
  if [[ -n "$DESK_VERSION" ]]; then defaults write com.qeude.defi lastLaunchedVersion -string "$DESK_VERSION"
  else defaults delete com.qeude.defi lastLaunchedVersion 2>/dev/null || true; fi
  if [[ -n "$DESK_DISPLAY" ]]; then
    kill "$DESK_DISPLAY" 2>/dev/null || true
    wait "$DESK_DISPLAY" 2>/dev/null || true
  fi
  # Opening com.qeude.defi by identifier must never find the staged copy.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$DESK_APP" 2>/dev/null || true
  rm -rf "$DESK_APP"
  if [[ ! -e "$DESK_DIR/session/ready" ]]; then # Defi was not running: only its saved layout to put back
    if [[ -e "$DESK_DIR/store.json" ]]; then cp "$DESK_DIR/store.json" "$DESK_STORE"; else rm -f "$DESK_STORE"; fi
    rm -rf "$DESK_DIR"
  elif DEFI_CLI="" "$DESK_ROOT/script/desktop_session.sh" restore "$DESK_DIR/session"; then
    rm -rf "$DESK_DIR"
  else
    echo "Session not restored; its checkpoint is $DESK_DIR/session" >&2
    [[ "$code" -ne 0 ]] || code=1
  fi
  exit "$code"
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
set -euo pipefail
usage() { sed -n '3,5p' "$0" | sed 's/^# //' >&2; exit 2; }
if [[ "${1:-}" == --locked ]]; then
  shift
  desk_open
  desk_daemon "$1" "$2"
  shift 2
  "$@"
  exit
fi
wait=() config=""
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --wait) wait=(--wait); shift ;;
    --config) [[ $# -gt 1 ]] || usage; config="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    *) usage ;;
  esac
done
[[ $# -gt 1 && -d "$1" ]] || usage
desk_build
exec "$DESK_ROOT/script/desktop_lock.sh" --idle ${wait[@]+"${wait[@]}"} "$0" --locked "$1" "$config" "${@:2}"
