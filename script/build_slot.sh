#!/usr/bin/env bash
# Runs a build in one of this Mac's build slots, which every Defi worktree shares: a Swift build uses every
# core and over 1 GB per compiler process, so more than a few at once swap and all finish later.
# Usage: script/build_slot.sh COMMAND...
# There is one slot per 6 CPUs, rounded up, or DEFI_BUILD_SLOTS; 0 turns the limit off. A build that waited
# DEFI_BUILD_SLOT_WAIT seconds (600) starts anyway, so a stuck build never blocks the others for good.
set -euo pipefail
[[ $# -gt 0 ]] || { sed -n '4p' "$0" | sed 's/^# //' >&2; exit 2; }
slots="${DEFI_BUILD_SLOTS:-$(( ($(sysctl -n hw.ncpu) + 5) / 6 ))}"
# A command that holds a slot may run this script again.
[[ "$slots" -gt 0 && -z "${DEFI_BUILD_SLOT_HELD:-}" ]] || exec "$@"
export DEFI_BUILD_SLOT_HELD=1
directory="${DEFI_BUILD_SLOT_DIR:-$HOME/Library/Caches/Defi/build-slots}"
mkdir -p "$directory"

# Perl holds the kernel lock while the command runs and closes it in the command, whose helper processes
# can outlive the build. The kernel frees the slot however Perl ends.
exec perl -e '
  use strict; use warnings; use Fcntl ":flock"; use POSIX ":sys_wait_h"; use Time::HiRes qw(time sleep);
  my ($directory, $slots, $limit, @command) = @ARGV;
  my ($start, $said, $lock) = (time, 0);
  WAIT: while (1) {
    for my $slot (1 .. $slots) {
      open(my $file, ">>", "$directory/$slot") or die "$directory/$slot: $!\n";
      if (flock($file, LOCK_EX | LOCK_NB)) { $lock = $file; last WAIT }
    }
    if (time - $start >= $limit) { print STDERR "No build slot after ${limit}s; building anyway\n"; last }
    print STDERR "Waiting for one of $slots build slots on this Mac\n" unless $said++;
    sleep 0.2;
  }
  printf STDERR "Waited %.0fs for a build slot\n", time - $start if $said;
  my $child;
  # The command gets each signal once: from the terminal with this process, or passed on from here.
  # It keeps what it would have ignored: a background job starts with INT ignored.
  my %inherited = map { $_ => $SIG{$_} || "DEFAULT" } qw(INT TERM HUP);
  $SIG{INT} = "IGNORE";
  $SIG{$_} = sub { kill $_[0], $child if $child } for qw(TERM HUP);
  $child = fork // die "fork: $!\n";
  if (!$child) {
    $SIG{$_} = $inherited{$_} for keys %inherited;
    exec { $command[0] } @command or do { print STDERR "$command[0]: $!\n"; POSIX::_exit(127) };
  }
  1 while waitpid($child, 0) < 0 && $!{EINTR};
  exit(WIFSIGNALED($?) ? 128 + WTERMSIG($?) : WEXITSTATUS($?));
' "$directory" "$slots" "${DEFI_BUILD_SLOT_WAIT:-600}" "$@"
