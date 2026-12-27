---
title: A yabai alternative
seo: A yabai alternative for macOS that scrolls
description: Looking for a yabai alternative without disabling SIP? Defi scrolls a row of columns, has its shortcuts built in and leaves System Integrity Protection on. What differs, and how to switch.
---
<!-- search: yabai, yabai alternative, yabai vs defi, skhd, bsp, binary space partitioning, disable sip, scripting addition -->

[yabai](https://github.com/asmvik/yabai) halves a window's space to fit the next one, so every window stays in view. Defi gives the next window a column of its own. The others keep their width, and the row scrolls when it is wider than the screen.

<!-- desk: ArrowRight ArrowRight ArrowLeft ArrowLeft KeyU KeyI -->

## Where they differ

| | yabai | Defi |
| --- | --- | --- |
| Layout | Splits, stacks or floating | Columns on a strip, with stacks and tabs |
| Workspaces | macOS Spaces | Its own, with a set for each display |
| Shortcuts | From another app, such as skhd | Built in |
| Settings | A shell script | A TOML file or a Settings window |
| System Integrity Protection | On for the basics, partly off for the rest | On |
| Animations | With System Integrity Protection partly off | With Screen Recording allowed |
| Mac | macOS 11 or later on Intel, 12 on Apple Silicon | macOS 15.4 or later, Apple Silicon |

## Without disabling SIP

yabai's basic tiling works with System Integrity Protection (SIP) on. Its [wiki](https://github.com/asmvik/yabai/wiki/Disabling-System-Integrity-Protection) lists what needs it partly off: creating, moving and removing Spaces, sticky windows, the scratchpad and window transparency, among others. Defi leaves it on. It has a [scratchpad](/docs/floating/#scratchpad), and pinned columns that stay on every workspace, but it does not manage Spaces or make windows transparent.

## Stay with yabai if

- You work with macOS Spaces. Defi replaces them with its own workspaces.
- You want every window in view, or splits inside splits.
- Your setup is made of scripts that move windows and Spaces around. Defi has a [command line](/docs/cli/) too, but it moves columns and its own workspaces, so they need rewriting.
- Your Mac has an Intel chip, or a macOS older than 15.4.

## Switch to Defi

1. Stop yabai and skhd, because two window managers fight over the same windows:

   ```sh
   yabai --stop-service
   skhd --stop-service
   ```

2. Install Defi, then allow it to [move your windows](/docs/installation/#2-allow-defi-to-move-your-windows):

   ```sh
   brew install --cask qeude/tap/defi
   open /Applications/Defi.app
   ```

3. Find your commands in the [yabai table](/docs/switching/#yabai).

If you had turned System Integrity Protection partly off for yabai, Defi does not need that. Your `yabairc` and `skhdrc` stay where they are, so you can go back.

### Bring your setup over

| In yabai or skhd | In Defi |
| --- | --- |
| `focus_follows_mouse` | [`focus_follows_mouse`](/docs/mouse-and-trackpad/) |
| `window_gap` | [`gaps`](/docs/layout/) |
| `rule --add` | An [app rule](/docs/app-rules/) |
| `signal --add` | The [event stream](/docs/event-stream/) |
| A script in `skhdrc` | A shortcut that runs [`spawn-sh`](/docs/keyboard/#run-a-script) |
