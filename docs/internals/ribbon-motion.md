# Ribbon motion

The ribbon overlay is the only motion system, on every display. It draws each
motion from window pictures, and the real windows move once, through public
Accessibility, underneath it.

## Pierced overlay

An opaque overlay makes macOS report the windows below as occluded: Chromium,
Safari, and Electron windows then pause and resume drawing at every step. An
empty `SLSSetWindowOpaqueShape` on the overlay did not help. An overlay just
short of opaque keeps them drawing, but the compositor then blends every window
and shadow below it, at every frame.

So an opaque backing lies under the pictures, with three missing points inside
each window's first and last frame. A window seen through one point stays
visible to macOS, and the rest of it is not drawn. The pictures above stay at
0.997, because macOS takes a layer at 0.999 for opaque.

Defi asks for the rate the display reports, in Low Power Mode too, and leaves any
limit to macOS. No measurement has been made in that mode.

## Warm-up on the modifier

A ProMotion display slows down at rest, and so does the GPU: the first 100 ms of
a motion then lose one or two frames, for plain layers too. The overlay draws
every frame for 0.4 s when the shortcut's modifier goes down, some 100 ms before
the key, and again when a motion ends with the modifier still held.

It animates the opacity of a black layer over the whole display between 0.001 and
0.004, which changes no pixel. A sub-pixel move of the same layer drew one frame,
after which the display rested again. A command without a modifier, from the CLI
or a trackpad, starts cold. Each press costs WindowServer about 85 ms of CPU on an
M6 at 5120x2880, 120 Hz.

## Ordered at rest

The overlay stays ordered between motions. Ordered at rest, the full-screen
panel makes WindowServer route every pointer move to Defi, even with
`ignoresMouseEvents`: about 5% of a core in a virtual machine while the pointer moves.
Ordering it out a second after each motion and back through `SLSOrderWindow`
before the next first commit cut that to 0.5%, but on a 120 Hz display it
delayed 8 of 32 motion starts past the slowest start of the always-ordered
overlay (up to 75 ms, once 162 ms) and raised late frames from 104 to 135 over
four trials. Alpha 0 or resetting `ignoresMouseEvents` kept most of the pointer
cost.
The panel also gets an empty event shape through `SLSSetWindowEventShape`,
resolved at run time and skipped when missing. That does not remove the pointer
cost: in a probe app with one full-screen transparent panel on a 5K 120 Hz
display, the app used about 1.7% of a core while the pointer moved, with or
without it. Clearing the event mask through `SLSSetWindowEventMask` did not help
either.

## Measured limit

Zero hitches is not reached on any overlay motion, and no public API or tested
private call removes the rest. On a 5K 120 Hz display (M1 Pro), a replica of the
overlay alone drops about 0.4 frames per motion; Defi drops about 3.5. The
difference is the real windows moving under the overlay, translucent or opaque.
`script/tools/fluidity_probe` shows native moves account for about half the
hitches, mostly in the first 100 ms and after 300 ms; the rest belongs to the
start and the landing. Instruments labels about a third "potentially expensive
app update", few "expensive render", and gives the rest no cause.

Controls vary from 1.6 to 3.8 hitches per column navigation, so a single run
cannot judge a change: compare several runs of each variant against several
controls. The probe now also judges cadence: the share of render gaps of at most
10 ms inside each `motion` signpost, and the worst gap. Base runs drift more
between runs than within one, so a gain counts only when every trial lies beyond
every pooled base trial (`script/tools/fluidity_report`).

## A new window

macOS shows a new window at its own size and place before Defi can move it. The
overlay holds the previous picture of the screen from that moment, then the
neighbours make room at once, and the window opens inside its slot when its app
has drawn it at the slot's size: 34 to 131 ms after the neighbours start, over ten
openings. Opening it at once instead showed its first size in a corner of the slot,
over a flat colour, for up to 200 ms. An app that has not drawn within 250 ms opens
with the picture it has, and dissolves into the next one. In dark mode, a light and
empty window counts as not drawn: Dictionary draws one before it turns dark. An
app blocked while it launches keeps the screen still for up to 0.8 s; lifting the hold at 0.5 s showed macOS's placement.

WindowServer answers nobody for 5 to 15 ms while it prepares a window, so a hold that
starts when the window shows came late for one opening in four: macOS's placement
showed for a frame. The app announces the window to Accessibility 20 to 50 ms
earlier, while WindowServer already describes it, undrawn. Defi holds from there, and
lets go when the window proves to be no column. The app is asked for the window's number
off the main thread: it answers only once the window is made, and the main thread reads
WindowServer's list meanwhile, 21 ms in all for an opening. Popovers and sheets are never
announced this way. An app that keeps making other windows, as Photoshop its task bar at
every zoom, gets no early hold until it opens a column.

Nothing announces the first windows of an app being launched, whose Accessibility observer
does not exist yet. Defi looks for them in WindowServer for a second after macOS reports the
launch: they are there about 0.1 s before they show. AppKit makes a helper window next to
them that never shows, so the hold passes to another window still coming when one proves
to be no column. Font Book shows its window 0.5 s after
it makes it: the hold lasts up to 0.8 s. A Mac too busy to report the launch in time
still shows a frame.

Subscribing to an app that launches waits for it to answer: 0.1 s for Preview, 0.5 s for
Font Book. Discovery waits for a first answer on its own queue before it subscribes on
the main thread, which otherwise missed the window and took no key meanwhile. An app that
lets that wait run out counts as asked: the main thread does not ask it again before the
retry, and each retry holds the discovery of the other apps for 0.25 s at most.

A hold that starts early uses the pictures it has: taking new ones waits 30 to 40 ms on
the same busy WindowServer. It is refused when the user typed or scrolled since those
pictures.

A window an app rule floats gets no hold: nothing makes room for it, and the still picture hid
it for 0.4 s. The title decides only once it exists, so when a rule floats a whole app but one
title, a column of that app that names itself late shows macOS's placement first.

## Lead before a motion from rest

The compositor drops frames in the first 50 ms after the commit, while the
native windows move under the overlay; delaying the focus write or the cursor
warp does not change that. A motion from rest starts two frames after its
commit, so its pictures and layers reach the compositor first.

Inside column moves, counted from the moment the motion starts (the `ribbon`
signpost begins at the commit, so the probe also counts the still lead as one
late gap):

| Display | Two frames | A thirtieth of a second |
| --- | --- | --- |
| Fixed 120 Hz external (8 trials each) | 95.7-99.5 % on time, 0.6 late frames per move | 97.5-100 %, 0.3 |
| MacBook Pro built-in, adaptive refresh | about 92 %, half the moves open late | about 96 %, one move in thirty opens late |

The longer lead did not ship. On the built-in display the compositor then ran
some column moves whole at 80 Hz (12 ms gaps), in 6 of 28 trials against none in
20 with two frames; asking for the display's own rate as the minimum, or
animating a one-point layer through the lead, did not prevent it. On the fixed
display it never did (16 trials), but the gain stays inside the spread between
trials and costs 16.7 ms before every motion. `NSScreen.minimumRefreshInterval`
equals `maximumRefreshInterval` on a fixed-rate display, should a per-display
lead be tried again.

Three frames on the fixed display did not ship either: past the lead, column moves
stayed on time 98.1 % against 96.9 % and workspace moves 97.6 % against 96.4 %, trials
overlapping on columns, for 8 ms more before every motion. On an M1 Pro's built-in
display they gained nothing (five trials each: columns 99.0 % against 99.2 %, workspaces
96.7 % against 97.7 %), and no motion ran at 80 Hz with either.

A shorter lead, one frame on the adaptive display only, did not ship either.
With every animation asking for 120 Hz as its minimum, column moves stayed on
time as often (87-93 % against 90-95 % over three trials each, inside the
spread), but Instruments counted more hitches per move than with two frames.

The cheatsheet's closing fade also leads by two frames. Its opening fade has no
lead: two frames made it worse on the adaptive display, and 60 ms on the fixed
one only moved its late frames (12-15 per eight openings against 9-13).

An AppKit cheatsheet (one view drawing every shortcut inside an
`NSGlassEffectView`) looked the same and opened at best slightly better than the
SwiftUI one: 7 to 13 late frames per eight openings against 10 to 17, ranges
that overlap, so SwiftUI stays. What costs is the glass and the tint over it:
an empty glass panel loses 4 to 6, the SwiftUI panel without glass as few.
Flattening the content (`drawingGroup`) or wrapping it in the AppKit glass
gained nothing.

The Overview's keyboard zoom waits for its panel. On a 5K fixed 120 Hz display
the compositor shows the first 60 ms after the panel appears in three frames
(gaps of 25 to 70 ms), whatever animates: the same without the glass fade,
without the corner and crop animations, with the panel kept just short of opaque,
or with the panel left in place and transparent between openings. A zoom that
waits 60 ms opens on time once the daemon is warm (13-14 late frames per eight
openings against 25-27; 40 ms gave half that gain, 80 ms no more). On a display
with adaptive refresh it waits two frames, for the 80 Hz reason above.

The closing zoom waits the same way, unless the fingers or an opening still
running already move the scene. Closed a second after it opened, the Overview
gains nothing from it. Closed after four seconds, which is how it is used, the
compositor showed the zoom's first frame and then nothing for 40 to 70 ms:
eight such holes in eight closings, none with the lead, so the motion is seen no
later than before. Releasing the previews after the zoom instead of before it
did not remove the hole.

The panel's background is an `NSVisualEffectView`, not an `NSGlassEffectView`.
On a 120 Hz built-in display, four openings and closings with the glass held
the compositor 100 to 167 ms five times, long enough to hide half the zoom; the
visual effect view held it twice, and a flat tint never. The two look alike
behind the Overview.

Replacing that live blur with a picture of the wallpaper blurred once is not
worth it. On a 5K display at 120 Hz, under a panel built like the Overview with
15 cards, both keep the GPU as busy at rest (under 1 %) and while the cards
scroll (73 % against 70-72 %, and 72-73 % with no blur at all), because nothing
behind them changes. Only the fade of the live blur during the zoom costs more:
81 % against 71-73 %, about 0.8 ms a frame for 0.22 s.

An app that keeps the GPU full costs motions a third to half of their frames,
and nothing Defi draws changes that. On a 5K display at 120 Hz, with iOS
simulators holding the GPU at 100 %, a 200-point square moved by Core Animation
alone reached the screen on time 64 % of the time, and three full columns 57 %.
A full-screen Metal layer drawing its own frames managed 44-71 %, and 73 % when
it drew nothing. Check the GPU before a frame measurement.

Measure with rest between actions (`DEFI_PROBE_REST=4` for the probe): one
second apart, the compositor still holds what the previous action showed, and
a start that is late in daily use reads as on time.

A scratchpad parking slides off the top of the screen before its spring settles:
nothing changes on screen in the rest of the motion, so the compositor renders
nothing and the probe counts those 30-60 ms as late frames nobody sees.

## Tried without a gain beyond noise

- delaying native moves (25 ms, or to the end of the spring), or spacing them by 16 ms
- parking every moving window at motion start and placing it at the landing
  (two writes per window; worse)
- an opaque overlay, always or only during bursts
- keeping border windows shown, or stopping the border settle loop after landing
- deferring landing captures by 700 ms, or focus writes past the motion
- keeping overlay layers alive at zero opacity between motions
- dropping layers off screen on one side for the whole motion
- writing parked windows 220 ms later
- removing the Overview's closing glass fade
- leaving still parked windows of other workspaces off the overlay
- fading the cheatsheet without group opacity
- for the frames a motion loses as it starts after a few seconds of rest: no
  wallpaper under the overlay, pictures handed over as IOSurfaces (worse), no
  recapture between motions, a small layer animating all the time or a
  full-screen one from just before the command, pictures kept composited in a
  two-point corner (worse), and an overlay that stays just short of opaque
- capturing a new window's mid-motion picture at nominal resolution: it removes
  the late frames around 180 ms of an opening, but the opening's cadence stays
  within noise
- once window snapshots got cheaper, together: a 120 Hz minimum on every
  animation (not only a preferred rate), deferring superseded snapshots,
  landing captures and hidden border frames past the motion, and letting the
  focus echo of Defi's own write wait for the landing. Border reorders stopped
  delaying frames, but late frames overall rose (66 to 83, 93 to 125 over two
  four-trial runs), with the 80 Hz minimum as with 120
- letting the focus echo of Defi's own write wait for the landing, alone: a third
  as many snapshots met a late frame, yet the time lost per motion did not move
  (100 to 98 ms per column, 113 to 113 per workspace down, seven trials each)
