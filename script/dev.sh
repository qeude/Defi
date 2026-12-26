#!/usr/bin/env bash
# Defi's developer CLI. Usage: script/dev.sh COMMAND [ARGS...]; without a command, lists them.
# A command is a built-in below, a Swift tool in script/tools/NAME, or a script script/NAME.sh,
# with dashes for underscores. `script/dev.sh --build` builds the Swift tools and prints their binary.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/script/tools"
command="${1:-help}"
[[ $# -gt 0 ]] && shift
script="$ROOT/script/${command//-/_}.sh"

build_tools() {
  # set -e does not apply inside $(build_tools), so chain the build to the path. It takes no build slot:
  # scripts call it while they hold the desktop.
  swift build -c release --package-path "$TOOLS" -q >&2 && echo "$TOOLS/.build/release/defi-dev"
}

case "$command" in
  build) cd "$ROOT" && exec "$ROOT/script/build_slot.sh" swift build "$@" ;;
  # Desktop tests skip themselves unless DEFI_E2E=1; this never touches the desktop.
  test)
    cd "$ROOT"
    [[ " $* " != *" --skip-build "* ]] || exec swift test "$@"
    exec "$ROOT/script/build_slot.sh" swift test "$@" ;;
  run) exec "$ROOT/script/build_and_run.sh" "$@" ;;
  # Build, sign, install to ~/Applications, and check the installed daemon starts.
  install) exec "$ROOT/script/build_and_run.sh" --verify "$@" ;;
  verify) [[ $# -gt 0 ]] || set -- local; exec "$ROOT/script/verify.sh" "$@" ;;
  verify-desktop) exec "$ROOT/script/verify.sh" full --filter "${1:-DesktopE2ETests}" "${@:2}" ;;
  verify-status) exec "$ROOT/script/verify.sh" status "$@" ;;
  strings) exec "$ROOT/script/build_slot.sh" "$script" "$@" ;;
  --build) build_tools ;;
  help | -h | --help)
    echo "usage: script/dev.sh COMMAND [ARGS...]"
    echo "built-in: build test run install verify verify-desktop verify-status"
    echo "swift tools: $(cd "$TOOLS" && ls -d */ | tr -d / | grep -vx defi-dev | tr _ - | xargs)"
    echo "scripts: $(cd "$ROOT/script" && ls *.sh | sed 's/\.sh$//' | grep -vx 'dev\|install' | tr _ - | xargs)" ;;
  *)
    if [[ -d "$TOOLS/${command//-/_}" ]]; then
      binary="$(build_tools)"
      exec "$binary" "$command" "$@"
    fi
    [[ "$command" != dev && -x "$script" ]] || { echo "unknown command: $command (script/dev.sh lists them)" >&2; exit 2; }
    exec "$script" "$@" ;;
esac
