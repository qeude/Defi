<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/defi-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/defi-icon-light.png">
    <img src="docs/assets/defi-icon-light.png" width="112" alt="Defi app icon">
  </picture>
</p>

<h1 align="center">Defi</h1>

<p align="center">A scrolling tiling window manager for macOS, inspired by Niri.</p>

<p align="center">English · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center">
  <a href="https://github.com/qeude/Defi/releases/latest"><img alt="Download the latest release" src="docs/assets/badges/download.svg"></a>
  <img alt="macOS 15.4+ on Apple Silicon" src="docs/assets/badges/macos.svg">
  <img alt="Status: beta" src="docs/assets/badges/status.svg">
  <a href="LICENSE"><img alt="MIT License" src="docs/assets/badges/license.svg"></a>
</p>

<p align="center">
  <a href="https://getdefi.app/">Website</a> ·
  <a href="#get-started">Get started</a> ·
  <a href="https://getdefi.app/docs/">Documentation</a> ·
  <a href="CONFIGURATION.md">Configuration</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>



https://github.com/user-attachments/assets/ce335897-177a-43e8-939f-a1378979e509



Defi lays out your windows as columns on a strip that scrolls sideways. Each new
window adds a column, and focusing one off screen scrolls it into view. Clicks,
the Dock, and Command-Tab work as usual.

Inspired by [Niri](https://github.com/niri-wm/niri), built for native macOS windows.
System Integrity Protection stays on. If you know another window manager, see what
changes [from Niri](https://getdefi.app/docs/niri-for-mac/),
[from AeroSpace](https://getdefi.app/docs/aerospace-alternative/) or
[from yabai](https://getdefi.app/docs/yabai-alternative/). You can also compare
[scrolling window managers](https://getdefi.app/docs/scrolling-window-managers/) or
[all kinds of window managers for macOS](https://getdefi.app/docs/mac-window-managers/).

Defi is in beta. Behavior and configuration may still change before 1.0, and
the release notes list every configuration change.

## Features

- **Scrolling columns**: automatic tiling, vertical stacks, tabbed columns, adjustable widths.
- **Workspaces**: each display keeps its own, with an empty one always ready.
  The Overview shows them all. Unplug a display and its workspaces move to
  another one, then return when you plug it back in.
- **Pinned columns and scratchpad**: keep a column at a screen edge while the
  rest scrolls, or call up floating windows from any workspace.
- **Smooth motion**: windows glide on an overlay, then move once underneath.
- **App rules**: send apps to a workspace, float them, or set their width.
- **Keyboard, mouse, and trackpad**: custom shortcuts with a cheatsheet, commands on
  extra mouse buttons, and optional swipe gestures. Hold your shortcut modifiers
  to drag a window from anywhere inside it.
- **Scriptable**: live TOML config, a CLI, a
  [Raycast extension](https://www.raycast.com/qeude/defi), and a
  [SketchyBar integration](contrib/sketchybar/README.md).

Window borders, gaps, and every other option are in the
[configuration reference](CONFIGURATION.md).

## Get started

```sh
brew install --cask qeude/tap/defi
open /Applications/Defi.app
```

> [!NOTE]
> Defi is self-signed and not notarized, so only install it if you trust this
> source. Homebrew and the install script skip the quarantine check; the script
> verifies the release signature instead.

<details>
<summary>Other ways to install</summary>

**Install script**

```sh
curl -fsSL https://raw.githubusercontent.com/qeude/Defi/main/script/install.sh | sh
```

**DMG**: download it from the
[latest release](https://github.com/qeude/Defi/releases/latest) and drag Defi to
Applications. On first launch, close the warning, click **Open Anyway** in
System Settings › Privacy & Security, and confirm. Later updates skip this step.

**From source**: see [Build and run](CONTRIBUTING.md#build-and-run).

</details>

### Permissions

Defi asks for Accessibility on first launch and picks it up without a restart,
then asks for Screen Recording.

<details>
<summary>Granting access on macOS 27.3 and later</summary>

macOS renamed Accessibility to **System & App Protection Override** and no
longer shows a grant prompt:

1. Open System Settings › Privacy & Security › System & App Protection Override.
2. Click **+**, choose **Choose App…**, and pick Defi.
3. Click **Override System Protections**, not Choose Apps: Defi needs control of
   every app.
4. Confirm each warning and enter your Mac password.

</details>

| Permission | Used to | Without it |
| --- | --- | --- |
| **Accessibility** (macOS 27.3+: **System & App Protection Override**) (required) | Focus and arrange windows | Defi cannot manage windows |
| **Screen Recording** | Animate window pictures, show Overview and recent windows previews, and hide the shadow of parked windows | Windows move at once; a shadow shows in the bottom corners; Overview and recent windows cards have no pictures |

Window pictures stay in memory and never leave your Mac. To start Defi with
macOS, turn on **Launch Defi at login** in Settings › General.

### Updates

Defi checks GitHub for a new release once a day. An arrow in the menu bar item
tells you when there is one, and **Update to Defi** in its menu installs it. Defi
only accepts a release signed by the same release certificate. Your workspaces are kept.
Defi contacts only GitHub, only for updates and their release notes. GitHub
receives what any web request carries, such as your IP address, language, and the
versions of Defi and macOS. Defi adds no identifier and no usage data.

Turn the check off in Settings › General. Homebrew users can keep using
`brew upgrade --cask defi`. After each update, a panel shows what is
new and invites you to support Defi; you can turn it off there too.

## Keyboard shortcuts

Shortcuts use <kbd>⌃</kbd><kbd>⌥</kbd> (Control + Option), leaving Option free
for typing. Hold them to show the cheatsheet.

| Action | Shortcut |
| --- | --- |
| Focus a column | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>←</kbd> <kbd>→</kbd> or <kbd>H</kbd> <kbd>L</kbd> |
| Focus a window in a stack | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>↑</kbd> <kbd>↓</kbd> or <kbd>K</kbd> <kbd>J</kbd> |
| Switch workspace | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>I</kbd> <kbd>U</kbd> or <kbd>1</kbd>…<kbd>9</kbd> |
| Move a column or window | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd> + arrow |
| Move a column to another workspace | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>I</kbd> <kbd>U</kbd> |
| Join a window to the next stack, or take it out | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>[</kbd> <kbd>]</kbd> |
| Cycle column width | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>R</kbd>, or <kbd>−</kbd> <kbd>=</kbd> |
| Toggle full width | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>F</kbd> |
| Open Overview | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>O</kbd> |
| Focus another display | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⇧</kbd> + arrow |

Control + Option focuses, adding Command moves what is focused, and adding
Shift reaches other displays or reorders workspaces.

See [all built-in shortcuts](CONFIGURATION.md#built-in-defaults).

> [!TIP]
> Prefer one key? Remap Caps Lock to a Hyper key (⌃⌥⌘), then set
> [`mod`](CONFIGURATION.md#mod) to `"ctrl+alt+cmd"` in your config or in
> Settings › Keyboard › Mod key.
> Hyper already holds Command, so moving takes `mod-shift` instead of `mod-cmd`,
> and the display shortcuts need bindings of your own in `[keys]`.

## Configuration

Defi works without a config file. Add overrides to `~/.config/defi/config.toml`;
changes reload on save and updates never touch it. Start from the
[configuration reference](CONFIGURATION.md), or borrow from the
[maintainer's setup](config.example.toml).

<details>
<summary>Command line</summary>

Homebrew puts the `defi` CLI on your `PATH`:

```sh
defi status
defi focus-column right
defi workspace dev  # needs a workspace named dev
defi doctor
```

`defi help` lists the commands and options, and `defi doctor` checks
permissions, versions, and the config.

With any other install, run `/Applications/Defi.app/Contents/MacOS/defi`, or the
same path under `~/Applications` for source builds and when `/Applications` is
not writable. See the [CLI reference](CONFIGURATION.md#cli-commands).

</details>

<details>
<summary>Uninstall</summary>

With Homebrew, `brew uninstall --cask --zap defi` also removes your config and
saved state. Otherwise, run the CLI of the app to remove:

```sh
/Applications/Defi.app/Contents/MacOS/defi uninstall --purge
```

This removes that app, plus Defi's config, saved state, logs, login item, and
privacy permissions. Other Defi app bundles stay but lose that shared data.

</details>

## Troubleshooting

<details>
<summary>Shortcuts do nothing</summary>

1. Check that the installed Defi app has Accessibility permission, or full
   control in System & App Protection Override on macOS 27.3 and later.
2. With a Hyper `mod`, make sure your keyboard remap sends the same keys.
3. Quit other window managers to rule out conflicting shortcuts.

</details>

<details>
<summary>An app does not tile well</summary>

Some apps limit their window size or support Accessibility poorly. Defi also
manages its own virtual workspaces, not native macOS Spaces.
[Open an issue](https://github.com/qeude/Defi/issues/new/choose) with the app name
and what you expected.

</details>

<details>
<summary>A dragged window fills the screen, then jumps back</summary>

Since macOS 15, macOS tiles a window you drag to a screen edge or to the menu
bar. Defi uses the same places: holding a dragged window at a side edge scrolls
the strip, and the menu bar targets a column's top. On release, macOS resizes
the window first and Defi then moves it where you dropped it. Turn off **Drag
windows to screen edges to tile** and **Drag windows to menu bar to fill
screen** in System Settings › Desktop & Dock › Windows. Defi's Settings ›
Mouse & Trackpad shows a notice while either is on.

</details>

<details>
<summary>How do I quit Defi without the menu bar?</summary>

Run `defi quit`, or quit `defi-daemon` in Activity Monitor.

</details>

<details>
<summary>How do I report a bug?</summary>

Run `defi triage`, or choose **Start Triage** in Settings › General ›
Diagnostics. It collects your machine facts, then starts your own `claude` or
`codex` to investigate and draft the issue with you. It asks before it fixes or
posts anything. To use another agent, pick **another agent** in the menu or run
`defi triage --agent <command>`; it reads its instructions from `AGENTS.md`. Without an agent, it prints a prompt
you can paste into any coding agent.

To report by hand, include your Defi and macOS versions, the affected apps, your
display setup, and steps to reproduce. `defi status` and `defi trace` help.
Their output can show window titles, paths, and workspace names, so share only
the relevant parts, redacted.

</details>

## Contribute

Bug reports and focused pull requests are welcome. See
[Contributing](CONTRIBUTING.md) or
[open an issue](https://github.com/qeude/Defi/issues/new/choose).

[MIT License](LICENSE)
