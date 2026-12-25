---
title: Troubleshooting
description: Find what you see, and what to do about it.
---
Look for your problem below. If it is not there, paste this in Terminal. It says what is wrong and how to fix it:

```sh
/Applications/Defi.app/Contents/MacOS/defi doctor
```

For commands that start with just `defi`, [add it to your terminal](/docs/cli/) once.

## Opening Defi

### macOS says Defi was not opened

<!-- search: cannot be opened, malware, damaged, unidentified developer, open anyway, apple could not verify, not opened, wont open -->

Defi has not gone through Apple's check, so macOS stops it once. Click **Done**, then **Open Anyway** in System Settings › Privacy & Security. Nothing to click there? Open Defi once more, then look again.

### Terminal says "command not found: defi"

<!-- search: command not found, defi not found, path -->

Terminal does not know where the command is. [Add it once](/docs/cli/), or write the whole path, such as `/Applications/Defi.app/Contents/MacOS/defi doctor`.

### Defi quit or crashed

<!-- search: crash, crashes, crashed, freeze, frozen, stopped working, quit unexpectedly -->

Open it again. Your workspaces come back as they were, unless you logged out. If it happens again, [report it](#report-a-problem) with the newest `defi-daemon` file in `~/Library/Logs/DiagnosticReports`.

## Shortcuts

### Shortcuts do nothing

<!-- search: shortcut not working, shortcuts not working, keyboard not working -->

1. Check that Defi has [its permission](/docs/installation/#2-allow-defi-to-move-your-windows): Accessibility, or System & App Protection Override on macOS 27.3 and later.
2. Quit other window managers, which may use the same keys.
3. If you use a Hyper key, from Karabiner-Elements for example, make sure it sends the keys your shortcuts start with.

### One shortcut does nothing

<!-- search: held by another app, shortcut conflict, shortcut clash -->

Open Settings › Keyboard and find it. The label beside it says why. To choose other keys, click the shortcut and press them.

- **Held by another app.** Quit that app, or pick other keys.
- **Held by ⌃⌥R**, or another shortcut. Two shortcuts want the same key; change one.
- **Not on this layout.** Your keyboard layout does not have that key.
- **A lock.** macOS pauses it while [a password field](/docs/keyboard/#shortcuts-in-password-fields) has the keyboard. Add Control or Command, without choosing a side of the keyboard.

## Windows

### I cannot find a window

<!-- search: window dissapeared, lost window, window missing, window disappeared, window gone, missing window -->

It is further along the strip, or on another workspace. Press {mod-o} and type its name. Command-Tab and the Dock also bring it back.

### Windows jump instead of gliding

<!-- search: windows jump, no animation, animations not working -->

Defi draws its animations with the Screen Recording permission. Turn it on for Defi in System Settings › Privacy & Security. Windows also jump when Reduce Motion is on in Accessibility settings, or `[animation].enabled` is `false`.

### The Overview shows icons, not windows

This is also Screen Recording. Turn it on for Defi, or check that `window_previews` is not `false`.

### A window floats, and I want it in a column

<!-- search: window not tiling, not tiling, window floats -->

Defi floats dialogs and windows that cannot be resized. If it is wrong about one, add a [rule](/docs/app-rules/) with `window = "force-tiled"`. To see why, run `defi trace` and read the `reason` on the window's `window-classified` line.

### A column will not get narrower

<!-- search: windows too small, minimum width -->

Many apps have a minimum width. The border flashes red when you reach it.

### A dragged window fills the screen, then jumps back

macOS also tiles windows you drag. Turn off **Drag windows to screen edges to tile** and **Drag windows to menu bar to fill screen** in System Settings › Desktop & Dock › Windows.

### An app does not tile well

<!-- search: app not tiling -->

Some apps limit their window size or do not let other apps move them. [Open an issue](https://github.com/qeude/Defi/issues/new/choose) with the app's name and what you expected.

## Displays, menu bar and config

### My displays moved

Defi shifts displays that sit side by side while it runs. Your arrangement comes back when it quits. If they still look wrong, see [what to do](/docs/displays/#if-displays-look-misplaced).

### Defi's menu bar icon is missing

<!-- search: menu bar icon missing, icon missing -->

macOS hides icons when the menu bar is full. Quit another menu bar app, then hold Command and drag Defi's icon next to the clock. If you turned the icon off, run `defi open-settings`, then turn it back on under Menu Bar.

### I cannot quit Defi from the menu bar

Run this in Terminal, or quit `defi-daemon`, which is Defi, in Activity Monitor:

```sh
/Applications/Defi.app/Contents/MacOS/defi quit
```

### My config change does nothing

When the file has an error, Defi keeps the last valid version. Check the file from the terminal:

```sh
/Applications/Defi.app/Contents/MacOS/defi config check
```

- **Key already exists.** A section such as `[input]` is in the file twice. Put all its settings under one.
- **`disabled_keys` is refused.** Move it to the top of the file, above every `[section]`.
- **A new app rule does nothing.** It applies to windows you open after saving.

## Get help

### Report a problem

<!-- search: report a bug, contact, support -->

[Open an issue](https://github.com/qeude/Defi/issues/new/choose) with your Defi and macOS versions, the app, your displays, and the steps. You need a free GitHub account. The output of `defi status` and `defi trace` helps. Remove window titles and paths you want to keep private.

If you use Claude Code or Codex, choose **Start Triage** in Settings › General › Diagnostics, or run `defi triage`. It looks for the cause and writes the report with you. It asks before it posts anything.

You can also [ask a question](https://github.com/qeude/Defi/discussions).

## Logs and markers

For developers, or when someone helping you asks for them.

<!-- CONFIGURATION.md#diagnostics -->
