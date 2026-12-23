---
title: Niri for Mac
description: Niri does not run on macOS. Defi is a free Mac app that brings over its scrolling columns, workspaces and Overview, with most of the same keys.
---
<!-- search: niri macos, niri on mac, scrolling window manager, scrollable tiling, paperwm, paperwm mac, wayland -->

<!-- desk: ArrowRight ArrowRight ArrowLeft ArrowLeft KeyO KeyO -->

[Niri](https://github.com/niri-wm/niri) is a Wayland compositor: it draws the screen and every window on it. On macOS, a part of the system called WindowServer does that, and an app cannot take its place.

Defi is a separate app, written in Swift for the Mac. It moves the windows of your Mac apps into the layout Niri made popular, and System Integrity Protection stays on.

## What works as in Niri

- **Columns on a strip.** Opening a window never resizes the others. The strip scrolls to the column you go to.
- **Workspaces.** They are stacked vertically, with an empty one always at the bottom. Each display has its own.
- **Unplugged displays.** Their workspaces move to another display, and go back when you plug it in again.
- **Stacks and tabs.** A column holds one window or several, one above the other or as [tabs](/docs/columns/#tabbed-columns).
- **The Overview.** It zooms out to show your workspaces, and you can drag windows between them.
- **A config file that reloads when you save it.** Defi also has a Settings window for the same options.

Most commands keep their name. The [Niri table](/docs/switching/#niri) puts them side by side, with their shortcuts.

## What to relearn

These are the defaults of both, and you can change Defi's:

| Default | Niri | Defi |
| --- | --- | --- |
| Main modifier | Super | {ctrl-alt} |
| Move instead of focus | Add Ctrl | Add {cmd} |
| Open the Overview | Tap Super | {mod-o} |
| Width of a new column | 50% | 80% |
| Widths that R goes through | 1/3, 1/2, 2/3 | 1/3, 1/2, 2/3, 80% |
| Minus and Equal | Change the width by 10% | Go to the previous or next width |
| Gaps | 16 | 8 |

To start with Niri's sizes, put this in `~/.config/defi/config.toml`:

```toml
[layout]
default_column_width = 0.5
preset_column_widths = [0.333, 0.5, 0.667]
gaps = 16

[keys]
"mod-minus" = "set-column-width -10%"
"mod-equal" = "set-column-width +10%"
```

Defi does not read `config.kdl`. Its file is TOML, and the [Layout](/docs/layout/) page lists the other options.

## What stays on Linux

<!-- search: blur, shaders, gradient border -->

- **Effects on windows.** Niri draws the windows, so it can blur behind them, run your own shaders and give borders a gradient. Defi draws a border in one color and can dim the windows you are not using.
- **Full control over sizes.** A Mac app can refuse a width. The sides of the border then flash red, and the column keeps the width the app accepts.
- **Windows fully off screen.** macOS keeps a sliver of each hidden window in view. Defi leaves one point and covers it with a thin black line.
- **Animations without a permission.** Defi needs Screen Recording to draw your windows as they glide. Without it, they jump to their place.

Defi also has things of its own to try: a [scratchpad](/docs/floating/#scratchpad), and [pinned columns](/docs/columns/#pinned-columns) that stay at the edge of the screen while the rest scrolls.

## Other ways to get scrolling columns on a Mac

<!-- search: omniwm, paneru, paperwm.spoon, hammerspoon, alternatives -->

Defi is not the only one. These three are free too, as of December 2026:

- [OmniWM](https://github.com/OmniNull/OmniWM) needs macOS 26 or later. It also has a layout that splits the screen, as Hyprland does, and Apple has notarized it.
- [Paneru](https://github.com/karinushka/paneru) works with macOS Spaces instead of replacing them, and you can script it in Lua.
- [PaperWM.spoon](https://github.com/mogenson/PaperWM.spoon) is a plugin for Hammerspoon. It suits you if you already use Hammerspoon.

Choose Defi if you want Niri's workspaces and command names on macOS 15.4 or later. It is in beta, needs an Apple Silicon Mac, and is not notarized: [Installation](/docs/installation/) explains the warning macOS shows.

## Try it

```sh
brew install --cask qeude/tap/defi
open /Applications/Defi.app
```

Then allow Defi to [move your windows](/docs/installation/#2-allow-defi-to-move-your-windows). If you change your mind, quit it and every window comes back on screen.
