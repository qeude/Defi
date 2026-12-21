#!/usr/bin/env bash
# Runs the glitch bench (script/tools/glitch_bench) in the defi-e2e VM for one or more staged bundles, leaving the user's desktop alone.
# Usage: script/glitch_vm.sh OUT LABEL=BUNDLE... [-- BENCH ARGS]
#        script/glitch_vm.sh --build   builds the bench tools only, as a caller holding the VM lock needs
# Each bundle runs from ~/defi-glitch/LABEL/Defi.app with its own TCC rows; the guest's installed app,
# config and grants are restored afterwards. DEFI_VM_SECOND_DISPLAY=1 adds a virtual display.
# DEFI_GLITCH_NO_CAPTURE=1 denies the daemons Screen Recording (pass --instant to the bench).
# DEFI_GLITCH_WIDTH sets default_column_width (0.6); DEFI_GLITCH_CONFIG appends TOML, e.g. "[animation]\nenabled = false\n".
# DEFI_GLITCH_CACHE=LABEL:COMMIT keeps LABEL's results in ~/Library/Caches/defi-dev/glitch/COMMIT-SETTINGS, shared by
# every worktree, and reuses them instead of running LABEL again with the same commit, settings and bench arguments:
#   DEFI_GLITCH_CACHE=main:$(git rev-parse main) script/glitch_vm.sh OUT main=MAIN cand=CAND -- --scenarios columns
# MAIN need not exist once cached. Each label's OUT/LABEL/hostload.txt samples the host's 1-minute load every 5 s.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
# shellcheck source=script/vm.sh
source "$ROOT_DIR/script/vm.sh"

build_tools() {
  mkdir -p .build/glitch
  swiftc -O -parse-as-library Tests/Fixtures/PerformanceFixture.swift -o .build/glitch/PerformanceFixture
  swiftc -O Tests/Fixtures/GlitchCamera.swift -o .build/glitch/GlitchCamera
  script/dev.sh --build >/dev/null
  if [[ "${DEFI_VM_SECOND_DISPLAY:-0}" == 1 ]]; then
    clang -fobjc-arc -w -framework Foundation -framework AppKit -framework CoreGraphics \
      Tests/Fixtures/VirtualDisplayFixture.m -o .build/glitch/DefiVirtualDisplay
  fi
}
[[ "${1:-}" != --build ]] || { build_tools; exit 0; }

OUT="$1"
shift
BUNDLES=()
while [[ $# -gt 0 && "$1" != -- ]]; do BUNDLES+=("$1"); shift; done
[[ "${1:-}" != -- ]] || shift
BENCH_ARGS=("$@")
[[ ${#BUNDLES[@]} -gt 0 ]] || { echo "usage: $0 OUT LABEL=BUNDLE... [-- BENCH ARGS]" >&2; exit 2; }

CACHE_LABEL="" CACHE_DIR=""
if [[ -n "${DEFI_GLITCH_CACHE:-}" ]]; then
  [[ "$DEFI_GLITCH_CACHE" =~ ^[A-Za-z0-9_-]+:[0-9a-f]{7,40}$ ]] || { echo "DEFI_GLITCH_CACHE must be LABEL:SHA" >&2; exit 2; }
  CACHE_LABEL="${DEFI_GLITCH_CACHE%%:*}"
  settings="$(printf '%s|' "${DEFI_GLITCH_WIDTH:-0.6}" "${DEFI_GLITCH_CONFIG:-}" "${DEFI_VM_SECOND_DISPLAY:-0}" \
    "${DEFI_GLITCH_NO_CAPTURE:-0}" "${DEFI_VM:-defi-e2e}" "${BENCH_ARGS[*]:-}" \
    "$(cat script/tools/glitch_bench/*.swift Tests/Fixtures/PerformanceFixture.swift Tests/Fixtures/GlitchCamera.swift | shasum)" | shasum | cut -c1-8)"
  CACHE_DIR="$HOME/Library/Caches/defi-dev/glitch/${DEFI_GLITCH_CACHE#*:}-$settings"
  if [[ -f "$CACHE_DIR/summary.json" ]]; then
    echo "== $CACHE_LABEL: cached $CACHE_DIR"
    mkdir -p "$OUT" && rm -rf "${OUT:?}/$CACHE_LABEL" && cp -R "$CACHE_DIR" "$OUT/$CACHE_LABEL"
    KEPT=()
    for entry in "${BUNDLES[@]}"; do [[ "${entry%%=*}" == "$CACHE_LABEL" ]] || KEPT+=("$entry"); done
    [[ ${#KEPT[@]} -gt 0 ]] || exit 0
    BUNDLES=("${KEPT[@]}")
  fi
fi

if [[ -z "${DEFI_VM_LOCKED:-}" ]]; then
  build_tools
  vm_lock "$ROOT_DIR/script/glitch_vm.sh" "$OUT" "${BUNDLES[@]}" -- ${BENCH_ARGS[@]+"${BENCH_ARGS[@]}"}
fi

# DEFI_VM_RUNNING=1: reuse a guest booted under a lock this shell's parent already holds.
[[ "${DEFI_VM_RUNNING:-0}" == 1 ]] || vm_start
G=/Users/admin/defi-glitch
TCC='/Library/Application Support/com.apple.TCC/TCC.db'
APPROVALS='/Users/admin/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist'
INSTALLED=/Users/admin/Applications/Defi.app/Contents/MacOS/defi-daemon

cleanup() {
  [[ -z "${sampler:-}" ]] || kill "$sampler" 2>/dev/null || true
  vm "sudo -n launchctl asuser 501 sudo -n -u admin sh -c 'for b in $G/*/Defi.app; do \"\$b/Contents/MacOS/defi\" service stop >/dev/null 2>&1; done'; pkill -x defi-daemon; pkill -f $G/tools; pkill -f PerformanceFixture; pkill -f DefiVirtualDisplay; true" || true
  vm "sudo -n sqlite3 -cmd '.timeout 10000' '$TCC' \"delete from access where client like '$G/%';\"; sudo -n pkill tccd; true" || true
  # Put the installed app's rows back as they were before the run, absent ones included.
  vm "if [ -f ~/.glitch-tcc.orig ]; then sudo -n sqlite3 -cmd '.timeout 10000' '$TCC' \"delete from access where client='com.qeude.defi';\" \".read \$HOME/.glitch-tcc.orig\" && rm -f ~/.glitch-tcc.orig; sudo -n pkill tccd; fi; true" || true
  vm "if [ -f ~/.glitch-approvals.orig ]; then mv ~/.glitch-approvals.orig '$APPROVALS'; elif [ -f ~/.glitch-approvals-created ]; then rm -f '$APPROVALS'; fi; rm -f ~/.glitch-approvals-created; true" || true
  vm "[ ! -f ~/.glitch-onboarding.orig ] || { v=\$(cat ~/.glitch-onboarding.orig); if [ -z \"\$v\" ]; then defaults delete com.qeude.defi hasCompletedOnboarding; else defaults write com.qeude.defi hasCompletedOnboarding -bool \$v; fi; rm -f ~/.glitch-onboarding.orig; }; true" || true
  # Only a config the bench created is removed; any other stays as found.
  vm "if [ -f ~/.glitch-config.orig ]; then mv ~/.glitch-config.orig ~/.config/defi/config.toml; elif [ -f ~/.glitch-config-created ]; then rm -f ~/.config/defi/config.toml; fi; rm -f ~/.glitch-config-created; rm -rf $G; sync" || true
  # The guest's installed daemon runs again if it ran before the bench.
  vm "[ ! -f ~/.glitch-daemon-was-running ] || { rm -f ~/.glitch-daemon-was-running; sudo -n launchctl asuser 501 sudo -n -u admin ~/Applications/Defi.app/Contents/MacOS/defi service start >/dev/null 2>&1; }; true" || true
  [[ "${DEFI_VM_RUNNING:-0}" == 1 ]] || { sleep 3; vm_stop; }
}
trap cleanup EXIT

vm "[ -f ~/.glitch-daemon-was-running ] || ! pgrep -x defi-daemon >/dev/null || touch ~/.glitch-daemon-was-running; pkill -x defi-daemon; [ ! -x ~/Applications/Defi.app/Contents/MacOS/defi ] || ~/Applications/Defi.app/Contents/MacOS/defi service stop >/dev/null 2>&1; rm -rf $G; mkdir -p $G/tools ~/.config/defi; [ -f ~/.glitch-config.orig ] || [ ! -f ~/.config/defi/config.toml ] || cp ~/.config/defi/config.toml ~/.glitch-config.orig; true"
# A config without its backup is never overwritten: cleanup would then delete it.
printf '[layout]\ndefault_column_width = %s\n\n[menu_bar]\nenabled = false\n%b' "${DEFI_GLITCH_WIDTH:-0.6}" "${DEFI_GLITCH_CONFIG:-}" |
  vm "[ -f ~/.glitch-config.orig ] || [ -f ~/.glitch-config-created ] || [ ! -f ~/.config/defi/config.toml ] || { echo 'config.toml has no backup' >&2; exit 1; }; [ -f ~/.config/defi/config.toml ] || touch ~/.glitch-config-created; cat > ~/.config/defi/config.toml"
# A daemon that shows first-launch onboarding leaves windows untiled; an empty backup means the key was unset.
vm "[ -f ~/.glitch-onboarding.orig ] || defaults read com.qeude.defi hasCompletedOnboarding > ~/.glitch-onboarding.orig 2>/dev/null || true; defaults write com.qeude.defi hasCompletedOnboarding -bool true"
for tool in .build/glitch/PerformanceFixture .build/glitch/GlitchCamera script/tools/.build/release/defi-dev; do
  vm "cat > $G/tools/${tool##*/} && chmod +x $G/tools/${tool##*/}" < "$tool"
done

grant() { # grant CLIENT SERVICE...: copies the installed daemon's row shape for a path client
  local client="$1"; shift
  for service in "$@"; do
    vm "sudo -n sqlite3 -cmd '.timeout 10000' '$TCC' \"insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, flags) values ('$service', '$client', 1, 2, 4, 1, 0);\""
  done
}
# macOS 27 also asks per-target rows for these services, and a daemon reads them only from its second launch.
grant_targets() { # grant_targets CLIENT [CLIENT_TYPE]
  for service in kTCCServiceAccessibilityPerTarget kTCCServicePostEventPerTarget kTCCServiceListenEventPerTarget; do
    vm "sudo -n sqlite3 -cmd '.timeout 10000' '$TCC' \"insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier_type, indirect_object_identifier, flags) values ('$service', '$1', ${2:-1}, 2, 4, 1, 0, '*', 0);\""
  done
}
grant "$G/tools/GlitchCamera" kTCCServiceScreenCapture kTCCServicePostEvent kTCCServiceAccessibility
grant_targets "$G/tools/GlitchCamera"
for entry in "${BUNDLES[@]}"; do
  label="${entry%%=*}" bundle="${entry#*=}"
  vm "mkdir -p $G/$label"
  COPYFILE_DISABLE=1 tar -C "$(dirname "$bundle")" -cf - "$(basename "$bundle")" | vm "tar -C $G/$label -xf -"
  if [[ "${DEFI_GLITCH_NO_CAPTURE:-0}" == 1 ]]; then
    grant "$G/$label/Defi.app/Contents/MacOS/defi-daemon" kTCCServiceAccessibility kTCCServicePostEvent
  else
    grant "$G/$label/Defi.app/Contents/MacOS/defi-daemon" kTCCServiceAccessibility kTCCServiceScreenCapture kTCCServicePostEvent
  fi
  grant_targets "$G/$label/Defi.app/Contents/MacOS/defi-daemon"
done
# macOS's monthly "bypass the private window picker" alert would cover the windows the camera reads.
vm "[ -f ~/.glitch-approvals.orig ] || [ -f ~/.glitch-approvals-created ] || if [ -f '$APPROVALS' ]; then cp '$APPROVALS' ~/.glitch-approvals.orig; else touch ~/.glitch-approvals-created; fi; $G/tools/defi-dev glitch-bench approve-capture '$APPROVALS' com.qeude.defi $G/tools/GlitchCamera $(for e in "${BUNDLES[@]}"; do printf "file://$G/%s/Defi.app/ $G/%s/Defi.app/Contents/MacOS/defi-daemon " "${e%%=*}" "${e%%=*}"; done); killall UserNotificationCenter NotificationCenter 2>/dev/null; true"
# A staged daemon started as a service is known by its bundle id, which the image may not have granted yet.
CAPTURE=2; [[ "${DEFI_GLITCH_NO_CAPTURE:-0}" != 1 ]] || CAPTURE=0
# Saved once, so a killed run keeps the first copy; cleanup restores it.
vm "[ -f ~/.glitch-tcc.orig ] || { sudo -n sqlite3 -cmd '.timeout 10000' -cmd '.mode insert access' '$TCC' \"select * from access where client='com.qeude.defi';\" > ~/.glitch-tcc.part && mv ~/.glitch-tcc.part ~/.glitch-tcc.orig; }"
for service in kTCCServiceAccessibility kTCCServicePostEvent kTCCServiceScreenCapture; do
  value=2; [[ $service != kTCCServiceScreenCapture ]] || value=$CAPTURE
  vm "sudo -n sqlite3 -cmd '.timeout 10000' '$TCC' \"insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, flags) values ('$service', 'com.qeude.defi', 0, $value, 4, 1, 0);\""
done
grant_targets com.qeude.defi 0
vm "sudo -n pkill tccd; true"

if [[ "${DEFI_VM_SECOND_DISPLAY:-0}" == 1 ]]; then
  vm "cat > $G/tools/DefiVirtualDisplay && chmod +x $G/tools/DefiVirtualDisplay" < .build/glitch/DefiVirtualDisplay
  vm "sudo -n launchctl asuser 501 sudo -n -u admin nohup $G/tools/DefiVirtualDisplay >/dev/null 2>&1 & sleep 4"
fi

mkdir -p "$OUT"
failed=0  # a stopped bench still has logs to collect; the run fails once they are copied
for entry in "${BUNDLES[@]}"; do
  label="${entry%%=*}"
  app="$G/$label/Defi.app"
  echo "== $label"
  mkdir -p "$OUT/$label"
  ( while :; do sysctl -n vm.loadavg | awk '{print $2}'; sleep 5; done ) > "$OUT/$label/hostload.txt" &
  sampler=$!
  label_failed=0
  vm "sudo -n launchctl asuser 501 sudo -n -u admin sh -c '\"$app/Contents/MacOS/defi\" service start >/dev/null 2>&1; sleep 2; \"$app/Contents/MacOS/defi\" service stop >/dev/null 2>&1'; pkill -x defi-daemon; sleep 1; true"
  vm "sudo -n launchctl asuser 501 sudo -n -u admin sh -c '\"$app/Contents/MacOS/defi\" service start >/dev/null; for i in \$(seq 60); do \"$app/Contents/MacOS/defi\" status 2>/dev/null | grep -q ^running && break; sleep 0.5; done; \"$app/Contents/MacOS/defi\" status | tr \" \" \"\\n\" | grep -E \"^(running|windows|overviewPermission|displayHz|accessibility)\"'"
  vm "killall UserNotificationCenter NotificationCenter 2>/dev/null; true"
  vm "sudo -n launchctl asuser 501 sudo -n -u admin $G/tools/defi-dev glitch-bench $app $G/out-$label ${BENCH_ARGS[*]:-}" 2>&1 | tee "$OUT/$label.log" || label_failed=1
  kill "$sampler" 2>/dev/null || true
  vm "sudo -n launchctl asuser 501 sudo -n -u admin \"$app/Contents/MacOS/defi\" service stop >/dev/null 2>&1; pkill -x defi-daemon; log show --last 30m --style compact --predicate 'process == \"defi-daemon\" and messageType == fault' 2>/dev/null | tail -20 > $G/out-$label/faults.txt; ls ~/Library/Logs/DiagnosticReports | grep -i defi > $G/out-$label/crashes.txt; true"
  vm "cd $G/out-$label && tar -cf - --exclude fixtures ." | tar -C "$OUT/$label" -xf -
  if [[ $label_failed == 1 ]]; then failed=1
  elif [[ "$label" == "$CACHE_LABEL" ]]; then
    rm -rf "$CACHE_DIR" && mkdir -p "$(dirname "$CACHE_DIR")" && cp -R "$OUT/$label" "$CACHE_DIR"
    echo "== $label: cached $CACHE_DIR"
  fi
done
exit "$failed"
