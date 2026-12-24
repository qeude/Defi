import Foundation
import Testing

import DefiConfig

@testable import DefiDaemon
@testable import DefiUI

private actor ReloadCounter {
  private(set) var value = 0
  private var waiter: (count: Int, continuation: CheckedContinuation<Bool, Never>)?

  func record() {
    value += 1
    resumeWaiterIfReached()
  }

  /// Awaits the watcher's callback; false when it never arrives, so a failure names itself here.
  func waitForReload(_ count: Int, timeout: Duration = .seconds(5)) async -> Bool {
    guard value < count else { return true }
    let deadline = Task {
      // real-time: times out a real file-system event
      try? await Task.sleep(for: timeout)
      self.expireWaiterIfStillWaiting()
    }
    let reached = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
      self.waiter = (count, continuation)
      self.resumeWaiterIfReached()
    }
    deadline.cancel()
    return reached
  }

  private func expireWaiterIfStillWaiting() {
    guard !Task.isCancelled, let waiter = self.waiter else { return }
    self.waiter = nil
    waiter.continuation.resume(returning: false)
  }

  private func resumeWaiterIfReached() {
    guard let waiter, value >= waiter.count else { return }
    self.waiter = nil
    waiter.continuation.resume(returning: true)
  }
}

struct ConfigFileWatcherTests {
  @Test
  func observesFirstConfigCreatedAfterStartup() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appending(path: "defi/config.toml")
    let counter = ReloadCounter()
    let watcher = ConfigFileWatcher(configURL: configURL, debounceInterval: 0.05) {
      Task { await counter.record() }
    }
    defer { watcher.stop() }

    try watcher.start()
    #expect(await counter.waitForReload(1))
    #expect(FileManager.default.fileExists(atPath: configURL.path) == false)
    try Data("[layout]\ngaps = 10\n".utf8).write(to: configURL, options: .atomic)
    #expect(await counter.waitForReload(2))
  }

  @Test
  func observesInPlaceAndAtomicConfigSavesAfterDebouncing() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let configURL = directory.appending(path: "config.toml")
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("[layout]\ngaps = 8\n".utf8).write(to: configURL)

    let counter = ReloadCounter()
    let watcher = ConfigFileWatcher(configURL: configURL, debounceInterval: 0.05) {
      Task { await counter.record() }
    }
    defer { watcher.stop() }
    try watcher.start()
    #expect(await counter.waitForReload(1))

    try Data("[layout]\ngaps = 10\n".utf8).write(to: configURL)
    #expect(await counter.waitForReload(2))
    #expect(await counter.value == 2)

    try Data("[layout]\ngaps = 12\n".utf8).write(to: configURL, options: .atomic)
    #expect(await counter.waitForReload(3))
    watcher.stop()

    #expect(await counter.value == 3)
  }
}
