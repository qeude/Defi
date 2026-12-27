#!/usr/bin/env bash
# Runs the pinned Blood compiler in blood/, downloading it once. Usage: script/blood.sh [BLOOD ARGS...], e.g. check
# DEFI_BLOOD_HOME=DIR uses the toolchain in DIR instead.
set -euo pipefail
VERSION=0.0.23
SHA256=f211878a859e2c230a952092a10b07979783afc18d68ab321f4ea927c3e34355
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOME_DIR="${DEFI_BLOOD_HOME:-$HOME/Library/Caches/defi-dev/blood-$VERSION}"
[[ "$HOME_DIR" == /* ]] || HOME_DIR="$PWD/$HOME_DIR"
if [[ ! -x "$HOME_DIR/blood" ]]; then
  # A download goes to the folder itself: moved into one that exists, it would land a level too deep.
  if [[ -d "$HOME_DIR" ]] && ! rmdir "$HOME_DIR" 2> /dev/null; then echo "$HOME_DIR holds no Blood toolchain: remove it" >&2; exit 1; fi
  mkdir -p "$(dirname "$HOME_DIR")"
  part="$(mktemp -d "$HOME_DIR.XXXXXX")"
  trap 'rm -rf "$part"' EXIT
  curl -fsSL --proto '=https' --retry 3 -o "$part/blood.tar.gz" \
    "https://github.com/anomalyco/blood/releases/download/v$VERSION/blood-$VERSION-macos-arm64.tar.gz"
  echo "$SHA256  $part/blood.tar.gz" | shasum -a 256 --check --status || { echo "Blood $VERSION: wrong checksum" >&2; exit 1; }
  tar -xzf "$part/blood.tar.gz" -C "$part"
  rm "$part/blood.tar.gz"
  # Another run may have put it there meanwhile.
  [[ -x "$HOME_DIR/blood" ]] || mv "$(dirname "$(find "$part" -maxdepth 3 -type f -name blood -perm -u+x | head -1)")" "$HOME_DIR"
  rm -rf "$part"
  trap - EXIT
fi
[[ "${1:-}" != --home ]] || { echo "$HOME_DIR"; exit 0; }
cd "$ROOT/blood"
export MACOSX_DEPLOYMENT_TARGET=15.4
# The packages of package.lock; a few milliseconds once they are there.
"$HOME_DIR/blood" pkg fetch > /dev/null
exec "$HOME_DIR/blood" "$@"
