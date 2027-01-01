# Configuration

Defi works without a config file. Add `~/.config/defi/config.toml` only for
what you want to change: workspace names, shortcuts, app rules, or layout and
visual tweaks. Every option and its default is listed below.

```toml
mod = "ctrl+alt+cmd"           # Hyper key as the shortcut modifier

[layout]
gaps = 12

[workspaces]
names = ["dev", "web"]         # ⌃⌥⌘1 and ⌃⌥⌘2 jump to them

[[rules]]
app_id = "com.apple.Safari"
workspace = "web"
```

The [example configuration](config.example.toml) is the maintainer's daily
setup, with named workspaces, a Hyper `mod`, and app rules.

**Contents**

- [Config file](#config-file)
- Layout: [`[layout]`](#layout) · [`[workspaces]`](#workspaces) · [`[[rules]]`](#rules)
- Keyboard: [`mod`](#mod) · [Cheatsheet](#show_cheatsheet_on_modifier_hold) ·
  [`[keys]`](#keys) · [Commands](#commands) · [Recent windows](#recent-windows)
- Mouse and trackpad: [`[input]`](#input) · [Mouse reordering](#mouse-reordering)
- Visuals: [`[animation]`](#animation) · [`[overview]`](#overview) ·
  [`[decorations.borders]`](#decorationsborders) · [`[menu_bar]`](#menu_bar)
- [Multiple displays](#multiple-displays) · [Native fullscreen](#native-macos-fullscreen)
- Scripting: [CLI commands](#cli-commands) · [Install scripts](#install-scripts) ·
  [Event stream](#event-stream) ·
  [Diagnostics](#diagnostics)
- [Built-in defaults](#built-in-defaults) · [Unsupported configuration](#unsupported-configuration)

## Config file

Defi reads `~/.config/defi/config.toml` and applies it each time you save. Your
workspaces, focus, widths, and scroll positions stay as they are. The file does
not exist until you create it.

To go back to the defaults, empty the file and save. Names in brackets, such as
`[layout]`, are sections: put each setting under its own. Write each section once,
and add to the one you have.

<details>
<summary>To use another file</summary>

Quit Defi, then start `defi-daemon`, its background process, with `--config`:

```sh
/Applications/Defi.app/Contents/MacOS/defi-daemon --config /path/to/config.toml
```

</details>

**When a change is not valid**

Defi keeps the last valid configuration. To see the problem, run
`defi config check` or open Settings. Fix the line and save again.

A key Defi does not know, such as a misspelled one, is ignored and the rest of the
file applies. `defi config check` and Settings › General name it.

<details>
<summary>If Defi starts with an error in the file</summary>

- **A bad value, or a badly written shortcut.** Defi shows the error and does not
  start. Fix the line, then open Defi again.
- **A key your keyboard layout does not have.** Only that shortcut is off, and
  Settings says why.

</details>

## `[layout]`

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `default_column_width` | `0.80` | `0.05` to `1.0` | Width of the column a window opens in, as a share of the display's width: `0.5` is half. |
| `preset_column_widths` | `[0.33, 0.50, 0.66, 0.80]` | non-empty list, `0.05` to `1.0` | Widths that `cycle-width` goes through, in a loop. |
| `preset_window_heights` | `[0.33, 0.50, 0.66]` | non-empty list, `0.05` to `0.95` | Heights that `switch-preset-window-height` goes through, as shares of the column. |
| `center_focused_column` | `"never"` | `"never"`, `"always"`, `"on-overflow"` | Where the focused column lands. See [Focused column centering](#focused-column-centering). |
| `always_center_single_column` | `false` | boolean | Centers a workspace's only column, in every mode. |
| `default_column_display` | `"normal"` | `"normal"`, `"tabbed"` | How new columns show their windows: stacked, or as tabs. See [Tabbed columns](#tabbed-columns). |
| `gaps` | `8` | `0` to `256` | Space between windows and around the display's edges, in points, the unit macOS measures windows in. |
| `outer_top_gap`, `outer_right_gap`, `outer_bottom_gap`, `outer_left_gap` | `gaps` | `0` to `256` | Override the gap on one display edge. |
| `reserved_top` | `0` | `0` to `512` | Space kept free below the macOS menu bar, for a status bar such as SketchyBar. |
| `reserved_bottom` | `0` | `0` to `512` | Space kept free at the bottom. |
| `hide_parked_edges` | `true` | boolean | Draws the wallpaper over the sliver and the shadow macOS keeps of each hidden window. Without Screen Recording, a thin black line covers the sliver only. |
| `park_in_corners` | `true` | boolean | Keeps hidden windows at the bottom corners, away from the side edges, unless both corners touch another display. |

**How widths are measured**

Widths are shares of the usable width: the display without its outer gaps.
Shares that add up to `1` fill the display exactly. If an app is a few points
off, as terminals often are, the next column absorbs the difference.

`reserved_top` keeps room for a status bar such as SketchyBar, and the gap comes
on top of it. The [SketchyBar integration](contrib/sketchybar/README.md) shows how
to find the right value.

### Per-display layout

Give a display its own widths and outer gaps, such as narrower columns on an
ultrawide. Use the display's name in System Settings, also listed in Settings ›
Spacing & Displays.

```toml
[layout.monitors."DELL U3818DW"]
default_column_width = 0.40
preset_column_widths = [0.25, 0.40, 0.60]
outer_left_gap = 64
outer_right_gap = 64
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `default_column_width` | `layout.default_column_width` | `0.05` to `1.0` | Width of the column a window opens in on this display. |
| `preset_column_widths` | `layout.preset_column_widths` | non-empty list, `0.05` to `1.0` | Widths that `cycle-width` steps through on this display. |
| `outer_top_gap`, `outer_right_gap`, `outer_bottom_gap`, `outer_left_gap` | `[layout]` | `0` to `256` | Override the outer gap on one edge of this display. |

A column you move to another display adapts to the default width there. With
defaults of 30% and 50%, a 30% column arrives at 50%, and comes back at 30%.

<details>
<summary>What applies where</summary>

- New windows, `cycle-width`, and `maximize-column` use the values of the display
  the column is on.
- A display without a table uses `[layout]`. Capitals in names do not matter.
- Gaps change as soon as you save. New widths leave open columns as they are.
- Inner gaps and the other `[layout]` settings are the same on every display.

</details>

### Focused column centering

| Mode | When focus moves to another column |
| --- | --- |
| `"never"` | Scroll just enough to show it. |
| `"always"` | Center it, even the first or last column, which leaves empty space at the strip edge. |
| `"on-overflow"` | Center it only when it does not fit on screen with the column you came from. |

<details>
<summary>More about centering</summary>

- With `"on-overflow"`, a jump over several columns usually centers, because the
  columns in between must fit too.
- A column wider than the screen is aligned left, in every mode.
- `center-column` keeps the column centered until you select another one.
- `center-visible-columns` centers the columns fully in view, as a group. It does
  nothing when they already fill the screen.
- After either command, unless the mode is `"always"`, the strip stays put while the column you select is fully
  in view.

</details>

### Pinned columns

A pinned column stays at the edge of the display, on every workspace, while the
other columns scroll beside it. It suits a chat, a terminal, or a player.

Press `mod-p` to pin the focused column on the left, or
`mod-shift-p` on the right. Press the same shortcut again to return the column
to the strip of the workspace you are on.

To pin a column on one workspace only, bind `pin-column-to-workspace left` or
`right`. The column leaves and comes back with its workspace. When a column is
also pinned to that edge on every workspace, both show side by side, the
workspace's one further in.

Each edge of a display holds one pinned column, and each edge of a workspace
one of its own. Alone, a pinned column takes up to half the width; with both edges
pinned, each takes up to a third. The other columns keep their widths and scroll
in the space left.

<details>
<summary>What a pinned column does with other commands</summary>

- Pinning at an edge already taken swaps the two columns: the old one takes the
  place the new one leaves. The other edge does not change.
- A pinned column cannot be maximized. One pinned on every workspace cannot be moved
  to another workspace; one pinned on its workspace is pinned again where you move it,
  or returns to the strip when that workspace already has its own at that edge.
- A workspace's pinned columns share what the display's leave of two thirds of the
  width. Defi refuses a pin, on either scope, that would leave one of them less
  than 15% on any workspace of the display.
- `move-column-to-monitor` pins it on the other display, unless a column is
  already pinned to that edge there.
- `focus-column` reaches it from the end of the strip on its side.
- To unpin it with the mouse, drag it into the strip.

</details>

### Tabbed columns

A tabbed column shows one window at a time, at full height. Press `mod-w` to turn
the column's windows into tabs, and again to stack them as they were.

`mod-up` and `mod-down` switch tabs, and so does a click on the icons left of the
column. Hover an icon to see its window's title.

To add a tab, join a window with `mod-leftbracket`, or drop it on the column. To
open every new column as tabs, put `default_column_display = "tabbed"` under
`[layout]` in the config file.

<details>
<summary>Tabs elsewhere in Defi</summary>

- The Overview shows one card, with an icon per tab. Click one to open that tab.
- The menu bar map marks a tabbed column with a line left of its bar.
- Height commands do nothing while a column is tabbed.

</details>

### Scratchpad

The scratchpad holds windows you show and hide together, such as notes or a
calculator. `mod-shift-s` adds the focused window, which hides until
you show the scratchpad. Press it again on that window to take it out.

`mod-s` shows the scratchpad on the display you are on, and hides it. While it
shows, it follows you from workspace to workspace. While one of its windows
has the focus, the direction shortcuts go only to its other windows.

<details>
<summary>More about the scratchpad</summary>

- A window from the strip floats at 60% of the display when you add it.
- If the scratchpad is behind other windows, or on another display, `mod-s` brings
  it to you.
- Going to one of its windows with Command-Tab or the Dock shows the scratchpad.
- A window you take out goes back to the strip, in a column of its own, or stays
  floating if it floated before you added it.
- Its windows cannot move to another workspace, and both shortcuts are off while
  the Overview is open.

</details>

## `[workspaces]`

Name the workspaces you always want, here or in Settings › Workspaces. App rules can send windows to them, and the
first number shortcuts reach them.

```toml
[workspaces]
names = ["dev", "web", "tools"]
default = "dev"
monitors = { tools = 2 }
icons = { dev = "terminal", web = "globe" }
```

The first number shortcuts go to these workspaces in `names` order, on any display:
here `mod-1`, `mod-2` and `mod-3` go to `dev`, `web` and `tools`. Later numbers go to
a position on the display you are on.

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `names` | none | unique names, without spaces | Workspaces that stay even when empty, for rules and shortcuts. |
| `default` | first of `names` | a name from `names` | Workspace shown at startup on its display. |
| `monitors` | none | name → display number, from `1` | Puts a named workspace on a display. Others use the primary display. For each workspace, use this or `monitor_ids`, not both. |
| `monitor_ids` | none | name → display ID, or ordered list of IDs | The same by display ID, which stays right when the numbers change. Pick displays in Settings and it fills this in. |
| `icons` | none | name → [SF Symbol](https://developer.apple.com/sf-symbols/) name | Apple icon shown in the [menu bar](#menu_bar). |
| `show_name_on_switch` | `false` | boolean | Shows the workspace's name, or its number, for a moment when you switch. |

<details>
<summary>Where new windows open, and reserved names</summary>

- New windows open on the active workspace, unless a rule says otherwise.
- A dialog stays with the window that opened it, and lands over it when you move it
  back to its workspace or display. Other floating windows open on the display you
  are on.
- A window you minimize, or hide with its app, returns to its workspace, place,
  and width.
- Workspaces, focus, widths, and scroll positions survive a restart of Defi, until
  you log out.
- A name cannot contain a space, or start with `__defi_dynamic_`.

</details>

<details>
<summary>When a display disconnects or reconnects</summary>

If a display disconnects, its workspaces move to another one and return with it. A
workspace you move yourself stays there until you log out.

If you work at several desks, list a display for each in `monitor_ids`. Pick a
display in Settings, and its ID appears in the file:

```toml
[workspaces]
names = ["dev", "chat"]
monitor_ids = { chat = ["desk-a-small-uuid", "desk-b-small-uuid", "built-in-uuid"] }
```

- The workspace goes to the first display of the list that is connected.
- It moves when one higher in the list connects.
- It stays where it is while none is connected.

</details>

## `[[rules]]`

An app rule decides where an app's windows open, how wide they are, and whether
they [float](#scratchpad). It applies to windows that open after you save it. A rule
that names a display with `monitor` also follows that display as you connect and
disconnect it.

```toml
[workspaces]
names = ["dev"]

[[rules]]
app_id = "com.apple.iphonesimulator"
workspace = "dev"
follow_focus = true
intrinsic_size = true
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `app_id` | unset | bundle ID | The app's bundle ID, or just its end: `Safari` matches `com.apple.Safari`. Capitals do not matter. |
| `title` | unset | text | Any part of the window title. Capitals do not matter. |
| `title_regex` | unset | regular expression | Advanced: a pattern to find in the title, in ICU syntax. Capitals do not matter. |
| `role` | unset | text | Advanced: the exact Accessibility role macOS gives the window, such as `AXWindow`. |
| `subrole` | unset | text | Advanced: the exact Accessibility subrole, such as `AXStandardWindow`. It only narrows another condition. |
| `workspace` | unset | a name from `[workspaces].names` | Opens matching windows on this workspace. |
| `monitor` | unset | display name | The whole rule applies only while this display is connected. Matching windows open on it, or on `workspace` when the rule sets one. Connecting it also gives windows already open the rule's workspace, pin and width; other settings wait for the next window. Use its name in System Settings. |
| `follow_focus` | `false` | boolean | Switches to that workspace when the new window has focus. |
| `open_focused` | unset | boolean | `false` opens the window without going to it. `true` always goes to it. Unset, Defi goes to it when its app is in front. |
| `window` | unset | `"force-floating"`, `"force-tiled"` | `"force-tiled"` always puts the window in a column, and `"force-floating"` always leaves it free. Only needed when Defi gets a window wrong. |
| `initial_column_width` | `layout.default_column_width` | `0.05` to `1.0` | Starting width of the window's column. You can still resize it. |
| `include_initial_width_in_cycle` | `false` | boolean | Adds `initial_column_width` to the widths `mod-r` goes through for this app. |
| `intrinsic_size` | `false` | boolean | Leaves the window at its own size instead of stretching it to fill its column. |
| `pin` | unset | `"left"`, `"right"` | [Pins](#pinned-columns) the window's new column to that edge, unless a column is already pinned to it. |

A rule needs at least one of `app_id`, `title`, `title_regex`, or `role`. When it
sets several, all of them must match.

**More examples**

<!-- search: picture in picture, pip, video -->

Float a browser's Picture-in-Picture window on an English system:

```toml
[[rules]]
app_id = "org.mozilla.firefox"
title = "picture-in-picture"
window = "force-floating"
```

Tile a terminal that hides its title bar buttons, which would otherwise float:

```toml
[[rules]]
app_id = "net.kovidgoyal.kitty"
window = "force-tiled"
```

Open a chat app on the built-in display without taking focus:

```toml
[[rules]]
app_id = "com.tinyspeck.slackmacgap"
monitor = "Built-in Retina Display"
open_focused = false
```

Open Spotify on the `others` workspace, but keep it pinned to the left of one display
whenever that display is connected:

```toml
[workspaces]
names = ["others"]

[[rules]]
app_id = "com.spotify.client"
workspace = "others"

[[rules]]
app_id = "com.spotify.client"
monitor = "DELL U2720Q"
pin = "left"
initial_column_width = 0.25
```

Open Messages at 44% and add that width to its `cycle-width` steps:

```toml
[[rules]]
app_id = "com.apple.MobileSMS"
initial_column_width = 0.44
include_initial_width_in_cycle = true
```

**When rules overlap, or titles change**

Use `app_id` alone when it is enough: titles change with the system language, and
some apps set them late. To match several titles, use a pattern:
`title_regex = "^(Settings|Preferences)$"`.

<details>
<summary>Several matching rules, and late titles</summary>

- When several rules match, the last one in the file wins for each setting.
- A rule with `monitor` wins over those without it, wherever it is in the file. When
  several of these displays are connected, the first one in the file wins.
- Connecting a display applies its rules to windows that are already open.
  Disconnecting it puts them back where they were, or where your other rules send
  them. What you changed by hand stays: Defi does not pin again a column you
  unpinned there, and keeps the width you gave it.
- For `follow_focus`, `intrinsic_size`, and `include_initial_width_in_cycle`, one
  `true` is enough: a later `false` does not undo it.
- If the title changes within a second of opening, Defi checks the rules once
  more. Later changes, such as a browser tab's, never move a window.

</details>

<details>
<summary>What floats on its own</summary>

- Sheets and dialogs.
- Windows with a fixed size or height.
- Windows with neither a full screen nor a zoom button, such as Finder's copy
  progress.

`force-tiled` also tiles the app's dialogs. Add `title` when only one window needs
it. Defi leaves the menus and palettes an app draws itself alone, unless a rule
sets `force-floating`.

The old keys `floating` and `force_tiling` are now `window`. Defi rewrites them in
your file when it loads it, and keeps the previous file beside it as `config.toml.bak`.

</details>

## `mod`

`mod` stands for the keys every built-in shortcut starts with: Control and Option
by default. Change it here or in Settings › Shortcuts › Main modifier.

```toml
mod = "ctrl+alt"
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `mod` | `"ctrl+alt"` | modifier names joined by `+`, such as `"lalt"` | The keys `mod` stands for in every shortcut. |

| Modifier | Accepted names |
| --- | --- |
| Command | `cmd`, `command` |
| Option | `alt`, `option` |
| Control | `ctrl`, `control` |
| Shift | `shift` |

A name stands for the keys on both sides of the keyboard. Put `l` or `r` in front
for one side: with `mod = "lalt"`, the left Option key drives Defi, and the right
one still types `@`, `€`, and accents. Each modifier has its own side, as in
`"lctrl+ralt"`. In Settings, use **Side of the keyboard** in **Modifier options**,
or right-click a shortcut to choose its own.

<details>
<summary>Shortcuts on one side</summary>

- The names work in `[keys]` too, such as `"rcmd-j"`. When `lalt-h` and `alt-h` are
  both bound, the left key runs `lalt-h`, and both pause in password fields.
- macOS cannot reserve a shortcut for one side, so Defi takes these keys itself.
  They pause in [password fields](#shortcuts-in-password-fields), and they never
  show "Held by another app".
- A keyboard remapper must send the left or right key you chose.

</details>

The built-in shortcuts come in three groups:

| Keys | What they do |
| --- | --- |
| `mod` | Go to a column, window, or workspace. |
| `mod-cmd` | Move the column or window you are on. |
| `mod-shift` | Go to another display, or reorder workspaces. |

<details>
<summary>What changes when <code>mod</code> already holds Command or Shift</summary>

- **Moving** takes Command, or Shift if `mod` holds Command.
- **Displays** take the other one, if it is free. With a Hyper `mod`
  (`ctrl+alt+cmd`), it is not: those shortcuts are off.
- With all four modifiers in `mod`, both groups are off.
- When two built-in shortcuts want the same keys, the one with fewer added
  modifiers wins. Yours always win.

The old settings `default_key_modifier` and `[modifier_combinations]` are now
`mod`. Defi rewrites them in your file when it loads it, shortcuts included, and
keeps the previous file beside it as `config.toml.bak`.

</details>

### Shortcuts in password fields

While a password field has the keyboard, macOS blocks shortcuts that could type
text. Some apps protect the keyboard for longer, such as Terminal with **Secure
Keyboard Entry** on.

| Shortcut | In a password field |
| --- | --- |
| With Control or Command, such as `ctrl-alt-l` | Works |
| Option, or Option and Shift, with a letter, digit, or symbol, such as `alt-l` | Paused |
| Option with an arrow, such as `alt-left` | Works |
| On one side of the keyboard, such as `lalt-l` | Paused |

No setting lifts this. Settings › Shortcuts shows a lock beside each paused
shortcut. To keep your shortcuts working everywhere, include Control or Command in
`mod`, as the default does, without choosing a side.

## `show_cheatsheet_on_modifier_hold`

Hold the `mod` keys for 0.6 seconds to see your shortcuts, and let go to hide them.
`mod-shift-slash` (`mod-?`) keeps them open until you press it again, press
Escape, click, or use a shortcut.

To turn the hold off and use a shortcut of your own:

```toml
show_cheatsheet_on_modifier_hold = false

[keys]
"mod-slash" = "toggle-cheatsheet"
```

**Show mod as ✧** in Settings › Shortcuts › Modifier options draws the `mod` keys as
one symbol in Settings and the cheatsheet. No shortcut changes.

## `[keys]`

The `[keys]` section binds shortcuts to [commands](#commands). Yours are added to the
[built-in ones](#built-in-defaults), and replace those with the same keys.

```toml
[keys]
"mod-g" = "center-visible-columns"
"mod-left" = "focus-column first"      # replaces the built-in one
```

To turn a built-in shortcut off, list it in `disabled_keys`, at the top of the file,
above every `[section]`:

```toml
disabled_keys = ["mod-left"]
```

If another app already uses a shortcut, Settings shows "Held by another app", and
the others keep working. Quit that app or pick other keys, then save the file to
try again.

<details>
<summary>When shortcuts pause</summary>

Shortcuts pause while you record one, while you type in Defi's own windows, and
while another app captures the keyboard. If none can be registered, Defi shows an
alert.

</details>

### Accelerator syntax

Write a shortcut as `<modifier>-<modifier>-<key>`, such as `alt-left`,
`cmd-shift-p`, or `mod-backslash`. Modifiers are the names in the [`mod`](#mod)
table, or `mod` itself. Order and capitals do not matter.
Only mouse buttons can be bound without a modifier.

The key is one of these names, or any other single character, such as `é`:

| Kind | Names |
| --- | --- |
| Letters | `a` to `z` |
| Digits | `0` to `9` |
| Arrows | `left`, `right`, `up`, `down` |
| Navigation | `return`, `tab`, `space`, `home`, `end`, `pageup`, `pagedown` (Fn with an arrow on keyboards without them) |
| Punctuation | `minus`, `equal`, `leftbracket`, `rightbracket`, `semicolon`, `quote`, `backslash`, `comma`, `period`, `slash` |
| Key left of `1` on a US keyboard | `grave` |
| Mouse buttons | `mousemiddle`, `mouseback`, `mouseforward`, `mouse6` to `mouse32` |

macOS uses `cmd-space` for Spotlight and, with several input sources,
`ctrl-space` and `ctrl-alt-space` to switch between them. Turn the macOS shortcut
off in System Settings › Keyboard › Keyboard Shortcuts before you bind one of these.

### Keyboard layouts

Shortcuts follow your keyboard layout and update when it changes:

| Key | Where it lands |
| --- | --- |
| Digits, arrows, Tab, Space, `grave`, and navigation keys | Always the same physical key: `ctrl-alt-1` stays on the number row on AZERTY. |
| Letters | The key that prints the letter. If there is none, its place on a US keyboard. |
| Punctuation | The key that prints it, with Shift or Option if needed: `ctrl-alt-period` is `⌃⌥⇧;` on French. |
| Other characters | The key that prints it. If there is none, the shortcut is off. |

The cheatsheet and Settings show the key you actually press, and say why when a
shortcut is off.

<details>
<summary>When two shortcuts want the same key</summary>

- Digits and arrows win over characters, and your shortcuts win over built-in ones.
- A built-in shortcut that loses its key moves to its place on a US keyboard, or
  to another free key.
- `[` and `]` move together. If one needs Shift or Option, both take their place on
  a US keyboard.
- With two keyboards of different types, the first key you press on the other one
  still follows the previous layout.

</details>

### Mouse button bindings

Assign commands in Settings › Mouse & Trackpad › Mouse Buttons, or alongside
keyboard shortcuts in `[keys]`. No mouse buttons are bound by default.

```toml
[keys]
mouseback = "focus-column left"
mouseforward = "focus-column right"
mod-mousemiddle = "toggle-overview"
```

Use `mousemiddle` for the wheel click, `mouseback` and `mouseforward` for the
back and forward buttons, and `mouse6` through `mouse32` for other buttons.
`mouse3`, `mouse4`, and `mouse5` are rejected with the correct name to use.
Left and right clicks cannot be rebound. Use the recorder in Settings to
identify the buttons your mouse reports. If mouse software translates a button
to a keyboard shortcut, configure it to send a mouse button instead, or bind
that shortcut under Keyboard.

The optional modifiers are the same as for keyboard shortcuts, including `mod`.
Modifiers must match exactly; an unmodified binding does not capture a
modified click. Each press runs one command on the active monitor, without
focusing the window under the pointer. Holding a button does not repeat the
command. Bound presses and releases are consumed so the application does not
also perform its normal action, such as browser history navigation. Unbound
buttons keep their normal behavior, and suspending shortcuts also suspends
mouse bindings. Mouse bindings appear in the cheatsheet but are not registered
as keyboard hotkeys.

With `recent-windows next` or `recent-windows previous`, releasing the held
modifiers confirms the selected window. Without modifiers, releasing the mouse
button confirms instead. Escape cancels the switcher.

In the Overview, supported commands use the same navigation and layout actions
as keyboard bindings. Other bound commands are consumed without running until
the Overview closes. The mouse recorder takes priority over existing bindings;
Escape, switching away from Settings, or closing its window cancels recording.
Changes reload live.
Mouse bindings do not introduce new commands: scrolling the strip without
changing focus is not provided by `focus-column`.

### Commands

Each command acts on the column, window, or workspace you are on. In command
names, a display is a `monitor`. A named workspace must be in
[`[workspaces].names`](#workspaces).

**Focus**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `focus-column left\|right` | Go to the column on the left or right. | `mod-left` / `mod-right`, `mod-h` / `mod-l` |
| `focus-column first\|last` | Go to the first or last column. | `mod-home` / `mod-end` |
| `focus-window up\|down` | Go to the window above or below in the same column. | `mod-up` / `mod-down`, `mod-k` / `mod-j` |
| `focus-window first\|last` | Go to the top or bottom window of the column. | unset |
| `focus-window-or-workspace up\|down` | Go to the window above or below or, past the last one, to the next workspace. | unset |
| `focus-window-previous` | Go back to the window you used before this one, on any workspace or display. | unset |
| `recent-windows next\|previous` | Open the recent windows switcher, or move its selection forward or backward. | `mod-tab` / `mod-shift-tab` |
| `recent-windows next app\|previous app` | The same, with only the windows of the current app. | `mod-grave` / `mod-shift-grave` |
| `recent-windows confirm\|cancel` | Go to the selected window, or close the switcher without changing anything. | unset |
| `activate-window` | Bring the window forward. For one in [full screen](#native-macos-fullscreen), switch to it, or come back. | `mod-return` |
| `focus-monitor left\|right\|up\|down\|next\|previous` | Go to the display on that side, or to the next or previous one. | `mod-shift-<arrow>`, `mod-shift-h/j/k/l` |
| `focus-column-or-monitor left\|right` | Go to the column on that side or, past the last one, to the next display. | unset |

**Workspaces**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `focus-workspace up\|down` | Go to the workspace above or below. | `mod-i` / `mod-u`, `mod-pageup` / `mod-pagedown` |
| `focus-workspace-position <n>` | Go to a workspace by its number. A number past the end goes to the empty one at the bottom. | `mod-1` … `mod-9` |
| `workspace <name>` or `focus-workspace-name <name>` | Go to a [named workspace](#workspaces), on any display. | unset |
| `focus-workspace-previous` | Go back to the workspace this display showed before. | unset |
| `reorder-workspace up\|down` | Move this workspace up or down. | `mod-shift-i` / `mod-shift-u`, `mod-shift-pageup` / `mod-shift-pagedown` |
| `move-workspace-to-monitor left\|right\|up\|down\|next\|previous` | Move this workspace to another display, and keep it there. | unset |

**Move columns and windows**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `move-column left\|right` | Move the column left or right. | `mod-cmd-left` / `mod-cmd-right`, `mod-cmd-h` / `mod-cmd-l` |
| `move-column first\|last` | Move the column to the start or end of the strip. | `mod-cmd-home` / `mod-cmd-end` |
| `move-window up\|down` | Move the window up or down in its column. | `mod-cmd-up` / `mod-cmd-down`, `mod-cmd-k` / `mod-cmd-j` |
| `move-column-to-workspace up\|down\|<name>` | Move the column to another workspace and go with it. | `mod-cmd-i` / `mod-cmd-u`, `mod-cmd-pageup` / `mod-cmd-pagedown` |
| `move-column-to-workspace-position <n>` | Move the column to a workspace by its number and go with it. | `mod-cmd-1` … `mod-cmd-9` |
| `send-column-to-workspace up\|down\|<name>` | Send the column to another workspace and stay here. | unset |
| `move-window-to-workspace up\|down\|<name>` | Move only this window to another workspace and go with it. | unset |
| `move-window-to-workspace-position <n>` | Move only this window to a workspace by its number and go with it. | unset |
| `move-window-or-to-workspace up\|down` | Move the window up or down in its column or, past the end, to the next workspace, and go with it. | unset |
| `send-window-to-workspace up\|down\|<name>` | Send only this window to another workspace and stay here. | unset |
| `send-window-to-workspace-position <n>` | Send only this window to a workspace by its number and stay here. | unset |
| `move-column-to-monitor left\|right\|up\|down\|next\|previous` | Move the column to the display on that side, or to the next or previous one. | `mod-shift-cmd-<arrow>`, `mod-shift-cmd-h/j/k/l` |
| `move-column-or-to-monitor left\|right` | Move the column left or right or, past the last one, to the next display. | unset |
| `move-window-to-monitor left\|right\|up\|down\|next\|previous` | Move only this window to the display on that side, or to the next or previous one. | unset |

When a workspace is named `up` or `down`, use `move-column-to-workspace-name
<name>` or `move-window-to-workspace-name <name>`.

A floating window has no column. While one is focused:

- `focus-column` and `focus-window` go to the nearest floating window on that
  side, and stay put when there is none. `first` and `last` go to the outermost
  one.
- `move-column` and `move-window` move it 50 points. Part of it always stays on
  screen, and it never spills onto another display. `first` and `last` do
  nothing.
- `center-column` centers it on its display. `center-visible-columns` does
  nothing.
- `focus-column-or-monitor` and `focus-window-or-workspace` go to the next
  display or workspace when no floating window is on that side. From the
  [scratchpad](#scratchpad), focus stays in it. `move-column-or-to-monitor` and
  `move-window-or-to-workspace` only move it 50 points.
- The commands that take a column to a workspace or a display take that window
  alone.
- `set-column-width` and `cycle-width` resize it around its center. Its widths are
  shares of the display's width, outer gaps included. `maximize-column` and
  `expand-column-to-available-width` do nothing.

**Widths and stacks**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `cycle-width previous\|next` | Go to the previous or next width in the [list](#layout): a third, half, two thirds, or 80%. | `mod-minus` / `mod-equal`; `mod-r` also steps forward |
| `maximize-column` | Make the column full width, or give its old width back. Double-clicking a title bar that macOS zooms or fills does the same. | `mod-f` |
| `set-column-width <width>` | Set the width: `60%` of the usable width, `960` points, or a change such as `+5%` or `-40`. | unset |
| `expand-column-to-available-width` | Widen the column into the free space on screen. | unset |
| `set-window-height <N%\|+N%\|-N%\|points>` | Set the height of a stacked window: `50%` of the column, `400` points, or a change such as `+10%`. | unset |
| `switch-preset-window-height` | Go to the next height in [`preset_window_heights`](#layout). | unset |
| `reset-window-height` | Give the windows of the column equal heights again. | unset |
| `center-column` | Center the column, or the floating window. | `mod-c` |
| `center-visible-columns` | Center the columns in view, as a group. | unset |
| `pin-column left\|right` | [Pin](#pinned-columns) the column to that edge, or return it to the strip. | `mod-p` / `mod-shift-p` |
| `pin-column-to-workspace left\|right` | [Pin](#pinned-columns) the column to that edge on this workspace only, or return it to the strip. | unset |
| `toggle-column-tabbed-display` | Show the column's windows as [tabs](#tabbed-columns), or stack them again. | `mod-w` |
| `join-window left\|right` | Add the window to the column on the left or right. | `mod-semicolon` / `mod-quote` |
| `unjoin-windows` | Take the window out of its stack, into a column of its own at the same width. | `mod-period` |
| `consume-or-expel-window left\|right` | Stack a lone window with the column on that side, or take a stacked one out. | `mod-leftbracket` / `mod-rightbracket` |
| `swap-window left\|right` | Swap the window with the one beside it in the next column. | unset |
| `close-window` | Close the window, as its close button does. | unset |

**Floating windows and scratchpad**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `toggle-floating` | Float the window, or put it back in a column. | `mod-v` |
| `activate-floating` | Go to the floating windows, or back to the column you left. | `mod-shift-v` |
| `focus-floating previous\|next` | Go to the previous or next floating window. | `mod-shift-comma` / `mod-shift-period` |
| `focus-floating first\|last` | Go to the first or last floating window. | unset |
| `toggle-scratchpad` | Show or hide the [scratchpad](#scratchpad). | `mod-s` |
| `toggle-scratchpad-window` | Add the window to the scratchpad, or take it out. | `mod-shift-s` |

**Other**

| Command | Description | Built-in shortcut |
| --- | --- | --- |
| `toggle-overview` | Open or close the Overview. | `mod-o` |
| `toggle-cheatsheet` | Show or hide the list of shortcuts. | `mod-shift-slash` |
| `open-settings` | Open Settings, even with the menu bar item hidden. | unset |
| `diagnostic-mark` | Record a marker for a [bug report](#diagnostics), without changing windows. | unset |
| `spawn-sh <command line>` | Run a [script or a shell command](#scripts). Shortcuts only; the CLI refuses it. | unset |

`previous` can be written `prev`. `focus-column` and `focus-window` also accept
`previous` and `next`.

<details>
<summary>More about going back, widths, heights, and stacks</summary>

**Going back.** `focus-workspace-previous` and `focus-window-previous` switch
between the last two places. Clicks, the Dock, and Command-Tab count too.

**Recent windows.** Hold `mod` and press Tab to move through your windows, and let
go to open one. A quick `mod-tab` goes back to the last window without showing the
list. From the CLI, the list stays open until `recent-windows confirm` or `cancel`.
To list fewer windows, see [Recent windows](#recent-windows).

**After the last one.** `cycle-width`, `switch-preset-window-height`,
`focus-floating`, `recent-windows`, and `focus-monitor next|previous` start again.
`focus-workspace` stops.

**Widths.** When an app refuses a width, the sides of the border flash red and
`defi` prints the reason. Asking again for a narrower width tries the app once
more, in case it now accepts, as Finder does once its sidebar is closed. After
`set-column-width`, `cycle-width` goes to the
nearest width in the list: from `60%`, `next` gives 66% and `previous` 50%.

**Heights.** The windows of a stack share its height evenly until you change it.
Dragging the edge between two windows resizes those two; a height command also
resizes the others. A window alone in its column always fills it.

**Stacks that do not fit.** Defi refuses to stack a window when the minimum heights
do not fit. If the display shrinks, the windows that no longer fit move to new
columns on the right.

</details>

### Recent windows

`mod-tab` steps through all your recent windows, and `mod-grave` through those of the
current app. On a US keyboard, `grave` is the key left of `1`.

While you hold the switcher open, press `W` to list only the windows of this
workspace, `O` those of this display, `A` all of them again, or `S` for the next of
these. After `mod-grave`, they still list only that app. The next time, the switcher
starts from all windows again.

For the Alt-Tab of Windows, record `⌥⇥` and `⌥⇧⇥` for **Recent windows** and
**Recent windows, backward** in Settings › Shortcuts, or write:

```toml
[keys]
"alt-tab" = "recent-windows next"
"alt-shift-tab" = "recent-windows previous"
```

When `mod` has neither Control nor Option, `mod-grave` is not built in, so
Command-`` ` `` stays the macOS shortcut.

### Scripts

`spawn-sh` runs a command line from a shortcut: open an app, or run a script of
`defi` commands.

```toml
[keys]
"mod-shift-t" = "spawn-sh open -na Ghostty"
"mod-m" = "spawn-sh ~/.config/defi/swap.sh"
```

A script reads Defi's state with `defi list-workspaces --json` or
`defi subscribe --json`.

<details>
<summary>Environment and permissions</summary>

The command runs with `/bin/sh -c` in your home folder. Its `PATH` starts with the
folder of `defi`, `/opt/homebrew/bin`, and `/usr/local/bin`.

macOS counts it as part of Defi, so it can control windows and record the screen
as Defi does. That is why the `defi` CLI refuses `spawn-sh`: another program could
use it to borrow those permissions.

</details>

## `[input]`

What the pointer, the trackpad, and the mouse wheel do. Only
`mod_drag_moves_windows` and `haptics` are on by default. The rest is off until
you turn it on.

```toml
[input]
focus_follows_mouse = true
scroll_gestures = true
overview_gesture = true
```

**Pointer and focus**

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `focus_follows_mouse` | `false` | boolean | Focuses the window under the pointer. |
| `focus_follows_mouse_max_scroll_amount` | `0` | `0` to `1` | How far the strip may scroll for this, as a share of the display's width. `0` only focuses windows fully in view. |
| `focus_follows_mouse_delay_ms` | `50` | `0` to `1000` | How long the pointer must rest first, in milliseconds. |
| `mouse_follows_focus` | `false` | boolean | Moves the pointer to the window you focus with the keyboard, or to the middle of an empty display you focus. |
| `mod_drag_moves_windows` | `true` | boolean | [Moves a window](#mouse-reordering) when you hold `mod` and drag anywhere in it. |

You can turn on both `focus_follows_mouse` and `mouse_follows_focus`. Only
shortcuts move the pointer: clicks, the Dock,
Command-Tab, and `defi` commands do not.

**Swipes along the strip**

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `scroll_gestures` | `false` | boolean | Moves the strip with trackpad swipes, or with the mouse wheel and the modifier. |
| `scroll_gesture_modifier` | `mod` | modifiers like `mod`, or `"none"` | Modifier held to start a swipe. `"none"` needs three or four fingers and turns the mouse wheel off. |
| `scroll_gesture_fingers` | `2` | `2`, `3`, `4` | Fingers that swipe the strip. Two-finger swipes are scrolls, so they need the modifier. |
| `scroll_gesture_snap` | `true` | boolean | Stops a sideways swipe on a column. `false` stops it where you let go. |
| `scroll_gesture_speed` | `1.0` | `0.25` to `4` | Multiplies how far a swipe goes. |
| `scroll_gesture_wheel_notches` | `1` | `1` to `10` | Mouse wheel notches to move one column. Raise it if a trackball or a free-spinning wheel goes past the column you want. |
| `scroll_gesture_wheel_smooth` | `false` | boolean | Moves the strip with the mouse wheel [without stopping at each column](#scroll-gestures). |
| `scroll_gesture_wheel_speed` | `1.0` | `0.25` to `4` | Multiplies how far each notch moves the strip with `scroll_gesture_wheel_smooth`. |
| `haptics` | `true` | boolean | Taps your finger when a swipe or a dragged window reaches another place. Force Touch trackpads only. |

**Overview swipe**

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `overview_gesture` | `false` | boolean | Opens the Overview with a swipe up and closes it with one down. [Free the swipe in macOS](#overview-gesture) first. |
| `overview_gesture_fingers` | `4` | `3`, `4` | Fingers that swipe the Overview open and closed. |
| `overview_gesture_focuses_hovered` | `false` | boolean | Swiping the Overview closed goes to the window under the pointer, as in Mission Control. The selection then follows the pointer. |

### Scroll gestures

Hold Control and Option (`mod`) and swipe with two fingers: sideways along the
columns, or up and down between workspaces. With a mouse, hold the same keys and
turn the wheel to change workspace, or add Shift to change column.

Turn on **Swipe between columns and workspaces** in Settings › Mouse & Trackpad, or
in the config file:

```toml
[input]
scroll_gestures = true
```

To glide along the columns with the mouse wheel instead of stepping, set
`scroll_gesture_wheel_smooth = true`. The strip follows the wheel while you hold
the modifier, and settles when you release it. This needs animations and the
Screen Recording permission; without them, the wheel moves by columns.

To swipe without holding a key, use three fingers:

```toml
[input]
scroll_gestures = true
scroll_gesture_fingers = 3
scroll_gesture_modifier = "none"
```

macOS uses three-finger swipes for Spaces and Mission Control. Free them first, in
System Settings › Trackpad › More Gestures.

<details>
<summary>Where a swipe lands</summary>

- A swipe works on the display under the pointer.
- Sideways, the strip stops on the nearest column. A quick flick goes one column
  at most.
- Up or down, a swipe goes one workspace at most.
- The mouse wheel goes one column or workspace per notch. For columns,
  `scroll_gesture_wheel_notches` asks for more notches.

</details>

<details>
<summary>Direction, full screen, and other apps</summary>

- Swipes follow **Natural scrolling** in System Settings › Trackpad. The Overview
  always opens with a swipe up.
- In a full screen app, nothing moves until you lift your fingers. Swipe until the
  mark at the screen's edge lights up, then let go. Pull back to cancel.
- The app under the pointer never sees a swipe that starts with the modifier.
- Defi never takes a swipe that macOS uses.
- Without Screen Recording, or with animations off, the strip moves when you lift
  your fingers.

</details>

### Overview gesture

Swipe up with four fingers to open the Overview, and down to close it. Turn on
**Trackpad swipe up** in Settings › Overview, or in the config file:

```toml
[input]
overview_gesture = true
```

macOS uses this swipe for Mission Control. To give it to Defi, open System
Settings › Trackpad › More Gestures. Set Mission Control and App Exposé to Off, or to
another number of fingers. Mission Control still opens from
its key, the Dock, or a hot corner.

<details>
<summary>Three fingers, and swipes that do nothing</summary>

- To use three fingers, set `overview_gesture_fingers = 3`, and turn off
  three-finger drag in Accessibility › Pointer Control.
- If both gestures use the same number of fingers, swipe sideways to move
  the strip, up to open the Overview and down to close it. To switch workspaces
  vertically, choose different finger counts or turn off the Overview swipe.
- Every finger of the swipe must move. A thumb or palm resting beside them does not count.
- To finish the zoom, lift your fingers past halfway, or flick.

</details>

## Mouse reordering

Hold Control and Option (`mod`) and drag a window from anywhere inside it,
or drag it by its title bar. A band shows where it will land: between two columns,
or inside a stack. If the stack turns red, the window does not fit there.

To reach a column off screen, hold the window near the left or right edge of the
display, and the strip scrolls.

> [!TIP]
> macOS also tiles windows you drag by the title bar to an edge, so a window may
> fill the screen for a moment before Defi places it. Turn that off in System Settings › Desktop &
> Dock › Windows.

<details>
<summary>More about dragging</summary>

- To drop a window at the top of another column, move the pointer into the menu
  bar above it.
- While the strip scrolls at the edge, a drop only makes a new column.
- Resizing a window never changes the order.
- Without Screen Recording, there is no preview and no scrolling at the edge, but
  dropping works the same.

</details>

<details>
<summary>Dragging with the modifier</summary>

- Floating windows and the scratchpad move the same way, and stay where you drop
  them. A pinned column dropped into the strip is no longer pinned.
- You can release the modifier once the drag has started. Escape cancels it.
- A click with the modifier and no drag focuses the window. The app never sees it.
- The app keeps its clicks in native full screen. The Overview has its own drag.
- Without Screen Recording, or with animations off, the window follows the pointer
  too, but no band shows where it will land.

If your `mod` is Option or Command alone, apps lose Option-click or Command-click.
To give it back to them, turn off **Drag a window from anywhere with the
modifier** in Settings › Mouse & Trackpad, or in the config file:

```toml
[input]
mod_drag_moves_windows = false
```

</details>

## `[animation]`

Windows glide when you move, resize, stack, open, or close them, and when you
switch workspace.

```toml
[animation]
stiffness = 1200  # faster
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `enabled` | `true` | boolean | Animates windows. `false` makes them jump to their place. |
| `stiffness` | `800` | `100` to `2000` | Speed of every motion. Higher is faster. |
| `damping_ratio` | `0.9` | `0.5` to `1` | `1` never overshoots. Lower values arrive sooner and overshoot slightly. |

Animations need the Screen Recording permission. Without it, or with Reduce Motion
on in System Settings, windows jump to their place.

<details>
<summary>How the animations work</summary>

Defi draws pictures of your windows gliding while each real window moves once,
underneath. A slow app never slows the motion. Screenshots, recordings, and screen
sharing include these pictures.

</details>

## `[overview]`

```toml
[overview]
zoom = 0.3  # smaller, to see more workspaces
pinch_zoom = true
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `zoom` | `0.5` | `0` to `0.75` | Size of the workspaces. Lower shows more of them. |
| `window_previews` | `true` | boolean | Shows pictures of your windows in the cards. |
| `window_corner_radius` | `12` | `0` to `64` | How round the corners of the cards are. |
| `search_bar` | `true` | boolean | Keeps a search field above the cards. When `false`, it appears only while you type. |
| `free_scroll` | `false` | boolean | Two fingers move the whole Overview in any direction. |
| `pinch_zoom` | `false` | boolean | Pinching zooms the open Overview, from 10% to 75%. |

**Find a window**

Start typing a title or an app name. Tab goes to the next match, Return opens it,
and Escape clears the search.

**Move or close a window**

Drag a card beside a column to give it a column of its own, or onto a column to
stack it. Hold it at an edge of the screen to scroll to columns or workspaces out of
view. Drop it between two workspaces to make a new one. Command-W closes the selected
window, and Command-Q quits its app, with all its windows. Finder and Defi stay open.

**Scroll and zoom**

A sideways scroll moves the strip under the pointer. Two more ways are off until you
turn them on in Settings › Overview:

- **Scroll in every direction** (`free_scroll`): two fingers move the whole
  Overview. Hold Command to move only one strip.
- **Pinch to zoom** (`pinch_zoom`): the next Overview opens at its
  usual size again.

<details>
<summary>Without Screen Recording</summary>

Cards show the app's icon and the title instead of a picture. Everything else
works. Settings › General shows the permission.

</details>

<details>
<summary>Window pictures, memory, and screen sharing</summary>

<!-- search: memory, ram, cpu, battery -->

- Defi takes a picture of a window when something changes, never continuously.
- Pictures stay in memory, with no audio and no cursor. Full-size ones take 128 MiB
  at most (about 170 MiB on a 5K display), less when the Mac runs low on memory.
- If you share a whole display, people see the Overview and its cards.

</details>

## `[decorations.borders]`

Borders around visible windows, and the dim over unfocused ones.

<!-- figure: borders -->

In Settings › Appearance, **Focused window** holds the color, width and position of
the border, and **Other windows** holds the dim. In the config file:

```toml
[decorations.borders]
width = 2
inactive_dim = 0.2  # darken the other windows a little
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `enabled` | `true` | boolean | Draws a border around the focused window. |
| `width` | `4` | `0` to `64` | Border width, in points. |
| `color` | `"#FF7FC8FF"` | `#AARRGGBB` or `0xAARRGGBB` | Border of the focused window. The first two digits are the opacity, from `00` (invisible) to `FF` (solid), then red, green, and blue. |
| `floating_color` | `color` | `#AARRGGBB` or `0xAARRGGBB` | Border of a focused floating window. |
| `inactive_enabled` | `false` | boolean | Also draws borders around the other visible tiled windows. |
| `inactive_color` | `"#667FC8FF"` | `#AARRGGBB` or `0xAARRGGBB` | Color of those borders. |
| `inactive_dim` | `0` | `0` to `0.9` | Darkens the tiled windows you are not using. `0` turns it off. Works with borders off. |
| `placement` | `"outside"` | `"outside"`, `"inside"` | Draws the border just outside the window, or over its outer pixels. |
| `capture_enabled` | `false` | boolean | Shows borders and the dim in screenshots and screen recordings. |

**Border placement**

With `"outside"`, the border sits between windows, and gaps start at its edge:
`gaps = 0` and `width = 4` leave 8 points between windows. With `"inside"`, it
covers the window's edge and takes no space.

**Good to know**

- A floating window gets a border only when it is focused, and is never dimmed.
- Every tiled window keeps room for the `"outside"` border, drawn or not.
- With Increase Contrast on in macOS, the border of the focused window is solid,
  and the dim, if on, is at least `0.3`.

## `[menu_bar]`

The menu bar item shows the workspaces of the display you are on. Click one to
switch to it. Click elsewhere on the item, or right-click, to open the menu. To
change its look, choose **Settings…** there, then Menu Bar: **Workspace indicator**
sets the shape.

```toml
[menu_bar]
indicator = "pill"
show = "all"
```

| Setting | Default | Values | Description |
| --- | --- | --- | --- |
| `enabled` | `true` | boolean | Shows the menu bar item. Without it, `defi open-settings` opens Settings. |
| `workspace_style` | `"name"` | `"name"`, `"icon"`, `"icon_and_name"`, `"number"`, `"none"` | What each workspace shows. One without a name shows its number, and `"none"` leaves the shapes empty. |
| `indicator` | `"dot"` | `"dot"`, `"pill"`, `"box"`, `"circle"` | The shape of each workspace. `"circle"` shows a number or an icon. |
| `inactive_style` | `"filled"` | `"filled"`, `"outlined"` | Draws inactive workspaces as dimmed shapes, or as outlines. |
| `equal_width` | `true` | boolean | Gives every `"box"` or `"pill"` the width of the widest one. |
| `show` | `"current"` | `"current"`, `"all"`, `"active"` | `"current"` shows the workspaces of the display you are on, `"all"` those of every display, `"active"` only the active workspace of the display you are on. |
| `columns` | `false` | boolean | Adds a map of the columns of the workspace you are on. |
| `columns_style` | `"bars"` | `"bars"`, `"icons"` | Draws plain bars, or puts the icons of the apps in them. |
| `columns_app_colors` | `false` | boolean | With `"icons"`, fills each bar with the main color of its app, or gray for a black or white icon. |
| `columns_width` | `60`, or `80` with icons | 30 to 300 points | The width past which the columns item narrows its bars. It still grows once they are at their narrowest. |

**What the marks mean**

<!-- figure: marks -->

Here, `dev` is active, `web` has windows, and `3` is empty. The active workspace is
solid. An empty one is the faintest, or a ring when the others are dots.

**A map of your columns**

Turn on **Show the columns of the active workspace** in Settings › Menu Bar, or set
`columns = true`. A second item draws one bar per column, and frames the ones on
screen. The focused column is solid. Click a bar to go to its column.

To see which apps they hold, set **Show columns as** to App icons, or
`columns_style = "icons"`. A stack shows an icon per window, up to three: the ones
around the window you used last. A tabbed column shows only the window in front. If the
smallest icons are hard to tell apart, turn on **Fill columns with app colors**. Icons
need more room than bars: from five columns on, the item is wider than the default 80
points.

<!-- figure: columns -->

**Several displays**

The item is the same on every display. With `show = "all"`, it lists the workspaces
of all of them, in the order of your arrangement. Displays you are not on are dimmer.

**If the item is hidden**

macOS hides items when the menu bar is full. Hold Command and drag Defi's item next
to the clock, or set `show = "active"` to make it narrow.

**Workspace icons**

Icons come from `[workspaces].icons`. A named workspace without one shows a grid of
four squares.

```toml
[workspaces]
names = ["dev", "web"]
icons = { dev = "terminal", web = "globe" }

[menu_bar]
workspace_style = "icon_and_name"
```

## Multiple displays

Each display has its own workspaces, focus, and strip. There is nothing to set up:
Defi follows the arrangement in System Settings › Displays.

**Displays side by side**

By default, macOS shows a window on one display at a time. Once most of a window is
past the edge between two displays, macOS moves it to the next one. To keep a column
that scrolls off the edge on its own display, Defi tells macOS that displays side by
side touch only at a corner, like steps of a staircase. Your pointer still crosses as
usual. Only apps that read display positions notice.

<!-- figure: staircase -->

An automatically hidden Dock on the left or right then opens on the main display. If
another display sits on that side, the pointer crosses to it before the Dock can open.
Put the Dock at the bottom, or in System Settings › Displays, make the display at that
end the main one.

Your own arrangement comes back when Defi quits, and while System Settings ›
Displays is in front, so you can still change it there.

**If displays look misplaced**

Run `defi status` in a terminal and find the line `displayArrangement`:

| `displayArrangement` | Meaning | What to do |
| --- | --- | --- |
| `ambiguous` | macOS kept Defi's staircase, and Defi does not know your arrangement. | Rearrange the displays in System Settings › Displays. |
| `suspended` | System Settings › Displays is in front, so your arrangement is shown. | Click another window or open another pane. |
| `observation-mismatch` or `failed:<code>` | macOS did not apply the staircase, so Defi left your arrangement alone. | Unplug a display and plug it in again. If nothing changes, [report it](https://github.com/qeude/Defi/issues/new/choose). |
| `isolated` | The staircase is on. | Nothing, this is normal. |
| `native` | Your arrangement needs no staircase. | Nothing, this is normal. |

<details>
<summary>More about displays</summary>

- Displays one above the other, or mirrored, are left as they are.
- Each set of displays, such as home and office, keeps its own arrangement.
- Your arrangement also comes back if Defi quits unexpectedly.
- A hidden window waits at an edge of its own display, with one point left on
  screen.

</details>

## Native macOS fullscreen

A window in macOS full screen leaves the strip for a Space of its own. An empty card
keeps its place, and the window returns there when it exits.

Go to the card with the usual shortcuts and press Return to switch to the window.
`mod-return` brings you back.

`maximize-column` (`mod-f`) is different: it makes a column as wide as the display,
without leaving the strip.

<details>
<summary>How Defi treats a full screen window</summary>

- Defi leaves the window alone. Moving past its card never switches Spaces.
- Choosing it in the recent windows switcher, the Overview, Command-Tab, or the
  Dock switches to it.
- If its display is gone when it exits, it goes to another one.

</details>

## CLI commands

Every [command](#commands) also runs from a terminal. `defi help` lists the options,
`defi commands` the commands, and `defi help <command>` explains one. The program
is inside the app, at `/Applications/Defi.app/Contents/MacOS/defi`.

```sh
defi focus-column right --wait
defi --window 1234 set-column-width 50%
defi place-window focused column dev 1
```

The commands below exist only in the terminal.

**Read the state**

| Command | Description |
| --- | --- |
| `status [--json]` | Print Defi's state: version, permissions, whether it [manages windows](#install-scripts), displays, focus, config, and pending work. |
| `list-workspaces` | Print the workspaces of each display. `--json` prints the fields listed below. |
| `list-windows` | Print the ID, app, and title of each window. `--json` prints the fields listed below. |
| `wait-idle [seconds]` | Wait until Defi has nothing left to do. Fails with `timeout` after `seconds` (5 by default, 60 at most) and says what is pending. |
| `subscribe [--event <name>]...` | Print one JSON line per change, for every event or only the named ones. See [Event stream](#event-stream). |

**Act on one window**

| Command | Description |
| --- | --- |
| `focus-window-id <id>` | Go to a window by its `list-windows` ID. |
| `close-window <id>` | Close a window by its `list-windows` ID. |
| `on-window <id> <command>` | Run a layout edit, such as `set-column-width 50%`, on a window without going to it. Not while the Overview is open. |
| `place-window <id\|focused> column <workspace> <index>` | Put a window in a column of its own at that place. Not while the Overview is open. |
| `place-window <id\|focused> stack <workspace> <column> <row>` | Put it in an existing column, at that row. |
| `place-window <id\|focused> floating <workspace> <x> <y> <width> <height>` | Float it at that place, in points from the top left of the usable area. |
| `place-window <id\|focused> new-workspace <display> <position>` | Put it on a new workspace, at that position on the display. |

In `place-window`, a workspace is its ID, its name, or `current`, and places count from 1.

**Change the config**

| Command | Description |
| --- | --- |
| `config path` | Print where the config file is. |
| `config check [file]` | Check the file, or another one, without applying it. |
| `config edit` | Open the file in your editor, then check it. |
| `config get <key>` | Print a value, such as `defi config get layout.gaps`. Quote a part that holds a dot: `keys."mod-."`. |
| `config set <key> <value>` | Change a value and keep your comments. A value that is not valid changes nothing. `rules.<n>.<key>` changes the nth rule, or adds one. |
| `config unset <key>` | Remove a value, or a whole rule with `rules.<n>`. |
| `config workspace add <name>` | Add a named workspace. |
| `config workspace rename <old> <new>` | Rename it everywhere: icons, displays, rules, and shortcuts. |
| `config workspace remove <name> [--clear-rules]` | Remove it everywhere. Refused while a shortcut names it, or a rule does without `--clear-rules`. |

Add `--file <path>` to a `config` command to work on another file.

**Look after Defi**

| Command | Description |
| --- | --- |
| `version` | Print the versions of the CLI and the running Defi, and whether they match. |
| `doctor` | Check versions, permissions, whether Defi manages windows, displays, other window managers, and the config. Each failed check says how to fix it. Exits 1 if one fails. |
| `check-for-updates` / `install-update` | Look for a new release, or install the one found. |
| `quit` | Quit Defi, and return every window to the size and place it had before Defi tiled it. Floating windows stay where you put them. |
| `service start\|stop\|restart\|status` | Start, stop, or restart Defi, or say whether it runs. `service enable\|disable` turns opening at login on or off. |
| `trace` | Print what Defi did lately, for a [bug report](#diagnostics). |
| `uninstall --purge` | Remove Defi and all its data from this Mac. |
| `quit-conflicting-window-managers` | Quit the other window managers Defi found. |
| `completions zsh\|bash\|fish` | Print a shell completion script. |
| `set-reserved-area top\|bottom <points>` | Override the reserved edge on every display, or on one with `--monitor`. |
| `clear-reserved-area` | Restore the configured reserved edges. |
| `triage [--agent <command>]` | Collect facts about your Mac, then start `claude` or `codex` to look for the cause of a problem and draft an issue. |

**Options**

Options go before the command:

| Option | Description |
| --- | --- |
| `--monitor <index>` | Run on a display, by its number from 1, the same as in SketchyBar. |
| `--window <id>` | Run a layout edit on that window without going to it. Focus and the tabs shown stay as they are, and the strip scrolls only to keep the selected window in view. Not with `--monitor`. |
| `--json` | Print JSON on stdout, errors included. |
| `--wait` | Wait until Defi is idle after the command, as `wait-idle` does. `--json` and `--wait` also work after the command. |
| `--timeout <seconds>` | The limit for `--wait` and `wait-idle`. |
| `--socket <path>` | The daemon's socket; also `DEFI_SOCKET`. |

**Exit codes**

| Code | Meaning |
| --- | --- |
| `0` | Done. |
| `1` | Defi refused, or failed. |
| `2` | Bad usage. A mistyped command gets suggestions. |
| `3` | Defi is not running. |
| `4` | Timeout. |

A failure prints its message and a `remedy:` line to stderr. With `--json`, it
prints an object instead:

```json
{ "ok": false, "code": "not-found", "message": "…" }
```

Its `code` is one of `usage`, `unknown-command`, `invalid-argument`,
`unavailable`, `timeout`, `not-found`, `refused`, `unsupported`,
`overview-open`, `busy`, `invalid-config`, and `failed`. They never change.

**Workspace fields**

`defi list-workspaces --json` prints:

```json
{
  "version": 2,
  "focusedMonitorID": 2,
  "overviewOpen": false,
  "monitors": [{
    "id": 2, "display": 1, "name": "DELL U3818DW", "focused": true,
    "activeWorkspace": "web", "scratchpadShown": false,
    "frame": { "x": 0, "y": 0, "width": 3840, "height": 1600 },
    "visibleFrame": { "x": 0, "y": 25, "width": 3840, "height": 1575 },
    "workspaces": [{
      "id": "web", "name": "web", "icon": "globe", "kind": "named", "position": 1,
      "active": true, "occupied": true, "windowCount": 1, "scrollOffset": 0,
      "applications": ["com.apple.Safari"], "focusedApplication": "com.apple.Safari",
      "selectedWindowID": 1234,
      "columns": [{ "index": 1, "windows": [1234], "widthFraction": 0.8, "focusedRow": 1, "tabbed": false }],
      "windows": [{
        "id": 1234, "appID": "com.apple.Safari", "column": 1, "row": 1, "selected": true,
        "floating": false, "scratchpad": false, "pinned": false, "nativeFullscreen": false,
        "columnWidth": "80%"
      }]
    }]
  }]
}
```

A field with nothing to say is absent, such as `icon` on a workspace without one.
Frames are in points, from the top left of the main display. To find the focused
window, follow `focusedMonitorID`, `activeWorkspace`, and `selectedWindowID`.

Each display, in `monitors`:

| Field | Meaning |
| --- | --- |
| `id` | The ID macOS gives the display. |
| `display` | Its number, from 1, as `--monitor` takes it. |
| `name` | Its name in System Settings. |
| `focused` | Whether you are on this display. |
| `activeWorkspace` | `id` of the workspace it shows. |
| `scratchpadShown` | Whether that workspace shows a scratchpad window. |
| `frame` | The whole display. |
| `visibleFrame` | The part columns can fill, without the menu bar, the Dock, and reserved edges. |

Each workspace, in `workspaces`:

| Field | Meaning |
| --- | --- |
| `id` | Stays the same while the workspace exists. |
| `name`, `icon` | From your config. |
| `kind` | `"named"`, `"ordinary"`, or `"trailing"` for the empty one at the end. |
| `position` | Its place on the display, from 1. |
| `active` | Whether its display shows it. |
| `occupied`, `windowCount` | Whether it has windows, and how many. Pinned and scratchpad windows do not count. |
| `applications`, `focusedApplication` | Bundle IDs of its apps, and of the one in use. |
| `selectedWindowID` | The selected window, on an active workspace. |
| `scrollOffset` | How far the strip is scrolled, in points. |

Each column, in `columns`, from left to right:

| Field | Meaning |
| --- | --- |
| `index` | Its place, from 1. |
| `windows` | IDs of its windows, from top to bottom. |
| `widthFraction` or `widthPoints` | Its width, as a share of the usable width, or in points of window width, without the gaps. |
| `focusedRow` | The row of its selected window, or of the tab it shows. |
| `tabbed` | Whether its windows are tabs. |
| `pinned` | `"left"` or `"right"` for a pinned column. |

Each window, in `windows`:

| Field | Meaning |
| --- | --- |
| `id` | Its ID, for `focus-window-id` and `--window`. |
| `appID` | The app's bundle ID. |
| `column`, `row` | Its place, from 1. Absent for a floating window. |
| `selected` | `true` only for the window in `selectedWindowID`. |
| `floating` | Whether it floats. |
| `scratchpad` | Whether it is in the scratchpad. A hidden one is listed on the workspace that holds it. |
| `pinned` | Whether it is in a pinned column, which is listed under the active workspace. |
| `pinEdge` | In a pinned column, `"left"` or `"right"`, as `pin-column` takes it. |
| `pinScope` | In a pinned column, `"display"` when it shows on every workspace, `"workspace"` when on its own only. |
| `columnWidth` | The width of its column, `"60%"` or `"960"`, as `set-column-width` takes it. Absent for a floating window. |
| `windowHeight` | The share of a stacked column it asks for, `"40%"`, as `set-window-height` takes it. Its real height can differ when an app limits its size. Absent when it is alone in its column, a tab, or in macOS full screen. |
| `nativeFullscreen` | Whether it is in macOS full screen. Its card takes the last column. |
| `tab` | In a tabbed column, `"shown"` or `"hidden"`. |

To restore a layout, pass these values back with `--window`, and turn a column into
tabs before you set its width. Each `set-window-height` also resizes the other windows
of the stack, so only a stack of two windows gets back its exact heights.

The `workspaceChanged` distributed notification uses the same fields.

**Window fields**

`defi list-windows --json` prints:

```json
{
  "version": 1,
  "windows": [{
    "id": 1234, "pid": 501, "appID": "com.apple.Safari", "appName": "Safari", "title": "Start Page",
    "workspace": { "id": "web", "name": "web", "position": 1 }, "monitorID": 2, "display": 1,
    "column": 1, "row": 1, "focused": true, "visible": true,
    "floating": false, "scratchpad": false, "pinned": false, "nativeFullscreen": false,
    "columnWidth": "80%",
    "frame": { "x": 12, "y": 37, "width": 3056, "height": 1551 },
    "observedFrame": { "x": 12, "y": 37, "width": 3056, "height": 1551 }
  }]
}
```

It shares most fields with the windows above, and adds:

| Field | Meaning |
| --- | --- |
| `pid` | The app's process ID. |
| `appName`, `title` | The names you see on screen. |
| `workspace` | `id`, `name`, and `position` of its workspace. |
| `monitorID`, `display` | The display it is on. |
| `focused` | Whether it has the focus. |
| `visible` | `false` while it is hidden off screen. |
| `frame` | Where Defi wants the window, at the size its app kept if it refused another one. |
| `observedFrame` | Where macOS last reported it. |

`list-windows` and the event stream include window titles. Only your own user
account can read them, and Defi never writes them to diagnostics files. See the
[SketchyBar integration](contrib/sketchybar/README.md) for example scripts.

### Install scripts

The daemon answers the CLI before it manages windows. `status --json` has
`windowManagement`, and plain `status` prints `windowManagement=true` or
`false`. When it is false, `windowManagementBlockedBy` says why:

| Value | Meaning |
| --- | --- |
| `welcome-window` | The first-launch welcome window is open. Defi starts managing windows once you finish or skip it. |
| `accessibility` | Defi lacks the Accessibility permission (System & App Protection Override on macOS 27.3 and later), or may control only some apps. |

Reopening the welcome window later from Settings › About only suspends the
shortcuts, so `windowManagement` stays true.

To skip the welcome window, set this before the first launch:

```sh
defaults write com.qeude.defi hasCompletedOnboarding -bool true
defi service start
until defi status --json 2>/dev/null | grep -q '"windowManagement":true'; do sleep 1; done
defi wait-idle
```

This grants no permission, and the loop runs until the user grants
Accessibility. The welcome window is also where Defi explains its permissions,
so tell the user what [each one is for](README.md#permissions). On macOS 27.3
and later, macOS shows no prompt and the user must add Defi by hand in System
Settings. `defi doctor` names the missing permission and where to grant it.

### Event stream

`defi subscribe --json` first prints a `snapshot`: the `workspaces` of
`list-workspaces --json` and the `windows` of `list-windows --json`. Then it prints
one line per change. Every line has `version` (now 1) and `event`:

| Event | Fields | Sent when |
| --- | --- | --- |
| `snapshot` | `workspaces`, `windows` | on connect |
| `monitors-changed` | `workspaces` | a display connects, disconnects, or changes order |
| `workspaces-changed` | `workspaces` | anything about a workspace changes: name, icon, order, windows, layout, selection, scratchpad, or the Overview |
| `workspace-activated` | `monitorID`, `display`, `workspace` | a display shows another workspace |
| `window-opened` | `window` | Defi starts managing a window |
| `window-closed` | `windowID` | Defi stops managing a window |
| `window-moved` | `window` | a window changes workspace, display, column, or row, or starts or stops floating |
| `window-changed` | `window` | a window's title, app, tab, scratchpad, pinned, or full screen state changes, or its `columnWidth`, `windowHeight`, `pinEdge`, or `pinScope`. One `set-window-height` changes every window of the stack, so only a stack of two windows replays its heights exactly |
| `focus-changed` | `window`, `windowID`, `monitorID` | the focused window or display changes; an empty workspace has no `window` |
| `overview-opened` / `overview-closed` | | the Overview opens or closes |
| `config-reloaded` | `ok`, `message` | Defi reloads the config; `message` holds the error when `ok` is false |
| `busy` / `idle` | `message` | Defi starts or finishes moving windows; `busy` lists what is pending |

- A window keeps its ID while it exists. Pass it to `focus-window-id`.
- Changes within about 30 ms arrive together.
- If your script falls more than 1 MiB behind, Defi disconnects it. Connect again
  for a new snapshot.
- Ignore events and fields you do not know: new ones may appear.

### Diagnostics

**Catch a problem that comes and goes**

Bind `diagnostic-mark` and press it right after the problem happens. It saves what
Defi just did, without changing your windows:

```toml
[keys]
"mod-d" = "diagnostic-mark"
```

Defi also records a marker on its own when a command is slow.

**Why a window floats or tiles**

Open the window and run `defi trace`. The `window-classified` line gives its `class`
and the `reason`. It never contains the title.

**Where logs are kept**

<!-- search: logs, log file -->

Defi logs commands and problems to `~/Library/Logs/Defi/Diagnostics`, in three files
of 10 MiB at most. They never contain window titles, documents, or typed text.

## Built-in defaults

These values apply without a config file. Your config should only contain what
you change.

```toml
mod = "ctrl+alt"
show_cheatsheet_on_modifier_hold = true

[layout]
default_column_width = 0.80
preset_column_widths = [0.33, 0.50, 0.66, 0.80]
preset_window_heights = [0.33, 0.50, 0.66]
center_focused_column = "never"
always_center_single_column = false
default_column_display = "normal"
gaps = 8
outer_top_gap = 8              # follows gaps when unset, like the next three
outer_right_gap = 8
outer_bottom_gap = 8
outer_left_gap = 8
reserved_top = 0
reserved_bottom = 0
hide_parked_edges = true
park_in_corners = true

[input]
focus_follows_mouse = false
focus_follows_mouse_max_scroll_amount = 0.0
focus_follows_mouse_delay_ms = 50
mouse_follows_focus = false
mod_drag_moves_windows = true
scroll_gestures = false
scroll_gesture_modifier = "ctrl+alt"   # follows mod when unset
scroll_gesture_fingers = 2
scroll_gesture_speed = 1.0
scroll_gesture_wheel_notches = 1
scroll_gesture_wheel_smooth = false
scroll_gesture_wheel_speed = 1.0
scroll_gesture_snap = true
haptics = true
overview_gesture = false
overview_gesture_fingers = 4
overview_gesture_focuses_hovered = false

[menu_bar]
enabled = true
workspace_style = "name"
indicator = "dot"
inactive_style = "filled"
equal_width = true
show = "current"
columns = false
columns_style = "bars"
columns_app_colors = false
columns_width = 60

[animation]
enabled = true
stiffness = 800
damping_ratio = 0.9

[overview]
zoom = 0.5
window_previews = true
window_corner_radius = 12
search_bar = true
free_scroll = false
pinch_zoom = false

[decorations.borders]
enabled = true
width = 4
color = "#FF7FC8FF"
inactive_enabled = false
inactive_color = "#667FC8FF"
inactive_dim = 0
capture_enabled = false
placement = "outside"

[workspaces]
names = []
show_name_on_switch = false

[keys]
# mod: focus
"mod-left" = "focus-column left"         # also mod-h
"mod-right" = "focus-column right"       # also mod-l
"mod-up" = "focus-window up"             # also mod-k
"mod-down" = "focus-window down"         # also mod-j
"mod-home" = "focus-column first"
"mod-end" = "focus-column last"
"mod-i" = "focus-workspace up"           # also mod-pageup
"mod-u" = "focus-workspace down"         # also mod-pagedown
"mod-1" = "focus-workspace-position 1"
# ... through mod-9

# mod-cmd: move
"mod-cmd-left" = "move-column left"      # also mod-cmd-h
"mod-cmd-right" = "move-column right"    # also mod-cmd-l
"mod-cmd-up" = "move-window up"          # also mod-cmd-k
"mod-cmd-down" = "move-window down"      # also mod-cmd-j
"mod-cmd-home" = "move-column first"
"mod-cmd-end" = "move-column last"
"mod-cmd-i" = "move-column-to-workspace up"     # also mod-cmd-pageup
"mod-cmd-u" = "move-column-to-workspace down"   # also mod-cmd-pagedown
"mod-cmd-1" = "move-column-to-workspace-position 1"
# ... through mod-cmd-9

# mod-shift: displays and workspace order
"mod-shift-left" = "focus-monitor left"  # also mod-shift-h, and up/down/right
"mod-shift-cmd-left" = "move-column-to-monitor left"  # also mod-shift-cmd-h, and up/down/right
"mod-shift-i" = "reorder-workspace up"   # also mod-shift-pageup
"mod-shift-u" = "reorder-workspace down" # also mod-shift-pagedown

"mod-leftbracket" = "consume-or-expel-window left"
"mod-rightbracket" = "consume-or-expel-window right"
"mod-period" = "unjoin-windows"
"mod-semicolon" = "join-window left"
"mod-quote" = "join-window right"
"mod-w" = "toggle-column-tabbed-display"
"mod-r" = "cycle-width next"
"mod-minus" = "cycle-width previous"
"mod-equal" = "cycle-width next"
"mod-f" = "maximize-column"
"mod-c" = "center-column"
"mod-p" = "pin-column left"
"mod-shift-p" = "pin-column right"
"mod-v" = "toggle-floating"
"mod-shift-v" = "activate-floating"
"mod-s" = "toggle-scratchpad"
"mod-shift-s" = "toggle-scratchpad-window"
"mod-return" = "activate-window"
"mod-shift-comma" = "focus-floating previous"
"mod-shift-period" = "focus-floating next"
"mod-o" = "toggle-overview"
"mod-tab" = "recent-windows next"
"mod-shift-tab" = "recent-windows previous"
"mod-grave" = "recent-windows next app"
"mod-shift-grave" = "recent-windows previous app"
"mod-shift-slash" = "toggle-cheatsheet"

# No rules by default.
```

## Unsupported configuration

Defi cannot run commands when it starts. Setting names may still change before
version 1.0, and old names then stop working.
