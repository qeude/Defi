#!/usr/bin/env bash
# Syncs Support/Localizable.xcstrings with the strings the compiler extracts from Sources.
# Usage: script/strings.sh [--check]; --check fails when the catalog is out of date.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CATALOG="$ROOT/Support/Localizable.xcstrings"
mode="${1:-sync}"
[[ "$mode" == sync || "$mode" == --check ]] || { echo "usage: $0 [--check]" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# A fresh scratch path makes every file compile, so every file emits its strings.
swift build -q --package-path "$ROOT" --product defi-daemon --scratch-path "$work/build" \
  -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$work/strings"

# xcstringstool matches the catalog's file name to the table name.
target="$CATALOG"
if [[ "$mode" == --check ]]; then
  target="$work/Localizable.xcstrings"
  cp "$CATALOG" "$target"
fi
xcrun xcstringstool sync "$target" --stringsdata "$work"/strings/*.stringsdata

if [[ "$mode" == --check ]] && ! cmp -s "$CATALOG" "$target"; then
  diff -u "$CATALOG" "$target" | head -60 >&2 || true
  echo "Support/Localizable.xcstrings is out of date; run script/dev.sh strings and commit it." >&2
  exit 1
fi
