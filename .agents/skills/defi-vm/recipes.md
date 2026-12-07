# defi-e2e recipes

Each recipe worked on a past issue. Run them in a session clone, under the
lock, with the guest rules of [SKILL.md](SKILL.md).

## Real daemon repro

- Stage the build on the host (`DEFI_STAGING_ROOT=DIR
  script/build_and_run.sh --stage`), copy it to `~/DIR/Defi.app` in the guest,
  give its `defi-daemon` path TCC rows, and start it with its own `defi
  service start`. Leave `~/Applications/Defi.app` in place: sessions share it.
- Check `defi status` (`running`, `windows=`, `overviewPermission`) and the
  `ribbon-proxy` log before acting. A fresh daemon has no window pictures
  until the strip scrolls once (`defi focus-column right`).
- Use `Tests/Fixtures/PerformanceFixture.swift` windows, and the slow-app
  pattern (borderless popups toggling, a busy main-thread timer) for focus
  races that plain apps rarely show.
- Detect focus bounces from `defi status` `focused=` samples; read native
  focus as the frontmost app's frontmost layer-0 CG window.
- Quit the guest's leftover Terminal first, or it takes focus.

## Recording

- `screencapture -v -V SECONDS -D N` per display; frames arrive only on
  change, so pad the shorter file with `tpad=stop_mode=clone` before stacking.
  `screencapture -v` can hang after a few runs; a VM restart clears it.
- Score frames by pixels (dark-pixel counts over a column, fixture hues)
  rather than by eye on tiles.
- If capture stalls (reproduce with `sudo kill -STOP $(pgrep -x replayd)`),
  record over VNC: `tart run … --vnc-experimental` prints the address; keep
  one `vncdotool` connection, loop `refreshScreen(incremental=True)` with a
  timestamp per frame, and join with ffmpeg's concat demuxer. In vncdotool,
  `meta` is Left Option and `super` is Command.

## Two displays

- `DEFI_VM_SECOND_DISPLAY=1` adds a 1280x800 display to the right of the
  1024x768 main one on the desk; the image's Dock is on the right. The
  daemon's staircase moves display 2 below-left, so take directions from CG
  bounds read before the daemon starts, never from `NSScreen`.
- Put a window on display 2 with a scratch-config rule (`[[rules]] app_id =
  "com.apple.finder"`, `title_regex = "^Documents$"`, `monitor = "Defi Test
  Display"`), then `open ~/Documents`.
- A window at x = -width+1 is parking's one-point sliver, not a leak.

## Browsers

- Page: a local HTML file whose body click handler calls the API directly
  (`requestFullscreen()`, `requestPictureInPicture()`, Safari's
  `webkitSetPresentationMode('picture-in-picture')`); an `await` first loses
  the user activation. A video source can be a base64 data URI. Report the
  outcome in the page title, readable through System Events.
- Click with `GlitchCamera click X Y` at a point computed from the window's
  System Events frame; exit fullscreen with a HID Escape (key 53).
- Safari reopens its last tab and may start in native fullscreen: set the URL
  with `osascript` and leave fullscreen with ctrl-cmd-F first. A second
  `requestFullscreen` needs a cmd-R reload.
- Chromium browsers run from a copied `.app` with `--user-data-dir=DIR
  --no-first-run`; open pages with `open -a PATH file://…`. Remove the copy
  afterwards.

## Settings screenshots

Build a scratch SwiftPM executable that depends on the repo by path and hosts
`DefiSettingsView` in a real `Settings` scene, opened through the app menu
item with key ",". Copy it in, run it in the GUI session, make it frontmost
with System Events (inactive glass renders flat grey), then `screencapture
-x`. SwiftUI buttons need `NSEvent.mouseEvent` clicks in window coordinates;
drags need HID CGEvents.

## Unit tests in the guest

Copy host-built `.build/debug/*.xctest` bundles. Run Swift Testing with the
shared toolchain's `swiftpm-testing-helper --test-bundle-path
BUNDLE.xctest/Contents/MacOS/NAME --testing-library swift-testing`, and XCTest
with `usr/bin/xctest BUNDLE.xctest`, both with the `DYLD_*` paths
`script/test_vm.sh` sets. Tests that read repository files by path fail in the
guest.
