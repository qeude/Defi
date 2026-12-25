import ApplicationServices
import CoreGraphics
import DefiConfig
import DefiModel
import Foundation
@testable import DefiMacOS

func onNavigationActor<T>(_ operation: @NavigationActor () throws -> T) rethrows -> T {
  try NavigationActor.shared.queue.sync {
    try NavigationActor.assumeIsolated(operation)
  }
}

func makeTestPlatform(frameCoordinator: AXFrameCoordinator? = nil) -> MacOSPlatform {
  onNavigationActor {
    let platform = frameCoordinator.map { MacOSPlatform(frameCoordinator: $0) } ?? MacOSPlatform()
    // Read from the process-wide overlay otherwise, which tests running alongside set in motion.
    platform.snapshotEngine.overlayMoving = { false }
    return platform
  }
}

func makeTestEngine(frameCoordinator: AXFrameCoordinator = AXFrameCoordinator()) -> SnapshotEngine {
  let engine = SnapshotEngine(frameCoordinator: frameCoordinator, userInputTracker: UserInputTracker())
  engine.overlayMoving = { false }
  return engine
}

func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  return try body(directory)
}

extension SnapshotEngine {
  func testDiscoverWindows(
    monitors: [MonitorSnapshot] = [],
    config: Config = Config(),
    incrementalProcessIDs: Set<pid_t>? = nil,
    forceWindowListRefresh: Bool = false,
    forceWindowListRefreshProcessIDs: Set<pid_t> = [],
    forceApplicationInventoryRefresh: Bool = false,
    capturedTopologyRequiresFullSnapshot: Bool = false,
    topologyProcessIDs: Set<pid_t> = [],
    createdElements: [pid_t: [AXUIElement]] = [:],
    preparedWindowAttributes: [WindowID: AXWindowAttributes] = [:],
    preparedTransientOwnerWindowIDs: [WindowID: WindowID] = [:],
    preparedApplicationWindows: [pid_t: PreparedAXApplicationWindows] = [:],
    explicitlyDestroyedWindowIDs: Set<WindowID> = [],
    frameRefreshWindowIDs: Set<WindowID>? = nil,
    shouldReadProcess: (pid_t) -> Bool = { _ in true },
    publicCGWindows: () -> [CGWindowRecord]? = { [] }
  ) -> SnapshotWindowDiscoveryResult {
    self.unresponsiveProcessIDs = []
    return discoverSnapshotWindows(
      monitors: monitors,
      config: config,
      incrementalProcessIDs: incrementalProcessIDs,
      forceWindowListRefresh: forceWindowListRefresh,
      forceWindowListRefreshProcessIDs: forceWindowListRefreshProcessIDs,
      forceApplicationInventoryRefresh: forceApplicationInventoryRefresh,
      capturedTopologyRequiresFullSnapshot: capturedTopologyRequiresFullSnapshot,
      topologyProcessIDs: topologyProcessIDs,
      createdElements: createdElements,
      preparedWindowAttributes: preparedWindowAttributes,
      preparedTransientOwnerWindowIDs: preparedTransientOwnerWindowIDs,
      preparedApplicationWindows: preparedApplicationWindows,
      explicitlyDestroyedWindowIDs: explicitlyDestroyedWindowIDs,
      frameRefreshWindowIDs: frameRefreshWindowIDs,
      shouldReadProcess: shouldReadProcess,
      publicCGWindows: publicCGWindows
    )
  }

  func primeCachedWindows(
    processIDs pids: Set<pid_t>,
    appID: (pid_t) -> String = { "app-\($0)" },
    windows: [Window] = [],
    elementsByID: [WindowID: AXUIElement] = [:],
    applicationWindows: [pid_t: [AXUIElement]]? = nil,
    enhancedUI: Bool = false,
    hasCompletedSnapshot: Bool = true
  ) {
    applications = Dictionary(uniqueKeysWithValues: pids.map { ($0, AXUIElementCreateApplication(-$0)) })
    self.applicationIDsByProcess = Dictionary(uniqueKeysWithValues: pids.map { ($0, appID($0)) })
    self.enhancedUIByProcess = Dictionary(uniqueKeysWithValues: pids.map { ($0, enhancedUI) })
    self.lastApplicationWindowElements = applicationWindows ?? Dictionary(uniqueKeysWithValues: pids.map { ($0, []) })
    self.hasCompletedWindowSnapshot = hasCompletedSnapshot
    if !windows.isEmpty {
      self.lastSnapshotWindows = windows
      elements = elementsByID
      processIDs = Dictionary(uniqueKeysWithValues: windows.compactMap { window in window.processID.map { (window.id, $0) } })
    }
  }

  func applyDiscoveryResult(_ result: SnapshotWindowDiscoveryResult) {
    elements = result.nextElements
    processIDs = result.nextProcessIDs
    self.lastSnapshotWindows = result.windows
    self.lastApplicationWindowElements = result.applicationWindows
    self.retainedWindowIDs = result.nextRetainedWindowIDs
  }
}

extension AsyncPositionWrite {
  static func test(
    element: AXUIElement? = nil,
    application: AXUIElement? = nil,
    processID: pid_t = 42,
    fromPoint: CGPoint = .zero,
    point: CGPoint = CGPoint(x: 100, y: 0),
    fromSize: CGSize = CGSize(width: 800, height: 600),
    size: CGSize = CGSize(width: 800, height: 600),
    positionChanged: Bool = true,
    sizeChanged: Bool = false,
    synchronousSizeWriteSucceeded: Bool = true,
    enhancedUIWasEnabled: Bool = false,
    timeoutSeconds: Float = 0.05,
    isParked: Bool = false,
    requiresVerifiedOffscreenWrite: Bool = false,
    binding: BorderGeometryReadTarget? = nil
  ) -> AsyncPositionWrite {
    let app = application ?? AXUIElementCreateApplication(-processID)
    return AsyncPositionWrite(
      element: element ?? app,
      application: app,
      processID: processID,
      fromPoint: fromPoint,
      point: point,
      fromSize: fromSize,
      size: size,
      positionChanged: positionChanged,
      sizeChanged: sizeChanged,
      synchronousSizeWriteSucceeded: synchronousSizeWriteSucceeded,
      enhancedUIWasEnabled: enhancedUIWasEnabled,
      timeoutSeconds: timeoutSeconds,
      isParked: isParked,
      requiresVerifiedOffscreenWrite: requiresVerifiedOffscreenWrite,
      binding: binding
    )
  }
}

extension QueuedPositionFrame {
  static func test(
    generation: UInt64 = 1,
    source: String = "test",
    writes: [WindowID: AsyncPositionWrite],
    monitorFrames: [Rect] = [],
    stagesVisibleBeforeParking: Bool = false,
    successfulWrite: (@Sendable (WindowID, TimeInterval) -> Void)? = nil,
    completion: (@Sendable (FrameWriteCompletion) -> Void)? = nil,
    cursorWarpAfterWindowCommit: (@Sendable (WindowID, UInt64) -> Void)? = nil
  ) -> QueuedPositionFrame {
    QueuedPositionFrame(
      generation: generation,
      source: source,
      writes: writes,
      monitorFrames: monitorFrames,
      stagesVisibleBeforeParking: stagesVisibleBeforeParking,
      successfulWrite: successfulWrite,
      completion: completion,
      cursorWarpAfterWindowCommit: cursorWarpAfterWindowCommit
    )
  }
}

extension CGWindowRecord {
  static func test(
    id: CGWindowID,
    processID: pid_t = 42,
    ownerName: String = "",
    layer: Int = 0,
    title: String = "",
    frame: Rect = Rect(x: 0, y: 0, width: 800, height: 600),
    isOnscreen: Bool = true,
    memoryUsage: Int? = nil,
    alpha: Double = 1
  ) -> CGWindowRecord {
    CGWindowRecord(
      id: id,
      processID: processID,
      ownerName: ownerName,
      layer: layer,
      title: title,
      frame: frame,
      isOnscreen: isOnscreen,
      memoryUsage: memoryUsage,
      alpha: alpha
    )
  }
}
