---
title: Installation
description: Install Defi, allow it to move your windows, and keep it up to date.
---
<!-- search: install, download, setup, macos version, intel, intel mac, requirements -->

You need an Apple Silicon Mac (M1 or newer) with macOS 15.4 or later. Intel Macs are not supported. To see what you have, open the Apple menu and choose **About This Mac**.

## 1. Install the app

### Download it

1. Download the `.dmg` file from the [latest release](https://github.com/qeude/Defi/releases/latest), open it, and drag Defi to Applications.
2. Open Defi. The first time, macOS says it was not opened, because Apple could not check it. Click **Done**.
3. In System Settings › Privacy & Security, click **Open Anyway** and confirm. Updates skip this step.

> [!NOTE]
> Defi has not gone through notarization, a check by Apple, which is why macOS warns you. Its code is [open on GitHub](https://github.com/qeude/Defi).

### Or use Homebrew

<!-- search: homebrew, brew, brew install, cask -->

If you already have [Homebrew](https://brew.sh), paste this in Terminal. macOS shows no warning this way:

```sh
brew install --cask qeude/tap/defi
open /Applications/Defi.app
```

<details>
<summary>Other ways: a script, or your own build</summary>

This script downloads the latest release and checks its signature:

```sh
curl -fsSL https://raw.githubusercontent.com/qeude/Defi/main/script/install.sh | sh
```

To build Defi yourself, see [Build and run](https://github.com/qeude/Defi/blob/main/CONTRIBUTING.md#build-and-run).

</details>

## 2. Allow Defi to move your windows

<!-- search: accessibility, accessibility permission, permission, system & app protection override -->

macOS lets an app move other apps' windows only if you allow it. The permission's name depends on your macOS version. You do not need to restart anything afterwards.

### On macOS 27.3 and later

macOS does not ask, so you turn it on yourself:

1. Open System Settings › Privacy & Security › **System & App Protection Override**.
2. Click **+**, choose **Choose App…**, and pick Defi in Applications.
3. Click **Override System Protections**. Defi arranges the windows of every app, and **Choose Apps** covers only the ones you list. You can turn it off here at any time.
4. Confirm each warning and enter your Mac password.

### On macOS 27.2 and earlier

The permission is called **Accessibility**. Turn Defi on when macOS asks.

## 3. Allow Screen Recording, if you want animations

Defi uses **Screen Recording** to draw your windows as they glide, and to show them in the Overview. The pictures stay in memory and never leave your Mac.

If you say no, everything still works: windows jump to their place, and the Overview shows icons.

## You are ready

Your open windows line up as columns. Press {mod-right} to go to the next one, and hold {ctrl-alt} to see the shortcuts. If you use VoiceOver, which has the same two keys, [choose others](/docs/keyboard/#with-voiceover) for Defi.

If nothing happens, paste this in Terminal. It names what is missing and how to fix it:

```sh
/Applications/Defi.app/Contents/MacOS/defi doctor
```

Otherwise, go on with [First steps](/docs/first-steps/).

## Open Defi at login

<!-- search: start at login, launch at login, startup, autostart -->

Right-click Defi in the menu bar and choose **Settings…**. In General, turn on **Launch Defi at login**.

## Update Defi

When a new release is out, an arrow appears in the menu bar item. Click it and choose **Update to Defi** to install it. Your workspaces stay as they are.

<details>
<summary>What the check sends, and how to turn it off</summary>

<!-- search: telemetry, tracking, analytics, privacy, data collection, phone home -->

<!-- README.md#updates -->

</details>

## Quit Defi

<!-- search: quit, exit, stop, close defi, turn off -->

Right-click Defi in the menu bar and choose **Quit Defi**. Every window goes back to the size and place it had before Defi tiled it. No icon in the menu bar? [Quit it another way](/docs/troubleshooting/#i-cannot-quit-defi-from-the-menu-bar).

## Uninstall Defi

<!-- search: uninstall, remove, delete, already deleted -->

Quit Defi and drag it to the Trash. Your settings stay, in case you come back.

To remove your settings too, quit Defi, leave it in Applications, and use Terminal. Already in the Trash? Put it back first.

> [!NOTE]
> These commands delete your config file. To keep a copy, first save `~/.config/defi/config.toml` somewhere else (`~` is your home folder).

With Homebrew:

```sh
brew uninstall --cask --zap defi
```

Without Homebrew:

```sh
/Applications/Defi.app/Contents/MacOS/defi uninstall --purge
```

The Homebrew command leaves Defi's entries in Privacy & Security and Login Items. You can remove them by hand.
