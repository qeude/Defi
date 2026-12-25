#!/usr/bin/env bash
# Runs DesktopE2ETests on this Mac while nobody uses it, with the installed Defi stopped, then restores the session.
# Usage: script/test_desktop.sh [DesktopE2ETests[/testName]]   or --build-tests, which only builds
# A Mac with one display gets a virtual second one; DEFI_SECOND_DISPLAY=0 leaves it out.
# DEFI_TEST_PRODUCTS=DIR runs the products script/prove.sh laid out.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
# shellcheck source=script/with_build.sh
source "$ROOT_DIR/script/with_build.sh"
export DEFI_SECOND_DISPLAY="${DEFI_SECOND_DISPLAY:-auto}"
PRODUCTS="${DEFI_TEST_PRODUCTS:-$ROOT_DIR/.build/desktop-fixtures}"
[[ "$PRODUCTS" == /* ]] || PRODUCTS="$ROOT_DIR/$PRODUCTS"
FIXTURE_BINARY="$PRODUCTS/DefiDesktopFocusFixture"

# Build before stopping the app or reserving the desktop.
if [[ "${1:-}" != "--run-built-tests" ]]; then
  "$ROOT_DIR/script/build_slot.sh" swift build --build-tests
  mkdir -p "$(dirname "$FIXTURE_BINARY")"
  swiftc -swift-version 6 -parse-as-library "$ROOT_DIR/Tests/Fixtures/DesktopFocusFixture.swift" -o "$FIXTURE_BINARY"
  desk_build
  [[ "${1:-}" != "--build-tests" ]] || exit 0
  exec "$ROOT_DIR/script/desktop_lock.sh" --idle --retry "$ROOT_DIR/script/test_desktop.sh" --run-built-tests "$@"
fi
shift
[[ -x "$FIXTURE_BINARY" ]] || { echo "Desktop fixture missing; run test_desktop.sh --build-tests first" >&2; exit 2; }
export DEFI_DESKTOP_FIXTURE_BINARY="$FIXTURE_BINARY"
if ! "$ROOT_DIR/script/desktop_lock.sh" --check; then
  echo "--run-built-tests requires a desktop reservation" >&2
  exit 2
fi
FILTER="${1:-DesktopE2ETests}"
[[ "$FILTER" == DesktopE2ETests* ]] || { echo "Filter must start with DesktopE2ETests" >&2; exit 2; }

# xctest directly: swift test also starts every other test bundle.
if [[ -z "${DEFI_TEST_PRODUCTS:-}" ]]; then
  PRODUCTS="$ROOT_DIR/.build/debug"
  # A pattern such as DesktopE2ETests/(testA|testB)$ becomes the exact names xctest takes.
  FILTER="$(sed -nE "s#^ +func (test[A-Za-z0-9_]+)\(.*#DesktopE2ETests/\1#p" Tests/DefiMacOSTests/DesktopE2ETests.swift |
    grep -E "^$FILTER" | sort | paste -sd, - || true)"
  [[ -n "$FILTER" ]] || { echo "No test matched ${1:-}" >&2; exit 1; }
fi

desk_open
developer="$(xcode-select -p)"
platform="$developer/Platforms/MacOSX.platform/Developer"
output="$(mktemp)"
code=0
env DEFI_E2E=1 DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks:$platform/Library/PrivateFrameworks" \
  DYLD_LIBRARY_PATH="$platform/usr/lib" "$developer/usr/bin/xctest" -XCTest "DefiMacOSTests.${FILTER//,/,DefiMacOSTests.}" \
  "$PRODUCTS/DefiMacOSTests.xctest" 2>&1 | tee "$output" || code=$?
# xctest passes a filter that matches nothing.
! grep -aq "Executed 0 tests" "$output" || { echo "No test matched $FILTER" >&2; code=1; }
rm -f "$output"
exit "$code"
