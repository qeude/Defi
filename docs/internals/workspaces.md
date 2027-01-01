# Workspaces

Workspaces are globally unique and owned by one monitor at a time, instead of a
configured copy of each workspace on every monitor. This matches Niri's
workspace model while keeping Defi's per-monitor active workspace and scrolling
strip.

## Lifecycle

Ordinary workspaces are dynamic: every monitor keeps one trailing empty
workspace, populated trailing workspaces become ordinary, and empty inactive
ordinary workspaces disappear. Named workspaces persist, are the only valid
application-rule destinations, and stay directly addressable whatever their
position.

`workspaces.names` declares only persistent named workspaces, with optional
default and monitor affinity. Built-in defaults declare none. Removing a
configured name converts an occupied workspace to ordinary and drops it only
when empty. Renaming at runtime is not supported.

## Hidden windows

A minimized window, or a window of a hidden app, leaves its column, so the strip
has no gap and navigation never brings the app back. `RuntimeState.hiddenWindows`
keeps its place until it closes, and reconciliation puts it back without moving
the view. Only the focus macOS gives a returning window moves the view, so
several windows of one app can go home at once. The place names its neighbours
instead of an index, because columns, stacks, and workspaces change while the
window is away, and windows return in any order.

Absence from discovery does not tell hidden from closed: WindowServer can keep
the surface of a closed window. A window is hidden only once Accessibility reports it
minimized or its app hidden, and `DesktopSnapshot.hiddenWindowIDs` then lists it
until it shows or closes.

A Dock click activates the app up to 0.6 s before macOS shows its window. When all
the app's windows are hidden and return to one workspace, Defi shows that workspace
at the activation, and no window wears the ring until the window is back. Command-Tab
leaves minimized windows in the Dock, so only a press on the Dock counts.

## Monitors

Each workspace has a monitor affinity distinct from its current owner. Display
loss temporarily migrates affected workspaces, and a confident reconnection
returns them; explicit monitor moves update affinity, while ambiguous matches
leave workspaces on the fallback monitor. A named workspace with configured
`monitor_ids` keeps its affinity pending until moved by hand: every topology
change places it on the first connected listed display, and an explicit move
sets affinity so that it overrides the list until that configuration changes.
Defi preserves the full workspace topology across daemon restarts within one
macOS session, then rebuilds named workspaces from configuration for a new
session.

## Navigation

Positions are one-based, non-wrapping, and resolve past the current stack to the
trailing workspace. Vertical transitions use public Accessibility position
writes and animate only when the whole transition is safe and refresh-budget
compliant; otherwise every participating window switches at once. When the
overlay refuses a slide it was asked for (no Screen Recording, no background
picture yet), arriving windows are written before departing ones park, so a
slow application never leaves the desk empty. A workspace
reached by native focus (Command-Tab, the Dock, a click) takes the same
transition as one reached by a command.

The empty trailing workspace is focusable without a Defi-owned focus sink. macOS
may therefore keep sending ordinary keys to the previously focused parked
application until a new native focus intent occurs. A window that opens into
it, even from a background application, is selected and so takes that focus.

## Pinned columns

A pinned column stays in `Workspace.columns`, flagged with `Column.pin`, at
index 0 for the left edge and last for the right, so membership, removal,
persistence, parking, and window moves need no second path. It belongs to the
monitor, though: `maintainWorkspaceLifecycle` carries it into whichever
workspace is active, and a workspace holding nothing else still counts as empty
for the lifecycle. Since it is the same window in the same frame before and
after a switch, the vertical motion leaves it still with no special case.
Moving the active workspace to another monitor must take it out first.

A column pinned on its workspace only (`ColumnPin.workspaceLeft`,
`workspaceRight`) belongs to the workspace like any other column and stands just
inside the monitor's. It gives way on width: the monitor's pinned columns keep
the same width on every workspace, since a switch that resized them would write
a size during the motion. So a pin or a resize of theirs is checked against
every workspace of the monitor (`displayPinRoom`), not the visible one alone,
and `releaseCrampedPins` returns a workspace's pin to the strip when a change no
command controls, such as a smaller display, leaves it no room. The column
remembers that pin (`Column.crampedPin`) and takes it back on a wider display,
until a pin command replaces it.

A strip column passes under a pinned one, really overlapping it: macOS cannot
clip windows, so the pinned window has to stay above. Each focus change brings
the activated app's windows forward, so the focus writer then raises the pinned
windows a column passes under (`pinnedWindowIDsOverStrip`). Such a raise lands
behind the active app's key window but above its other windows (see
[macOS authority](macos-authority.md)), and the key window is always scrolled
clear of the pins, so columns of the active app pass under too. A pinned window
of the active app itself would take the keyboard: it is raised before the focus
moves, and only when a strip window covers it. Command-Tab and
the Dock bring all of an app's windows forward, so they raise the pins again even
when the selection stays the same.

Layout and scrolling give the pinned column no width in the strip and narrow
the viewport by its width, so scroll offsets count in the scrolling strip beside
it. Every fraction still counts in the whole strip, the pinned column's capped at
`maximumPinnedColumnFraction` and the others' at the room it leaves: pinning,
unpinning, or carrying the pin to another workspace then moves windows without
resizing them, so no width write lands on a window whose picture the overlay is
sliding in. Resizing the pinned column changes what a scroll offset means, so
`followPinnedColumnResize` converts it; the overlay moves the strip by the same
`PinnedColumnReach` while the mouse holds the edge. During motion the overlay
draws it above the strip, so columns slide beneath it as in a compositor. A
workspace's pinned column slides with its strip during a vertical switch, where
a still cover cannot hide what passes under it: the overlay crops those cards at
its inner edge (`clipStrip`).
`ScrollFocus.pinned` is unrelated: it records `center-column`.

## Scratchpad

Scratchpad windows reuse the floating machinery: a shown one is an ordinary
entry of `Workspace.floatingWindows`, and a parked one moves to
`Workspace.scratchpadWindows`, which the layout parks on every workspace,
active or not. Parked windows stay in a workspace so location, removal,
persistence, and display migration need no second path, while selection,
floating focus, and the Overview never see them. Membership lives in
`RuntimeState.scratchpadWindowIDs`, since a shown scratchpad window is otherwise
indistinguishable from a floating one.

Like a pinned column, a shown scratchpad belongs to no workspace:
`maintainWorkspaceLifecycle` carries its windows into the monitor's active
workspace, and a trailing workspace holding only them stays trailing. Parked
windows are parked wherever they live, so they stay where they were parked and
move only off a workspace about to go; a workspace switch never writes them. A move to
another workspace would be carried straight back, so the reducer refuses it.

macOS raises only the window it focuses, so the daemon raises every scratchpad
window through Accessibility, the selected one last, each time the scratchpad
comes forward with the focus, and never while another window has it: raised at
every layout, its windows swapped places with each other many times a second. A click has
already brought its window forward, and a window of the same app raised then would
flash over it, so those overlapping it stay where they are. Accessibility cannot
order a window above the active app's windows: a raise stops just below them, while
within the active app it goes on top. Focusing a tiled window therefore leaves
its app's scratchpad windows where they are, or they would flash over it. So
the scratchpad stays in front only while it has the focus, which is why a focused
scratchpad keeps it across a workspace switch, and `toggle-scratchpad` parks
only a focused scratchpad and brings an unfocused one forward. For the same
reason a focus write that activates an app waits for its windows to come forward
before raising the floating windows above it. Overview edits copy back a single workspace and would lose
membership changes, so the daemon refuses both scratchpad commands while the
Overview is open.
