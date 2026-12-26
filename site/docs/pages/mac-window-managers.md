---
title: Window managers for macOS
seo: Window managers for macOS: snapping, tiling or scrolling?
description: The free window managers (WM) for macOS, from Rectangle to AeroSpace, yabai and Defi, sorted by how they arrange your windows.
---
<!-- search: window manager macos, wm macos, mac wm, tiling window manager, best window manager, rectangle, loop, magnet, amethyst, yabai, omniwm, rift -->

Window managers for the Mac work in one of three ways:

- **Snapping.** You send a window to a half or a quarter of the screen with a shortcut. The others stay where they are.
- **Tiling.** Your windows share the screen, and the app rearranges them when one opens or closes.
- **Scrolling.** Your windows sit side by side on a strip wider than the screen. You scroll to the ones past the edge.

macOS 15 and later can already snap a window you drag to the edge of the screen. Try that first if you only want two windows side by side.

## Free and open source apps

We make Defi. What we say of the others comes from their own pages, read in December 2026.

| App | Kind | How it works |
| --- | --- | --- |
| [Rectangle](https://github.com/rxhanson/Rectangle) | Snapping | Keyboard shortcuts and snap areas |
| [Loop](https://github.com/MrKai77/Loop) | Snapping | A radial menu that opens when you hold a key |
| [AeroSpace](https://github.com/nikitabobko/AeroSpace) | Tiling | A tree of windows, as in i3, with its own workspaces |
| [yabai](https://github.com/asmvik/yabai) | Tiling | Splits the screen in halves, driven from the command line |
| [Amethyst](https://github.com/ianyh/Amethyst) | Tiling | Ready-made layouts to cycle through, as in xmonad |
| [OmniWM](https://github.com/OmniNull/OmniWM) | Tiling and scrolling | Columns as in Niri or splits as in Hyprland, chosen for each workspace |
| [Rift](https://github.com/acsandmann/rift) | Tiling and scrolling | Several layouts, one of them with scrolling columns |
| [Defi](https://github.com/qeude/Defi) | Scrolling | Columns as in Niri, with workspaces for each display |

[Scrolling window managers](/docs/scrolling-window-managers/) has a few more, including paid ones.

## How to choose

With **snapping**, you keep placing windows yourself. Rectangle does it from the keyboard, Loop from a menu around the pointer.

With **tiling**, every window of a workspace stays in view, which works well on a large display. If you know i3, start with AeroSpace. If you know xmonad, start with Amethyst. If you like to script everything, look at yabai.

With **scrolling**, each window keeps its width, and you see only a few at a time. It suits a laptop, where tiles get narrow. Defi works this way.

## About Defi

Defi has its shortcuts, window borders, menu bar item and Settings in one app. It needs an Apple Silicon Mac with macOS 15.4 or later. It is in beta, and Apple has not notarized it: [Installation](/docs/installation/) explains the warning macOS shows.

If you already use another one, see what changes from [AeroSpace](/docs/aerospace-alternative/), [yabai](/docs/yabai-alternative/) or [Niri](/docs/niri-for-mac/).
