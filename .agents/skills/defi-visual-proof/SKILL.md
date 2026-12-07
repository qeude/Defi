---
name: defi-visual-proof
description: Prove a visible Defi change is smooth and glitch-free before claiming it: animation, overlay, parking, gesture, flicker, jump, rollback, focus glitch, frame rate. Use before saying such a change works, before showing a before/after video, and to A/B a performance change.
---

# Defi visual proof

Tests prove where windows land and in what state; this skill proves how they
get there, on screen. Spend proof in proportion to risk: every visible change
gets one real pass, a bug fix proves it fails on `main`, and only a change to
the motion pipeline pays for statistics. CI and `verify-desktop` certify the
rest.

## 1. Every visible change: one real pass

1. A wrong state (focus, workspace, parking target, pinned column, restart) is
   a test at the lowest layer that fails, run with `script/dev.sh verify`:
   `RibbonProxyTests` covers the motion plan, `ParkingTests` the parking
   spots, the desktop tests real windows.
2. Stage the candidate (`DEFI_STAGING_ROOT=DIR script/build_and_run.sh
   --stage`, with the installed app's signing identity), run it in the VM
   (load the `defi-vm` skill), and confirm the overlay draws: the
   `ribbon-proxy` log says `present`, not `fallback`.
3. Film the touched interaction once, at human pace, as a user would use it.
4. Extract the frames around each motion and look at every one: a window in
   two places, a blank or flashing frame, a jump instead of a slide, motion
   that reverses, a snap at landing, the overlay missing.

Done when you can name each motion's frame range and say what it shows. Fix
anything rough and repeat. This takes minutes; most changes stop here.

## 2. A visual bug fix: prove it on `main`

Film the same sequence on `main` and the candidate: the defect must show on
`main` and not on the candidate. When the defect is a bench kind (flash, jump,
two-step, parking leak, bare desk), one bench run of each on its scenario is
the proof: `script/glitch_vm.sh OUT main=MAIN cand=CAND -- --scenarios NAME`,
then `script/dev.sh glitch-table main=OUT/main cand=OUT/cand`.

## 3. Motion pipeline or timing: measure

Only for a change to the ribbon, the overlay, parking, AX write timing, or
frame pacing. Run both lanes at once; they take different locks.

- **Glitches, VM**: the step 2 command on the scenarios the change reaches:
  columns, workspaces, windows, activation, overview, fullscreen, restart,
  slow, displays (with `DEFI_VM_SECOND_DISPLAY=1`), settings, hidden-close,
  pinned, app-switch, requested. A scenario takes about 30 seconds per build.
  Counts that match need nothing more; where they differ, run two more trials
  of each build on that scenario. On `main`, `columns` and `slow` vary by 5 to
  10 defects between trials, while `restart`, `workspaces`, `pinned`,
  `app-switch` and `hidden-close` repeat the same count.
- **Cadence, maintainer's Mac**, under `script/desktop_lock.sh`, with a
  scratch `--config`; the maintainer lends it for sessions under 15 minutes.
  `DEFI_PROBE_REST=4 script/dev.sh fluidity-probe OUT --bundle base=…
  --bundle cand=… --trials 3 --only ACTION`, then `script/dev.sh
  fluidity-report OUT --base base`. One action takes about a minute per
  trial. The probe waits for 10 idle seconds before it starts and restores
  the session afterwards.

A regression is a scenario or metric whose candidate trials all sit beyond
every base trial, or a scenario steady at 0 on `main` that is not on the
candidate. Steady non-zero counts on `main` are known defects.

To diagnose a defect, read `OUT/LABEL/summary.json` under `examples`: each
names its action, window label and time `t`; the `*-trace.txt` named after
the nearest action holds Defi's trace, and `camera.jsonl` what the screen
showed. When the cause is a state, write the test first.

## 4. Show

A before/after embedded by absolute path, one or two lines on what it shows,
any numbers from step 3, and the lane behind each claim: the VM runs at 60 Hz
and has no multitouch, so 120 Hz cadence and three- or four-finger gestures
need the maintainer's Mac. Name what you could not measure. Show only a video
you watched.

## Traps

- Screen captures run at about 60 fps and cannot judge 120 Hz; cadence comes
  from Instruments renders, which `fluidity-probe` reads. `screencapture`
  writes variable-rate frames: read their times with `ffprobe`.
- A ribbon motion leads by two frames: a ~25 ms gap after the commit is the
  lead, not a hole.
- Border panels never appear in captures: set `[decorations.borders]
  capture_enabled = true` in the scratch config to film them, or read their
  frames instead.
- The bench's camera reads fixture colours: any setting that changes them,
  such as `inactive_dim`, fakes disappearing windows. Run it with the VM's
  scratch config, never the maintainer's.
- A `start_jump` on a window entering from the screen edge often measures its
  first visible pixel, not its start: check the trace before counting it.
- Stop `xctrace` with `-INT`, never `-KILL`; export the numbers, then delete
  the `.trace` and `$TMPDIR/instruments*.ktrace`.
- Read "Tried without a gain beyond noise" in `docs/internals/ribbon-motion.md`
  before measuring an idea.
- Screenshot a UI variant before trusting its timing: an empty panel wins any
  A/B. Likewise prove a scripted click landed before timing what it opens.
