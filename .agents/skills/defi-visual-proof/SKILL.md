---
name: defi-visual-proof
description: Prove a visible Defi change is smooth before claiming it: animation, overlay, gesture, flicker, jump, rollback or focus glitch. Use before saying such a change works, and before showing the maintainer a before/after video.
---

# Defi visual proof

The maintainer judges motion by eye, and an agent that calls a change smooth
without measuring it gets "toujours pas fluide" back. Measure first, film
second, watch your own film frame by frame third, and only then show it.

## 1. Pick the lane

- **VM (default)**: the `defi-e2e` guest draws the overlay once Defi holds
  Screen Recording. It runs the glitch bench and films without touching the
  maintainer's desktop.
- **Maintainer's Mac, under `script/desktop_lock.sh`**: only for what the VM
  cannot show: real 120 Hz cadence, three- and four-finger trackpad gestures,
  real third-party apps. Use a staged bundle and a scratch `--config`.

Say which lane each claim comes from. A VM recording proves nothing about
120 Hz, and the VM has no multitouch device.

## 2. Measure base and candidate

Interleave both builds and run several trials: one run cannot judge a change,
because controls vary by more than most effects.

- **Glitches** (flicker, jumps, focus errors, incoherent states), in the VM:
  `script/glitch_vm.sh OUT base=BUNDLE cand=BUNDLE -- --scenarios LIST`, then
  `script/dev.sh glitch-table base=OUT/base cand=OUT/cand`. Scenarios:
  columns, workspaces, windows, activation, overview, fullscreen, restart,
  slow, displays, settings, hidden-close, pinned, app-switch, requested.
- **Cadence** (render gaps inside motion, hitches, start lateness, CPU), on a
  real display: `script/dev.sh fluidity-probe OUT --bundle base=… --bundle cand=…`,
  with `DEFI_PROBE_REST=4` to match daily use, then `fluidity-report` against
  pooled base trials.

Done when no defect count rose and no cadence metric got worse beyond the
pooled base range. Report the numbers and the trial count.

## 3. Film

- Grant Screen Recording the way a user has it, then confirm the overlay draws:
  the `ribbon-proxy` log category says `present`, not `fallback`.
- Record the same short human-paced sequence on base and candidate.
- For a trackpad change, show the gesture beside the screen.

## 4. Watch it yourself

Extract frames around every motion and look at each one. Look for: a window
in two places, a blank or flashing frame, a jump instead of a slide, motion
that reverses, a snap at landing, the overlay missing. A per-frame difference
spike points at a flash; the GlitchCamera's `camera.jsonl` does the same
in the bench.

Done when you can name the frame range of each motion in both videos and say
what each shows. Anything you saw, report; never show a video you did not watch.

## 5. Show

A side-by-side before/after, embedded with an absolute path, plus one or two
lines on what it shows and the numbers from step 2. Name what you could not
measure instead of calling it smooth.

## Traps

- Screen capture cannot judge 120 Hz: `screencapture` writes variable-rate
  frames (read times with `ffprobe`), ScreenCaptureKit delivers about 60 fps.
  Cadence comes from Instruments renders, which `fluidity-probe` reads.
- A ribbon motion leads by two frames: a ~25 ms gap after the commit is the
  lead, not a hole.
- Stop `xctrace` with `-INT`, never `-KILL`; delete each `.trace` and
  `$TMPDIR/instruments*.ktrace` once exported (AGENTS.md, disk).
- Border panels never appear in captures: set
  `[decorations.borders] capture_enabled = true` in a scratch config to film them.
- In the guest, Defi's Screen Recording grant is the `com.qeude.defi` row of
  the system TCC.db plus the daemon path row; touch only Defi's rows, and
  restore them afterwards.
- Read "Tried without a gain beyond noise" in `docs/internals/ribbon-motion.md`
  before measuring an idea.
- Screenshot a UI variant before trusting its timing: an empty panel wins any A/B.
