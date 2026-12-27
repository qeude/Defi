---
title: Scrolling window managers for macOS
seo: Scrolling window managers for macOS compared
description: Seven Mac apps that put your windows in columns on a scrolling strip, as Niri and PaperWM do on Linux, and what differs between them.
---
<!-- search: scrolling window manager, scrollable tiling, scrolling wm, omniwm, paneru, paperwm.spoon, hammerspoon, rift, chainyourmac, chain your mac, ribbon, meetribbon -->

A scrolling window manager puts your windows in columns, side by side on a strip. A new window adds a column and the others keep their width. When the strip gets wider than the screen, it scrolls to the column you go to.

<!-- desk: ArrowRight ArrowRight ArrowLeft ArrowLeft KeyO KeyO -->

The idea is also called scrollable tiling. PaperWM made it known on Linux, then [Niri](https://github.com/niri-wm/niri). Neither runs on macOS.

## The Mac apps

We make Defi. What we say of the others comes from their own pages, read in December 2026.

| App | Price | Needs | What differs |
| --- | --- | --- | --- |
| [Defi](https://github.com/qeude/Defi) | Free | macOS 15.4 | Workspaces and command names close to Niri's, pinned columns, a scratchpad |
| [OmniWM](https://github.com/OmniNull/OmniWM) | Free | macOS 27 | Also splits the screen, as Hyprland does |
| [Paneru](https://github.com/karinushka/paneru) | Free | | Works with macOS Spaces, and you can script it in Lua |
| [PaperWM.spoon](https://github.com/mogenson/PaperWM.spoon) | Free | Hammerspoon | A Hammerspoon plugin, set up in Lua |
| [Rift](https://github.com/acsandmann/rift) | Free | | Scrolling is one of its six layouts |
| [ChainYourMac](https://chainyourmac.com/) | Paid once | macOS 13 | One strip for each macOS Space |
| [Ribbon](https://meetribbon.app/) | Paid once | macOS 14 | Ready-made arrangements of two to six windows |

The free ones are open source. Defi, OmniWM, ChainYourMac and Ribbon need an Apple Silicon Mac.

Some reasons to pick another one than Defi:

- You want an app that opens without a warning from macOS. OmniWM, ChainYourMac and Ribbon do; Defi is not notarized by Apple.
- You want to keep using macOS Spaces. Paneru and ChainYourMac work with them; Defi has its own workspaces.
- You want to go back and forth between scrolling and tiling. OmniWM and Rift do both.

## PaperWM for macOS

<!-- search: paperwm, paperwm macos, paperwm mac, paperwm alternative, gnome -->

[PaperWM](https://github.com/paperwm/PaperWM) is an extension for GNOME Shell, so it does not run on macOS. Two of the free apps above, side by side:

- **PaperWM.spoon** is directly inspired by it. You install Hammerspoon first, then choose your shortcuts in a Lua file. It uses macOS Spaces as workspaces.
- **Defi** is an app of its own, with its shortcuts and a Settings window built in. It has its own workspaces instead of macOS Spaces, and an [Overview](/docs/overview/) that shows them all.

## What we want Defi to be

We want you to forget Defi is there.

Shortcuts, window borders, the menu bar item, the Overview and Settings are all in the app, so there is no hotkey tool or status bar to add. Clicks, the Dock and Command-Tab work as before. When you quit, every window comes back on screen.

We also want it to move like the rest of macOS. While the strip scrolls, Defi shows pictures of your windows at the refresh rate of your display, up to 120 Hz, and moves each real window once underneath. A slow app does not slow the motion down. This is what [Screen Recording](/docs/installation/#3-allow-screen-recording-if-you-want-animations) is for. Without it, windows jump to their place.

## Try it

```sh
brew install --cask qeude/tap/defi
open /Applications/Defi.app
```

Defi is in beta. [Installation](/docs/installation/) covers the permission it needs, and [First steps](/docs/first-steps/) the main shortcuts.
