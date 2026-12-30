import DefiConfig
import DefiModel
import Foundation
import Synchronization
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiUI

/// An event tap that fails to install a set number of times; its retries wait on virtual time.
@NavigationActor
private final class FakeEventTap {
  var failures: Int
  private(set) var attempts = 0
  private(set) var delays: [Duration] = []
  private(set) var suspendedAtInstall: Bool?
  private unowned let daemon: Daemon

  init(failures: Int, daemon: Daemon) {
    self.failures = failures
    self.daemon = daemon
    daemon.restorationInFlight = true
    daemon.windowManagementStarted = true
    daemon.hotKeyRetrySleep = { self.delays.append($0) }
    daemon.startHotKeys = { manager in
      self.attempts += 1
      guard self.attempts > self.failures else { throw HotKeyError.eventTapUnavailable }
      self.suspendedAtInstall = manager.shortcutsSuspended
    }
  }

  func runRetries() async {
    var finished: Task<Void, Never>?
    while let task = daemon.hotKeyRetryTask, task != finished {
      await task.value
      finished = task
    }
  }
}

// The tests share the process-wide keyboard status that Settings shows.
@Suite(.serialized)
struct HotKeyRetryTests {
  @NavigationActor
  private func withTap(
    failures: Int, body: @NavigationActor (Daemon, FakeEventTap) async throws -> Void
  ) async throws {
    try await withTestDaemon(prefix: "defi-tap", flushTopology: false) { daemon in
      try await body(daemon, FakeEventTap(failures: failures, daemon: daemon))
    }
  }

  @Test @NavigationActor
  func failedInstallationIsRetriedUntilTheTapWorks() async throws {
    try await withTap(failures: 2) { daemon, tap in
      let staleModes = Mutex(0)
      await MainActor.run { daemon.overviewInputMode = { _ in staleModes.withLock { $0 += 1 } } }
      daemon.installHotKeys()
      #expect(tap.attempts == 1)
      #expect(daemon.hotKeys == nil)
      daemon.needsDesktopSync = false
      await tap.runRetries()
      #expect(tap.attempts == 3)
      let manager = try #require(daemon.hotKeys)
      // Display reconciliation waits for the tap.
      #expect(daemon.needsDesktopSync)
      await MainActor.run { daemon.overviewInputMode(true) }
      #expect(staleModes.withLock { $0 } == 0)
      #expect(await MainActor.run { DefiSettingsRuntimeStatus.shared.keyboardMessage } == nil)

      daemon.handleDesktopSessionActivity(false)
      daemon.handleDesktopSessionActivity(true)
      #expect(tap.attempts == 3)
      #expect(daemon.hotKeys === manager)
    }
  }

  @Test @NavigationActor
  func retriesAreBoundedAndStartAgainWithTheDesktopSession() async throws {
    try await withTap(failures: .max) { daemon, tap in
      daemon.installHotKeys()
      await tap.runRetries()
      #expect(tap.attempts == 4)
      #expect(tap.delays == [.seconds(1), .seconds(3), .seconds(10)])

      daemon.handleDesktopSessionActivity(false)
      daemon.handleDesktopSessionActivity(true)
      #expect(tap.attempts == 5)
      daemon.handleDesktopSessionActivity(false)
      await tap.runRetries()
      #expect(tap.attempts == 5)

      tap.failures = 0
      daemon.handleDesktopSessionActivity(true)
      #expect(tap.attempts == 6)
      #expect(daemon.hotKeys != nil)
    }
  }

  @Test @NavigationActor
  func configurationReloadSupersedesAPendingRetry() async throws {
    try await withTap(failures: 1) { daemon, tap in
      daemon.hotKeyRetrySleep = { [unowned daemon] _ in await daemon.configReloadTask?.value }
      daemon.installHotKeys()
      try "[input]\nfocus_follows_mouse = true\n".write(to: daemon.configURL, atomically: true, encoding: .utf8)
      daemon.reloadConfiguration()
      await daemon.configReloadTask?.value
      #expect(tap.attempts == 2)
      let manager = try #require(daemon.hotKeys)
      await tap.runRetries()
      #expect(tap.attempts == 2)
      #expect(daemon.hotKeys === manager)
    }
  }

  @Test @NavigationActor
  func `A new swipe speed or wheel setting reaches the event tap`() async throws {
    try await withTap(failures: 0) { daemon, tap in
      daemon.installHotKeys()
      try "[input]\nscroll_gesture_speed = 2\n".write(to: daemon.configURL, atomically: true, encoding: .utf8)
      daemon.reloadConfiguration()
      await daemon.configReloadTask?.value
      #expect(tap.attempts == 2)
      var toml = "[input]\nscroll_gesture_speed = 2\n"
      for (attempts, line) in zip(3..., ["wheel_notches = 3", "wheel_smooth = true", "wheel_speed = 2"]) {
        toml += "scroll_gesture_\(line)\n"
        try toml.write(to: daemon.configURL, atomically: true, encoding: .utf8)
        daemon.reloadConfiguration()
        await daemon.configReloadTask?.value
        #expect(tap.attempts == attempts)
      }
    }
  }

  @Test @NavigationActor
  func `A shortcut saved in Settings waits for the watcher, as its keys are still held`() async throws {
    try await withTap(failures: 0) { daemon, tap in
      daemon.installHotKeys()
      let toml = "[keys]\nctrl-alt-j = \"focus-column left\"\n"
      try toml.write(to: daemon.configURL, atomically: true, encoding: .utf8)
      daemon.reloadAfterSettingsSave(try Config.decode(Data(toml.utf8)), buttonIsDown: false)
      #expect(daemon.configReloadTask == nil)
      daemon.reloadConfiguration()
      await daemon.configReloadTask?.value
      #expect(tap.attempts == 2)
    }
  }

  @Test @NavigationActor
  func retryDuringOnboardingKeepsShortcutsSuspended() async throws {
    try await withTap(failures: 1) { daemon, tap in
      daemon.installHotKeys()
      daemon.setOnboardingVisible(true)
      await tap.runRetries()
      #expect(tap.attempts == 2)
      #expect(tap.suspendedAtInstall == true)
      daemon.setOnboardingVisible(false)
      #expect(daemon.hotKeys?.shortcutsSuspended == false)
    }
  }

  @Test @NavigationActor
  func shutdownStopsRetries() async throws {
    try await withTap(failures: .max) { daemon, tap in
      daemon.installHotKeys()
      daemon.shouldShutdown = true
      await tap.runRetries()
      #expect(tap.attempts == 1)
    }
  }

  @Test @NavigationActor
  func invalidBindingsAreNotRetried() async throws {
    try await withTap(failures: 0) { daemon, tap in
      daemon.config = Config(keys: ["unknown-no-such-key": "focus-column right"])
      let start = daemon.startHotKeys
      daemon.startHotKeys = { manager in
        try start(manager)
        // A newer generation keeps the binding error alert off the desktop.
        daemon.hotKeyGeneration.withLock { $0 &+= 1 }
      }
      daemon.installHotKeys()
      #expect(daemon.hotKeys?.bindingError != nil)
      #expect(daemon.hotKeyRetryTask == nil)
      #expect(tap.attempts == 1)
    }
  }
}
