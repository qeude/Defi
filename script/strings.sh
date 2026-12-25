#!/usr/bin/env bash
# Syncs Support/Localizable.xcstrings with the strings the compiler extracts from Sources.
# Usage: script/strings.sh [--check [DIR]]; --check fails when the catalog is out of date. DIR holds the
# .stringsdata of a finished build, which CI passes to skip the build here.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CATALOG="$ROOT/Support/Localizable.xcstrings"
mode="${1:-sync}"
[[ "$mode" == sync || "$mode" == --check ]] || { echo "usage: $0 [--check [DIR]]" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
extracted="${2:-}"
if [[ -z "$extracted" ]]; then
  # Every compiled file writes its strings and an unchanged one keeps those of its last compile, so both
  # directories live and go together.
  kept="$ROOT/.build/strings-sync"
  extracted="$kept/strings"
  [[ -d "$extracted" ]] || rm -rf "$kept"
  mkdir -p "$extracted"
  swift build -q --package-path "$ROOT" --target DefiDaemon --scratch-path "$kept/build" \
    --disable-index-store -Xswiftc -gnone -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$extracted"
fi

# A build of the tests extracts their strings too, and a reused one keeps those of deleted files.
stringsdata=()
while read -r source; do
  file="$extracted/$(basename "$source" .swift).stringsdata"
  [[ ! -f "$file" ]] || stringsdata+=("$file")
done < <(find "$ROOT/Sources" -name "*.swift")
[[ ${#stringsdata[@]} -gt 0 ]] || { echo "no .stringsdata in $extracted" >&2; exit 1; }

# xcstringstool matches the catalog's file name to the table name.
target="$CATALOG"
if [[ "$mode" == --check ]]; then
  target="$work/Localizable.xcstrings"
  cp "$CATALOG" "$target"
fi
xcrun xcstringstool sync "$target" --stringsdata "${stringsdata[@]}"

if [[ "$mode" == --check ]] && ! cmp -s "$CATALOG" "$target"; then
  diff -u "$CATALOG" "$target" | head -60 >&2 || true
  echo "Support/Localizable.xcstrings is out of date; run script/dev.sh strings and commit it." >&2
  exit 1
fi
