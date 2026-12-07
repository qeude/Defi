#!/usr/bin/env bash
# Runs DesktopE2ETests in a windowless Tart VM, leaving the user's desktop untouched.
# Usage: script/test_vm.sh [DesktopE2ETests[/testName]]
# DEFI_VM_SECOND_DISPLAY=1 adds a virtual display to the guest. The VM always stops afterwards to free its memory.
# DEFI_VM_PRODUCTS=DIR runs prebuilt products instead of building (script/prove.sh lays them out);
# DEFI_VM_RUNNING=1 reuses a guest booted under a lock this shell's parent already holds.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
# shellcheck source=script/vm.sh
source "$ROOT_DIR/script/vm.sh"
FILTER="${1:-DesktopE2ETests}"
[[ "$FILTER" == DesktopE2ETests* ]] || { echo "Filter must start with DesktopE2ETests" >&2; exit 2; }
DEBUG="${DEFI_VM_PRODUCTS:-.build/debug}"
FIXTURES="${DEFI_VM_PRODUCTS:-.build/desktop-fixtures}"

# Build before queueing. Concurrent runs would share one guest desktop, and one could stop the VM under another.
if [[ -z "${DEFI_VM_LOCKED:-}" && -n "${DEFI_VM_PRODUCTS:-}" ]]; then
  vm_lock "$ROOT_DIR/script/test_vm.sh" "$@"
elif [[ -z "${DEFI_VM_LOCKED:-}" ]]; then
  ./script/test_desktop.sh --build-tests
  swiftc -swift-version 6 -parse-as-library Tests/Fixtures/ClampFixture.swift -o .build/desktop-fixtures/ClampFixture
  if [[ "${DEFI_VM_SECOND_DISPLAY:-0}" == 1 ]]; then
    clang -fobjc-arc -w -framework Foundation -framework AppKit -framework CoreGraphics \
      Tests/Fixtures/VirtualDisplayFixture.m -o .build/desktop-fixtures/DefiVirtualDisplay
  fi
  vm_lock "$ROOT_DIR/script/test_vm.sh" "$@"
fi

[[ "${DEFI_VM_RUNNING:-0}" == 1 ]] || vm_start

vm 'rm -rf ~/defi-e2e; mkdir -p ~/defi-e2e'
COPYFILE_DISABLE=1 tar -C "$DEBUG" -cf - DefiMacOSTests.xctest $(cd "$DEBUG" && ls -d ./*.bundle 2>/dev/null) | vm 'tar -C ~/defi-e2e -xf -'
vm 'cat > ~/defi-e2e/fixture && chmod +x ~/defi-e2e/fixture' < "$FIXTURES/DefiDesktopFocusFixture"
# The daemon lane runs the real daemon beside its resource bundles; a rewritten inode keeps a stale signature.
for tool in "$DEBUG/defi-daemon" "$FIXTURES/ClampFixture"; do
  vm "rm -f ~/defi-e2e/${tool##*/} && cat > ~/defi-e2e/${tool##*/} && chmod +x ~/defi-e2e/${tool##*/}" < "$tool"
done
if [[ "${DEFI_VM_SECOND_DISPLAY:-0}" == 1 ]] && ! vm 'pgrep -f defi-e2e/DefiVirtualDisplay >/dev/null'; then
  vm 'cat > ~/defi-e2e/DefiVirtualDisplay && chmod +x ~/defi-e2e/DefiVirtualDisplay' < "$FIXTURES/DefiVirtualDisplay"
  vm 'sudo -n launchctl asuser 501 sudo -n -u admin nohup ~/defi-e2e/DefiVirtualDisplay >/dev/null 2>&1 & sleep 4'
fi
vm 'cat > ~/defi-e2e/run.sh && chmod +x ~/defi-e2e/run.sh' <<'GUEST'
#!/bin/sh
X="/Volumes/My Shared Files/xcode/Contents/Developer"
P="$X/Platforms/MacOSX.platform/Developer"
cd ~/defi-e2e
exec /usr/bin/env DEVELOPER_DIR="$X" DEFI_E2E=1 DEFI_DESKTOP_FIXTURE_BINARY="$HOME/defi-e2e/fixture" \
  DEFI_E2E_DAEMON_BINARY="$HOME/defi-e2e/defi-daemon" DEFI_E2E_CLAMP_FIXTURE_BINARY="$HOME/defi-e2e/ClampFixture" \
  DEFI_E2E_FIXTURE_DISCOVERY_SECONDS=20 DEFI_E2E_NOTIFICATIONS=1 \
  DYLD_FRAMEWORK_PATH="$P/Library/Frameworks:$P/Library/PrivateFrameworks" \
  DYLD_LIBRARY_PATH="$P/usr/lib:$X/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx" \
  "$X/usr/bin/xctest" -XCTest "DefiMacOSTests.${1//,/,DefiMacOSTests.}" "$HOME/defi-e2e/DefiMacOSTests.xctest"
GUEST

# A daemon installed for manual checks would fight the tests' frame writes.
vm '[ ! -x ~/Applications/Defi.app/Contents/MacOS/defi ] || ~/Applications/Defi.app/Contents/MacOS/defi service stop >/dev/null 2>&1; pkill -x defi-daemon; for a in TextEdit Calculator Notes "System Settings"; do pkill -x "$a"; done; true'
# The first AppKit launch after boot is slow; warm it so the first test does not pay for a cold cache.
vm 'sudo -n launchctl asuser 501 sudo -n -u admin sh -c "sleep 3 | ~/defi-e2e/fixture warmup >/dev/null 2>&1"' || true
echo "VM lane: $(vm csrutil status) A pass here does not certify SIP-enabled behavior; use verify.sh desktop for that."
# launchctl asuser places the tests in the guest's GUI session; the image already grants its SSH path TCC access.
output="$(mktemp)"
vm "sudo -n launchctl asuser 501 sudo -n -u admin ~/defi-e2e/run.sh '$FILTER'" 2>&1 | tee "$output"
# xctest passes a filter that matches nothing.
summary="$(grep -a "Executed" "$output" | tail -1 || true)"
rm -f "$output"
[[ "$summary" != *"Executed 0 tests"* ]] || { echo "No test matched $FILTER" >&2; exit 1; }
