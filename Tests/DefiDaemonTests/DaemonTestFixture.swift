import DefiConfig
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
@testable import DefiDaemon
@testable import DefiUI

@NavigationActor
func makeTestDaemon(
  in directory: URL,
  configURL: URL? = nil,
  socketName: String = "daemon.sock",
  lockName: String = "daemon.lock",
  topologyStore: WorkspaceTopologyStore? = nil,
  menuBar: MenuBarState,
  platform: MacOSPlatform = MacOSPlatform(),
  workspaceStatePublisher: @escaping @Sendable (Data) -> Void = { _ in },
  desktopSnapshotOverviewUpdater: @escaping @NavigationActor @Sendable (Daemon) -> Void = { _ in }
) throws -> Daemon {
  let resolvedConfigURL = configURL ?? directory.appending(path: "config.toml")
  return try Daemon(
    options: DaemonOptions(arguments: [
      "--config", resolvedConfigURL.path,
      "--socket", directory.appending(path: socketName).path,
    ]),
    menuBar: menuBar,
    platform: platform,
    instanceLockURL: directory.appending(path: lockName),
    topologyStore: topologyStore ?? WorkspaceTopologyStore(url: directory.appending(path: "topology.json")),
    diagnosticsDirectoryURL: directory.appending(path: "Diagnostics", directoryHint: .isDirectory),
    workspaceStatePublisher: workspaceStatePublisher,
    desktopSnapshotOverviewUpdater: desktopSnapshotOverviewUpdater
  )
}

@NavigationActor
func withTestDaemon<T>(
  prefix: String = "defi-test",
  config: String = "",
  flushTopology: Bool = true,
  workspaceStatePublisher: @escaping @Sendable (Data) -> Void = { _ in },
  desktopSnapshotOverviewUpdater: @escaping @NavigationActor @Sendable (Daemon) -> Void = { _ in },
  body: @NavigationActor (Daemon) async throws -> T
) async throws -> T {
  let directory = URL(filePath: "/tmp/\(prefix)-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let configURL = directory.appending(path: "config.toml")
  try config.write(to: configURL, atomically: true, encoding: .utf8)
  let menuBar = await MainActor.run { MenuBarState(accessibilityState: { .denied }, detectConflictingWindowManagers: { [] }) }
  let daemon = try makeTestDaemon(
    in: directory,
    configURL: configURL,
    menuBar: menuBar,
    workspaceStatePublisher: workspaceStatePublisher,
    desktopSnapshotOverviewUpdater: desktopSnapshotOverviewUpdater
  )
  // A late write would recreate the removed directory.
  defer { daemon.diagnostics.flush() }
  defer { if flushTopology { daemon.flushPendingTopologyWrite() } }
  return try await body(daemon)
}

extension Daemon {
  func applySnapshot(
    _ snapshot: DesktopSnapshot,
    nativeFocusWasPending: Bool = false,
    forceFullWindowRefresh: Bool = false,
    forceWindowListRefresh: Bool = false,
    forceApplicationInventoryRefresh: Bool = false,
    targetedWindowRetryRefresh: Bool = false,
    consumePeriodicWindowRefresh: Bool = false
  ) {
    applyDesktopSnapshot(
      snapshot,
      nativeFocusWasPending: nativeFocusWasPending,
      forceFullWindowRefresh: forceFullWindowRefresh,
      forceWindowListRefresh: forceWindowListRefresh,
      forceApplicationInventoryRefresh: forceApplicationInventoryRefresh,
      targetedWindowRetryRefresh: targetedWindowRetryRefresh,
      consumePeriodicWindowRefresh: consumePeriodicWindowRefresh
    )
  }
}
