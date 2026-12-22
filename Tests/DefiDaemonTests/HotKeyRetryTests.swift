import DefiModel
import Foundation
import Synchronization
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiUI

/// An event tap that fails to install a set number of times, and the virtual clock its retries wait on.
@NavigationActor
private final class FakeEventTap {
  var failures: Int
  private(set) var attempts = 0
  private(set) var suspendedAtInstall: Bool?
  private var now = Duration.zero
  private var timers: [(id: Int, at: Duration, body: @NavigationActor @Sendable () -> Void)] = []
  private var scheduled = 0

  init(failures: Int, daemon: Daemon) {
    self.failures = failures
    daemon.restorationInFlight = true
    daemon.windowManagementStarted = true
    daemon.startHotKeys = { manager in
      self.attempts += 1
      guard self.attempts > self.failures else { throw HotKeyError.eventTapUnavailable }
      self.suspendedAtInstall = manager.shortcutsSuspended
    }
    daemon.scheduleHotKeyRetry = { delay, body in
      self.scheduled += 1
      let id = self.scheduled
      self.timers.append((id, self.now + delay, body))
      return { self.timers.removeAll { $0.id == id } }
    }
  }

  func advance(_ duration: Duration = .seconds(3600)) {
    let target = now + duration
    while let next = timers.indices.min(by: { timers[$0].at < timers[$1].at }), timers[next].at <= target {
      let timer = timers.remove(at: next)
      now = timer.at
      timer.body()
    }
    now = target
  }
}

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
      #expect(await MainActor.run { DefiSettingsRuntimeStatus.shared.keyboardMessage } != nil)

      tap.advance(.milliseconds(500))
      #expect(tap.attempts == 1)
      daemon.needsDesktopSync = false
      tap.advance()
      #expect(tap.attempts == 3)
      let manager = try #require(daemon.hotKeys)
      // Display reconciliation waits for the tap.
      #expect(daemon.needsDesktopSync)
      await MainActor.run { daemon.overviewInputMode(true) }
      #expect(staleModes.withLock { $0 } == 0)
      #expect(await MainActor.run { DefiSettingsRuntimeStatus.shared.keyboardMessage } == nil)

      tap.advance()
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
      tap.advance()
      #expect(tap.attempts == 4)

      daemon.handleDesktopSessionActivity(false)
      daemon.handleDesktopSessionActivity(true)
      #expect(tap.attempts == 5)
      daemon.handleDesktopSessionActivity(false)
      tap.advance()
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
      daemon.installHotKeys()
      try "[input]\nfocus_follows_mouse = true\n".write(to: daemon.configURL, atomically: true, encoding: .utf8)
      daemon.reloadConfiguration()
      await daemon.configReloadTask?.value
      #expect(tap.attempts == 2)
      let manager = try #require(daemon.hotKeys)
      tap.advance()
      #expect(tap.attempts == 2)
      #expect(daemon.hotKeys === manager)
    }
  }

  @Test @NavigationActor
  func onboardingSupersedesAPendingRetryWithShortcutsSuspended() async throws {
    try await withTap(failures: 1) { daemon, tap in
      daemon.installHotKeys()
      daemon.setOnboardingVisible(true)
      tap.advance()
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
      tap.advance()
      #expect(tap.attempts == 1)
    }
  }
}
