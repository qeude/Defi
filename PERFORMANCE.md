# Defi performance initiative

This document records the performance and native-integration contract agreed
before implementation. The initiative targets macOS 26 and later.

## Outcome

Defi should feel like part of macOS because it remains stable and responsive,
not because it replaces the compositor. Priorities, in order, are:

1. No glitches, rollbacks, focus oscillation, or lost input.
2. Low input latency.
3. Smooth, refresh-aware motion.
4. Low CPU, memory, wakeup, and energy cost.

Real windows move through public Accessibility, under a captured overlay that
draws the motion, and private APIs never move third-party windows
([macOS authority](docs/internals/macos-authority.md)).

## Performance contract

For applications that can service Accessibility writes within the display
refresh budget:

- input event to planned native update: P95 at or below 4 ms
- input event to first observed native movement: P95 at or below 16.7 ms
- input event to converged final frame: P95 at or below 50 ms
- command intake never waits for a latency-sensitive application
- idle CPU and wakeups remain near zero and are reported with every benchmark

P50, P95, and P99 are reported. Optimization prioritizes visible tail latency
over improving an already-fast average. Remaining P99 outliers must be
attributed to Defi, an application, Accessibility, or macOS.

These measurements are not input-to-photon. They correlate the hardware event
timestamp with command planning, the first successful Accessibility write, the
first subsequently observed native frame, final convergence, and confirmed
focus. Installed-build validation separately checks the visible result.

## Interaction invariants

When idle, the daemon schedules its next discovery watchdog deadline instead
of running a repeating heartbeat. Platform events still wake it immediately.
`timerHz=0` reports this one-shot mode or an inactive desktop session, whose
timer is disarmed. Pending repairs without progress fall back to 2 Hz after
two seconds; pending focus retains the faster follow-up cadence.

Overview preview fades share the screen's display link with viewport motion.
Opacity-only frames reuse the current projection, and unchanged presentations
do not request another draw.

- Speculative navigation is latest-wins.
- A stale completion cannot restore older focus, layout, frames, or visibility.
- The latest human focus intent wins. Without new human intent, delayed or
  redundant platform events do not create focus changes.
- Confirmed native focus is followed without issuing a duplicate focus write.
- Focus moves as soon as its target has a safe visible frame; it does not wait
  for unrelated windows or the full animation.
- Horizontal position-only motion advances on one shared timeline, pausing
  while any participating application lane is busy. Vertical transitions and
  resizing retain their conservative latency budget and coherent fallback.
- A command that changes no state performs no layout, persistence, menu, border,
  focus, or Accessibility work.
- Monitor state, layout work, animation, and parking remain isolated.

## Transient windows and pointer focus

- Dialogs, sheets, and modals inherit their owner's monitor and workspace when
  Accessibility exposes ownership.
- When ownership is unavailable, Defi uses an unambiguous focused window from
  the same application, then the transient window's own geometry.
- A background transient never activates a workspace by itself.
- While a modal is open, pointer focus may enter the modal or its descendants
  but cannot focus a window behind it.
- A real click, Dock action, or Command-Tab remains authoritative.
- Closing a modal does not synthesize focus; Defi waits for the next human action
  or confirmed native focus.
- Visible unmanaged popovers continue to block pointer focus from passing
  through to a managed window below them.

## Inter-monitor commands

The performance work is followed by two explicit commands:

```text
move-column-to-monitor left|right|up|down
move-window-to-monitor left|right|up|down
```

- Directions use physical monitor topology. No monitor in the requested
  direction is a strict no-op without frame or focus writes.
- The destination is the active workspace of the target monitor.
- A moved column retains its full stack and is inserted after the destination's
  focused column.
- A moved tiled window becomes an independent column; it never joins a stack
  implicitly.
- Pixel widths scale with the source-to-destination viewport ratio. Fractional
  widths retain their semantic value.
- Focus follows the moved window or column and the target monitor becomes active.
- Floating windows remain floating, keep their size, and are rebased inside the
  destination viewport.
- A transient cannot move independently; its owner and transient chain move as
  one unit.
- Cross-monitor motion uses the normal animation only while Accessibility keeps
  pace. Otherwise it commits one final frame.
- Generated column bindings use `<mod>-shift-cmd-<arrow>` and
  `<mod>-shift-cmd-h/j/k/l`. The single-window command is available to the CLI
  and custom key bindings without a generated shortcut.
- Local `move-column left|right` never implicitly crosses a monitor boundary.

## Benchmark matrix

Run every relevant interaction with:

- 1, 10, and 30 managed windows
- one fast application, one latency-sensitive application, and mixed processes
- one and two monitors
- 60 Hz and 120 Hz refresh rates when hardware permits
- ordinary navigation and short command bursts
- native click, Dock, and Command-Tab focus
- modal creation, hover, click, and dismissal
- monitor connection, disconnection, and geometry changes

Deterministic tests gate CI. Desktop performance runs are reproducible and
report regressions, but variable Accessibility timings do not create a flaky
automatic CI failure. An unexplained installed-build regression blocks manual
promotion.

## Release performance check

Before tagging, `script/dev.sh perf-release [BASE [CANDIDATE]]`
measures the candidate against the previous release tag and writes
`dist/perf/<run>/report.md` and `results.json`. A candidate whose version
differs from the base also writes `perf/releases/v<version>.json` and `.md`.
Commit them on the version-bump branch. The Release workflow refuses a tag
without them. It never fails on the numbers: an unexplained regression blocks
promotion by a maintainer, as above.

It runs in the `defi-e2e` Tart VM. The other places were rejected:

- GitHub-hosted macOS runners grant no Accessibility to a signed daemon and
  run on varying hardware, so results from two releases are not comparable.
- The user's Mac needs the desktop reservation, interrupts the user, and
  measures whatever else is open.
- The VM can run the real daemon: SIP is off, its TCC rows grant
  `~/Applications/Defi.app`, and nothing on the host desktop moves.

The VM has no overlay drawing (`overviewPermission=disabled`), one 60 Hz
display, and 4 slow virtual CPUs. Its absolute numbers exceed the budgets and
describe the Accessibility path, not hardware results; the report shows the
budgets for reference. Its value is the comparison. Both builds are built from
clean worktrees and measured in one VM session, so host, guest, and macOS
changes between releases cancel out. Stored results of older releases are a
history, not a baseline.

Each round installs one build, starts its daemon with a fixed config, opens six
fixture windows, sends 120 `focus-column` commands at a 250 ms pace sweeping
across the strip, and records `defi status` and idle CPU over 10 s. Five rounds
per build alternate which build goes first. Input time is IPC receipt, not a
hardware event; that is a consistent offset for both builds. Window motion is
timed by the fixture: each window logs its own `windowDidMove`, and the report
pairs those times with each command's input time from the daemon's diagnostics
log, both on the guest's uptime clock. The first and last move before the next
command give input to first and last window move; a command that moves no
window gives no sample. The daemon's own observed and converged metrics are
not used here: they wait for a later Accessibility read, so they follow the
read cadence rather than the motion. A round in which the daemon planned no
command measured nothing; the report leaves it out and names it.

The report also counts the Accessibility work of each round: successful
position and size writes, and attribute reads. The same scenario asks for the
same work, load barely changes position writes, and one position write is one
window moved, so the table shows a daemon that does more platform work even
when no timing percentile moves. Size writes and attribute reads are reported
for context: a round makes only a handful of size writes, and attribute reads
follow the snapshot estimator, which load and caching move a lot.

Position writes count only the writes that hold. A park macOS pulls back — from
under a side Dock, for example — is retried and never counted, so the number
follows landing work rather than attempted work: a rise can mean parking began
to land, a drop that writes began to fail. Explain a shift in either direction
before reading it as cost.

A loaded variant, with every core busy or with a shader loop holding the GPU,
was measured on 2026-11-24 and rejected for this lane. Load does expose stalls
the idle run hides — first-write P99 reached 204 ms, convergence P95 doubled,
and 43 % of commands saw no movement before being superseded — but per-round
P95 under load spanned three to seven times its value and the two builds'
verdicts inverted. Loaded rounds say that load hurts, not which build to ship.

### Noise threshold

A candidate P50 or P95 is a regression only when all three hold:

1. its median over rounds is more than 25 % above the base median,
2. by more than 1 ms, and
3. every candidate round is worse than every base round.

Rule 3 is a rank test. With five rounds each and no real change, all five
candidate rounds land above all five base rounds with probability 1/252
(0.4 %), so eleven gated values raise a false alarm in about 4.3 % of runs.

A candidate position-write count is a regression only when its median over
rounds is more than 10 % above the base and every candidate round is above
every base round. Counts have no tail, so neither the millisecond floor nor the
25 % latency threshold fits them.

Single rounds vary too much to judge alone. In the first run (v0.8.0 against
main, 2026-11-07), each build's planning P95 ranged over about 1.2–3.0 ms
across rounds and convergence P95 over 280–878 ms. Main's median planning P95
was 96 % and 1.25 ms above v0.8.0's, which passes rules 1 and 2, yet its rounds
overlapped v0.8.0's: rule 3 correctly treats it as noise. Rules 1 and 2 drop
real but negligible shifts, such as a few tenths of a millisecond of planning.
P99 of about
120 samples is near the worst sample and is reported, never flagged.

## Delivery order

Implementation status: complete for the public Accessibility backend. Command
generations correlate input, planning, the first successful Accessibility
write, the first subsequently observed native frame, final convergence, and
confirmed focus. `defi status` reports bounded N/P50/P95/P99 samples, per-app
AX latency, and `defi trace` exposes individual correlated events. The installed
benchmark reports CPU and memory after returning to the initial focus.

1. Correlate input, planning, frame submission, observation, convergence, and
   focus; add percentile and resource reporting.
2. Remove repeated main-thread work, strict-no-op work, global layout work for a
   local change, and polling or blocking IPC from the input path.
3. Bound Accessibility tail latency per process while preserving final
   convergence and responsive command intake.
4. Enforce normalized focus authority, transient ownership, and modal pointer
   behavior.
5. Add and validate the two inter-monitor commands.
6. Evaluate the authorized private position/size backend where measured
   public-API limits violate the contract; ship it only when a normal signed
   process can mutate third-party frames and measurably improve the tail.

## Measured result

Revalidation on 2026-09-04 with 10 windows and one 120 Hz display did not
establish a general latency gain from the focus and animation fixes. Planning
and observed-convergence P95 remained above budget. The historical measurements
below describe a different hardware setup.

The final installed-build run on 2026-08-19 used one 2560×1362 viewport at
120 Hz, 14 managed windows across nine applications, and 20 ordinary column
navigation commands. It reported:

| Metric | P50 | P95/P99 |
| --- | ---: | ---: |
| input to plan | 1.53 ms | 2.97 ms |
| input to first successful AX write | 7.96 ms | 24.35 ms |
| input to first fresh frame observation | 84.00 ms | 160.51 ms |
| input to fresh final-frame convergence | 84.00 ms | 160.51 ms |
| input to confirmed focus | 111.79 ms | 283.35 ms |

The Defi-owned planning budget is met. The remaining tail begins after frame
submission and is attributed per process by `axAppDetails`; in this run the AX
EMA ranged from 0.9 to 13.9 ms. A fresh frame observation requires a later
public AX snapshot, so it is intentionally slower than the first successful
native write and is not a proxy for first pixel. Measuring input-to-photon would
require the rejected Screen Recording permission. Idle sampling after
settlement reported 0.0% CPU and 15 MiB resident memory with the timer at 2 Hz.

Validation covered the full deterministic suite and all 17 real-desktop tests
with Accessibility permission, including hotkey intake while the MainActor is
blocked, native focus, rapid latest-wins focus, pointer tracking, cursor warp,
animation convergence, one-pixel anchors, parking, and rollback repair. A
partial IPC client held open for three seconds did not delay a concurrent status
request (47 ms).

Only one 120 Hz display was available. Two-display routing, disconnected-display
migration, physical directions, width scaling, floating rebasing, transient
chains, and no-target no-ops are covered deterministically; physical two-display
and 60 Hz runs remain hardware-dependent validation, not an implementation gap.

A private frame path was evaluated on the signed installed build with
Accessibility permission. `SLSMoveWindow` succeeded on a Defi-owned probe
window but returned `CGError` 1000 for a third-party window. The group-move and
transform variants returned success without changing the third-party bounds or
transform. Defi therefore keeps the public backend, and the probe and the
experimental backend policy were removed.

## Completion

The initiative is complete when the contract holds on benchmarked hardware,
the remaining P99 outliers are attributed, no avoidable work remains on the
input path, and further improvement would require a rejected permission or
fragility.

Before handoff, run:

```sh
swift build
swift test
./script/build_and_run.sh --verify
./script/test_desktop.sh
```

Installed-build checks exercise realistic clicks and short command sequences,
restore the initial workspace, and leave exactly one `defi-daemon` process.

Native fullscreen, trackpad gestures, overview, Settings UI, and visual polish
are outside this initiative.

## Deterministic interaction checks

The first-version interaction checks run without a daemon or Accessibility
permission. Swift Testing runs independent cases in parallel:

```sh
swift test --filter 'FocusStateTests|NativeFocusTests|AnimationTests|FrameCommitTests'
```

The scenarios cover late focus results after native activation or session
interruption, forward and reverse animation retargeting from completed frames,
clock stalls at 60/120 Hz, and a completed target alongside an unfinished AX
lane. Deferred sizes, parking, and newer frame generations must still block
readiness. Clock delay extends motion instead of skipping directly toward its
final frame.

Use `swift test` for the full parallelizable logic suite. Reserve
`./script/test_desktop.sh` and installed-build interaction checks for a serial
integration pass: only one desktop test run or daemon may own the session.
These deterministic checks establish ordering and readiness guarantees, not a
measured end-to-end latency gain. Trackpad navigation remains outside V1.

## Persistent diagnostics

Defi will keep a bounded local diagnostic record so intermittent latency,
focus, frame, and parking problems can be investigated after ordinary use.
Diagnostics must not add synchronous file I/O or Accessibility work to the
input path.

The always-on record contains one compact entry per command with wall-clock and
monotonic timestamps, build and daemon session identifiers, command generation,
monitor, workspace, managed window, application bundle ID and process ID, the
command result, and the measured planning, first-write, observation,
convergence, and focus latencies. A diagnostic marker adds the recent detailed
trace. Target and observed frames, Accessibility writes, retries,
cancellations, stale work, dropped frames, and repairs are recorded only for an
anomaly or a diagnostic marker.

Diagnostic storage uses three rotating files of at most 10 MiB each. Files
survive daemon restarts and application updates; rotation replaces the oldest
file. Writes run outside the input path on a low-priority queue.

`diagnostic-mark` records the current status and recent in-memory trace without
changing focus, layout, frames, or visibility. It has no generated default
binding. The development configuration binds `hyper-d` to it.

Diagnostics never record window titles, document names or contents, typed text,
or complete configuration files. Application bundle IDs, process IDs, window
IDs, monitor IDs, workspace IDs, geometry, and timing data are diagnostic data
and may be included.

Investigation order is:

1. user diagnostic markers
2. broken invariants and automatic repairs
3. per-application P95 and P99 latency outliers
4. slow animation without a focus or frame error

The first investigation compares the installed daemon's reported input-to-plan
P95 with the 4 ms contract and the 2.97 ms installed benchmark above. It must
determine whether the higher observed value is input queueing or incorrect
timestamp attribution before optimizing layout code.
