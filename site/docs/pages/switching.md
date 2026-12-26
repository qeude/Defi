---
title: From another window manager
description: Coming from AeroSpace, yabai or Niri? What works the same, what does not, and the commands you already know.
---
## Quit the other one first

Two window managers fight over the same windows. Defi's welcome offers to quit the other one. You can also do it from the terminal:

```sh
/Applications/Defi.app/Contents/MacOS/defi quit-conflicting-window-managers
```

If it comes back at login, turn it off in System Settings › General › Login Items. With yabai, stop skhd too.

Not sure which kind of window manager you want? [Compare them](/docs/mac-window-managers/) first.

## What feels different

<!-- search: sip, disable sip, need disable sip, system integrity protection, rectangle, magnet, amethyst -->

- **You do not place windows.** Rectangle and Magnet put a window where you ask. Defi gives each new window its place.
- **Windows do not shrink.** AeroSpace and yabai split the screen. Defi lets the row grow past its edge.
- **There is no tree.** A workspace is a row of columns, and a column is one window or a stack.
- **Workspaces are Defi's own.** As in AeroSpace, they are not macOS Spaces, and System Integrity Protection stays on.
- **You do not create workspaces.** There is always an empty one at the bottom. [Name](/docs/workspaces/#named-workspaces) the ones you want to keep.

## AeroSpace

Still choosing? See [how the two differ](/docs/aerospace-alternative/).

| In AeroSpace | In Defi | Shortcut |
| --- | --- | --- |
| `focus left` | `focus-column left` | {mod-left} |
| `move left` | `move-column left` | {mod-cmd-left} |
| `join-with left` | `join-window left` | {mod-semicolon} |
| `layout accordion` | `toggle-column-tabbed-display` | {mod-w} |
| `layout floating tiling` | `toggle-floating` | {mod-v} |
| `fullscreen` | `maximize-column` | {mod-f} |
| `workspace 1` | `focus-workspace-position 1` | {mod-1} |
| `move-node-to-workspace 1` | `send-window-to-workspace-position 1` | None |
| The same, with `--focus-follows-window` | `move-window-to-workspace-position 1` | None |
| | `move-column-to-workspace-position 1`, for the whole column | {mod-cmd-1} |
| `focus-monitor left` | `focus-monitor left` | {mod-shift-left} |
| `move-node-to-monitor left` | `move-window-to-monitor left` | None |
| `resize width +50` | `cycle-width next`, or `set-column-width +50` | {mod-r} |
| `workspace-back-and-forth` | `focus-workspace-previous` | None |
| `on-window-detected` | An [app rule](/docs/app-rules/) | |

Where it says None, [give the command a shortcut](/docs/keyboard/#your-own-shortcuts) of your own.

## yabai

Still choosing? See [how the two differ](/docs/yabai-alternative/).

| `yabai -m …` | In Defi | Shortcut |
| --- | --- | --- |
| `window --focus west` | `focus-column left` | {mod-left} |
| `window --swap west` | `move-column left` | {mod-cmd-left} |
| `window --warp west` | `join-window left` | {mod-semicolon} |
| `window --toggle float` | `toggle-floating` | {mod-v} |
| `window --toggle zoom-fullscreen` | `maximize-column` | {mod-f} |
| `space --focus 1` | `focus-workspace-position 1` | {mod-1} |
| `window --space 1` | `send-window-to-workspace-position 1` | None |
| `display --focus west` | `focus-monitor left` | {mod-shift-left} |
| `window --display west` | `move-window-to-monitor left` | None |
| `window --resize right:50:0` | `cycle-width next`, or `set-column-width +50` | {mod-r} |
| `rule --add` | An [app rule](/docs/app-rules/) | |

Defi has its own shortcuts, so you do not need skhd. To run a script from one, bind [`spawn-sh`](/docs/keyboard/#run-a-script).

## Niri

<!-- search: hyprland, paperwm, linux -->

You already know Defi, and [Niri for macOS](/docs/niri-for-mac/) lists what differs. Most commands have the same name, and most default keys match once you read `Mod` as {ctrl-alt} and `Ctrl` as {cmd}:

| In Niri | In Defi | Shortcut |
| --- | --- | --- |
| `focus-column-left` | `focus-column left` | {mod-left} |
| `move-column-left` | `move-column left` | {mod-cmd-left} |
| `focus-workspace-down` | `focus-workspace down` | {mod-u} |
| `consume-or-expel-window-left` | `consume-or-expel-window left` | {mod-leftbracket} |
| `switch-preset-column-width` | `cycle-width next` | {mod-r} |
| `toggle-column-tabbed-display` | `toggle-column-tabbed-display` | {mod-w} |
| `toggle-window-floating` | `toggle-floating` | {mod-v} |
| `toggle-overview` | `toggle-overview` | {mod-o} |
| `next-window filter="app-id"` | `recent-windows next app` | {mod-grave} |

Defi adds a [scratchpad](/docs/floating/#scratchpad) and [pinned columns](/docs/columns/#pinned-columns). Its config is TOML, not KDL.

## What Defi does not do

<!-- search: import config, import aerospace config, bsp, tree -->

- Split a workspace into nested halves, as a tree or BSP layout does.
- Control macOS Spaces.
- Read another window manager's config. Start with the defaults and add what you miss.

Next, try the [first steps](/docs/first-steps/).
