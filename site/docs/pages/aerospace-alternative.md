---
title: An AeroSpace alternative
seo: An AeroSpace alternative for macOS that scrolls
description: AeroSpace divides the screen between your windows. Defi keeps each window's width and scrolls to the ones that do not fit. Here is how to choose, and how to switch.
---
<!-- search: aerospace, aerospace alternative, aerospace vs defi, i3, i3 mac, windows too narrow, windows too small -->

<!-- desk: ArrowRight ArrowRight ArrowLeft ArrowLeft KeyU KeyI -->

Open a fourth window in [AeroSpace](https://github.com/nikitabobko/AeroSpace) and the other three shrink to make room, unless you overlap them in an accordion or send one to another workspace.

In Defi, the fourth window gets a column of its own and the other three keep their width. The columns that do not fit wait past the edge of the screen, and {mod-left} and {mod-right} scroll to them. The cost is that you do not see every window at once.

## What they share

Both are free and open source, and still in beta. Both have their own workspaces instead of macOS Spaces, leave System Integrity Protection on, and come with a command line. Neither is notarized by Apple.

## Where they differ

| | AeroSpace | Defi |
| --- | --- | --- |
| Layout | A tree of tiles and accordions, as in i3 | Columns on a strip, as in Niri |
| A new window | Takes space from the others | Adds a column |
| Workspaces | One set, shared by all displays | One set per display, with an empty one always ready |
| Settings | A TOML file | A TOML file or a Settings window |
| Animations | None, by choice | Windows glide, if you allow Screen Recording |
| See every workspace | No | The [Overview](/docs/overview/) |
| Displays | Each needs a free bottom corner in your arrangement | Any arrangement; Defi [shifts side-by-side displays](/docs/displays/#several-displays) while it runs |
| Mac | macOS 13 or later | macOS 15.4 or later, Apple Silicon |

## Stay with AeroSpace if

- You want every window of a workspace in view, on a large display for example.
- You build your layouts by hand, with containers inside containers. Defi has no tree.
- You use binding modes. Defi has none.
- You want no animation and one permission. Defi works without Screen Recording, but its windows then jump and the Overview shows icons.
- Your Mac has an Intel chip, or a macOS older than 15.4.

## Switch to Defi

1. Quit AeroSpace. If it starts at login, set `start-at-login = false` in its config, because two window managers fight over the same windows.
2. Install Defi, then allow it to [move your windows](/docs/installation/#2-allow-defi-to-move-your-windows):

   ```sh
   brew install --cask qeude/tap/defi
   open /Applications/Defi.app
   ```

3. Keep the [AeroSpace table](/docs/switching/#aerospace) open for the first day. It gives the Defi command and shortcut for each AeroSpace command.

Your AeroSpace config stays where it is, so you can go back.

### Keep your Option keys

<!-- search: alt key, option key, option as modifier -->

AeroSpace starts its shortcuts with Option, and Defi with {ctrl-alt}. To use Option in Defi too, put this in `~/.config/defi/config.toml`:

```toml
mod = "alt"
disabled_keys = ["mod-left", "mod-right"]
```

The second line leaves {alt-left} and {alt-right} to your apps, where they move the cursor by one word.

Option with H, J, K or L then moves the focus, and Option with a digit goes to a workspace, as before. Moving takes {alt-cmd} instead of {alt-shift}, which goes to another display. As in AeroSpace, the Option shortcuts no longer type their special characters. Those with a letter or digit, and without Control or Command, also pause [in password fields](/docs/keyboard/#shortcuts-in-password-fields).

### Keep your workspaces and app rules

<!-- search: on-window-detected, assign app to workspace -->

An `on-window-detected` callback that sends an app to a workspace becomes a named workspace and a rule:

```toml
[workspaces]
names = ["web", "chat"]

[[rules]]
app_id = "com.apple.Safari"
workspace = "web"

[[rules]]
app_id = "com.tinyspeck.slackmacgap"
workspace = "chat"
```

On one display, the first two number shortcuts go to `web` and `chat`. The next numbers reach the workspaces Defi adds as you need them. [App rules](/docs/app-rules/) can also float an app or set its width.
