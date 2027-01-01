# Exact behavior

The rules behind [the configuration reference](../../CONFIGURATION.md), which gives
users the short version. Read this before changing one of these behaviors or
diagnosing a report about it, and update it when the behavior changes.

## Configuration errors

Invalid TOML, values, workspace references, commands, accelerators, and `mod`
values stop startup, a malformed shortcut included, and an alert names the
problem. A reload with an error keeps the last valid configuration without an
alert: Settings shows the problem while it is open, `defi doctor` and
`defi status --json` report it, and the event stream sends it with
`config-reloaded`. A well-formed key name
that the current keyboard layout does not have is not an error: only that
shortcut is inactive, and Settings says why.

A key Defi does not read, misspelled or from another version, is not an error
either: the rest of the file applies. Its path, such as `layout.gap`, goes to the
log when the list changes, to `configUnknownKeys` in `defi status --json`, to
`defi config check`, to `defi doctor` as a warning, and under the file's name in
Settings › General. Names you choose, such as shortcuts and workspaces, are never
reported.

## Per-display layout

A column you move to another display adapts to the default width there. Say new
columns take 30% of one display and 50% of the other: a column at 30% arrives at
50%, and is back to 30% when it returns.

The display a column is on decides: a window opens at that display's width, and
`cycle-width` and `maximize-column` use its presets and default. A width that
would pass the full display stops there, and a maximized column stays maximized.
Names ignore case. A display with no table, or one that is disconnected, uses
`[layout]`.

Outer gaps apply to that display's strip, scrolling, pinned columns, and edge
calculations, and take effect on reload. Reloading a width leaves existing
columns as they are. Inner gaps and the other `[layout]` settings are the same on
every display. This works like Niri's per-output `layout` and `struts`.

## Option details

- `show_name_on_switch` shows the name in the middle of the display that switched,
  and not while the Overview is open.
- `rules.monitor` matches the name in System Settings, ignoring case; the first
  display wins when names repeat. While that display is disconnected, the whole
  rule is skipped.
- `open_focused = false` opens a window without focus or scrolling, and gives focus
  back to the previous window if the app takes it within a second. `true` focuses
  the window and shows its workspace even when it opens in the background. Unset, a
  window the frontmost app opens takes focus. Windows already open when Defi starts
  keep that default.
- `initial_column_width` does not affect floating windows or `intrinsic_size`.
- `inactive_dim` darkens every visible tiled window except the focused one and the
  selected window of each other display.
- `mouse_follows_focus` leaves the pointer alone when it is already inside the window,
  or already on the empty display.
- An unset `floating_color` follows `color`; `#00000000` hides the ring.
- With both `[animation].enabled` and `overview.window_previews` off, Defi takes no
  pictures at all.

## Focused column centering

| Value | Behavior |
| --- | --- |
| `"on-overflow"` | Center it only if it does not fit on screen together with the column you came from. Otherwise, act like `"never"`. |

- `"on-overflow"` measures the span from the left edge of the leftmost of the two
  columns to the right edge of the rightmost, every column between them and
  their gaps included. It fits when it is at most the usable width; an exact fit
  counts. The previous column holds the window Defi last scrolled to reveal on
  that workspace.
- Focus that jumps over other columns, such as `focus-column first`, measures the
  whole span and usually centers.
- With no previous column, such as the first window on a workspace or after the
  previous window closed, Defi scrolls only enough to reveal the new column.
- A column wider than the screen is left-aligned in every mode.
- `"on-overflow"` and `"never"` never leave edge space on their own.
- `always_center_single_column` applies while the workspace holds exactly one
  column. A second column ends it and the mode's normal rule takes over.
- `center-column` centers the focused column once, in any mode, and keeps it
  centered while the selection stays in that column, through width changes and
  focus moves inside a stack. Selecting another column ends the centering, but
  under `"never"` and `"on-overflow"` the strip stays put while the selected
  column is fully in view, as Niri does; selecting a column outside the screen
  hands back to the mode's normal rule. Pressing it
  again changes nothing. It does nothing on an empty workspace or for a window in
  native fullscreen, and it leaves a floating selection in the floating layer.
- `center-visible-columns` scrolls once so the columns fully in view, taken
  together, sit in the middle of the screen: two 36 % columns at the left end
  up centered. Partially visible columns are not part of the group and may
  slide further out. It does nothing under `"always"` or, for a lone column,
  `always_center_single_column`, since the focused column is already centered.
  It also does nothing when the focused column is not fully in view, when the
  group fills the screen, when the group is already centered, on an empty
  workspace, or for a window in native fullscreen. The strip stays there while
  the selected column is fully in view, including after selecting another
  column of the group; a width change moves it only as far as keeps the
  focused column in view. Selecting a column outside the screen drops it, and
  the mode's normal rule takes over.
- Moving focus within one column keeps that column where it is. Focusing the
  selected window again changes nothing.
- The decision holds until the selected window changes. Moving the column or
  changing its width does not decide again, so a centered column stays centered
  and a revealed column is only kept visible.

## Pinned columns

- Each edge holds one pinned column. Pinning at a taken edge sends the column
  there to the place the newly pinned one leaves, in the strip or at the other
  edge. The other edge keeps its column.
- `pin-column-to-workspace` pins the column on its workspace only. Each edge of a
  workspace holds one such column, beside the display's and further in. Pinning
  a column with the other scope changes its scope. Everything below holds for
  both, except where it says otherwise.
- A pinned column takes half the usable width at most, or a third when both
  edges have one, so the strip always keeps room to scroll. A workspace's pinned
  columns share what the display's leave of two thirds of the width. A pin or a
  resize that would leave one of them less than 15%, on any workspace of the
  display, is refused or stops there.
- A column pinned on its workspace slides with it during a switch, and goes with
  it to another display. Moving the column to another workspace pins it there,
  unless that workspace already has its own at that edge.
- One pinned on the display cannot move to another workspace. `move-workspace-to-monitor` leaves it on
  its display, and `move-column-to-monitor` pins it on the other display unless
  that edge already has a pinned column there.
- It cannot be maximized. The widths of the other columns stay fractions of the
  whole usable width, so pinning and unpinning resize nothing. A column wider
  than the room left, such as a maximized one, fills that room.
- The other columns pass under a pinned column as they pass the edge of the
  screen, and stay partly visible beside it.
- Resizing a pinned column moves the strip as moving that edge of the screen
  would: the columns against its inner edge stay against it, and no gap opens
  past the last column. The mouse stops at the same limit as the keyboard.
- `focus-column` reaches the pinned column from the end of the strip beside it,
  and leaves it for the column showing next to it.
- `move-column` refuses the pinned column. Dragging it into the strip with the
  mouse unpins it.

## Tabbed columns

A tabbed column shows one window at a time, at full height. Press `mod-w`
(`toggle-column-tabbed-display`) to turn the focused column's windows into tabs,
and again to stack them at the heights they had.

`mod-up` and `mod-down` switch tabs. You can also click an app icon in the narrow
bar of icons left of the column; hover one to see its window's title.

To add a tab, join a window to the column with `mod-leftbracket` or drop it
there with the mouse. To start every new column as tabs, set
`default_column_display = "tabbed"`.

- Window heights and `set-window-height` do not apply while a column is tabbed.
- `join-window` and `consume-or-expel-window` both add a tab; taking a window out
  of the column removes its tab.
- The Overview shows a tabbed column as one card, with its tabs' app icons;
  click an icon to open that tab. The menu bar columns item marks a tabbed
  column with a line left of its bar.

## Scratchpad

The scratchpad holds windows you call up and put away together, such as notes or
a calculator. Press `mod-shift-s` (`toggle-scratchpad-window`) to add the focused
window, and the same shortcut on a scratchpad window to take it out.

Press `mod-s` (`toggle-scratchpad`) to show the scratchpad on the display you are
on, and again to hide it. While it shows, it follows you from workspace to
workspace.

- A tiled window that joins the scratchpad floats first, centered over the strip
  at 60% of the display, each later one a little offset. It hides at once unless
  the scratchpad is showing.
- The windows drop in from the top and take the focus. `mod-s` sends them back up
  when they show on this display with the focus; on another display, it brings
  them there.
- macOS puts the focused window of another app in front, so the scratchpad goes
  behind when you focus a window of the strip. `mod-s` brings it forward again.
- While a scratchpad window has the focus, `focus-column`, `focus-window`, and their
  `-or-monitor` and `-or-workspace` variants reach only the other scratchpad windows
  and their dialogs, and stay put past the last one. Click a window outside it, or
  use `activate-floating` or `focus-monitor`, to leave without hiding it.
- Focusing a hidden scratchpad window, with Command-Tab, the Dock, or
  `focus-window-previous`, shows the scratchpad.
- A window you take out goes back to the strip if it was tiled when it joined, in a
  column of its own beside the focused one, as with `toggle-floating`. One that
  floated stays where it is as an ordinary floating window.
- Defi refuses to move a scratchpad window to another workspace, and refuses both
  commands while the Overview is open.

## Where new windows open

- New windows open on the active workspace of their display, unless a rule sends
  them elsewhere. Defi does not remember an app's previous workspace after its
  windows close.
- Windows an app opens together line up from left to right in the order it opened them.
- A dialog or sheet stays with the window that opened it. Moving one back to the
  workspace or display of that window scrolls to it and puts the dialog over it,
  inside the usable area, or to its right when the dialog is tiled. Another
  floating window that the app in use opens appears on the focused display, not
  where the app last left it, unless the app's other windows are all on another
  display.
- A minimized window, or one of a hidden app, returns to its workspace, place, and
  width, or to its floating frame, and Defi goes there when macOS focuses it. A
  workspace that went away because it was empty comes back. If its display is gone,
  the window opens on another one.
- So does a window on another desktop of Mission Control, once that desktop shows again.
  Until then it holds no column: Defi tiles the windows of the desktop each display shows,
  in the same workspaces. Full screen is not another desktop.
- Workspaces, focus, widths, and scroll positions survive a restart of Defi
  within the same macOS login session.
- Command arguments are split on spaces, so a name with a space cannot be used in
  shortcuts or the CLI. The `__defi_dynamic_` prefix is reserved.

## Display loss and return

If a display disconnects, its workspaces move to another display and return when
the same display reconnects. A workspace you move to another display yourself
stays there until you log out.

Settings shows each display's name and stores its ColorSync display UUID in
`monitor_ids`. The value is one UUID or an ordered list. With a list, the
workspace goes to the first listed display that is connected, moves when a
higher-priority display connects, and stays where it is while none of its
displays is connected. An unlisted display never claims it.

```toml
[workspaces]
names = ["dev", "chat"]
monitor_ids = { chat = ["desk-a-small-uuid", "desk-b-small-uuid", "built-in-uuid"] }
```

Existing `monitors` entries keep using their display position; choosing a display
in Settings converts that workspace to a UUID. An unavailable display stays
pending. When a second display connects as the primary display for the first time
in the session, it adopts the existing workspaces, active workspace, and scroll
position. Existing homes and `monitors` entries take precedence, and each display
keeps its empty workspace at the end.

## App rules

Prefer `app_id` alone when it is enough: titles follow the system language, and
some apps set them just after opening a window. To match one of several titles, use
a pattern with `title_regex`, such as
`title_regex = "^(Settings|Preferences)$"`.

Matching rules combine in file order, those that set `monitor` after the others:
only those of the first connected display apply, and they send the window to that
display unless they name a `workspace`. The last `workspace`, `window`,
`initial_column_width`, `pin`, and set `open_focused` win; and booleans combine
with OR, so a later `false` cannot clear an earlier `true`. `subrole` only narrows
the other matchers.

Defi checks the rules again
once, on the first new title within a second of opening, and places the window
as if it had opened with that title: `workspace`, `monitor`, `window`,
`initial_column_width`, and `intrinsic_size` apply, while the window keeps the
focus it already has, so `open_focused` and `follow_focus` do not. It skips this
if you moved, resized, or floated the window first. A title that changes later,
such as a browser tab's, never moves a window.

When the connected displays change, Defi applies the rules of a display to the open
windows they match, and undoes them when it leaves: the window goes back to the
workspace, pin, and width it had before, or to those of the rules without a
display if it opened under these. For each window and display, Defi remembers for
the session what you changed by hand: a pin or a width replaces that of the rule,
and a window you moved elsewhere is left alone. The view follows only the window
that holds the keyboard. Windows whose app is hidden, minimized windows, and native
fullscreen windows wait until they are back; dialogs follow their window; the
scratchpad is left alone. Saving a rule moves nothing before the next connection.

Defi floats sheets, dialogs, modal windows, native floating panels, and standard
windows that are fixed-size, height-locked, auxiliary, or offer neither an enabled full-screen
nor zoom button, such as Finder copy progress. Non-modal system-dialog and
system-floating windows are app-drawn menus or palettes and stay unmanaged;
`window = "force-floating"` still manages them. Floating windows keep their size
and position, hide with their workspace, and stay on their display.
`window = "force-tiled"` also tiles the app's dialogs and fixed-size windows, so
add `title` when only one window needs it.

Initial widths do not override later manual resizing or widths restored on
daemon restart. Tiled windows still fill the available height.

`include_initial_width_in_cycle` has an effect only when a matching rule sets
`initial_column_width`; it never adds the global default width. The width is
inserted before the first larger preset, or at the end, without duplicates.
Cycling uses the focused window's rules, including in a shared column; other apps
keep the global presets. Reloaded rules affect the next cycle at once, without
resizing existing windows.

`window` replaced the `floating` and `force_tiling` rule keys. A file that
still sets them fails to load and names the replacement.

## Modifier groups

Changing `mod` moves every built-in shortcut, and every `mod-` shortcut you
wrote, to the new modifiers.

A group uses a modifier that `mod` lacks. Moving takes Command, or Shift when
`mod` already holds Command, and the display group takes the other one when it is
free. With a Hyper `mod` (`ctrl+alt+cmd`), `mod-shift` moves and the display
shortcuts are off; with all four modifiers, both groups are off.

If `mod` already includes Shift or Command, the shortcut with fewer added
modifiers wins the keys they share. Your own `[keys]` entries still win. Names
and their order are case-insensitive.

`mod` replaced `default_key_modifier` and `[modifier_combinations]`. A file
that still sets them fails to load and names the replacement.

## Cheatsheet

Adding another modifier or pressing a key before the delay cancels it. After a
shortcut, release the modifiers before holding them again. Reloading the
configuration and display or session changes also close it.

**Show mod as ✧** in Settings › Shortcuts draws the `mod` combination as one symbol
in Settings and the cheatsheet. It does not change any shortcut. The
cheatsheet fade follows `[animation].enabled` and Reduce Motion.

## Shortcut capture

Settings can change, disable, and restore built-in shortcuts for you. It writes
the same `[keys]` and `disabled_keys` entries.

If another app already uses a shortcut, Defi skips it, shows "Held by another
app" in Settings, and keeps the others working. Quit that app or pick other keys,
then save the config to try again.

Defi reserves shortcuts with Carbon global hotkeys and observes input through a
passive event tap, so commands stay responsive while the main event loop is
busy, and Defi's tap never discards normal shortcut events. A chord that names a
side, such as `lalt-h`, is the exception: Carbon cannot tell left from right and
would take the key on both, so the filtering tap consumes it instead. Secure Event
Input hides keys from taps, so these chords pause there; so does `alt-h` while
`lalt-h` is also bound, since Carbon would run it for either key. For other chords
the Carbon hot key runs the command there, but WindowServer holds back one that types a
letter, digit, or symbol without Control or Command, such as `alt-l`; only an Apple
entitlement lifts that. Synthetic key events may not show the block, so check it with a real
keyboard. Settings marks the chords that pause. Reservations pause
while you record a shortcut or edit text in Defi. If no shortcut registers at all
and no chord names a side, shortcuts are disabled and the failure appears in
Settings and in an app alert; input observation stays active. Defi also retries a
held shortcut when the keyboard layout changes. Shortcuts stay silent while another app captures the
keyboard. A separate filtering tap handles one-sided chords, Overview
navigation, shortcut recording, help dismissal, and pointer routing. A second one
takes left clicks for `mod_drag_moves_windows`. It is on only while exactly `mod`
is held or a press it took is still down, so other clicks never wait on Defi.
macOS does not move the pointer it reports for a mouse drag a tap takes, so read it with
`mousePointerLocation`. Drags posted with `CGEvent` do move it: a film cannot show this
failure, only a hand on the mouse, or `IOHIDPostEvent`, can.

## Keyboard layouts

| Key | What the shortcut follows |
| --- | --- |
| Digits, arrows, Tab, Space, and navigation keys | Always the same physical key. `ctrl-alt-1` stays on the number row on AZERTY. |
| Letters | The key printing that letter, such as `ctrl-alt-f` on Dvorak. A layout without the letter keeps the US position. |
| Punctuation | The key printing the character, adding Shift or Option when it needs them: `ctrl-alt-period` is `⌃⌥⇧;` on French. |
| Other characters | The key printing the character. If the layout lacks it, only that shortcut is inactive. |

The cheatsheet and Settings show the key you actually press. An inactive
shortcut reads "Not on this layout", "Held by" the shortcut that owns its key,
or "Held by another app".

Defi reads the active ASCII-capable layout, so switching between Romaji and kana
changes nothing. Where the layout is unavailable, every key name stays on its US
position.

`leftbracket` and `rightbracket` with the same modifiers move together: if
either would need added modifiers, both take their US positions when free
(`⌃⌥^` and `⌃⌥$` on French). A name written with Shift, such as
`ctrl-alt-shift-minus`, takes the key of its unshifted sibling when that sibling
needs no added modifiers and the chord is free. If a punctuation chord is taken,
Defi tries the key's US position, then the first main-block key that is free
with the modifiers as written, so a default shortcut is never lost. That search
tries keys printing a symbol first, then letters, then digits, lowest key number
first within each. Keys the keyboard lacks (§ off ISO keyboards, ¥ and _ off
JIS) are never used. A character whose key is held by another shortcut (digits
and arrows win) is inactive, and the others are unaffected.

Chords are claimed in this order: digits and arrows, characters on the
unmodified key, bracket pairs on their US positions, characters that need Shift
or Option, US positions, then the free-key search. Ties break by accelerator
name, so the result never depends on the order of the file. A shortcut you wrote
in `[keys]` claims its digit, arrow, or character before any built-in one, so on
French `ctrl-alt-é` keeps the key of the digit 2 and the default `ctrl-alt-2`
reads "Held by" it. A displaced default moves on to its own fallbacks. The
keypad is never used.

Shortcuts containing `cmd` read the layout as Command sees it, which matters on
Dvorak-QWERTY⌘. So does Defi's detection of Command-Q and Command-W as a window
about to close.

Defi logs one line per inactive shortcut whenever the table changes. The
Settings recorder stores a name that resolves back to the pressed key on the
current layout, and refuses a shortcut whose key another shortcut already holds,
even when the names differ.

The layout is read for the keyboard type of the last key pressed. With an ANSI
and a JIS keyboard attached at once, shortcuts re-resolve when you switch
keyboards, so the first key from the other one still follows the previous table.
Settings reads the same type but only refreshes when the input source changes.

## Commands

`previous` may be written `prev`. `focus-column` and `focus-window` also accept
`previous`/`next`, and `focus-floating` accepts `left`/`right` and `up`/`down`.
Commands are checked when the config loads; some direction checks happen when
the command runs, so prefer the forms listed above.

**Workspace and window history.** `focus-workspace-previous` returns to the workspace this display
showed before the active one; press it again to go back. Any change of the
active workspace counts, including a click, the Dock, Command-Tab, and the
Overview. Each display keeps one entry. Nothing happens when that workspace is
gone or has moved to another display.

`focus-window-previous` returns to the managed window that held focus before the
current one and activates its workspace; press it again to go back. Any
committed focus change counts, including a click, the Dock, Command-Tab, and the
Overview; windows passed over during rapid navigation do not. If the current
window closes, the entry stays on the last window still open. Nothing happens
when the previous window has closed or left Defi's management; an older window
still open is chosen instead. The history survives daemon restarts in the same
macOS session.

**Recent windows.** `mod-tab` works like Command-Tab, but per window and across
every workspace and display. While `mod` stays held, each Tab moves forward
through the windows by latest focus, followed by windows never focused, and
`mod-shift-tab` moves back; the Left and Right arrows move too, with or without
`mod`. Releasing `mod` focuses the selected window and
activates its workspace, like `focus-window-id`; Escape closes the switcher
without changing anything. The switcher appears after 150 ms, without animation,
on the active display, so a brief `mod-tab` goes back to the previous window
like `focus-window-previous` without showing anything. Moving through the list
does not focus the windows or change the history.

The switcher always opens on every window. `next app` and `previous app` keep the
windows of the current app; pressed in an open switcher, they keep those of the
selected window's app, and plain steps then stay in that app. In a switcher held open
by a shortcut, `A`, `O`, and `W` list every window, those of the active display, or
those of its active workspace, floating windows included, and `S` takes the next of
these scopes; an app filter stays on. A hidden scratchpad window is on no workspace, so only `A` lists it,
once it has been focused. The letters follow the keyboard layout and win over any
binding on them. A scope without windows is passed over, and the selection stays or
moves to the closest window before it, as in Niri. A switcher opened from the CLI
leaves the letters to the app.

Cards show the window picture the animations and the Overview keep, or the app
icon when there is none, when Screen Recording is missing, or with
`[overview].window_previews = false`. A window that closes leaves the list, and
the selection moves to the next one. When the list scrolls, a badge on each side
counts the windows past it, as in the Overview. Holding `mod` with the switcher open never
opens the cheat sheet. Any other command, the Overview, a display change, or
locking the screen closes the switcher without choosing. While the Overview is
open, `recent-windows next` and `previous` fail. From the CLI, `recent-windows
next` opens the switcher until `recent-windows confirm` or `cancel`.

`focus-window-or-workspace` gives the new workspace its remembered selection. It
also switches workspace with no tiled window selected, stops at the first
workspace without wrapping. `move-window-or-to-workspace` follows the same rules
for when it crosses, and a window alone in its column crosses at once.

**Centering.** `center-column` keeps the column centered until you select another
one; the strip then stays put while the next selection is fully in view.
`center-visible-columns` holds while the selected column stays in view. See
[Focused column centering](../../CONFIGURATION.md#focused-column-centering).

**Floating windows.** `activate-floating` goes to the floating window
focused last, shown scratchpad windows included. From a floating window it returns
to the column, and the window in its stack, focused before; the strip scrolls only
if that column is out of view. It does nothing when the workspace has no floating
window or no column, and fails while the Overview is open.
`toggle-floating` centers a window leaving the strip on its display, or returns it
to its last floating position. `close-window` works on tiled, stacked, and
floating windows; an app that asks to save first keeps the window, and Defi keeps
it in place.

With a floating window focused, the focus, move, and center commands follow Niri's
floating layer and leave the columns alone. A side is judged by window centers;
among equals, the window used last wins. A move builds on the frame last asked for,
so a held key does not wait for slow apps, until macOS settles the window
elsewhere: that place becomes its frame. Unlike in Niri, the title bar stays below
the menu bar and above the visible bottom, where macOS would put it back, and a
window stops at the edge of another display.

**Swapping.** `swap-window` takes the window at the same row of the adjacent
column, or its last window when that column is shorter. Columns keep their widths.

**Leaving a column.** A window taken out of a stack or tabs, by a command, a move,
or a drag, gets a column as wide as the one it leaves, as in Niri. From a
maximized column the new one is maximized too, and `maximize-column` gives back
the earlier width. A window coming back from floating has no column to match, so
it gets the default width.

**Wrapping.** `cycle-width`, `switch-preset-window-height`, `focus-floating`,
`recent-windows`, and `focus-monitor next|previous` wrap around. `focus-workspace`
and workspace positions do not. `move-workspace-to-monitor` remembers the display.

**Columns or displays.** `focus-column-or-monitor` also switches display from an
empty workspace, and that display keeps its remembered selection.
`move-column-or-to-monitor` lands the column after the other display's focused
column and keeps the focus. With no display in that direction, both behave
exactly like `focus-column` and `move-column`.

**Title bar double-click.** Defi does not look for title bars or read the macOS
setting. A resize that follows a plain double-click inside a tiled window is a
zoom: at the first change of size, Defi runs `maximize-column` in place of the size
macOS chose. An app animating its zoom answers no Accessibility read, so the
WindowServer frame tells the change. A press in the top 52 points draws the display
still first, so that macOS's own resize never shows; without a resize, the still
picture lifts 250 ms after the release. A double-click on an edge is no zoom, and a
floating window keeps the size macOS gives it.

A double-click can also send a video to full screen, which resizes the window about
half a second before macOS shows the fullscreen Space. That resize is no zoom:
Firefox and Chrome put the window over the whole display, and Safari and Firefox
resize it while it is off screen. With the menu bar and the Dock hidden, a real zoom
fills the display too, so a window covering it still counts as zoomed after a press
in the top 52 points.

**Widths.** `expand-column-to-available-width` fills the space beside the other
fully visible columns. Width commands respect the usable width and each window's verified
minimum and maximum width. `set-column-width` clamps to the whole usable width,
at least 5% of it, and those bounds. A percentage stays a share of the usable
width when the display changes; a point width follows the display like a width
set by a native resize. It ends a maximized state, so `maximize-column` then
maximizes again.

On a focused floating window, `set-column-width` and `cycle-width` resize that
window, and the other width commands do nothing, as in Niri. Shares count in the
whole working area, without subtracting outer gaps. The window keeps its center,
where Niri keeps its left edge, and moves only to stay on its display. Niri lets
it hang off the edge; on a Mac, macOS moves a window to the next display once most
of it is past the edge. When the app chooses another width than the one asked for,
Defi centers the window again once that width has settled.

When `set-column-width` or `cycle-width` changes nothing because the column or
floating window is already at one of those limits, the side edges of the focused border flash red,
and `defi` prints the reason, such as `window keeps its width`. With borders
off, the red edges show alone, just inside the window, as wide as `width` or 4
points when it is `0`.

An app can accept a width it once refused, as Finder does after its sidebar
closes. When only such a learned minimum stops `set-column-width` or
`cycle-width`, Defi asks that one window for the narrower width, once, with the
column and its neighbours left in place. While the app answers, the display is
drawn still from pictures, for at most half a second, so a width it takes shows
as one motion with the neighbours. A later answer, or one without Screen
Recording, shows the window narrow at once and the neighbours follow. A refusal
moves nothing. Dropping the bound and laying out first
would slide the neighbours in and back, because a refusal takes half a second
to learn. If the command itself resized the column, the question waits for
that motion to land. A minimum the app declares is never asked again, nor is a
learned maximum: macOS also clamps growth at the display's edge, so its answer
would prove nothing. In a stack only the window with the largest minimum is
asked.

While a window opens, a width its app has not taken may only mean that the app is
still loading. Defi then learns a minimum only from an app that answered the
resize with it, and asks once more, without holding the picture still, when the
opening period of 2.5 s ends.

Some refused widths can never be learned: an app with both a minimum and a
maximum, or a maximized column. Defi asks for the same size four times in a row,
then leaves the window at the size it kept and only moves it, until the layout
asks for another size or the app changes its own. Niri sends a size
[once](https://github.com/niri-wm/niri/blob/main/src/window/mapped.rs), but a busy
Mac app can drop a resize. Refusals while a window opens do not count.

`expand-column-to-available-width` resizes no other column. The fully visible
columns stay in view, the ones after it sliding over by its growth, and partly
visible columns move out of view. It does nothing when the focused column is not
fully visible or no space is free.

After either command, `cycle-width` steps to the nearest preset in its
direction, as after a native resize: from `60%`, `next` selects `0.66` and
`previous` selects `0.50`.

**Stacks.** `set-window-height` sets a share of the column, changes it by that many
percentage points, or sets a height in points; the rest of the stack absorbs the
difference and keeps its relative heights.

A stack splits its column's height evenly, after gaps, until a
height command or a native resize gives its windows their own proportions.
Dragging a stacked window's top or bottom edge moves only the neighbour across
that edge; the stack's outer edges stay at the column edges. A height command
scales all the other windows of the stack. Every window keeps at least 5% of the
column and 60pt, the height below which Defi stops managing a window. A window
joining a resized stack gets the average share, and the proportions follow the
windows when they are reordered or one closes. They are kept with the session
state across daemon restarts. A single tiled window always fills the column, so
height commands change nothing there.

A window's verified minimum height still forces a taller slot and its maximum
still caps it; the others share the rest by their proportions. When every window
is capped, the spare height is spread evenly and each window is centered in its
slot.

`join-window` is refused, with the required and available height in the error,
when the stack would need more than the usable height. `consume-or-expel-window`
and `swap-window` are refused the same way when a resulting stack would not fit.
After either command, focus stays on the window that moved; both do nothing at
the end of the strip. If a display shrinks or a
constraint changes so a stack no longer fits, Defi keeps the longest
top-to-bottom run that fits and moves the rest, in order, into new columns of
the same width on its right. Columns are never merged back automatically. A
single window whose minimum height exceeds the usable height (which excludes the
Dock and reserved areas) is placed at its minimum, top-aligned, and listed in
`oversized-stack-windows` of `defi status`.

## Scripts

A script reads Defi's state with `defi list-workspaces --json` or
`defi subscribe --json`. Each `defi` command in it animates on its own, so a
script that chains moves shows each step.

Defi starts the command line with `/bin/sh -c` in your home folder and does not
wait for it. Its `PATH` starts with the folder holding `defi`, then
`/opt/homebrew/bin` and `/usr/local/bin`.

macOS treats the command as part of Defi, so it shares Defi's window-control
permission (Accessibility, or System & App Protection Override on macOS 27.3 and
later) and Screen Recording permission. That is why `spawn-sh` runs only from a
shortcut: the `defi` CLI refuses it, so another program cannot borrow those
permissions through Defi's socket.

## Scroll gestures

macOS uses three-finger swipes for Spaces and Mission Control by default, and they
stay with macOS until you change them. Do that first in System Settings › Trackpad ›
More Gestures.

- A swipe works on the display under the pointer. Its first 16 points decide
  whether it goes sideways or vertically.
- Sideways, the strip stretches a little past the first and last column. It
  settles on the nearest column, placed as `center_focused_column` would place
  it. When several columns are fully in view there, the one furthest in the
  swipe's direction takes focus, even if the strip springs back. A flick reaches
  the next column at most.
- Vertically, the workspaces follow your fingers, one above or below at most. The
  switch completes or springs back, depending on where the flick would stop.
- A shortcut during a swipe takes over from where the strip is drawn; the rest of
  that swipe does nothing.
- A three-finger swipe starts to move once its fingers have been down for 40 ms, so four
  fingers landing one after the other move nothing. A fourth finger that lands within
  150 ms, or before the swipe has moved, makes it another gesture: what moved glides
  back, until every finger lifts. Later, the swipe keeps its fingers, and a thumb
  brushing the trackpad changes nothing. The Overview swipe follows the same rules.
- What the fingers travelled during that wait is not lost: the content starts from rest,
  then gains on them until it has caught up. A swipe over sooner still counts as far as
  the fingers went.
- Fingers that lift one after the other release at the speed the first one left at. Once
  one has been gone for 120 ms, the swipe ends with the others at rest.
- The strip is drawn between the trackpad's reports, about 60 a second, so it moves evenly at
  every refresh of the display.
- A thumb or palm that stays put is no finger of a swipe. The others carry it once they
  went 4% of the trackpad. Two fingers scrolling beside a resting thumb never move
  the strip.
- The mouse wheel moves one workspace per notch, at most one every 150 ms, and one
  column every `scroll_gesture_wheel_notches` notches, without that limit. Turning back
  or releasing the modifier as the wheel turns starts the count over.
- With `scroll_gesture_wheel_smooth = true`, a sideways wheel is a swipe without a lift.
  Releasing the modifier, a key press, or a workspace step ends it, and the strip then
  settles as after a swipe released at rest. It stops at the strip's ends instead of
  stretching, since a wheel cannot let it spring back. Without the overlay nothing
  would move before the release, so the wheel then moves by columns. Where the
  overlay turns out unable to draw, as in a native fullscreen Space, the notches after
  the first move by columns until the modifier goes up.
- On a Force Touch trackpad, a light tap marks each column or workspace the swipe
  would land on if you let go there. A fast flick taps once. `haptics = false`
  turns the taps off.
- With `scroll_gesture_snap = false`, the strip stays where the swipe stops,
  momentum included, within the strip's ends. The column fully in view nearest
  the middle takes focus; if none is fully in view, the strip slides just enough
  to show the nearest one. The strip keeps that position, whatever
  `center_focused_column` says, until focus leaves the column.

- Swipes follow the scroll direction set in System Settings › Trackpad: with
  **Natural scrolling** off, the strip and the workspaces move against your
  fingers. The Overview gesture always opens with a swipe up.
- In the Overview, the strip swipe scrolls the Overview without a modifier.
  It scrolls only sideways if the Overview swipe shares its finger count.
  Two-finger scrolling works there too, or moves the whole Overview with
  [`[overview].free_scroll`](../../CONFIGURATION.md#overview).
- The same finger travel crosses the same share of any display. On a 1,512-point
  laptop display the strip follows two fingers about one to one at the default
  speed. With three or four fingers, a swipe across the trackpad's width moves
  the strip two displays, and the same finger travel counts the same vertically.
- An app in native full screen has its own macOS Space. A swipe there moves
  nothing until the fingers lift, then steps at most one column or one workspace.
  An edge indicator previews the target and lights up once letting go would switch;
  on a Force Touch trackpad, a tap marks crossing that threshold and pulling back
  to cancel. A quick flick also commits one step, while pulling back below the
  threshold always cancels.
- Without Screen Recording permission or with animations off, the strip moves
  once the fingers lift.

- Defi keeps a gesture that starts with the modifier, momentum included, until it
  ends, so the app under the pointer never sees part of it (no half-started
  swipe back in a browser). A gesture that starts without the modifier stays the
  app's, even if the modifier is pressed later.
- Defi only reads three- and four-finger swipes, so it leaves alone each
  direction macOS gives them in Trackpad settings (Mission Control, Spaces,
  three-finger drag), read again at the start of each swipe. Three- and
  four-finger swipes follow the scrolling direction too. macOS also scrolls with fingers its swipes leave free;
  Defi keeps that scroll, momentum included, so the app under the pointer does
  not scroll during the swipe. The same holds for the Overview swipe. As the last
  fingers leave, macOS announces another scroll in the middle of that momentum: after an Overview swipe, Defi
  keeps whatever scroll begins within 0.25 s of the lift, so the Overview stays still.
  A scroll the strip's swipe leaves as the fingers lift, begun during it or within 0.25 s, does not
  cancel the focus the swipe asked for.
- Moving the pointer uses a CoreGraphics API that emits no mouse-moved event.
  Defi drops a delayed pointer move when you moved the pointer after the
  keyboard command.

## Overview gesture

macOS uses this swipe for Mission Control, and Defi leaves it to macOS until you
change that. In System Settings › Trackpad › More Gestures, set Mission Control
(and App Exposé, if it is on) to Off or to the other number of fingers. Mission
Control still opens from its key, the Dock, or a hot corner.

To go to the window under the pointer when you swipe down, as in Mission Control,
add `overview_gesture_focuses_hovered = true`.

- `overview_gesture_fingers = 3` uses three fingers instead. Three-finger drag, in
  Accessibility › Pointer Control, takes every three-finger swipe.
- When both gestures use the same finger count, sideways swipes move the strip.
  Vertical swipes open or close the Overview and never switch workspaces.
  The strip then follows after about 2% of the trackpad's width instead of 0.5%,
  so fingers that lean the wrong way at first still get the swipe they meant.
- Settings shows a button that opens More Gestures while macOS keeps the swipe.
  Defi reads these settings again for each swipe, so no restart is needed.

- The Overview follows once the fingers went about two millimeters up or down. Fingers
  that lean sideways or dip as they land still open it; past 8% of the trackpad another
  way, the swipe does nothing. Every finger of the swipe must move.
- The zoom follows the fingers. Lifting them finishes it the way they were moving,
  or, if they had stopped, when they had gone past halfway. A flick needs 10% of
  the way.
- macOS almost never reports the lift itself: the touches just stop. The end of its own
  scroll, which runs beside the swipe, tells it at once. Without that scroll, 0.5 s without
  a touch ends the swipe, or 0.14 s when a finger had already left.
- Once the Overview has changed since it opened, for example after scrolling, or
  with animations off, closing waits for the fingers to lift.
- With `overview_gesture_focuses_hovered`, a swipe down focuses the selected
  window, as Return would, and the selection follows the pointer onto a card. Without
  it, pointing leaves the selection alone. A swipe that focuses another window waits
  for the fingers to lift; with the window that already has focus selected, the swipe
  closes as usual.

## Mouse reordering

- The closest edge to the pointer wins: a gap between two columns opens a new
  column there; a border between two windows of the column under the pointer, or
  that column's bottom, adds the window to its stack there.
- Another column's top counts once the pointer enters the menu bar above it, or
  reaches the display's top edge: a title bar crossing columns runs along their
  tops. In the window's own stack, its top counts like any border.
- The dragged window stops at the menu bar, as macOS keeps a real window below it.
  The pointer still counts as over the strip under the menu bar or beside the
  Dock.
- The other windows close up the place it leaves, once, as the drag starts; then
  nothing moves until the release. The strip scrolls after a drop only when the
  dropped window would otherwise sit partly off screen.
- Resizing a window changes its width, never the order. Dragging a
  [pinned column](../../CONFIGURATION.md#pinned-columns) into the strip unpins it. When you press on a
  neighboring column, the strip waits for the release before scrolling, so it
  stays still while Defi tells a click from a drag.
- A drag with `mod` takes the press, the drag, and the release from the app. macOS
  moves nothing, so the overlay carries the picture and the window gets one
  Accessibility move, on the drop. Without the overlay, Defi moves the window itself
  under the pointer, and a cancelled drag puts it back. Defi never replays a taken click, because that
  would post synthetic input.

- Scrolling starts after a quarter second within 48 points of the left or right
  edge, and stops at the strip's end or when the pointer moves away. The zone
  reaches the display's edge past a side Dock; moving onto a neighboring display
  drops there instead.
- While the pointer is in the zone, the drop only creates a new column, so columns
  sliding under a still pointer never stack the window by accident.
- Without Screen Recording, the outline and preview are missing and the strip does
  not scroll at the edge, but the drop behaves the same.
- macOS tiling uses the same places: it fills the screen with a window released in
  the menu bar, and tiles one released against a side edge, before Defi moves it
  to the drop. Settings › Mouse & Trackpad says when it is on, and Defi explains it
  once after the first drop it affects.

## Animation overlay

The overlay draws pictures of your windows while each real window moves once,
underneath, to its target, so motion never waits on a slow app. Windows also move
at once when the overlay cannot draw a motion yet, for example before the
wallpaper is captured. Screen recordings, screenshots, and screen sharing include
the overlay.

Proxies follow the spring and keep their position and velocity when a new
command retargets them. Each display has its own overlay, and a command moves
only the displays it changes. Pictures of visible windows refresh after each
landing, never at rest, and fill resized proxies without stretching. The app icon
is laid over a missing picture, or over an old one arriving from another
workspace, and the overlay fades into the real windows.

The spring changes only how the overlay draws a motion; each window still moves
once. The default `damping_ratio` reaches 90% of the travel about 12% sooner
than `1` and lands a column step visibly about 0.1 s earlier, overshooting by
under 0.2% of the travel (about 2 points on a full-display move).

## Overview

A sideways scroll moves the strip under the pointer. Two more ways are off until you
turn them on in Settings › Overview:

- **Scroll in every direction** (`free_scroll`): two fingers move the whole Overview
  in any direction. Closing it moves no window.
- **Pinch to zoom** (`pinch_zoom`): the next Overview opens at its usual
  size again.

- A dragged card held within 56 points of a side edge scrolls the strip under it, or
  the whole Overview with `free_scroll`, after 0.25 s, so a card on its way to another
  display scrolls nothing.
- Search ignores case and accents; with several words, each must match. Shift-Tab
  goes back a match, Delete and Option-Delete edit the search, and a second Escape
  closes the Overview.
- Shortcuts, arrows, and keys with Command or Control keep their action. While the
  Overview is open, typed keys never reach the app underneath.
- With `overview_gesture_focuses_hovered`, moving the pointer onto a card selects it,
  without moving the view.
- After Command-W or `close-window`, the selection moves to the neighbor once the
  window is gone; if the app asks to save first, the card stays selected.
- Command-Q asks the selected card's app to quit, which closes its windows on every
  workspace and display. The selection moves as after Command-W. Holding the keys quits
  one app. Finder ignores Command-Q, as it does outside the Overview, and so does Defi.

- The outer quarter of a column makes a new column beside it; its middle half adds
  the card to the stack, at the height of the pointer. The Overview shows the
  result at once, and real windows only move to the final layout.
- A bar marks the gap between two strips while a card is over it, as in Niri. Above
  the first strip works too. Below the last one, the window goes to the empty
  workspace at the end. A floating window keeps its place on the screen.
- With `free_scroll`, if your fingers lift with no window left on screen, the view
  springs back to the nearest ones. A mouse wheel stops at their edge. The arrow on
  a strip with windows out of view counts them; while the view is moved, clicking
  it brings the view back, and so does moving the selection with the keyboard. A
  scroll that starts with Command held moves only the strip under the pointer.
  Three- and four-finger swipes scroll as before.
- Opening the Overview zooms your windows out to their cards, and closing it zooms
  them back, with or without previews. With `window_previews = false`, each window
  turns into its plain card on the way and back into itself. Reduce Motion or
  `[animation].enabled = false` switches without zooming.

The Overview opens with plain cards: icon and title, no picture. Everything else
works. Defi asks for Screen Recording right after Accessibility (System & App
Protection Override on macOS 27.3 and later). If it is still missing and
`window_previews = true`, it asks once more before the first Overview, then not
again until Defi restarts. Settings › General shows the permission.


Animations and the Overview share one picture per window, refreshed by one rule
under one memory budget. Pictures are one-shot screenshots taken on events (a
landing, a layout, a resize, an Overview opening), never continuous capture, and
each consumer scales the same picture on the GPU. Opening the Overview shows the
pictures it already has at once and refreshes the cards in view. The zoom uses
each visible window's full-resolution picture when its size still matches.

Pictures stay in memory and contain no audio or cursor. The cache holds up to
128 MiB of full-resolution pictures, or three screens of the largest display when
that is more (about 170 MiB on 5K): the most recently shown windows keep full
resolution, older ones shrink to 1,024 pixels on their longest edge and, when
compressible, keep their full pixels compressed; smaller ones are dropped past
the cap. A memory pressure warning lowers the cap to a quarter, never below
twice the displays' pixels; critical pressure releases every picture. Defi
checks the window and process identity before showing a picture. Closed
Overview panels and their desktop images are released right after the closing
animation.

A window without a picture zooms as its plain card, icon and title, from its
verified frame. Protected content and capture errors leave the cards fully
usable. When geometry prevents a zoom, the plain Overview opens instead. A scroll during
the opening zoom carries its pictures along; any other change of the projection
returns to plain cards. Closing zooms every shown window of the workspace back
to where the strip will rest: at the scrolled offset, or where the focused
column is in view if the scroll hid it. The menu bar and the Dock then fade in.
Freshness during typing or animated content, shadows, widgets, and
native fullscreen windows remain limits.

Sharing a whole display can include the Overview and the content in its cards;
sharing one app or window normally does not include Defi's overlay.

## Borders and dimming

With `"outside"`, the border sits between windows: gaps start at its outer edge,
so `gaps = 0` and `width = 4` leave windows 8 points apart. With `"inside"`, the
border covers the window's edge and takes no space.

**Accessibility and details**

With Increase Contrast on in Accessibility › Display, both focused-window border
colors are drawn opaque and a nonzero `inactive_dim` is at least `0.3`; the
Overview's selection ring follows. Width and layout do not change.

Floating windows get only the focused-window border, never unfocused borders or
the dim. Borders and the dim ignore clicks and, with `capture_enabled = false`,
need no Screen Recording permission.

A window that loses the focus darkens over 0.15 s. With `[animation].enabled =
false` or Reduce Motion it darkens at once.

With `placement = "outside"`, every tiled window reserves one border width on each
side, drawn or not. Two 50% columns still fill the display exactly. Hidden windows
never get borders or the dim.

Defi uses native WindowServer bounds and corner radii when available, with
Accessibility-frame and stable-radius fallbacks. With `capture_enabled = false`,
border surfaces use `NSWindowSharingNone`. Near the bottom corners of a round display,
borders and the dim follow the larger corners macOS gives the window
([why they are computed](macos-authority.md#private-apis)).

## Menu bar drawing

- With `show = "all"`, a display with no windows and no focus is left out, because
  its lone mark would read like a workspace of the display before it.
- Column bars cut through a column that is half off screen. The other columns on
  screen are dimmed, and those off screen are fainter. Stacked windows split their
  bar, up to three.
- The bars narrow to keep the item within `columns_width`, down to 2 points each,
  or 14 with app icons, past which it grows. The map shows where the strip is
  heading, not each frame of the scroll.

## Display staircase and hidden windows

Displays stacked vertically keep their native arrangement, and mirrored displays
are left unchanged. When the pointer reaches an edge two displays share in your
arrangement, Defi moves it to the matching point of the neighbor, while moving or
dragging, with or without `focus_follows_mouse` and `mouse_follows_focus`. While
System Settings › Displays is active, focus does not follow the pointer. `defi status`
counts these moves in `displayPointerWarps`.

When you connect another set of displays, such as one at home and another at the
office, Defi uses the arrangement macOS restores for that set. Defi tells displays
apart by their hardware identity, so a different display never inherits another
one's side.

Defi restores your arrangement for the login session when it stops, so the
restoration outlasts the process. The staircase uses the CoreGraphics
application-lifetime scope, so macOS also returns to your arrangement if Defi
quits unexpectedly. On start, Defi applies the staircase again only when it is
needed. It saves your arrangement for the login session and recovers it if macOS
keeps the staircase across a restart. Defi never adopts its own staircase as your
arrangement; if macOS restores it for a set of displays, Defi uses the arrangement
it last saw for that set. Resolution and main-display changes keep the existing
arrangement.

When Defi quits, each tiled window returns to the frame Defi first saw it at, on
the display it is on now. It is moved and shrunk to fit entirely on that display:
the frame seen first can be one that another daemon parked or left off screen. A
window opened while Defi runs returns to the frame its app opened it at. Floating
windows stay where they are. Minimized, hidden, and fullscreen windows are not
touched and keep their saved frame, because they are still at their column size.
`defi service restart` leaves windows tiled and hands these frames to the next
daemon. They are also saved while Defi runs, so a crash does not lose them. A
clean quit forgets those of the windows it returned, because the user may resize
them before the next start.

Hidden windows are windows of inactive workspaces and columns scrolled out of
view. Each waits in a corner or along an edge of its own display, with one point
of its edge left on that display, or its title bar along the bottom edge. Defi
picks the first spot clear of every other display, or the one that overlaps them
least, using the staircase positions while it is active.

## Native fullscreen

A window in macOS full screen leaves the strip for a separate screen of its own, as
macOS always does, and Defi keeps its place. When it exits, it goes back to the same column.

Until then, an empty card keeps its place. Go to it with the usual shortcuts and
press Return to switch to the full screen window; `mod-return` brings you back.

`maximize-column` (`mod-f`) is different: it only makes a column as wide as the
display, without a Space.

- Defi stops moving, hiding, bordering, or focusing the window on its own. It keeps
  its column slot, width, display, workspace, and selection.
- Navigating onto its slot selects the placeholder and gives it the keyboard, so
  crossing several full screen windows never switches Spaces. Navigating from
  inside a full screen Space returns to the desktop first.
- `activate-window`, `focus-window-id`, `focus-window-previous`, the recent
  windows switcher, and choosing it in the Overview also switch to its Space, as
  Command-Tab and the Dock do.
- `activate-window` inside a full screen Space returns to the window's placeholder
  and selects it, so `mod-return` toggles between both even when the window is
  alone on its workspace.
- If the original display is gone when the window exits, it goes to another one.
- A late full screen event never restores an older layout, visibility, or focus.

## Diagnostic markers

Bind `diagnostic-mark` and press it right
after the problem happens. It records the current status and recent trace
without changing focus, layout, or windows:

```toml
[keys]
"mod-d" = "diagnostic-mark"
```

Defi also records a marker on its own (`kind=marker`, `event=auto`, with a
`reason`) when a command's first write takes over 150 ms or its focus over
500 ms, at most once per 30 seconds and 20 times per hour.

## Window classification trace

When Defi tiles, floats, or ignores a window you expected it to place
differently, open the window and run `defi trace`. Each time a window's
classification changes, Defi adds a `window-classified` line with what it read
from the window (role, subrole and, for standard windows, title bar buttons,
resizability, and modality) and the resulting `class` with its `reason`. The line says whether
the window has a title, never the title itself. `diagnostic-mark` saves these
lines with the rest of the trace.
