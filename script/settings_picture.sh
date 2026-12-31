#!/usr/bin/env bash
# Draws a page of Defi's Settings into a PNG, off screen, from this checkout's real views.
#   settings_picture.sh PAGE OUT.png [--dark] [--height POINTS] [--config FILE] [--search QUERY]
# --search opens the first setting it finds, and with it the subpage that holds the setting.
# The --dark sidebar keeps black labels: its glass needs a real window. Judge the page beside it.
# Pages: general columns spacing workspaces appRules appearance overview menuBar shortcuts input about
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ $# -ge 2 ]] || { sed -n '3p;6p' "$0" | sed 's/^# *//' >&2; exit 2; }
absolute() { case "$1" in /*) echo "$1" ;; *) echo "$PWD/$1" ;; esac; }
export DEFI_SETTINGS_PAGE="$1" DEFI_SETTINGS_PICTURE
DEFI_SETTINGS_PICTURE="$(absolute "$2")"
shift 2
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dark) export DEFI_SETTINGS_DARK=1 ;;
    --height) export DEFI_SETTINGS_HEIGHT="$2"; shift ;;
    --search) export DEFI_SETTINGS_SEARCH="$2"; shift ;;
    --config) DEFI_SETTINGS_CONFIG="$(absolute "$2")"; export DEFI_SETTINGS_CONFIG; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
mkdir -p "$(dirname "$DEFI_SETTINGS_PICTURE")"
rm -f "$DEFI_SETTINGS_PICTURE"
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
cd "$ROOT"
DEFI_E2E=0 "$ROOT/script/dev.sh" test --disable-xctest --filter SettingsPictureTests > "$log" 2>&1 && [[ -s "$DEFI_SETTINGS_PICTURE" ]] \
  || { grep -E 'error:|recorded an issue|No page' "$log" >&2 || tail -n 25 "$log" >&2; exit 1; }
echo "$DEFI_SETTINGS_PICTURE"
