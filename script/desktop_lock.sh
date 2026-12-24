#!/usr/bin/env bash
# Reserve this user's desktop across Defi worktrees and child commands.
# Usage: desktop_lock.sh [--wait] COMMAND...   run COMMAND holding the reservation (exit 75 when busy)
#        desktop_lock.sh --idle [--wait] COMMAND...
#          only while nobody uses this Mac: no human input for DEFI_DESKTOP_IDLE seconds (30), screen unlocked.
#          Input during the run stops COMMAND, which restores the session, and exits 75. DEFI_DESKTOP_NOW=1
#          skips both, once the person at the Mac agreed to lend it now.
#          With --retry instead of --wait, COMMAND starts over once the Mac is idle again.
#        desktop_lock.sh --check               succeed when this process runs under the reservation
#        desktop_lock.sh --owner               print the holder as JSON, or null
set -euo pipefail

LOCK="${DEFI_DESKTOP_LOCK_PATH:-$HOME/Library/Caches/Defi/desktop-verification.lock}"
OWNER="$LOCK.owner"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

# lockf exits 75 when another process holds the kernel lock; the kernel releases it when the holder exits.
busy() { [[ -e "$LOCK" ]] && ! lockf -k -s -t 0 "$LOCK" true; }

# shortcut: holding is inferred from the inherited path plus a busy lock, which trusts cooperating
# processes; pass a file descriptor instead if a non-cooperating writer ever needs excluding.
held() { [[ "${DEFI_DESKTOP_LOCK:-}" == "$LOCK" ]] && busy; }

# idle_now PRESENCE: nobody has touched this Mac for long enough, and its screen is unlocked.
idle_now() {
  local seconds state
  read -r seconds state <<< "$("$1" desktop-presence)"
  [[ "$state" == free && "$seconds" -ge "${DEFI_DESKTOP_IDLE:-30}" ]]
}

case "${1:-}" in
  --check) held; exit ;;
  --owner) if busy && [[ -s "$OWNER" ]]; then cat "$OWNER"; else echo null; fi; exit ;;
  --owned)
    shift
    if [[ "${1:-}" == --watch ]]; then # --watch PRESENCE TARGET MARKER: the run stops when a person comes back
      ready="$(mktemp -u)"
      mkfifo "$ready"
      "$2" desktop-presence watch $$ "$3" "$4" > "$ready" &
      read -r line < "$ready" || true
      rm -f "$ready"
      [[ "${line:-}" == ready ]] || exit 1
      # Someone came back while this run waited for the lock: checked once the watcher misses nothing.
      idle_now "$2" || { touch "$4.early"; exit 75; }
      caffeinate -du -w $$ &
      shift 4
    fi
    jq -cn --argjson pid $$ --arg cwd "$PWD" --arg report "${DEFI_VERIFICATION_REPORT:-}" \
      '{pid: $pid, cwd: $cwd, acquired_at: now, report: (if $report == "" then null else $report end)}' > "$OWNER"
    exec "$@"
    ;;
esac

wait=0 idle=0 retry=0
while :; do
  case "${1:-}" in
    --wait) wait=1 ;;
    --idle) idle=1 ;;
    --retry) wait=1 retry=1 ;;
    *) break ;;
  esac
  shift
done
[[ $# -gt 0 ]] || { echo "usage: desktop_lock.sh [--wait] COMMAND..., e.g. --wait bash for an interactive reservation" >&2; exit 2; }
held && exec "$@"
[[ "${DEFI_DESKTOP_NOW:-0}" != 1 ]] || idle=0
owned=(--owned)
RETURNED=""
if [[ "$idle" -eq 1 ]]; then
  PRESENCE="${DEFI_DESKTOP_PRESENCE:-$("$(dirname "$SELF")/dev.sh" --build)}"
  RETURNED="$LOCK.returned.$$"
  owned+=(--watch "$PRESENCE" $$ "$RETURNED")
fi
await_idle() {
  local announced=0
  until idle_now "$PRESENCE"; do
    if [[ "$wait" -eq 0 ]]; then
      echo "This Mac is in use or locked. Ask whether to run now (DEFI_DESKTOP_NOW=1) or wait until it is idle (--wait)." >&2
      exit 75
    fi
    [[ "$announced" -eq 1 ]] || echo "Waiting until nobody uses this Mac…" >&2
    announced=1
    sleep "${DEFI_DESKTOP_POLL:-2}"
  done
}
[[ "$idle" -eq 0 ]] || await_idle
if [[ "$wait" -eq 0 ]] && busy; then
  echo "Desktop busy: $(cat "$OWNER" 2>/dev/null || echo "$LOCK")" >&2
  exit 75
fi
mkdir -p "$(dirname "$LOCK")"
export DEFI_DESKTOP_LOCK="$LOCK"
# Keep the file (-k): unlinking a locked inode would let another process lock a new one.
options=(-k)
[[ "$wait" -eq 1 ]] || options+=(-s -t 0)
# An interactive reservation stays in the foreground, where it owns the terminal.
[[ "$idle" -eq 0 && -t 0 ]] && exec lockf "${options[@]}" "$LOCK" "$SELF" --owned "$@"
# The command runs in a background group, which the terminal would stop for reading it.
[[ ! -t 0 ]] || exec < /dev/null

# lockf releases the lock on SIGTERM while its command still runs, so a signal to our process group
# must not reach it: run it in its own group and signal the command's whole tree, as a group signal
# would, so a shell blocked on a synchronous child stops too and then cleans up.
holder=""
forwarded=0
signaled=0
# pgrep exits 1 without a match, and above 1 when it could not list processes: taken for "no child",
# that would release the lock while the command still restores the session.
children() {
  local out code
  for _ in {1..100}; do
    code=0
    out="$(pgrep -P "$1")" || code=$?
    [[ "$code" -gt 1 ]] || break
    sleep 0.05
  done
  echo "$out"
}
# Stopped while its children are listed, a process cannot start one that the signal would miss.
signal_tree() {
  local child
  kill -STOP "$1" 2>/dev/null || return 0
  for child in $(children "$1"); do signal_tree "$child"; done
  kill -TERM "$1" 2>/dev/null || true
  kill -CONT "$1" 2>/dev/null || true
}
forward() {
  signaled=1
  [[ "$forwarded" -eq 0 ]] || return 0
  [[ -n "$holder" ]] || exit 143
  forwarded=1
  local command
  command="$(children "$holder")"
  if [[ -n "$command" ]]; then
    for command in $command; do signal_tree "$command"; done
  else
    kill -TERM "$holder" 2>/dev/null || true
  fi
}
trap forward INT TERM
reserve() { # reserve COMMAND...: run it under the lock and return its status
  local code
  set -m
  # Killed by a hangup, lockf would release the lock while the command still runs.
  (trap '' HUP; exec lockf "${options[@]}" "$LOCK" "$SELF" "${owned[@]}" "$@") &
  holder=$!
  set +m
  while :; do
    signaled=0
    code=0
    wait "$holder" || code=$?
    # Bash reaps exited background jobs before wait returns after a trap, so kill -0 cannot tell
    # whether wait was interrupted or actually collected the child's status.
    [[ "$signaled" -eq 1 ]] || return "$code"
  done
}
while :; do
  code=0
  reserve "$@" || code=$?
  holder=""
  forwarded=0
  if [[ "$retry" -eq 1 && -e "$RETURNED" ]]; then
    rm -f "$RETURNED" "$RETURNED.early"
    echo "Someone came back to this Mac: the run stopped and restored the session. It starts over once idle." >&2
  elif [[ -e "$RETURNED.early" ]]; then
    rm -f "$RETURNED" "$RETURNED.early"
  else
    break
  fi
  await_idle
done
if [[ "$idle" -eq 1 && -e "$RETURNED" ]]; then
  rm -f "$RETURNED"
  echo "Someone came back to this Mac: the run stopped and restored the session. Rerun it later." >&2
  exit 75
fi
exit "$code"
