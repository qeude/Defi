#!/usr/bin/env bash
# Offline checks for verification isolation, contention, session restoration, and result reporting.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
FAILURES=0
CURRENT=""
# These fixtures reserve a scratch lock, never the desktop, so whether someone uses this Mac is irrelevant.
export DEFI_DESKTOP_NOW=1
# Nor do their fake builds wait for the real builds of other worktrees.
export DEFI_BUILD_SLOT_DIR="$SCRATCH/build-slots"

check() { # check DESCRIPTION COMMAND...: record a failed expectation without stopping
  local description=$1
  shift
  "$@" && return 0
  echo "FAIL [$CURRENT] $description" >&2
  FAILURES=$((FAILURES + 1))
}
equal() { [[ "$1" == "$2" ]] || { echo "  expected: $2" >&2; echo "  actual:   $1" >&2; return 1; }; }
contains() { [[ "$1" == *"$2"* ]] || { echo "  missing '$2' in: $1" >&2; return 1; }; }
fake() { # fake DIR NAME BODY: an executable shell fake
  mkdir -p "$1"
  printf '#!/bin/bash\n%s\n' "$3" > "$1/$2"
  chmod +x "$1/$2"
}
case_dir() { CURRENT=$1; dir="$SCRATCH/$1"; mkdir -p "$dir"; }
not() { ! "$@"; }
# Waits up to 30 s for a file a background step writes; the checks that follow report a miss.
await_file() { for _ in {1..600}; do [[ -e "$1" ]] && return; sleep 0.05; done; }

# A worktree copy holding the real verification scripts and fakes for everything they drive.
fixture_root() {
  local root=$1
  mkdir -p "$root/script" "$root/Tests/Verification" "$root/bin"
  cp "$ROOT/script/verify.sh" "$ROOT/script/unit_tests.sh" "$ROOT/script/build_slot.sh" "$ROOT/script/check_test_waits.sh" "$ROOT/script/desktop_lock.sh" "$root/script/"
  fake "$root/script" blood.sh true
  echo "echo fixture workflow check" > "$root/Tests/Verification/test_verification.sh"
  printf 'dist/\nbin/\nprepared/\n*.out\nsession\nlive.json\n' > "$root/.gitignore"
  echo original > "$root/input.txt"
  git -C "$root" init -q
  git -C "$root" add .
  git -C "$root" -c user.name=Test -c user.email=test@example.invalid commit -qm Fixture
}

test_lock_excludes_waits_and_nests() {
  local dir out holder waiter
  case_dir lock
  export DEFI_DESKTOP_LOCK_PATH="$SCRATCH/$CURRENT.lock"
  local lock="$ROOT/script/desktop_lock.sh"
  "$lock" sh -c "\"$lock\" --check && echo held > \"$dir/nested\"; \"$lock\" echo inner > \"$dir/inner\"; touch \"$dir/nested-done\"; until [ -e \"$dir/release\" ]; do sleep 0.05; done" &
  holder=$!
  await_file "$dir/nested-done"
  check "the holder's child sees the reservation" equal "$(cat "$dir/nested" 2>/dev/null)" held
  check "a nested reservation runs at once" equal "$(cat "$dir/inner" 2>/dev/null)" inner
  check "owner names the holder" equal "$("$lock" --owner | jq -r .cwd)" "$PWD"
  out="$("$lock" true 2>&1)"
  check "a contender exits 75" equal "$?" 75
  check "a contender names the owner" contains "$out" "Desktop busy"
  check "an outside process is not the holder" bash -c "! \"$lock\" --check"
  "$lock" --wait sh -c "echo acquired > \"$dir/waited\"" &
  waiter=$!
  sleep 0.2
  check "a waiter blocks while held" test ! -e "$dir/waited"
  touch "$dir/release"
  wait "$holder"
  wait "$waiter"
  check "a waiter runs after release" equal "$(cat "$dir/waited" 2>/dev/null)" acquired
  check "the kernel releases the lock with its holder" equal "$("$lock" --owner)" null
  check "the lock file keeps its inode" test -e "$DEFI_DESKTOP_LOCK_PATH"
  unset DEFI_DESKTOP_LOCK_PATH
}

test_builds_share_the_slots() {
  local slot="$ROOT/script/build_slot.sh" holder out
  case_dir build-slots
  export DEFI_BUILD_SLOTS=1 DEFI_BUILD_SLOT_DIR="$dir/slots"
  unset DEFI_BUILD_SLOT_HELD
  "$slot" sh -c "touch \"$dir/held\"; until [ -e \"$dir/release\" ]; do sleep 0.05; done; exit 3" &
  holder=$!
  await_file "$dir/held"
  out="$(DEFI_BUILD_SLOT_WAIT=0 "$slot" echo built 2>&1)"
  check "a build never waits past its limit" contains "$out" built
  check "it says so" contains "$out" "building anyway"
  "$slot" sh -c "\"$slot\" touch \"$dir/second\"" 2> "$dir/waiter.out" &
  await_file "$dir/waiter.out"
  sleep 0.3
  check "a second build waits for the slot" test ! -e "$dir/second"
  touch "$dir/release"
  wait "$holder"
  check "the build keeps its status" equal "$?" 3
  wait $!
  check "the second build runs after it, and a nested one at once" test -e "$dir/second"
  "$slot" sh -c "sleep 5 > /dev/null 2>&1 &"
  check "a helper that outlives its build frees the slot" equal "$(DEFI_BUILD_SLOT_WAIT=1 "$slot" echo built 2>&1)" built
  "$slot" sh -c "touch \"$dir/running\"; exec sleep 20" &
  holder=$!
  await_file "$dir/running"
  kill -TERM "$holder"
  wait "$holder"
  check "a signal reaches the build" equal "$?" 143
  "$slot" sh -c 'kill -INT $$; echo ignored' > "$dir/background.out" &
  wait $!
  check "a background build still ignores SIGINT" contains "$(cat "$dir/background.out")" ignored
}

test_idle_reservation_yields_to_a_person() {
  local dir lock="$ROOT/script/desktop_lock.sh" out
  case_dir idle
  # presence prints the file it is given; its watcher signals the run once "$dir/returns" exists.
  fake "$dir" presence "[ \"\$2\" = watch ] || { cat \"$dir/idle\"; exit; }
echo ready
[ -e \"$dir/returns\" ] || exec sleep 5 > /dev/null 2>&1
until [ -e \"$dir/started\" ]; do sleep 0.05; done
touch \"\$5\"; kill -TERM \"\$4\""
  idle() { DEFI_DESKTOP_NOW=0 DEFI_DESKTOP_POLL=0.05 DEFI_DESKTOP_LOCK_PATH="$dir/lock" DEFI_DESKTOP_PRESENCE="$dir/presence" "$lock" --idle "$@" 2>&1; }
  local state
  for state in "29 free" "9999 locked"; do
    echo "$state" > "$dir/idle"
    out="$(idle touch "$dir/ran")"
    check "$state is refused" equal "$?" 75
    check "$state says to ask" contains "$out" "Ask whether to run now"
    check "$state runs nothing" test ! -e "$dir/ran"
  done
  DEFI_DESKTOP_NOW=1 DEFI_DESKTOP_LOCK_PATH="$dir/lock" "$lock" --idle touch "$dir/lent"
  check "a lent Mac runs at once" test -e "$dir/lent"
  DEFI_DESKTOP_NOW=1 DEFI_DESKTOP_LOCK_PATH="$dir/lock" "$lock" --idle --retry sh -c "exit 4"
  check "a lent retried run keeps its status" equal "$?" 4
  echo "30 free" > "$dir/idle"
  idle sh -c 'exit 3' > /dev/null
  check "an idle Mac runs the command and keeps its status" equal "$?" 3
  idle sh -c "echo run >> \"$dir/runs\"; exit 76" > /dev/null
  check "status 76 is not a retry" equal "$? $(wc -l < "$dir/runs" | tr -d " ")" "76 1"
  touch "$dir/returns"
  out="$(idle bash -c "trap 'touch \"$dir/restored\"; exit 143' TERM; touch \"$dir/started\"; sleep 20 & wait")"
  check "a person coming back stops the run" equal "$?" 75
  check "the stopped run restores first" test -e "$dir/restored"
  check "it says why" contains "$out" "Someone came back"
  # A child started while the run is being stopped stops too: here listing the processes takes a while.
  rm "$dir/started"
  fake "$dir/slow" pgrep "/usr/bin/pgrep \"\$@\"; code=\$?; sleep 0.3; exit \$code"
  PATH="$dir/slow:$PATH" idle bash -c "touch \"$dir/started\"; sleep 0.5; sleep 21 & echo \$! > \"$dir/child\"; wait" > /dev/null
  kill -0 "$(cat "$dir/child" 2>/dev/null || echo none)" 2>/dev/null; code=$?
  check "a child started during the stop stops too" test "$code" -ne 0
  rm "$dir/started"
  out="$(idle --retry bash -c "[ ! -e \"$dir/again\" ] || exit 0; touch \"$dir/again\"; trap 'rm \"$dir/returns\"; exit 143' TERM; touch \"$dir/started\"; sleep 20 & wait")"
  check "a retried run starts over and finishes" equal "$?" 0
  check "a retried run waited to start over" contains "$out" "starts over once idle"
  # The person stays: the presence turns busy once the run stopped, and a signal ends the wait.
  rm "$dir/started"
  touch "$dir/returns"
  idle --retry bash -c "trap 'echo \"0 free\" > \"$dir/idle\"; exit 143' TERM; touch \"$dir/started\"; sleep 20 & wait" > "$dir/stay.out" &
  local run=$!
  for _ in {1..200}; do grep -q "Waiting until" "$dir/stay.out" && break; sleep 0.05; done
  pkill -TERM -P "$run" -f desktop_lock.sh || kill -TERM "$run"
  wait "$run"
  check "a signal ends the wait to start over" equal "$?" 143
}

test_staged_run_keeps_a_stopped_sessions_layout() {
  local dir
  case_dir stopped-session
  mkdir -p "$dir/state"
  echo saved > "$dir/state/workspace-topology.json"
  fake "$dir/bin" pgrep "exit 1"
  fake "$dir/bin" defaults "exit 0"
  HOME="$dir" PATH="$dir/bin:$PATH" DEFI_STATE_DIR="$dir/state" \
    bash -c "source \"$ROOT/script/with_build.sh\"; desk_open; echo test > \"$dir/state/workspace-topology.json\"; exit 5" > "$dir/run.out" 2>&1
  check "the run keeps its status" equal "$?" 5
  check "the saved layout is back" equal "$(cat "$dir/state/workspace-topology.json")" saved
}

test_glitch_label_stays_in_its_output() {
  local entry
  case_dir glitch-label
  for entry in ../../Sources "../up=Defi.app" "label="; do
    "$ROOT/script/glitch.sh" "$dir/out" "$entry" > "$dir/run.out" 2>&1
    check "$entry is refused" equal "$?" 2
  done
}

test_local_never_enables_desktop_and_reports_failure_or_drift() {
  local behavior expected dir report code body
  for behavior in pass fail drift; do
    case_dir "local-$behavior"
    fixture_root "$dir"
    case "$behavior" in
      pass) expected=passed; body="exit 0" ;;
      fail) expected=failed; body='echo "Broken.swift:3: error: no such type"; seq 100; exit 3' ;;
      drift) expected=invalidated; body='echo changed >> input.txt' ;;
    esac
    fake "$dir/bin" swift "[ \"\$1\" = --version ] && { echo Fixture; exit 0; }
[ \"\$DEFI_E2E\" = 0 ] || exit 99
[ \"\$(pwd -P)\" = \"$(cd "$dir" && pwd -P)\" ] || exit 98
$body"
    # Called from another directory, it still builds and tests its own worktree.
    (cd "$SCRATCH" && PATH="$dir/bin:$PATH" DEFI_E2E=1 "$dir/script/verify.sh" local > "$dir/run.out" 2>&1)
    code=$?
    report="$(ls "$dir"/dist/verification/*/result.json)"
    check "status is $expected" equal "$(jq -r .status "$report")" "$expected"
    check "exit code matches status" equal "$([[ $code -eq 0 ]] && echo passed || echo other)" \
      "$([[ $expected == passed ]] && echo passed || echo other)"
    check "every step has a log" bash -c "jq -r '.steps[].log' '$report' | while read -r log; do [ -f \"\$log\" ] || exit 1; done"
    [[ "$behavior" != fail ]] || check "a failed build stops the run" equal "$(jq -c '[.steps[].name]' "$report")" '["blood-check","blood","build"]'
    [[ "$behavior" != fail ]] || check "it prints the error above the log's end" contains "$(cat "$dir/run.out")" "1:Broken.swift:3: error: no such type"
  done
}

prepared_run() { # prepared_run ROOT: a passing local --stage report with a bundle
  local root=$1 run="$1/prepared"
  mkdir -p "$run/staged/Defi.app"
  echo original > "$run/staged/Defi.app/binary"
  (
    # shellcheck source=/dev/null
    source "$root/script/verify.sh"
    jq -n --arg root "$root" --argjson source "$(source_identity)" --arg bundle "$run/staged/Defi.app" \
      --arg sha "$(bundle_digest "$run/staged/Defi.app")" \
      '{mode: "local", status: "passed", root: $root, source: $source, bundle: $bundle, bundle_sha256: $sha}' \
      > "$run/result.json"
  )
}

test_desktop_rechecks_after_wait_before_installing() {
  local mutation dir report holder expected
  for mutation in none source bundle; do
    case_dir "desktop-$mutation"
    fixture_root "$dir"
    export DEFI_DESKTOP_LOCK_PATH="$SCRATCH/$CURRENT.lock"
    fake "$dir/bin" swift 'echo Fixture'
    fake "$dir/script" test_desktop.sh "[ \"\$1\" = --build-tests ] && ! \"$dir/script/desktop_lock.sh\" --check"
    fake "$dir/script" desktop_session.sh "echo \"\$1\" >> \"$dir/session\""
    fake "$dir/script" build_and_run.sh 'exit 1'
    git -C "$dir" add . && git -C "$dir" -c user.name=T -c user.email=t@t commit -qm fakes
    prepared_run "$dir"
    "$dir/script/desktop_lock.sh" sh -c "touch '$dir/held.out'; until [ -e '$dir/release.out' ]; do sleep 0.05; done" &
    holder=$!
    until [[ -e "$dir/held.out" ]]; do sleep 0.05; done
    (cd "$dir" && PATH="$dir/bin:$PATH" script/verify.sh desktop prepared --wait > "$dir/run.out" 2>&1) &
    until jq -e '.phase == "waiting-desktop"' "$dir"/dist/verification/*/result.json >/dev/null 2>&1; do sleep 0.05; done
    case "$mutation" in
      source) echo changed >> "$dir/input.txt" ;;
      bundle) echo changed > "$dir/prepared/staged/Defi.app/binary" ;;
    esac
    touch "$dir/release.out"
    wait "$holder"
    wait $!
    report="$(ls -d "$dir"/dist/verification/*/result.json)"
    if [[ "$mutation" == none ]]; then
      check "installs after the wait" equal "$(jq -c '[.steps[].name]' "$report")" '["prepare-tests","checkpoint","install"]'
      check "a failed install fails the run" equal "$(jq -r .status "$report")" failed
    else
      check "never touches the desktop after a change" equal "$(jq -c '[.steps[].name]' "$report")" '["prepare-tests"]'
      check "a change invalidates the run" equal "$(jq -r .status "$report")" invalidated
      check "no checkpoint" test ! -e "$dir/session"
    fi
    check "records the wait" jq -e 'has("desktop_wait_seconds")' "$report" >/dev/null
    unset DEFI_DESKTOP_LOCK_PATH
  done
}

test_full_prepares_then_enters_desktop_and_publishes_progress() {
  local dir report
  case_dir full
  fixture_root "$dir"
  export DEFI_DESKTOP_LOCK_PATH="$SCRATCH/$CURRENT.lock"
  fake "$dir/bin" swift 'echo Fixture'
  fake "$dir/script" build_and_run.sh 'mkdir -p "$DEFI_STAGING_ROOT/Defi.app" && echo signed > "$DEFI_STAGING_ROOT/Defi.app/binary"'
  fake "$dir/script" test_desktop.sh 'exit 0'
  fake "$dir/script" desktop_session.sh "cp \"\$DEFI_VERIFICATION_REPORT\" \"$dir/live.json\"; exit 1"
  git -C "$dir" add . && git -C "$dir" -c user.name=T -c user.email=t@t commit -qm fakes
  (cd "$dir" && PATH="$dir/bin:$PATH" script/verify.sh full > "$dir/run.out" 2>&1)
  check "full fails when the checkpoint fails" equal "$?" 1
  report="$(ls "$dir"/dist/verification/*/result.json)"
  check "phases run in order" equal "$(jq -c '[.steps[].name]' "$report")" \
    '["blood-check","blood","build","tests","stage","prepare-tests","checkpoint"]'
  check "progress is live under the reservation" equal \
    "$(jq -c '[.status, .preparation, (.desktop_wait_seconds != null)]' "$dir/live.json")" '["running","passed",true]'
  unset DEFI_DESKTOP_LOCK_PATH
}

test_interruption_stops_the_step_and_still_restores_the_session() {
  local report run
  case_dir interrupted
  fixture_root "$dir"
  export DEFI_DESKTOP_LOCK_PATH="$SCRATCH/$CURRENT.lock"
  fake "$dir/bin" swift 'echo Fixture'
  fake "$dir/bin" defi 'echo "running focused=1"'
  # The staged bundle carries the fake CLI that the run calls once it is installed.
  fake "$dir/script" build_and_run.sh "if [ \"\$1\" = --stage ]; then
  mkdir -p \"\$DEFI_STAGING_ROOT/Defi.app/Contents/MacOS\" && cp \"$dir/bin/defi\" \"\$DEFI_STAGING_ROOT/Defi.app/Contents/MacOS/\"
else rm -rf \"$dir/Applications/Defi.app\" && mkdir -p \"$dir/Applications\" && cp -R \"\$2\" \"$dir/Applications/Defi.app\"; fi"
  # macOS once hung up the reserved group, which must still restore the session.
  fake "$dir/script" test_desktop.sh "[ \"\$1\" = --build-tests ] && exit 0; kill -HUP 0; touch \"$dir/tests-started\"; sleep 30 && touch \"$dir/tests-finished\""
  fake "$dir/script" desktop_session.sh "case \"\$1\" in
  checkpoint) mkdir -p \"\$2\" && touch \"\$2/ready\" ;;
  restore) echo restored > \"$dir/session\"
    if lockf -k -s -t 0 \"$DEFI_DESKTOP_LOCK_PATH\" true; then echo released > \"$dir/lock-at-restore\"; fi ;;
  daemons) echo 1 ;;
esac"
  git -C "$dir" add . && git -C "$dir" -c user.name=T -c user.email=t@t commit -qm fakes
  # The first look for lockf's child fails, as when the system cannot list its processes.
  fake "$dir/bin" pgrep "if [ \"\$(ps -o comm= -p \"\$2\")\" = lockf ] && mkdir \"$dir/pgrep-failed\" 2>/dev/null; then exit 3; fi
exec /usr/bin/pgrep \"\$@\""
  # Its own process group, so the TERM below reaches the whole run as a supervisor would send it.
  set -m
  (cd "$dir" && HOME="$dir" PATH="$dir/bin:$PATH" exec script/verify.sh full > "$dir/run.out" 2>&1) &
  run=$!
  set +m
  await_file "$dir/tests-started"
  kill -TERM -- "-$run"
  wait "$run"
  check "an interrupted run exits 130" equal "$?" 130
  check "pgrep failed once" test -d "$dir/pgrep-failed"
  report="$(ls "$dir"/dist/verification/*/result.json)"
  check "the run is interrupted" equal "$(jq -r .status "$report")" interrupted
  check "the desktop tests stop" test ! -e "$dir/tests-finished"
  check "the session is restored" equal "$(cat "$dir/session" 2>/dev/null)" restored
  check "the reservation is held through the restore" test ! -e "$dir/lock-at-restore"
  check "steps after the tests are only diagnostics and restore" equal \
    "$(jq -c '[.steps[] | select(.name | IN("desktop-tests","status-after","trace-after","restore-session")) | [.name, .status]]' "$report")" \
    '[["desktop-tests","interrupted"],["status-after","passed"],["trace-after","passed"],["restore-session","passed"]]'
  [[ "$FAILURES" -eq 0 ]] || cat "$dir/run.out"
  unset DEFI_DESKTOP_LOCK_PATH
}

test_desktop_counts_keep_skips_and_failures_apart() {
  local dir log counts
  case_dir counts
  (
    # shellcheck source=/dev/null
    source "$ROOT/script/verify.sh"
    RUN=$dir
    for i in 0 1 2; do
      state=(passed skipped failed)
      printf "Test Case 'case-%s' started.\nTest Case 'case-%s' %s (0.001 seconds).\n" "$i" "$i" "${state[$i]}"
    done > "$dir/log"
    check "counts" equal "$(desktop_counts "$dir/log")" '{"tests":3,"failed":1,"skipped":1,"not_run":{}}'
    check "xml marks the skip" contains "$(cat "$dir/desktop.xml")" "<skipped"
    cat >> "$dir/log" <<'LOG'
Test Case '-[DefiMacOSTests.DesktopE2ETests testTwoDisplay]' started.
DEFI_E2E not-run lane=two-display test=-[DesktopE2ETests testTwoDisplay] reason=requires 2 displays, found 1
Test Case '-[DefiMacOSTests.DesktopE2ETests testTwoDisplay]' skipped (0.001 seconds).
LOG
    check "a named lane is not run, not skipped" equal "$(desktop_counts "$dir/log")" \
      '{"tests":4,"failed":1,"skipped":1,"not_run":{"two-display":{"testTwoDisplay":"requires 2 displays, found 1"}}}'
    : > "$dir/empty"
    check "an empty log runs nothing" equal "$(desktop_counts "$dir/empty" | jq .tests)" 0
    echo "Test Case 'truncated' started." > "$dir/truncated"
    check "a truncated log fails" bash -c "! (source \"$ROOT/script/verify.sh\"; RUN=$dir desktop_counts $dir/truncated) 2>/dev/null"
    exit "$FAILURES"
  )
  FAILURES=$((FAILURES + $?))
}

# A daemon whose service and status calls are driven by files in DIR.
session_fakes() {
  local dir=$1
  mkdir -p "$dir/state"
  fake "$dir/bin" pgrep "[ -f \"$dir/running\" ] && echo 123; [ -f \"$dir/running\" ]"
  fake "$dir/bin" defi "case \"\$1 \${2:-}\" in
  'service stop') echo stop >> \"$dir/events\"; n=\$(grep -c stop \"$dir/events\"); [ \"\$n\" = \"\${STOP_FAILS_AT:-0}\" ] && exit 1; rm -f \"$dir/running\" ;;
  'service start') echo start >> \"$dir/events\"
    [ -f \"$dir/refuse-first\" ] && { rm \"$dir/refuse-first\"; exit 1; }
    grep -q '\"new\"' \"$dir/state/workspace-topology.json\" 2>/dev/null && [ -n \"\${NEW_STORE_FAILS:-}\" ] && exit 1
    touch \"$dir/running\" ;;
  'status '*) [ -f \"$dir/running\" ] && echo 'running focused=42 drift=0[] focusPending=false axPending=false monitors=1[1] snapshots=3/3' ;;
  'list-workspaces '*) cat \"$dir/live.json\" 2>/dev/null || echo '{\"monitors\": []}' ;;
  '--monitor '*) echo \"\$*\" >> \"$dir/commands\"; cp \"$dir/switched.json\" \"$dir/state/workspace-topology.json\" ;;
esac"
}

in_session() { # in_session DIR COMMAND...: run with the fake daemon under a reservation
  local dir=$1
  shift
  DEFI_DESKTOP_LOCK_PATH="$dir/desktop.lock" PATH="$dir/bin:$PATH" DEFI_CLI="$dir/bin/defi" \
    DEFI_STATE_DIR="$dir/state" DEFI_SESSION_POLL=0 DEFI_SESSION_ATTEMPTS=20 "$ROOT/script/desktop_lock.sh" "$@"
}

test_session_restore_reinstates_store_and_checks_monitors() {
  local dir topology
  case_dir session-restore
  session_fakes "$dir"
  mkdir -p "$dir/saved"
  topology='{"sessionID":"same","topology":{"monitors":[{"id":1,"workspaces":[{"width":0.8}]}]}}'
  echo "$topology" > "$dir/saved/workspace-topology.json"
  echo '{"sessionID":"same","topology":{"monitors":[]}}' > "$dir/state/workspace-topology.json"
  touch "$dir/saved/ready" "$dir/running"
  echo 'focused=42' > "$dir/saved/status.txt"
  echo '{"monitors": []}' > "$dir/saved/workspaces.json"
  in_session "$dir" "$ROOT/script/desktop_session.sh" restore "$dir/saved" > "$dir/run.out" 2>&1
  check "restore succeeds" equal "$?" 0
  check "the checkpointed store is back" equal "$(jq -c . "$dir/state/workspace-topology.json")" "$topology"
  check "one stop, one start" equal "$(tr '\n' ' ' < "$dir/events")" "stop start "
  check "evidence is kept" test -e "$dir/saved/restored-topology.json"
  (
    # shellcheck source=/dev/null
    source "$ROOT/script/desktop_session.sh"
    close() { jq -en --argjson a "$1" --argjson b "$2" "$CLOSE close(\$a; \$b)" >/dev/null; }
    check "widths beyond tolerance differ" not close '[{"width":1}]' '[{"width":0.8}]'
    check "identifiers differ" not close '[{"id":1}]' '[{"id":2}]'
    check "tiny float noise is equal" close '[{"width":0.8}]' '[{"width":0.8000000001}]'
    exit "$FAILURES"
  )
  FAILURES=$((FAILURES + $?))
}

test_session_restore_follows_a_renumbered_display() {
  local dir
  case_dir session-renumbered
  session_fakes "$dir"
  mkdir -p "$dir/saved"
  # store ID ACTIVE EMPTY WIDTH: one monitor with a workspace in use and an empty one.
  store() {
    jq -cn --argjson id "$1" --arg active "$2" --arg empty "$3" --argjson width "$4" '{sessionID: "same", topology: {monitors: [
      {id: $id, activeWorkspace: $active, workspaces: [{id: "dev", affinity: 1, width: $width}, {id: $empty, affinity: $id}]}]}}'
  }
  # The display 120 comes back as 124, on a new empty workspace.
  store 120 dev dynamic_55 0.8 > "$dir/saved/workspace-topology.json"
  store 124 dynamic_57 dynamic_57 0.8 > "$dir/state/workspace-topology.json"
  live() { jq -c '{monitors: [.topology.monitors[] | . + {display: 1, focused: true}]}'; }
  live < "$dir/saved/workspace-topology.json" > "$dir/saved/workspaces.json"
  live < "$dir/state/workspace-topology.json" > "$dir/live.json"
  store 124 dev dynamic_57 0.8 > "$dir/switched.json"
  touch "$dir/saved/ready" "$dir/running"
  echo 'focused=42' > "$dir/saved/status.txt"
  in_session "$dir" "$ROOT/script/desktop_session.sh" restore "$dir/saved" > "$dir/run.out" 2>&1
  check "restore succeeds" equal "$?" 0
  check "the workspace in use is shown again" equal "$(cat "$dir/commands" 2>/dev/null)" "--monitor 1 workspace dev"
  store 124 dev dynamic_57 0.5 > "$dir/switched.json"
  in_session "$dir" "$ROOT/script/desktop_session.sh" restore "$dir/saved" > "$dir/run.out" 2>&1
  check "a lost width still fails" equal "$?" 1
  echo '{"monitors": [{"id": 124, "display": 1, "focused": true, "workspaces": [{"id": "other"}]}]}' > "$dir/live.json"
  in_session "$dir" "$ROOT/script/desktop_session.sh" restore "$dir/saved" > "$dir/run.out" 2>&1
  check "an unknown display is refused" contains "$(cat "$dir/run.out")" "Monitor topology changed"
}

test_session_restore_recovers_store_on_failure() {
  local failure dir events
  for failure in replace start recovery-stop; do
    case_dir "session-$failure"
    session_fakes "$dir"
    mkdir -p "$dir/saved"
    echo '{"version": "old"}' > "$dir/state/workspace-topology.json"
    echo '{"version": "new"}' > "$dir/saved/workspace-topology.json"
    touch "$dir/running"
    [[ "$failure" != replace ]] || fake "$dir/bin" mv "[ -f \"$dir/mv-failed\" ] || { touch \"$dir/mv-failed\"; exit 1; }; /bin/mv \"\$@\""
    touch "$dir/saved/ready"
    echo 'focused=42' > "$dir/saved/status.txt"
    echo '{"monitors": []}' > "$dir/saved/workspaces.json"
    NEW_STORE_FAILS=1 STOP_FAILS_AT=$([[ $failure == recovery-stop ]] && echo 2 || echo 0) \
      in_session "$dir" "$ROOT/script/desktop_session.sh" restore "$dir/saved" > "$dir/run.out" 2>&1
    check "replacement reports failure" equal "$?" 1
    events="$(uniq < "$dir/events" | tr '\n' ' ')"
    if [[ "$failure" == recovery-stop ]]; then
      check "recovery stops once more" equal "$events" "stop start stop "
      check "the backup is retained" equal "$(jq -r .version "$dir"/state/.restore-*/workspace-topology.json.backup)" old
      check "the backup path is reported" contains "$(cat "$dir/run.out")" "backup retained"
    else
      check "the previous store is back" equal "$(jq -r .version "$dir/state/workspace-topology.json")" old
      check "never starts with the new store after failure" equal "$events" \
        "$([[ $failure == replace ]] && echo "stop start " || echo "stop start stop start ")"
      check "no transaction is left" bash -c "! ls -d '$dir'/state/.restore-* 2>/dev/null"
    fi
  done
}

test_session_start_retries_a_refused_launch() {
  local dir
  case_dir session-launch
  session_fakes "$dir"
  touch "$dir/refuse-first"
  in_session "$dir" "$ROOT/script/desktop_session.sh" start > "$dir/run.out" 2>&1
  check "start succeeds" equal "$?" 0
  check "launches twice, never with a daemon running" equal "$(tr '\n' ' ' < "$dir/events")" "start start "
}

test_session_checkpoint_stops_a_relaunched_daemon() {
  local dir seen
  # The daemon looks gone once, then is back; or is back before anyone looks.
  for seen in "exit 1" true; do
    case_dir "session-relaunch-${seen% *}"
    session_fakes "$dir"
    touch "$dir/running" "$dir/relaunch" "$dir/state/workspace-topology.json"
    fake "$dir/bin" pgrep "[ ! -f \"$dir/running\" ] && [ -f \"$dir/relaunch\" ] && { rm \"$dir/relaunch\"; touch \"$dir/running\"; $seen; }
[ -f \"$dir/running\" ] && echo 123; [ -f \"$dir/running\" ]"
    in_session "$dir" "$ROOT/script/desktop_session.sh" checkpoint "$dir/saved" > "$dir/run.out" 2>&1
    check "checkpoint succeeds" equal "$?" 0
    check "the relaunched daemon is stopped too" equal "$(tr '\n' ' ' < "$dir/events")" "stop stop "
    check "no daemon is left" test ! -e "$dir/running"
  done
}

test_failed_install_recovers_old_bundle_and_service() {
  local dir bundle version
  case_dir install
  for bundle in installed staged; do
    version=$([[ $bundle == installed ]] && echo old || echo broken)
    mkdir -p "$dir/$bundle/Contents/MacOS"
    plutil -create xml1 "$dir/$bundle/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string com.qeude.defi "$dir/$bundle/Contents/Info.plist"
    echo "$version" > "$dir/$bundle/version"
    fake "$dir/$bundle/Contents/MacOS" defi "if [ \"\$1 \$2\" = 'service stop' ]; then rm -f \"\$HOME/running\"; exit 0; fi
if [ \"\$1 \$2\" = 'service start' ]; then $([[ $version == broken ]] && echo 'exit 3' || echo 'touch "$HOME/running"; exit 0'); fi
[ \"\$1\" = status ] && [ -f \"\$HOME/running\" ]"
  done
  mkdir -p "$dir/Applications"
  mv "$dir/installed" "$dir/Applications/Defi.app"
  touch "$dir/running"
  fake "$dir/bin" codesign 'for a in "$@"; do case "$a" in --extract-certificates=*) echo same-cert > "${a#*=}0" ;; esac; done
for a in "$@"; do [ "$a" = -dr ] && echo "designated => same-requirement"; done; exit 0'
  fake "$dir/bin" pgrep '[ -f "$HOME/running" ] && echo 123'
  fake "$dir/bin" pkill 'rm -f "$HOME/running"'
  fake "$dir/bin" ditto 'cp -R "$1" "$2"'
  HOME="$dir" PATH="$dir/bin:$PATH" "$ROOT/script/build_and_run.sh" --install-staged "$dir/staged" --verify > "$dir/run.out" 2> "$dir/err"
  check "a broken bundle fails installation" bash -c "[ $? -ne 0 ]"
  check "it says it restores" contains "$(cat "$dir/err")" "restoring the previous bundle"
  check "the old bundle is back" equal "$(cat "$dir/Applications/Defi.app/version")" old
  check "the old service runs again" test -e "$dir/running"
  check "no install transaction is left" bash -c "! ls -d '$dir'/Applications/.Defi-install.* 2>/dev/null"
}

test_signing_requires_same_certificate_and_requirement() {
  local dir certificate requirement expected
  case_dir signing
  mkdir -p "$dir/installed" "$dir/staged"
  fake "$dir/bin" codesign 'p="${!#}"; for a in "$@"; do case "$a" in --extract-certificates=*) cp "$p/certificate" "${a#*=}0" ;; -dr) echo "designated => $(cat "$p/requirement")" ;; esac; done; exit 0'
  echo certificate-A > "$dir/installed/certificate"
  echo requirement-A > "$dir/installed/requirement"
  while read -r certificate requirement expected; do
    echo "$certificate" > "$dir/staged/certificate"
    echo "$requirement" > "$dir/staged/requirement"
    PATH="$dir/bin:$PATH" "$ROOT/script/check_signing.sh" "$dir/installed" "$dir/staged" >/dev/null 2>&1
    check "$certificate with $requirement exits $expected" equal "$?" "$expected"
  done <<'CASES'
certificate-A requirement-A 0
certificate-B requirement-A 1
certificate-A requirement-B 1
CASES
}

test_unlisted_installed_certificate_names_the_identity() {
  local dir out
  case_dir signing-identity
  mkdir -p "$dir/script" "$dir/Applications/Defi.app"
  cp "$ROOT/script/resolve_signing_identity.sh" "$dir/script/"
  fake "$dir/bin" codesign 'for a in "$@"; do case "$a" in --extract-certificates=*) touch "${a#*=}0" ;; esac; done'
  fake "$dir/bin" openssl 'echo "sha1 Fingerprint=AB:CD"'
  fake "$dir/bin" security 'case " $* " in *" -v "*) ;; *) echo "  1) ABCD \"Defi Release\" (CSSMERR_TP_NOT_TRUSTED)" ;; esac'
  out="$(env -u DEFI_CODESIGN_IDENTITY -u DEFI_DEVELOPMENT_TEAM HOME="$dir" PATH="$dir/bin:$PATH" "$dir/script/resolve_signing_identity.sh" 2>&1)"
  check "it still refuses to choose" equal "$?" 1
  check "it says how to sign with the same identity" contains "$out" "DEFI_CODESIGN_IDENTITY='Defi Release'"
}

test_invalid_build_mode_fails_before_build_or_install() {
  local out
  CURRENT=build-mode
  out="$("$ROOT/script/build_and_run.sh" --typo 2>&1)"
  check "exits 2" equal "$?" 2
  check "prints usage" contains "$out" "usage:"
}

test_stage_without_an_identity_fails_before_the_build() {
  case_dir stage-identity
  mkdir -p "$dir/script" # a copy: the checkout's own .env.local may name an identity
  cp "$ROOT/script/build_and_run.sh" "$ROOT/script/resolve_signing_identity.sh" "$dir/script/"
  fake "$dir/bin" security 'echo "     0 valid identities found"'
  fake "$dir/bin" swift "echo built >> '$dir/swift'"
  env -u DEFI_CODESIGN_IDENTITY -u DEFI_DEVELOPMENT_TEAM HOME="$dir" PATH="$dir/bin:$PATH" DEFI_STAGING_ROOT="$dir/stage" \
    "$dir/script/build_and_run.sh" --stage > "$dir/out" 2>&1
  check "exits 1" equal "$?" 1
  check "names the missing identity" contains "$(cat "$dir/out")" "No Apple Development signing identity found."
  check "never builds" test ! -e "$dir/swift"
}

test_workflow_tests_rerun_only_for_their_own_files() {
  local dir run
  case_dir rerun
  fixture_root "$dir"
  run() { DEFI_TEST_CEILING=30 "$dir/script/unit_tests.sh" 2>/dev/null; }
  check "a first run includes them" contains "$(run)" "fixture workflow check"
  mkdir -p "$dir/script/tools/.build"
  echo product > "$dir/script/tools/.build/product"
  check "build products do not run them again" equal "$(run | grep -c "fixture workflow check")" 0
  echo "# changed" >> "$dir/script/verify.sh"
  check "a changed script does" contains "$(run)" "fixture workflow check"
  check "a run within its target does not warn" equal "$(DEFI_TEST_TARGET=30 run | grep -c ::warning::)" 0
  check "a slow run passes with a warning" contains "$(DEFI_TEST_TARGET=0 run && echo passed)" "over their 0s target; find the slow one with swift test --no-parallel
passed"
}

test_test_waits_need_a_reason() {
  case_dir test-waits
  printf "func a() async throws {\n  try await Task.sleep(for: .seconds(1))\n}\n" > "$dir/A.swift"
  check "an unexplained sleep fails" bash -c "! '$ROOT/script/check_test_waits.sh' '$dir' > /dev/null"
  printf "func a() async throws {\n  // real-time: a real callback\n  try await Task.sleep(for: .seconds(1))\n}\n" > "$dir/A.swift"
  check "an explained sleep passes" "$ROOT/script/check_test_waits.sh" "$dir"
}

test_agent_context_budget_is_current() {
  CURRENT=agent-context
  # A change to AGENTS.md or a skill updates the budget in the same commit, so review sees the cost.
  check "budget matches script/agent_context.sh" equal "$("$ROOT/script/agent_context.sh")" "$(cat "$ROOT/.agents/context-budget.txt")"
}

test_the_tools_build_only_when_their_sources_change() {
  local tools
  case_dir tools-build
  tools="$dir/checkout/script/tools"
  fake "$dir/bin" swift "echo built >> '$dir/builds'
[ ! -e '$dir/broken' ] || exit 1
mkdir -p '$tools/.build/release' && printf '#!/bin/bash\n' > '$tools/.build/release/defi-dev' && chmod +x '$tools/.build/release/defi-dev'"
  mkdir -p "$tools/film_kit"
  cp "$ROOT/script/dev.sh" "$dir/checkout/script/"
  echo source > "$tools/film_kit/Film.swift"
  build() { PATH="$dir/bin:$PATH" "$dir/checkout/script/dev.sh" --build; }
  builds() { wc -l < "$dir/builds" | tr -d ' '; }
  build > /dev/null
  check "prints the binary" equal "$(build)" "$tools/.build/release/defi-dev"
  check "unchanged sources build once" equal "$(builds)" 1
  echo changed > "$tools/film_kit/Film.swift"
  touch "$dir/broken"
  check "a failed build fails the command" not build
  rm "$dir/broken"
  build > /dev/null
  check "changed sources build until one succeeds" equal "$(builds)" 3
  mv "$dir/checkout" "$dir/moved"
  PATH="$dir/bin:$PATH" "$dir/moved/script/dev.sh" --build > /dev/null
  check "a moved checkout builds again" equal "$(builds)" 4
}

test_prove_verdicts_and_exit_codes() {
  local name base head expected out code
  case_dir prove
  # A canned run: meta.json, then each side as its desktop run leaves it.
  prove_run() { # prove_run NAME MODE KIND
    out="$dir/$1"
    mkdir -p "$out/base" "$out/head" "$out/bench/base" "$out/bench/head"
    jq -n --arg mode "$2" --arg kind "$3" '{mode: $mode, target: "T", kind: (if $kind == "" then null else $kind end),
      base: {rev: "main", sha: "b", label: "b", build_seconds: 1, cached: true}, head: {sha: "h", label: "h-dirty"}}' > "$out/meta.json"
    printf 'build_base 1.5\ndesktop_wait 60\nrun 30\ntotal 95\n' > "$out/times"
  }
  xctest() { # xctest STATE...: an xctest log with one case per state; "crash" starts one that never ends
    local state i=0
    for state in "$@"; do
      i=$((i + 1))
      echo "Test Case '-[DefiMacOSTests.DesktopE2ETests test$i]' started."
      [[ "$state" == crash ]] || echo "Test Case '-[DefiMacOSTests.DesktopE2ETests test$i]' $state (1.0 seconds)."
    done
    echo "Executed $# tests"
  }
  bench() { # bench SIDE LEAKS [running]: a bench log section and summary for scenario T
    echo "== $1" >> "$out/bench.log"
    [[ "${3:-running}" != running ]] || echo running >> "$out/bench.log"
    jq -n --argjson n "$2" '{scenarios: {T: {checks: 4, parking_leak: $n, defects: $n}, other: {defects: 9}},
      examples: {parking_leak: [range($n) | {scenario: "T", action: "switch", t: (10 + .)}],
                 jump: [{scenario: "other", t: 1}]}}' > "$out/bench/$1/summary.json"
    touch "$out/bench/$1/switch-9.5-trace.txt" "$out/bench/$1/switch-12.0-trace.txt"
  }
  verdict() { # verdict NAME EXPECTED_EXIT
    "$ROOT/script/prove.sh" __report "$dir/$1" > "$dir/$1.out" 2>&1
    code=$?
    check "$1 exits $2" equal "$code" "$2"
    check "$1 records its exit" equal "$(jq .exit "$dir/$1/prove.json" 2>/dev/null)" "$2"
  }

  prove_run test-proven test ""; xctest failed > "$out/base/test.log"; xctest passed > "$out/head/test.log"
  verdict test-proven 0
  check "proven fails on base" equal "$(jq -c '[.failsOnBase, .passesOnHead, .head.label]' "$out/prove.json")" '[true,true,"h-dirty"]'
  check "timings recorded" equal "$(jq -c '[.timing.desktop_wait, .base.cached]' "$out/prove.json")" '[60,true]'
  check "summary names the verdict" contains "$(cat "$out/summary.md")" "test T: proven"
  check "prints the summary path" contains "$(cat "$dir/test-proven.out")" "$out/summary.md"
  prove_run test-same test ""; xctest passed > "$out/base/test.log"; xctest passed > "$out/head/test.log"
  verdict test-same 1
  prove_run test-head-fails test ""; xctest failed > "$out/base/test.log"; xctest passed failed > "$out/head/test.log"
  verdict test-head-fails 1
  prove_run test-build test ""; touch "$out/head/build.failed"; xctest failed > "$out/base/test.log"
  verdict test-build 2
  prove_run test-no-match test ""; xctest > "$out/base/test.log"; xctest passed > "$out/head/test.log"
  verdict test-no-match 3
  prove_run test-crash test ""; xctest crash > "$out/base/test.log"; xctest passed > "$out/head/test.log"
  verdict test-crash 3
  prove_run test-skip test ""; xctest skipped > "$out/base/test.log"; xctest passed > "$out/head/test.log"
  verdict test-skip 3

  prove_run scenario-proven scenario parking_leak; bench base 2; bench head 0
  verdict scenario-proven 0
  check "examples keep the scenario's kind" equal "$(jq -c '[.base.defects, (.base.examples | length), .head.defects]' "$out/prove.json")" '[2,2,0]'
  check "an example names the trace after it" equal "$(jq -r '.base.examples[0].trace' "$out/prove.json")" "$out/bench/base/switch-12.0-trace.txt"
  check "the camera is an artifact" equal "$(jq -r '.base.artifacts.camera' "$out/prove.json")" "$out/bench/base/camera.jsonl"
  prove_run scenario-clean scenario ""; bench base 0; bench head 0
  verdict scenario-clean 1
  prove_run scenario-blind scenario ""; bench base 2; bench head 0
  jq '.blind_actions = 3' "$out/bench/head/summary.json" > "$out/s" && mv "$out/s" "$out/bench/head/summary.json"
  verdict scenario-blind 3
  prove_run scenario-broken scenario ""; bench base 2; bench head 0
  jq '.scenarios.T.scenario_error = 1' "$out/bench/head/summary.json" > "$out/s" && mv "$out/s" "$out/bench/head/summary.json"
  verdict scenario-broken 3
  prove_run scenario-app scenario ""; bench base 2; bench head 0 stopped
  verdict scenario-app 2
  prove_run scenario-error scenario ""; bench base 2; echo "== head" >> "$out/bench.log"; echo running >> "$out/bench.log"
  verdict scenario-error 3
  prove_run desktop-failed scenario ""; touch "$out/desktop.failed"
  verdict desktop-failed 3
}

test_prove_waits_for_the_session_to_return() {
  local dir out run
  case_dir prove-desktop
  out="$dir/out"
  mkdir -p "$dir/script" "$out/base" "$out/head"
  cp "$ROOT/script/prove.sh" "$ROOT/script/with_build.sh" "$dir/script/"
  cat > "$dir/script/test_desktop.sh" <<EOF
#!/usr/bin/env bash
trap 'sleep 0.3; touch "$dir/restored"; exit 143' TERM
echo run >> "$dir/runs"
[[ -e "$dir/finish" ]] && { echo "Session not restored; its checkpoint is x"; exit 1; }
sleep 20 & wait
EOF
  chmod +x "$dir/script/test_desktop.sh"
  LOCK_START=0 "$dir/script/prove.sh" __desktop "$out" test T "" b h > /dev/null 2>&1 & run=$!
  await_file "$dir/runs"
  kill -TERM "$run"
  pkill -TERM -P "$run"
  wait "$run"
  check "an interrupted prove reports it" equal "$?" 143
  check "prove outlives the restoration" test -e "$dir/restored"
  check "an interrupted prove starts no other side" equal "$(wc -l < "$dir/runs" | tr -d ' ')" 1
  touch "$dir/finish"
  LOCK_START=0 "$dir/script/prove.sh" __desktop "$out" test T "" b h > /dev/null 2>&1
  check "a session left unrestored fails the desktop phase" equal "$?" 1
}

# Each case owns its directory, lock and state, so they run side by side; output keeps their order.
tests=($(declare -F | awk '{print $3}' | grep '^test_'))
pids=()
trap 'for test in "${tests[@]}"; do [[ -e "$SCRATCH/$test.done" ]] || echo "stopped while running $test"; done; exit 143' TERM
for test in "${tests[@]}"; do
  ( "$test"; touch "$SCRATCH/$test.done"; exit "$FAILURES" ) > "$SCRATCH/$test.out" 2>&1 &
  pids+=($!)
done
for index in "${!tests[@]}"; do
  wait "${pids[$index]}" || FAILURES=$((FAILURES + 1))
  cat "$SCRATCH/${tests[$index]}.out"
done
if [[ "$FAILURES" -gt 0 ]]; then
  echo "$FAILURES verification workflow case(s) failed" >&2
  exit 1
fi
echo "All verification workflow checks passed"
