# Overview capture

Defi builds each monitor's Overview from the same runtime state as the strip. Window previews
are on by default, refreshed once per Overview session, and never required for
navigation, focus, or window movement. All committed focus and topology changes
still pass through `DefiRuntime` (see [macOS authority](./macos-authority.md)).

## Permission

Screen Recording is requested once Accessibility is granted, and again before
the first Overview of a session if still missing, before the Overview appears so
the system prompt is not covered. Missing, stale, protected, or denied previews
degrade to identifiable cards without errors or repeated prompts;
`overview.window_previews = false` opts out.

## Capture

Pictures normally come from the window's own WindowServer capture. When its
content depends on the desktop behind a translucent window, such as Liquid
Glass, Defi uses the onscreen composite below that window instead and keeps
that choice on the cached picture. The compositor crop is read from the live
WindowServer frame before and after capture because Accessibility applies
position and size separately during a resize; a capture whose window moved is
discarded and retried. The composite comes from `CGWindowListCreateImage`,
which newer SDKs mark unavailable, so it is resolved at runtime; without it a
translucent window keeps its own capture. Its retries never run on the
navigation actor, where a window that needs its backdrop keeps its previous
picture. ScreenCaptureKit remains the fallback and lights the menu bar
recording indicator.

A glass sheet or alert defeats that probe: its window is mostly a transparent
shadow margin, so it reads as a window with its own alpha and its own capture
is a flat grey card. A window whose WindowServer parent chain reaches a managed
window (sheets, and on macOS 27 an alert's host window) rides that window on
the overlay, as macOS moves it, and its picture is the composite cut to its own
alpha. The backdrop it carries is its parent, which moves with it. Only a
capture taken fully on screen replaces that picture.

The last valid images may stay in a bounded memory-only cache while fresh
captures are pending. There are explicit pixel-buffer budgets, no persistent
capture sessions, no disk cache, and no frame history. Persistent per-window
streams kept the capture badge on captured windows and disrupted ribbon motion,
so every capture is one-shot.

No timer recaptures windows either: macOS 15 may light its indicator for each capture (issue #778).
Input that comes before a motion does: the shortcut modifier, the pointer reaching another window,
a click outside the focused one, Command-Tab, Command-N, Command-W, a shortcut with two modifiers, three
fingers landing, or an app making a window. Typing, copying, scrolling and clicks in the focused
window ask for nothing. Only the windows in view whose picture is too old to depart with are recaptured.
A script's command waits for the picture of the front window on its own connection, 50 ms at most, or the motion would show the old text
for about 50 ms. No capture may hold navigation: any other motion nothing announced departs at once with old pictures,
and the new ones replace them within the first frames, without a dissolve. A shortcut of one modifier pressed just
before it, as one another app runs `defi` with, announces the next ones.

When another app shares a whole display, it shares the Overview and ribbon
overlay too, so other workspaces' windows can appear in the share.
`NSWindow.sharingType = .none` cannot guarantee exclusion, because the capturing
app controls its own filter.

## Zoom

Opening and closing the Overview zoom the real windows to their cards and back.
Every zoom runs on a critically damped spring: Niri's `overview-open-close` from
rest, so a key press shows at once, and a softer one after a swipe, which carries
the fingers' speed.
The zoom does not depend on previews: it uses Defi-owned Core Animation layers,
never native-window scale or opacity changes, and draws from a ready capture,
then the bounded preview cache, then lightweight cards, all from verified native
geometry. Fallback layers are released at the end of opening so progressive
previews remain visible.

With `overview.window_previews = false`, the zoom still uses the pictures the
animations keep and fades each into the plain card the open Overview shows, so
nothing is captured for the Overview but the desktop. Without Screen Recording,
or with animations off too, there is no picture of the desktop to cover the
windows with: the panel is transparent and the windows are parked out from
behind it, once the zoom's first pose hides them. They return as the closing
zoom starts; the frosted glass stays to hide them, and dissolves with the cards
once those land.

The opening's scene runs backward only while the
native geometry and Overview offsets are unchanged. After a scroll, a second
scene takes the cards from where they are to where the windows will land; a
closing swipe holds either one with the fingers.

The same captures feed the [ribbon overlay](./ribbon-motion.md) outside the
Overview.
