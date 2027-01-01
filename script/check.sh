#!/usr/bin/env bash
# Type-checks the app and its tests without generating code: the compile errors of a build in seconds.
# Usage: script/dev.sh check
# A module checks again only after a change in it or in one it imports; warnings are errors, as in a build.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
OUT="$ROOT/.build/check"
PRODUCTS="$ROOT/.build/debug"
mkdir -p "$OUT/modules" "$OUT/passed"
# Two checks at once would save each other's keys.
[[ -n "${DEFI_CHECK_LOCKED:-}" ]] || DEFI_CHECK_LOCKED=1 exec lockf -k "$OUT/lock" "$ROOT/script/check.sh"
# TOMLDecoder comes from a build.
[[ -e "$PRODUCTS/TOMLDecoder.swiftmodule" ]] || "$ROOT/script/build_slot.sh" swift build --target DefiConfig -q || exit 1
ln -sfn "$PRODUCTS/TOMLDecoder.swiftmodule" "$OUT/modules/TOMLDecoder.swiftmodule"

DEVELOPER="$(xcode-select -p)"
PLATFORM="$DEVELOPER/Platforms/MacOSX.platform/Developer"
FLAGS=(-swift-version 6 -target "$(uname -m)-apple-macos15.4" -sdk "$(xcrun --show-sdk-path)" -package-name swift_port
  -I "$OUT/modules" -enable-testing -DSWIFT_PACKAGE -DDEBUG -warnings-as-errors -parse-as-library
  -module-cache-path "$OUT/cache" -F "$PLATFORM/Library/Frameworks" -I "$PLATFORM/usr/lib"
  -plugin-path "$DEVELOPER/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins/testing")

# Each module after those it imports, as in Package.swift; the modules of a line do not import each other.
LEVELS=("DefiModel DefiPictureCapture" "DefiCore DefiConfig" "DefiRuntime DefiIPC DefiMacOS" "DefiUI DefiCLI DefiPictures" "DefiDaemon"
  "DefiModelTests DefiCoreTests DefiConfigTests DefiRuntimeTests DefiIPCTests DefiCLITests DefiMacOSTests DefiDaemonTests")
imports() { sources "$1" | xargs grep -hoE '^(@testable |package |public )*import Defi[A-Za-z]+' | grep -oE 'Defi[A-Za-z]+$' | sort -u; }

sources() { find Sources/"$1" Tests/"$1" -name '*.swift' 2>/dev/null; }
digest() { shasum -a 256 | cut -c1-64; }

interface() { # interface MODULE: what importing modules see of it, bodies left out
  swiftc "${FLAGS[@]}" -module-name "$1" -wmo -emit-module -emit-module-path "$OUT/modules/$1.swiftmodule" \
    -Xfrontend -experimental-skip-non-inlinable-function-bodies-without-types $(sources "$1") > "$OUT/$1.log" 2>&1
}
typecheck() {
  swiftc "${FLAGS[@]}" -module-name "$1" -typecheck -enable-batch-mode -j "$(sysctl -n hw.ncpu)" $(sources "$1") > "$OUT/$1.log" 2>&1
}

# Interfaces seen by an importer, those its own imports bring in included.
imported() {
  local seen=" " queue="$1" module next
  while [[ -n "$queue" ]]; do
    next=""
    for module in $queue; do
      for module in $(cat "$OUT/$module.imports"); do
        [[ "$seen" == *" $module "* ]] || { seen+="$module "; next+=" $module"; }
      done
    done
    queue="$next"
  done
  echo "$seen"
}

# The key of a module covers its files, the interfaces it imports, this script and the toolchain, so an edit inside a
# function leaves the other modules alone.
toolchain="$( { cat "$0"; swiftc --version 2>/dev/null; sw_vers -buildVersion; } | digest)"
checks=() failed=0
for level in "${LEVELS[@]}"; do
  running=()
  for module in $level; do
    imports "$module" > "$OUT/$module.imports"
    { echo "$toolchain"; for used in $(imported "$module"); do cat "$OUT/modules/$used.swiftmodule"; done
      sources "$module" | sort | xargs shasum -a 256; } | digest > "$OUT/$module.key"
    ! cmp -s "$OUT/$module.key" "$OUT/passed/$module" || continue
    checks+=("$module")
    [[ "$module" == *Tests ]] || { interface "$module" & running+=("$!:$module"); }
  done
  for job in ${running[@]+"${running[@]}"}; do
    wait "${job%%:*}" || { failed=1; cat "$OUT/${job#*:}.log"; }
  done
  [[ "$failed" -eq 0 ]] || exit 1
done
running=()
for module in ${checks[@]+"${checks[@]}"}; do typecheck "$module" & running+=("$!:$module"); done
for job in ${running[@]+"${running[@]}"}; do
  module="${job#*:}"
  if wait "${job%%:*}"; then
    cp "$OUT/$module.key" "$OUT/passed/$module"
  else
    failed=1
    cat "$OUT/$module.log"
    # What imports a broken module mostly repeats its errors.
    [[ "$module" == *Tests ]] || { pkill -P $$; break; }
  fi
done
[[ "$failed" -ne 0 ]] || echo "ok: ${#checks[@]} modules checked"
exit "$failed"
