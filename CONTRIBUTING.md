# Contributing

Bug reports and focused pull requests are welcome. Defi is in beta: APIs,
behavior, and configuration may change before the first stable release.

```sh
git clone https://github.com/qeude/Defi.git
cd Defi
script/dev.sh run     # build, sign, install, and launch
script/dev.sh verify  # build, tests, and workflow checks; never touches your desktop
```

**Contents**: [Prerequisites](#prerequisites) · [Build and run](#build-and-run) ·
[Checks](#checks) · [Code boundaries](#code-boundaries) ·
[Pull requests](#pull-requests) · [Removed configuration keys](#removed-configuration-keys) ·
[Release packaging](#release-packaging) · [Development scripts](#development-scripts)

## Prerequisites

- macOS 26 or newer
- Swift 6.2 or newer
- Xcode 26 or newer, for the app icon and signing tools
- Accessibility permission, for desktop tests and local runtime checks

## Build and run

`script/dev.sh run` (`script/build_and_run.sh`) installs `~/Applications/Defi.app` and
launches it. It needs a full Xcode installation and a signing identity:

- **One Apple Development identity**: nothing to do.
- **Several identities**: copy `.env.example` to the ignored `.env.local` and set
  `DEFI_DEVELOPMENT_TEAM`, or set `DEFI_CODESIGN_IDENTITY` to an exact identity.
- **Self-signed instead**: create the identity from
  [Release packaging](#release-packaging), then build with:

  ```sh
  DEFI_CODESIGN_IDENTITY='Defi Release' ./script/build_and_run.sh
  ```

Keep the same signing identity between builds, or macOS treats the app as new
and asks for its permissions again. On first launch, grant Accessibility; Defi
picks it up without a restart.

The script never creates or replaces `~/.config/defi/config.toml`. Without a
config, Defi uses its built-in Control-Option shortcuts and unnamed workspaces.
`config.example.toml` is the maintainer's setup, not a default.

## Checks

Every check runs through `script/dev.sh` and needs only the Swift toolchain and tools
macOS ships, such as `jq` and `lockf`.

| Command | What it does | Touches your desktop |
| --- | --- | --- |
| `script/dev.sh test` | Swift tests; desktop tests skip themselves. | No |
| `script/dev.sh check` | Compile errors of the app and its tests, without generating code. After an edit inside a function, only its module checks again. | No |
| `script/dev.sh verify` | Build, then the Swift tests without `DesktopE2ETests` and the workflow checks in `Tests/Verification`, side by side. Skips a test bundle, or the workflow checks, unchanged since its last pass (delete `dist/verification/passed` to rerun all). Fails past 30 seconds of tests, more when the Mac is busy (`DEFI_TEST_CEILING` sets a fixed ceiling). Recorded under `dist/verification/`. | No |
| `script/dev.sh verify-desktop '…'` | `script/dev.sh verify`, then installs the signed build and runs the selected desktop tests. | Yes |
| `script/dev.sh verify-status` | Shows the progress of a running verification. | No |
| `script/dev.sh install` | Builds, installs, and checks the installed daemon starts. | Yes |

Builds from every worktree on a Mac share a few build slots, one per 6 CPUs rounded up, and wait for a free one
(`script/build_slot.sh`). `DEFI_BUILD_SLOTS` changes the number, and 0 turns the limit off.

Run the desktop tests that cover the interactions you changed, and widen the
selection, up to the whole suite, wherever a side effect is plausible:

```sh
script/dev.sh verify-desktop 'DesktopE2ETests/(testFocusFollowsLatestNativeIntent|testTiledFocusKeepsFloatingWindowAboveIt)$'
```

Omit the filter for the full suite, which is required on the release commit before
tagging. `script/dev.sh verify-desktop` runs `script/verify.sh full`: it prepares locally,
never installs after a failed preparation, then waits for the shared desktop
reservation. It needs exactly one installed daemon running, for its session
checkpoint. Desktop tests drive only Defi-owned fixture windows. They need
Accessibility and Screen Recording, with Reduce Motion off, and fail loudly
otherwise. Automated checks do not certify animation quality or realistic Dock
and Command-Tab interactions, so inspect those by hand when your change affects
them.

`script/dev.sh verify` forces `DEFI_E2E=0` even if your shell enabled it. Tests using
AppKit notification centers or fake AX elements stay local; real window changes,
event posting, and global hotkey capture belong in `DesktopE2ETests`.

### Prepare now, test later

Prepare a signed app without stopping the installed daemon:

```sh
script/verify.sh local --stage
```

It prints a run directory under `dist/verification/` with `result.json`, step
logs, source identity, and the bundle's SHA-256. Run the desktop phase with it
when your desktop is free:

```sh
script/verify.sh desktop dist/verification/<run-directory> --wait
script/verify.sh desktop dist/verification/<run-directory> --wait --filter DesktopE2ETests/testFocusFollowsLatestNativeIntent
```

This installs that exact bundle without rebuilding, and rejects it if the
sources or the bundle changed. Follow progress from another terminal with
`script/dev.sh verify-status` or `script/verify.sh status dist/verification/<run-directory>`.

<details>
<summary>Reading a verification report</summary>

Reports update atomically after each phase and step. Status shows the desktop
owner's PID, project directory, report path, and time spent in the current
phase. A killed process can leave a running report; `process_alive` tells that
case apart. The OS lock, not the retained owner metadata, decides availability.

The desktop phase compiles test code before reserving the desktop and records
normalized XCTest XML plus status and trace logs. Case events are read from the
serial runner, because SwiftPM's parallel XML writer can hide skipped cases.
Zero executed tests or any skipped test make the result incomplete, never a full
pass.

Three lanes may skip by name, and are listed under `desktop.not_run` with their
reason: `testTwoDisplay*` needs two displays, so a Mac with one gets a virtual
second one unless `DEFI_SECOND_DISPLAY=0`,
`testPerfOverviewNavigationRenderBudget` runs only with `DEFI_E2E_PERF=1`, and
`notification-banner` runs only with `DEFI_E2E_NOTIFICATIONS=1`. They never
count as passed. The report also records the session `restoration` and
the `daemons` count before and after, which must both be exactly one. Visual
inspection is always reported as `not-run`.

</details>

<details>
<summary>What desktop verification does to your Mac</summary>

**Signing.** Without an explicit identity, signing reuses the installed app's
certificate. Installation requires the same certificate and designated
requirement, checked before stopping the daemon. If that key is unavailable,
restore the identity rather than picking another. The checks never reset or
grant privacy permissions.

**Your session.** Before installing, verification stops the daemon to flush and
checkpoint its topology store. After the tests, failures included, it restores
that store with the daemon stopped, restarts it, and checks every monitor's
workspaces, logical focus, column widths, scroll, and window frames. The
checkpoint and the observed restoration stay with the run. Closed windows,
changed monitors, or your own input can prevent exact restoration, which fails
the check instead of passing it. Native focus and visual appearance are not
certified. Session identity uses the boot UUID and audit session ID, so restarts
keep the same topology while another login or boot cannot reuse stale window
identities.

**Installation.** The installer copies and verifies the candidate before
stopping the app, keeps the previous bundle during startup, and restores it if
replacement or startup fails. If a daemon refuses to stop during recovery, it
keeps the backup and reports its path rather than replacing a running bundle.
Debug mode commits the installation before handing control to LLDB.

**The desktop lock.** A per-user file lock serializes installation and desktop
tests. Busy commands exit with code 75, and the OS releases the lock when its
processes exit; never delete the lock file to get around it. With
`desktop --wait`, the command resumes automatically when the desktop frees up,
then rechecks source and bundle hashes; changes during the wait invalidate the
run. Waiting is not first-in, first-out. Cancel with Ctrl-C.

Desktop tests and benches move real windows, so they start only once nobody has
touched the Mac for 30 seconds (`DEFI_DESKTOP_IDLE` seconds) and its screen is
unlocked. Without `--wait` they exit 75 instead. Your first key press, click,
scroll or real pointer move stops the run, which restores your session. Benches
started with `--wait`, `prove` and `test_desktop.sh` start over by themselves
once the Mac is idle again; `perf-release` keeps its finished rounds. Other
runs exit 75. `DEFI_DESKTOP_NOW=1` starts at once and leaves your input alone.
Once a month macOS asks to let the tested "Defi" capture the screen; benches
stop until you answer, then need a rerun. For manual checks, hold the
reservation in an interactive shell:

```sh
script/desktop_lock.sh --wait bash
# Install and inspect the app from this shell.
# Restore the original workspace, confirm one daemon, then exit to release the desktop.
```

`script/dev.sh install` and `./script/test_desktop.sh [DesktopE2ETests/testName]` use the
same reservation. The test script restores a previously running service on
success, failure, or interruption.

**Focus fixture.** The owned focus fixture is a normal-level window whose public
`accessibilityPerformRaise()` calls `orderFrontRegardless()` synchronously and
returns success. It raises only at launch or on explicit request. These tests
cover Defi's public raise request against an explicit AXRaise while keeping
native keyboard-delivery assertions. They do not prove that every third-party or
default AppKit window reorders while inactive.

`testFocusFollowsLatestNativeIntent` fails on any desktop while another app's
window with a non-zero alpha sits above the fixtures, because it blocks the
pointer hit test. Notification Center's full-display window blocks only over its
content.

`testPointerResolvesThroughNotificationBannerOverlay` posts one real
notification, the only system surface the desktop tests create. It reports not
run if none appears.

</details>

## Code boundaries

- Keep `DefiModel`, `DefiCore`, `DefiConfig`, `DefiRuntime`, and `DefiIPC`
  independent from AppKit, ApplicationServices, and CoreGraphics.
- Route state mutation through `DefiRuntime`.
- Keep Accessibility writes asynchronous, bounded, and diffed.
- Add deterministic tests for layout, parsing, commands, and state changes.
- Add or run desktop validation for focus, parking, animation, hotkeys, mouse,
  or multi-monitor behavior.

## Pull requests

Use a focused branch with a conventional prefix such as `feat/`, `fix/`,
`docs/`, or `refactor/`. Describe the user-visible change, the tests you ran,
and known limitations. Keep changes small and reversible.

A visible change needs before and after screenshots of the same view, or a short
video when it is about motion. Attach them to the pull request; do not commit
them.

Automated reviews of an outside pull request start once the maintainer has looked
at it, so none appears when you open it.

Macroscope reviews only pull requests labelled `macroscope-review`. These settings
live only in its dashboard (Settings → Repos): Review Cross-Repo PRs on,
Correctness on manual invocation only, Always Review PR Labels set to
`macroscope-review`, and Approvability never run.

## Translations

Defi's own text lives in `Support/Localizable.xcstrings`, keyed by the English
source. To translate, open the catalog in Xcode, add the language, and fill in
its strings; the app build compiles the catalog into `Defi.app`. A machine
translation may ship after review; corrections from native speakers are
welcome.

Text shown to people goes through SwiftUI string literals or
`String(localized:)`; use `Text(verbatim:)` for text that must stay as is. After
changing such text, run `script/dev.sh strings` and commit the catalog; CI fails
when it is out of date. Command names, configuration keys, logs, and CLI output
stay in English.

## Removed configuration keys

When a change renames or replaces a configuration key, Defi refuses a file that
still sets the old key instead of silently ignoring it:

1. List the old key in `removedConfigKeys` in
   `Sources/DefiConfig/RemovedConfigKeys.swift` with a one-line replacement hint.
   A path through an array of tables matches any of its entries.
2. List the old and new keys under `### Configuration changes` in the
   [release highlights](#release-highlights).

A file that still sets a removed key fails to load with that hint. Defi never
rewrites the file itself. Empty `removedConfigKeys` at the first stable release.

## Release packaging

Releases are signed with a stable self-signed certificate and are not notarized.
The Homebrew Cask removes quarantine itself, and `script/install.sh` downloads
with `curl`, which adds none. A DMG downloaded in a browser stays quarantined
until the user clicks Open Anyway in System Settings, as the README explains.

Create the release identity once:

```sh
./script/setup_release_certificate.sh
```

Back up `Defi Release` from Keychain Access to encrypted offline storage. Never
commit the exported private key or attach it to a release. The encrypted export
may only live in a protected GitHub Actions secret for automated signing.

### Automated releases

1. On the branch that bumps the version and build number in
   `Support/Defi-Info.plist`, run `script/dev.sh perf-release` and commit the
   `perf/releases/v<version>.json` and `.md` it writes (see
   [Release performance check](PERFORMANCE.md#release-performance-check)), and
   write `release-notes/v<version>.md` (see [Release highlights](#release-highlights)).
   For a stable release, also set the version beside the wordmark in `site/index.html`.
   The Release workflow refuses a tag without them.
2. After merging, push a matching tag from `main`, such as `v0.2.2`. The workflow
   checks the version and ancestry, builds, runs the tests, and waits for
   approval of the `release` environment.
3. Inspect the tagged commit, then approve.

The signing job uses a temporary keychain, checks the certificate fingerprint,
packages the app, removes the signing files, and publishes the ZIP, the
DMG and their checksums. Stable tags then open a PR in `qeude/homebrew-tap` to review and merge
separately; prerelease tags do not update the Cask.

To check signing and packaging without publishing, use **Actions › Release ›
Run workflow** on `main`. A workflow retry cannot overwrite a published release;
a failed draft upload can be retried before publication.

<details>
<summary>Setting up the <code>release</code> environment</summary>

Require a maintainer reviewer, and allow deployments only from `v*` tags and
`main`. Store these environment secrets:

- `DEFI_RELEASE_P12_BASE64`: Base64-encoded encrypted export of the existing
  `Defi Release` certificate **and private key**.
- `DEFI_RELEASE_P12_PASSWORD`: the export password.
- `HOMEBREW_TAP_TOKEN`: a fine-grained token restricted to `qeude/homebrew-tap`,
  with Contents and Pull requests read/write access. Renew it before it expires.

The maintainer can approve their own deployment, so a solo maintainer needs no
second account. The Homebrew job may ask for another approval. If it fails,
rerun only that job: it reads the published checksum and never rebuilds or
replaces the release.

See GitHub's
[certificate setup](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)
and
[environment protection](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
docs.

</details>

<details>
<summary>Packaging by hand</summary>

After the required checks pass, build the non-notarized arm64 ZIP, DMG, and
checksums:

```sh
./script/package_release.sh
```

The script checks the bundle signature and architecture, rejects private key
material, provisioning profiles, personal source paths, and email addresses,
then writes `Defi-v<version>.zip`, `Defi-v<version>.dmg`, and their SHA-256
files under `dist/`. It also writes `Defi-v<version>.dSYM.zip`, the symbols of
that same build, which crash reports need. Upload only those five files to the
matching release tag.

Then update `qeude/homebrew-tap` with the release URL and SHA-256. The Cask must
install `Defi.app`, expose `Defi.app/Contents/MacOS/defi` through a `binary`
stanza, remove `com.apple.quarantine` in `postflight`, and zap:

- `~/.config/defi`
- `~/Library/Application Support/Defi`
- `~/Library/Caches/com.qeude.defi`
- `~/Library/Caches/com.quentin.defi` (pre-0.5 identifier)
- `~/Library/Logs/Defi`
- `~/Library/Logs/Defi.log`
- `~/Library/Preferences/com.qeude.defi.plist`
- `~/Library/Preferences/com.quentin.defi.plist` (pre-0.5 identifier)
- `~/Library/Saved Application State/com.qeude.defi.savedState`
- `~/Library/Saved Application State/com.quentin.defi.savedState` (pre-0.5 identifier)
- `~/Library/LaunchAgents/com.quentin.defi.plist` (legacy installations)

</details>

> [!WARNING]
> Installed apps update themselves from the release marked latest, and accept a
> download only if it satisfies `defiReleaseRequirement` in
> `Sources/DefiUI/Chrome/AppUpdater.swift`. Rotating the release certificate strands
> every installed copy: change that requirement, the pin in `release.yml`, and
> the one in `script/install.sh` together, and expect users to reinstall by hand.

### Release highlights

The release page opens with a summary written by hand, as T3 Code does.
`script/release_notes.sh <version>` prints the page: a change count, the bullets
from `release-notes/v<version>.md`, a line such as "Plus 3 more bug fixes", and
GitHub's generated list folded under **Full changelog**. Run it to preview the page
before tagging. After each update, Defi shows the short names of these
bullets and the fix count in a panel.

Write at most seven bullets, often fewer:

- One bullet per change that lets people do something new, removes a limit they
  hit in normal use, or saves steps in a common task. A new option, a large diff,
  or one more edge case is not enough.
- A fix gets a bullet only when it lost work or blocked a core workflow; other
  fixes stay in the count. Skip docs, tests, CI, and dependency bumps.
- Write `- **Short name.** One sentence of at most 20 words.` Say what now works,
  in the words of the app, without implementation details, PR numbers, or hype.
- End each bullet with the pull requests it covers, such as `<!-- #497 #502 -->`,
  including fixes to that change made before the release: they fix nothing
  users had, so they leave the fix count.

Put any further section, such as `### Configuration changes`, after the bullets.

## Development scripts

`script/dev.sh` is the single entry point: `script/dev.sh` alone lists every
command. Besides its built-ins (`build`, `test`, `run`, `install`, `verify`,
`verify-desktop`, `verify-status`), it runs each script below by name, with
dashes, such as `script/dev.sh with-build`, and each Swift tool in `script/tools`.

| Script | Purpose |
| --- | --- |
| `build_and_run.sh` | Build, sign, install, and launch Defi; `--install-staged` reuses a prepared bundle. |
| `verify.sh` | Local preparation or exclusive desktop verification, with recorded results. |
| `test_desktop.sh` | Stop Defi, run desktop tests with two displays, and restore the app. |
| `with_build.sh` | Run a command with a staged build as the only daemon and a scratch config, then restore the session: `with-build [--wait] [--config FILE] BUNDLE COMMAND...`. The installed app is not replaced. `DEFI_SECOND_DISPLAY=1` adds a virtual display. |
| `desktop_lock.sh` | Reserve the desktop across concurrent and nested commands; `--idle` also waits until nobody uses the Mac. |
| `desktop_session.sh` | Checkpoint and restore session stores under the desktop reservation. |
| `check_signing.sh` | Compare certificates and designated requirements without changing anything. |
| `resolve_signing_identity.sh` | Pick the signing identity for the build script. |
| `setup_release_certificate.sh` | Create the stable local release certificate. |
| `package_release.sh` | Package the signed app as a ZIP and DMG with checksums. |
| `update_homebrew_release.sh` | Open a Cask update PR from a published release checksum. |
| `install.sh` | The end-user install script the README points to; not a `dev.sh` command. |
| `perf_release.sh` | Release performance check: previous release against the candidate, on this Mac. |
| `glitch.sh` | Optional: count visible glitches, focus errors, incoherent states and daemon counters (AX writes, snapshots, parking repairs) per scenario for one or more staged bundles, on this Mac. `script/dev.sh glitch-table` compares runs side by side and judges each against the first, from one trial each, beyond the per-machine noise floors that `glitch-table noise` derives once from A/A runs. `DEFI_GLITCH_CACHE=main:COMMIT` keeps that label's results in `~/Library/Caches/defi-dev/glitch/` and reuses them, so `main` runs once per commit. |
| `script/tools` | Swift tools, built into one `defi-dev` binary: `fluidity-probe` is an optional A/B of two builds per user action on the real display (render cadence inside motion signposts, hitches, daemon CPU, wakeups and AX writes, idle cost), `fluidity-report` tables a run against base trials pooled from every worktree in `~/Library/Caches/defi-dev/bench/`, or against the pool alone when the run has no base build, `perf-report` summarizes a `perf_release.sh` run, `flight-recorder` films your own displays for glitch reports (below). |
| `settings_picture.sh` | Draw a Settings page of this checkout into a PNG, off screen: `settings-picture shortcuts out.png [--dark]`. |
| `film.sh` | Before/after film of the same steps on `--base REV` (default `main`) and on this checkout, with real key presses and TextEdit windows: `film 'key mod-right; sleep 1.5'`. Writes `before-after.mp4` and sheets of frames to `dist/prove/<run>/`. Notifications and permission alerts stay out of the picture. Films the main display only. |
| `prove.sh` | One-command proof that a fix works: `--test DesktopE2ETests/testName` or `--scenario NAME [--kind DEFECT]` on `--base REV` (default `main`) and on this checkout, in one desktop session. Exits 0 only when it fails on base and passes on head; writes `dist/prove/<run>/prove.json` and `summary.md`. Caches products per commit in `~/Library/Caches/defi-dev`. |

### Flight recorder

`script/dev.sh flight-recorder install` starts a recorder at login on your own
Mac; it never ships in Defi.app. It keeps the last 60 seconds of every display
in memory, at a quarter of the resolution and the full refresh rate, and writes
a clip to `~/Library/Logs/Defi/FlightRecorder` at each diagnostics marker: the
60 seconds before `diagnostic-mark`, or 10 seconds around an automatic marker.
Nothing reaches the disk between markers, and the folder keeps at most 500 MB,
deleting the oldest clips first. Each clip folder holds the marker with its
trace, and `clip.txt` gives each video's start in the uptime the trace lines
use. `stop` pauses it until the next login, `start` resumes it, and `uninstall`
removes the agent and keeps the clips.

Install signs the binary with the installed app's certificate and keeps the
identifier of an earlier copy, so macOS asks for Screen Recording once. On a
built-in display during continuous animations, the recorder took about 2 % of
a core and WindowServer one point more, with no measurable loss of smoothness.
It captures at the full rate throughout: switching ScreenCaptureKit's rate takes
50 to 80 ms, longer than the 15 to 20 ms before a motion's first frame.

See [PERFORMANCE.md](PERFORMANCE.md) for performance investigation.
