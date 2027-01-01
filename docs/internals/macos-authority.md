# macOS authority

Defi manages real third-party windows through public Accessibility APIs and
treats confirmed native focus together with the latest human focus intent as
authoritative. Focus, lifecycle, Spaces, Dock, Command-Tab, and modal behavior
remain owned by macOS.

Motion is drawn from captured window pictures on a Defi-owned overlay, and the
real windows move underneath it through Accessibility (see
[ribbon motion](./ribbon-motion.md)). The overlay only draws: navigation, focus,
and window movement never depend on capture or on Screen Recording, and without
the permission windows move at once. The Overview degrades to cards in the same
case (see [Overview capture](./overview-capture.md)).

## Activation

Defi follows an application activation without a recent click, such as a link
opened from another app. It resolves the activated window for at most two
seconds, only while that app is still frontmost, and drops the resolution on
newer focus input or a newer Defi command. An activation cannot prove a human
caused it, so one that would switch workspaces also needs user input newer than
the latest Defi command. When the Accessibility read fails, Defi retries the
read and never reuses a previous window.

When the active app quits, macOS activates the next one itself, sometimes
before the quitting app's windows are gone. Defi refuses that activation when
it would leave the workspace, and focuses the neighbor there. The signal is the
kernel's: the app that was active before is exiting or gone. The termination
notification and the window's destruction can both arrive after the activation,
so neither can decide it. Command-Tab, a Dock click, or a click on a window of
the activated app still switches, if it came after the quitting app took over and
no later Command-Q or click followed. Typing does not cancel it. A click on a
menu is no such request, because Quit is one.

An app can restore its previous window during activation even when setting
AXMain succeeded. For a specific window selection, Defi checks focus again
after the app comes forward on any display. Waiting for the target display
can stall until timeout when the target itself needs a corrective raise.
Only ordering floating windows requires waiting for the target display.
Without newer focus intent, an activation reporting another window of that
app cannot redirect the command.

Defi suppresses an activation that matches its own focus request while that
write is outstanding or has failed; only a click on that window lifts the
suppression. After the write succeeds, keyboard focus input newer than its
completion, such as Command-Tab, lifts it, and older input does not.

When the frontmost application switches focus between two of its own managed
windows without a click or application activation (such as Command-backtick,
a window switcher, or the Window menu), Defi follows the focus change when a
key, modifier, or button press occurred within two seconds and newer than the
latest Defi command, provided no command focus is in flight, native focus is
not suppressed, the left mouse button is up, and Overview is closed.

## Native fullscreen exit

AppKit returns a window from native fullscreen to the frame its app last set
itself, not to the one Defi wrote through Accessibility, and macOS animates it
there. Writes made before or during fullscreen do not change that frame. During
the animation WindowServer shows an exit surface in place of the window, and
lists the window again about 140 ms after the animation ends. A write before
that moment lands inside the exit surface, which then shows its last frame
again: the window visibly bounces between both sizes. Defi therefore resizes
the window once it is back, capturing a fresh post-exit picture at its live
return frame so the overlay morphs it into its slot (and falling back to an
unanimated resize when Screen Recording or capture is unavailable).

Defi also reads the WindowServer's read-only Space type metadata, so it knows
which displays show a native fullscreen Space and which windows live in one
before any surface frame shows it. When those symbols are missing or the data
is malformed, the same decision comes from public WindowServer surface frames.

Accessibility also stops listing the windows of a desktop once another one shows, as if they
had closed. Space metadata tells them apart: a window there keeps its Space, and a closed
window whose surface WindowServer keeps has none. Defi sets all of them aside in one
snapshot, since focusing one left behind would bring its desktop back. On return they come back
listed one by one, so Defi waits about a second at most for all those on screen: placing each as it comes
would move the strip back and forth. Without the metadata, they are dropped as closed.

On a display with a notch, WebKit's fullscreen video window stops below it. A tiled
window can have that same frame, so Defi also asks for a fullscreen Space or the
`AXDialog` subrole. Without Space metadata, such a video can go undetected.

## Firm limits in shipped builds

- Third-party window position and size change only through public Accessibility.
  A private frame backend was evaluated, could not move third-party windows, and
  was removed.
- Stacking order between two applications changes only by activating one.
  `AXRaise` on a window of a background application puts it just behind the
  active application's key window, above that application's other windows
  (measured on macOS 27.3). Pinned columns rely on it. Dragging the edge of a
  background window does not activate its app, so Defi focuses that window on
  release. Nothing lowers a window,
  so a parked one in front of a visible one cannot be pushed behind it: Defi
  raises the visible one instead (see the wallpaper cover below). Re-parking such
  windows by stacking order was tried: the order changes with every write, and the
  layout never settled.
- macOS draws the shadow of a parked window on the display it is parked beside, and only the
  app that owns a window can turn its shadow off. Shadows add up: 15 windows at one side
  edge darken a band about 17 points wide along its whole height. A shadow reaches 23
  points sideways, 45 for the key window (macOS 27.3). `layout.park_in_corners` parks them
  at the bottom corners, where only the corner is shaded, and `layout.hide_parked_edges`
  draws the wallpaper over what is left.
- A resize that would leave less than 24 points of a window on screen at the left
  edge of a display is refused or widened; at the right edge any size is taken
  (measured on macOS 27.3). A window resized while parked therefore takes its new
  size at the right edge, then returns to the edge nearest its column.
- Defi works with System Integrity Protection enabled.
- Defi injects no code into another process.

## Private APIs

Other private APIs ship when they are optional read-only metadata, read-only
captures, reading the global hotkey operating mode or the fingers in a trackpad
gesture event, or calls on Defi-owned
surfaces. Symbols are resolved dynamically, and every use has a fully
functional public fallback.

The windows on screen come from SkyLight's window query, for a third of the processor time of
`CGWindowListCopyWindowInfo`, which sends every property as a dictionary: Defi lists them several
times per navigation. The first read of a session is compared with the public list, and Defi keeps
to the public one if they disagree or a symbol is missing. The windows of WindowServer itself, such
as the cursor's, have no process in the query (macOS 27.3).

Accessibility reports a minimized window only once its animation ends. WindowServer
flags the window, then posts an event as the animation starts, 0.5 s earlier, so the
ring leaves with the window (macOS 27.3). Without the symbols, the ring leaves at the
Accessibility notification.

An app that is quitting can report its window gone 100 ms after it left the screen, and the
ring stayed around nothing meanwhile. WindowServer posts an event as the window leaves. It
posts the same one for every window of a Space that stops showing, so the ring goes only
when the window is ordered out or closed, and no other window of its app shows in its exact
place, as when a native tab replaces another. These events come only for the windows asked for,
and each request replaces the last one of the whole process: every request goes through
`SkyLight.requestEvents`, which adds up what the borders, the parking cover, and the motions
ask for. Without the symbols, the ring leaves at the Accessibility notification.

The overlay leaves out a window that left, whatever starts it: its app still lists it, so the
strip would bring its picture back over the desktop. A layout still draws one gone for less
than 80 ms, so the window of an app that quits at once leaves with the motion; a gesture or a
hold does not, as it would keep the picture until it ends. One that leaves during a motion
fades out at the next one. Defi keeps asking for the events of a window
that left, or it would not learn that a hidden app shows again.

On a display with round corners, macOS 27 enlarges the bottom corners of a window near them,
and WindowServer then reads 0 for all four radii of that window. A titled window that reads 0 is
therefore never square. No symbol tells the fitted radii, so Defi computes them with the rule
measured on AppKit's own windows, from the radius of the display. The resting ring, the dim and the
overlay's cards use the private `cornerRadii` of their own layers. Without the display's radius or that
property, all corners keep the window's own radius.

Only a clip draws uneven corners cheaply. A border with them cost the GPU 0.37 ms per full-size window
and frame against 0.03 ms (M5 Pro, Retina), so the dim is a square fill under a rounded clip, and the
overlay's ring is a stretched image, at 0.05 ms. The resting ring keeps its border: its thin strips
cost 0.05 ms, and only when something under them changes.

WindowServer also posts an event as it shows a window on a Space. Accessibility reports a
new window later, and never reports the first window of an app just launched, whose
observer does not exist yet: macOS's own placement showed for 60 to 115 ms before the
window slid into its column (macOS 27.3). Defi holds the screen from the event, and
reads the window's tags and parent to leave popovers, panels and child windows alone.
The event can also come before the window is on screen, or too late to hide its first
frame, so Defi reads the same metadata from the first sign of a new window until it
shows, for at most 0.12 s.
Without the symbols, the hold starts at the Accessibility notification, unless the window
already shows: hiding it then would blink it, so it grows into its slot from where it is.

The wallpaper cover (`ParkingCoverManager`) is a strip of the desktop's own pixels at the
normal window level, right above the frontmost parked window and under the visible ones.
Above every window, it would hide the live shadow of the visible window beside it, which
changes by up to 38/255 with the focus. An app that comes forward brings its parked
windows with it, over the cover, and only WindowServer says so in time: its reorder event
comes within 3 to 5 ms, against no Accessibility notification at all. That still left the
slivers on screen for one or two frames, so at rest a guard above every normal window shows
the same corner, visible windows' shadows included and their frames cut out. A shadow
changes with the focus, before a new picture can be read: the guard leaves when the focus goes
to an app with nothing parked, or when Defi asks for another window of the app in front, and
otherwise shows the picture it had the last time that window was focused. A reorder event alone
proves no focus change: an app can raise its windows from the background. It also hides when a visible window moves.
Several layout passes follow each motion, and each picture read costs the processor time: a pass that finds
the windows, their order and the focus as they were reads no new picture, but for one check in the next 0.6 s, for an
app slow to draw its shadow. Once two reads of the same windows, order and focus agreed, coming back to them reads the guard
no more: the check of the desktop picture finds what else changed, within two seconds. An app raises its windows one by one and buries again
the one Defi just raised, so Defi asks up to four times. Raising another window of the app in front hands it the keyboard for 13 to 36 ms, so that one
is raised before the focus moves instead, and otherwise stays under until the next focus: the
guard then draws its rounded corner, and adds back the light the shadow takes. Reading the screen
for that left the shadow for two to four frames, so the light is ready at rest and shows as
Command-Tab ends, on a press outside every window, or at the first reorder event. It stays
between what shows and the last picture without a shadow, so it is invisible where none falls. `CABackdropLayer`
and its `colorMatrix` filter read what WindowServer draws below, so the content stays live: a
picture left old colours on content that changed. Without them, the shadow stays. The guard fades
out where parked shadows end, so a shadow that changes before it shows no square. Without the motion overlay, windows
land one by one, and the guard stays until the last one has, cut out where they arrive.
Mission Control and a sliding full-screen Space report parked windows elsewhere: the covers
stay as they are until those are back. macOS takes transient panels away in both, so the
cover is not transient. Leaving a full-screen Space, macOS puts hidden windows of its app back on
screen for about 0.25 s. The cover leaves by its opacity while one is over it: the content of a
window whose Space slides is frozen. The hidden set lags a landing by up to 75 ms, so a managed window
showing one point counts as parked too, and the overlay lifts only once the covers are placed
under it. Without the symbols, the cover is put back at the next layout pass. macOS announces no change of the desktop
picture, so Defi compares the covered corners with the desktop: every frame or two after a
hint, then less and less often, down to every 2 seconds, or 10 while nobody uses the Mac. WindowServer never frees 16 KB of each picture
made from a list of windows (macOS 27.3), and this check alone cost it over 2 GB a day: each capture names one
window, and Defi stacks the pictures over the desktop it already has. Each costs about 16 ms, one after the other, so only
windows near the edge are read, and parked windows of one app at the same place once. Each picture
of a window also leaks 176 bytes into the process that asks for it, whichever CoreGraphics or
SkyLight function makes it. ScreenCaptureKit does not, but takes four times as long and failed for
34 pictures out of 200 asked for in a row. So an XPC service in the bundle, `defi-pictures`, asks
for them, linking nothing of Defi but the module `DefiPictureCapture`, and is replaced every 1000 pictures or more, while nobody uses the Mac. It has Defi's
Screen Recording permission, and needs `JoinExistingSession` to capture anything. Defi captures by
itself when the service does not answer. Without Screen Recording there is
no wallpaper to draw, and a 1 pt black line covers the sliver but not the shadow. While
the daemon restarts, nothing covers either.

A process that exits during a screen or window capture makes macOS ask the user about direct
access to the screen, even with Screen Recording granted: `replayd` checks the process after it
is gone. When Defi quits, it starts no capture and waits up to 0.5 s for those under way. A crash,
a forced quit, or a longer stall can still bring the alert up.

Defi reads the fingers of a swipe from the event itself. AppKit gives them only for a
trackpad in its own list, and waking the Mac can drop the trackpad from it: every
swipe is then empty until the process restarts, and recreating the event tap does not
help (issue #762). Without the symbols, AppKit reads the fingers, with that defect.

Settings pages blur under the window title through `CABackdropLayer` and the `variableBlur` filter, which
read only Defi's own window. No public API blurs by an amount that varies: a material blurs evenly and
tints white, the system's scroll edge ends in a line in this window, `CIMaskedVariableBlur` draws nothing
behind SwiftUI content, and a blurred copy faded over the sharp drawing shows both (macOS 27.3). Without
the symbols, the page fades out under the title.

Prototypes may try any other private API within the last two limits. One ships
only with a gain measured beyond noise and a complete public fallback, and this
page records why.
