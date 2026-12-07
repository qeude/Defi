---
name: defi-vm
description: Work in the defi-e2e Tart VM: desktop tests, the glitch bench, a repro with the real daemon, a recording, two displays, guest permissions or input. Use before any tart, guest or script/vm.sh command.
---

# The defi-e2e VM

The VM keeps tests, repros and films off the maintainer's desktop. It is
shared by every agent, so the guest is a lab bench you leave as you found it.

## Sessions

Each session boots a throwaway clone, `defi-e2e-session`, under the lock
`~/.tart/defi-e2e.lock`, and deletes it on exit; nothing written in the guest
survives. `script/vm.sh prepare` alone changes the image, keeping it minimal.
Leave the image to `prepare`: boot clones only, install no tools in it
(Homebrew, Command Line Tools, browsers), and keep
`/opt/homebrew/bin/tart-guest-agent`, which `tart exec` needs.

Pick the entry point:

- desktop tests: `script/test_vm.sh [DesktopE2ETests[/testName]]`; the
  certifying lane remains `verify.sh desktop`
- fails on base, passes on head: `script/dev.sh prove --test|--scenario`,
  see the `defi-visual-proof` skill
- glitch bench: `script/glitch_vm.sh`, see the `defi-visual-proof` skill
- one command or a shell: `script/vm.sh shell ['CMD']`
- a longer repro: your own script run as `lockf -k ~/.tart/defi-e2e.lock
  script`, with `DEFI_VM_LOCKED=1`, sourcing `script/vm.sh` and calling
  `vm_start`, which assumes the lock and stops the clone on exit

`DEFI_VM_SECOND_DISPLAY=1` adds a virtual display to the first two. Start long
runs as background tasks; a `nohup … &` dies with its tool call.

## Guest rules

- Build on the host and copy products in; the guest cannot build Defi and
  has about 1 GB free. Work in a private guest directory and remove copies
  when done.
- Run GUI work in the user session: `sudo -n launchctl asuser 501 sudo -n -u
  admin CMD`.
- Grant a staged daemon its own TCC rows in
  `/Library/Application Support/com.apple.TCC/TCC.db` (client = the
  `defi-daemon` path, `csreq` NULL), then `pkill tccd`. A bundle launched with
  `open` also needs the `com.qeude.defi` Screen Recording row at 2. Touch only
  Defi's rows, scoped by `client`, and put them back afterwards: an unscoped
  update once denied ssh and `screencapture`.
- Grant Screen Recording for any film or bench: without it the overlay stays
  off and windows jump.
- Restore the guest's `~/.config/defi/config.toml`; give runs a scratch
  config instead.
- Run `sync` in the guest before the clone stops, or the last writes vanish.
  Stop the VM only while your own lock is held: waiting agents boot it the
  instant the lock frees.

## Input

- Post real input through the HID tap from a tool inside the guest:
  `GlitchCamera click X Y` and `GlitchCamera cmdtab`
  (`Tests/Fixtures/GlitchCamera.swift`). Defi refuses scripted activation and
  ignores focus without human intent; use HID input or `defi
  focus-window-id ID`.
- Clear modifiers after a HID shortcut (`flags = []` on each event, then
  flagsChanged key-ups for 55, 56, 58, 59), or the next click arrives as a
  right-click.
- Switch the guest's input source to `com.apple.keylayout.ABC` before HID
  shortcuts (it may be Japanese Kotoeri) and restore it after.
- Validate pointer-idle heuristics and three- or four-finger gestures on the
  maintainer's Mac: the guest ignores synthetic moves for input age and has
  no multitouch device.

## Shell quirks

- `log` is a zsh builtin in the guest: call `/usr/bin/log show`.
- `ssh host "cmd &"` hangs until the child exits: use `( cmd ) </dev/null
  >/dev/null 2>&1 &`.
- Fixture windows exit on stdin EOF: start them as `sleep 100000 | fixture
  'Title'`, and `wait $pid` for named jobs, never a bare `wait`.
- `osascript` reaches only System Events and Safari; other targets hang on an
  unseen prompt. Drive Finder with `open` and System Events keystrokes.
- Kill a daemon by its path (`pkill -f DIR/defi-daemon`), then check none is
  left: a renamed copy escapes `pkill -x`.

## Recipes

Before a repro with the real daemon, a recording, two displays, a browser
fixture, a Settings screenshot or unit tests in the guest, read
[recipes.md](recipes.md).
