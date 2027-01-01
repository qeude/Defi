import ApplicationServices
import CoreGraphics
import DefiConfig
import DefiCore
import DefiIPC
import DefiModel
import Foundation
import os
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiRuntime
@testable import DefiUI

extension Rect {
  var maxX: Double { x + width }
  var maxY: Double { y + height }
  var midX: Double { x + width / 2 }
  var midY: Double { y + height / 2 }
}

struct SimulatedWindow: Sendable {
  let id: WindowID
  var appID: String
  var processID: pid_t
  var title: String
  var frame: Rect
  var minimumSize: CGSize?
  var maximumSize: CGSize?
  /// Enforced without being declared, as Finder's is.
  var enforcedMinimumWidth: Double?
  var refusesClose: Bool
  var isHidden: Bool = false
  /// Where macOS puts the window instead of the frame asked for.
  var placement: (@Sendable (Rect) -> Rect)?
  /// Off for an app that enforces a size its window metadata does not declare.
  var declaresSizeLimits = true
  var transientOwnerID: WindowID?

  func clamped(_ requested: Rect) -> Rect {
    var width = requested.width
    var height = requested.height
    if let minSize = minimumSize {
      width = max(width, Double(minSize.width))
      height = max(height, Double(minSize.height))
    }
    if let maxSize = maximumSize {
      width = min(width, Double(maxSize.width))
      height = min(height, Double(maxSize.height))
    }
    width = max(width, enforcedMinimumWidth ?? 0)
    let frame = Rect(x: requested.x, y: requested.y, width: width, height: height)
    return placement?(frame) ?? frame
  }

  func asModelWindow(monitorID: MonitorID) -> Window {
    let minimumSize = declaresSizeLimits ? minimumSize : nil
    let maximumSize = declaresSizeLimits ? maximumSize : nil
    return Window(
      id: id,
      appID: appID,
      title: title,
      frame: frame,
      processID: processID,
      transientOwnerID: transientOwnerID,
      monitorID: monitorID,
      minimumTiledWidth: minimumSize.map { Double($0.width) },
      maximumTiledWidth: maximumSize.map { Double($0.width) },
      maximumTiledHeight: maximumSize.map { Double($0.height) },
      minimumTiledHeight: minimumSize.map { Double($0.height) }
    )
  }
}

struct SimulatedFrameWrite: Equatable, Sendable {
  let windowID: WindowID
  let requested: Rect
  let actual: Rect
  let hidden: Bool
  let positionsOnly: Bool
  let source: String
}

struct SimulatedDragResult {
  let heldColumns: [[WindowID]]
  let previewTarget: MouseDropTarget?
  let previewedFrames: [WindowID: Rect]?
  let rejectedFrame: Rect?
}

/// Deterministic in-process macOS desktop for testing the full `Daemon` (IPC commands,
/// runtime reducer, layout, parking, focus, drag preview, scroll pan, overview) in
/// milliseconds without touching Accessibility, WindowServer, or AppKit windows.
@NavigationActor
final class SimulatedDesktop: SimulatedPlatformBackend {
  let directory: URL
  let configURL: URL
  let socketURL: URL
  let lockURL: URL
  let topologyStore: WorkspaceTopologyStore
  private let menuBar: MenuBarState
  var daemon: Daemon
  var monitors: [MonitorSnapshot]
  var windows: [WindowID: SimulatedWindow] = [:]
  var windowOrder: [WindowID] = []
  /// Minimized windows and those of hidden apps: alive, but left out of discovery.
  var hiddenWindowIDs: Set<WindowID> = []
  var focusedWindowID: WindowID?
  var nativeFullscreenWindowIDs: Set<WindowID> = []
  var offScreenWindowIDs: Set<WindowID> = []
  /// Those whose fullscreen Space is showing.
  var activeNativeFullscreenWindowIDs: Set<WindowID> = []

  var writes: [SimulatedFrameWrite] = []
  var applyLog: [(animated: Bool, source: String, changedCount: Int)] = []
  var focusRequests: [(windowID: WindowID, requestID: NativeFocusRequestID)] = []
  var cursorWarps: [Rect] = []
  var quitRequests: [pid_t] = []
  var defersFocus = false
  var widthRequests: [(windowID: WindowID, width: Double)] = []
  var pendingWidthAnswers: [@NavigationActor () -> Void] = []
  var pendingFocusCompletions: [(
    windowID: WindowID,
    requestID: NativeFocusRequestID,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
  )] = []

  var previews: [(frames: [WindowID: Rect], heldWindowID: WindowID, rejectedFrame: Rect?, hint: Rect?)] = []
  private var activeDetentLanding: (@Sendable (Double) -> Int?)?
  private var lastDetentLanding: Int?
  var scrollPanHapticLandings: [Int] = []
  enum ScrollPanEnding { case released, cut }
  var scrollPanEndings: [ScrollPanEnding] = []

  private var nextWindowRawID: UInt64 = 100
  private var nextProcessID: pid_t = 1_000
  private var nextFocusRequestRawID: UInt64 = 1
  private var nextGestureID: UInt64 = 1
  private var clock: TimeInterval = ProcessInfo.processInfo.systemUptime

  init(
    config: String = "",
    monitors: [MonitorSnapshot] = [
      MonitorSnapshot(
        id: MonitorID(rawValue: 1),
        frame: Rect(x: 0, y: 25, width: 1_440, height: 875),
        physicalFrame: Rect(x: 0, y: 0, width: 1_440, height: 900),
        name: "Built-in"
      )
    ],
    menuBar: MenuBarState,
    platform: MacOSPlatform = MacOSPlatform()
  ) throws {
    self.directory = URL(filePath: "/tmp/defi-sim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    self.configURL = directory.appending(path: "config.toml")
    self.socketURL = directory.appending(path: "daemon.sock")
    self.lockURL = directory.appending(path: "daemon.lock")
    self.topologyStore = WorkspaceTopologyStore(url: directory.appending(path: "topology.json"))
    self.menuBar = menuBar
    let fullConfig = config.contains("[animation]") ? config : config + "\n[animation]\nenabled = false\n"
    try fullConfig.write(to: configURL, atomically: true, encoding: .utf8)
    self.monitors = monitors
    self.daemon = try makeTestDaemon(
      in: directory, configURL: configURL, topologyStore: topologyStore, menuBar: menuBar, platform: platform
    )
    daemon.platform.simulatedBackend = self
    daemon.restorationInFlight = false
    daemon.windowManagementStarted = true
    daemon.latestMonitors = monitors
    daemon.activeMonitorID = monitors.first?.id
    for monitor in monitors {
      daemon.state.attachMonitor(monitor.id)
    }
    sync()
  }

  func updateConfig(_ toml: String) throws {
    let fullConfig = toml.contains("[animation]") ? toml : toml + "\n[animation]\nenabled = false\n"
    try fullConfig.write(to: configURL, atomically: true, encoding: .utf8)
  }

  func reloadConfig() async {
    daemon.reloadConfiguration()
    await daemon.configReloadTask?.value
    sync()
  }

  private var restartCount = 0

  /// Simulates `defi service restart`: flushes persisted topology, drops the old daemon,
  /// boots a fresh `Daemon` against the same store/config, and reconciles live windows.
  func restart() throws {
    daemon.flushPendingTopologyWrite()
    daemon.diagnostics.flush()
    daemon.platform.simulatedBackend = nil
    restartCount += 1
    let next = try makeTestDaemon(
      in: directory, configURL: configURL,
      socketName: "r\(restartCount).sock", lockName: "r\(restartCount).lock",
      topologyStore: topologyStore, menuBar: menuBar
    )
    next.platform.simulatedBackend = self
    next.restorationInFlight = false
    next.windowManagementStarted = true
    next.latestMonitors = monitors
    for monitor in monitors {
      next.state.attachMonitor(monitor.id)
    }
    daemon = next
    sync()
  }

  static func make(
    config: String = "",
    monitors: [MonitorSnapshot] = [
      MonitorSnapshot(
        id: MonitorID(rawValue: 1),
        frame: Rect(x: 0, y: 25, width: 1_440, height: 875),
        physicalFrame: Rect(x: 0, y: 0, width: 1_440, height: 900),
        name: "Built-in"
      )
    ],
    platform: MacOSPlatform = MacOSPlatform()
  ) async throws -> SimulatedDesktop {
    let menuBar = await MainActor.run { MenuBarState(accessibilityState: { .granted }, detectConflictingWindowManagers: { [] }) }
    return try SimulatedDesktop(config: config, monitors: monitors, menuBar: menuBar, platform: platform)
  }

  func cleanup() {
    daemon.flushPendingTopologyWrite()
    daemon.diagnostics.flush()
    daemon.platform.simulatedBackend = nil
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: SimulatedPlatformBackend

  func applyFrames(
    _ assignments: [FrameAssignment],
    hiddenWindowIDs: Set<WindowID>,
    skippedWindowIDs: Set<WindowID>,
    positionsOnly: Bool,
    animated: Bool,
    source: String
  ) -> [WindowID: Rect] {
    let eligible = assignments.filter { !skippedWindowIDs.contains($0.windowID) }
    var accepted: [WindowID: Rect] = [:]
    var changedCount = 0
    for assignment in eligible {
      guard var window = windows[assignment.windowID] else { continue }
      let requested = positionsOnly
        ? Rect(x: assignment.frame.x, y: assignment.frame.y, width: window.frame.width, height: window.frame.height)
        : assignment.frame
      let actual = window.clamped(requested)
      let hidden = hiddenWindowIDs.contains(assignment.windowID)
      let changed = window.frame != actual || window.isHidden != hidden
      if changed {
        changedCount += 1
        writes.append(SimulatedFrameWrite(
          windowID: assignment.windowID,
          requested: requested,
          actual: actual,
          hidden: hidden,
          positionsOnly: positionsOnly,
          source: source
        ))
        window.frame = actual
        window.isHidden = hidden
        windows[assignment.windowID] = window
      }
      accepted[assignment.windowID] = actual
    }
    if !eligible.isEmpty {
      applyLog.append((animated: animated, source: source, changedCount: changedCount))
    }
    return accepted
  }

  func focusWindow(
    _ windowID: WindowID,
    completion: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
  ) -> NativeFocusRequestID {
    let requestID = NativeFocusRequestID(rawValue: nextFocusRequestRawID)
    nextFocusRequestRawID &+= 1
    focusRequests.append((windowID, requestID))
    if defersFocus {
      pendingFocusCompletions.append((windowID, requestID, completion))
    } else if windows[windowID] != nil {
      focusedWindowID = windowID
      completion?(.completed)
    } else {
      completion?(.failed)
    }
    return requestID
  }

  func resolvePendingFocus(at index: Int = 0, result: NativeFocusResult = .completed) {
    let entry = pendingFocusCompletions.remove(at: index)
    if result == .completed, windows[entry.windowID] != nil {
      focusedWindowID = entry.windowID
    }
    entry.completion?(result)
  }

  func cancelFocus(_ requestID: NativeFocusRequestID) -> Bool {
    guard let index = pendingFocusCompletions.firstIndex(where: { $0.requestID == requestID }) else {
      return false
    }
    let entry = pendingFocusCompletions.remove(at: index)
    entry.completion?(.cancelled)
    return true
  }

  func warpCursor(toCenterOf frame: Rect) {
    cursorWarps.append(frame)
  }

  func pressCloseButton(_ windowID: WindowID) -> Bool {
    guard let window = windows[windowID] else { return false }
    if !window.refusesClose {
      windows.removeValue(forKey: windowID)
      windowOrder.removeAll { $0 == windowID }
      if focusedWindowID == windowID {
        focusedWindowID = windowOrder.last
      }
    }
    return true
  }

  func quitApplication(_ processID: pid_t) -> Bool {
    quitRequests.append(processID)
    for window in windows.values where window.processID == processID { _ = pressCloseButton(window.id) }
    return true
  }

  func askWidth(
    _ width: Double, for windowID: WindowID,
    completion: @escaping @NavigationActor @Sendable (Rect?) -> Void
  ) {
    widthRequests.append((windowID, width))
    pendingWidthAnswers.append { [self] in
      guard var window = windows[windowID] else { return completion(nil) }
      window.frame = window.clamped(Rect(x: window.frame.x, y: window.frame.y, width: width, height: window.frame.height))
      windows[windowID] = window
      completion(window.frame)
    }
  }

  /// The asked apps answer: each takes the width it accepts now.
  func answerWidthRequests() {
    let answers = pendingWidthAnswers
    pendingWidthAnswers.removeAll()
    for answer in answers { answer() }
    sync()
  }

  func windowServerFrame(_ windowID: WindowID) -> Rect? {
    windows[windowID]?.frame
  }

  func isWindowOnScreen(_ windowID: WindowID) -> Bool { !offScreenWindowIDs.contains(windowID) }

  func presentWindowProxyPreview(
    _ frames: [WindowID: Rect],
    heldWindowID: WindowID,
    rejectedFrame: Rect?,
    hint: Rect?
  ) {
    previews.append((frames, heldWindowID, rejectedFrame, hint))
  }

  func endWindowProxyPreview() {}

  func beginScrollPanDetents(_ id: UInt64, landing: @escaping @Sendable (Double) -> Int?) {
    activeDetentLanding = landing
    lastDetentLanding = landing(0)
  }

  func endScrollPan() {
    activeDetentLanding = nil
    lastDetentLanding = nil
    scrollPanEndings.append(.released)
  }

  func cancelScrollPan() {
    activeDetentLanding = nil
    lastDetentLanding = nil
    scrollPanEndings.append(.cut)
  }

  // MARK: Desktop operations

  @discardableResult
  func openWindow(
    appID: String? = nil,
    title: String? = nil,
    frame: Rect? = nil,
    minimumHeight: Double? = nil,
    minimumWidth: Double? = nil,
    maximumWidth: Double? = nil,
    maximumHeight: Double? = nil,
    refusesClose: Bool = false,
    on monitorID: MonitorID? = nil,
    focus: Bool = true,
    processID: pid_t? = nil
  ) -> WindowID {
    let id = WindowID(rawValue: nextWindowRawID)
    nextWindowRawID &+= 1
    let pid = processID ?? nextProcessID
    if processID == nil { nextProcessID += 1 }
    let targetMonitor = monitors.first { $0.id == (monitorID ?? daemon.activeMonitorID) } ?? monitors[0]
    let minSize: CGSize? = (minimumWidth != nil || minimumHeight != nil)
      ? CGSize(width: minimumWidth ?? 0, height: minimumHeight ?? 0) : nil
    let maxSize: CGSize? = (maximumWidth != nil || maximumHeight != nil)
      ? CGSize(width: maximumWidth ?? .greatestFiniteMagnitude, height: maximumHeight ?? .greatestFiniteMagnitude) : nil
    let defaultFrame = Rect(
      x: targetMonitor.frame.x + 40,
      y: targetMonitor.frame.y + 40,
      width: max(minimumWidth ?? 0, min(600, targetMonitor.frame.width * 0.4)),
      height: max(minimumHeight ?? 0, targetMonitor.frame.height)
    )
    let window = SimulatedWindow(
      id: id,
      appID: appID ?? "com.defi.sim.app-\(id.rawValue)",
      processID: pid,
      title: title ?? "Window \(id.rawValue)",
      frame: frame ?? defaultFrame,
      minimumSize: minSize,
      maximumSize: maxSize,
      refusesClose: refusesClose
    )
    windows[id] = window
    windowOrder.append(id)
    if focus { focusedWindowID = id }
    sync(nativeFocusChanged: focus)
    return id
  }

  func closeWindow(_ id: WindowID) {
    windows.removeValue(forKey: id)
    windowOrder.removeAll { $0 == id }
    if focusedWindowID == id {
      focusedWindowID = windowOrder.last
    }
    sync(nativeFocusChanged: true)
  }

  /// Command-M on a window, or Command-H on the app owning it.
  func hide(_ ids: WindowID...) {
    hiddenWindowIDs.formUnion(ids)
    if let focusedWindowID, ids.contains(focusedWindowID) {
      self.focusedWindowID = windowOrder.last { !hiddenWindowIDs.contains($0) }
    }
    sync(nativeFocusChanged: true)
  }

  /// Brings hidden windows back from the Dock; macOS focuses `focus`.
  func unhide(_ ids: WindowID..., focus: WindowID) {
    hiddenWindowIDs.subtract(ids)
    focusedWindowID = focus
    sync(nativeFocusChanged: true)
  }

  @discardableResult
  func send(_ command: String, monitorIndex: Int? = nil) -> CommandResponse {
    clock = ProcessInfo.processInfo.systemUptime
    let response = daemon.handle(command, monitorIndex: monitorIndex, receivedAt: clock)
    sync()
    return response
  }

  @discardableResult
  func run(_ command: String, monitorIndex: Int? = nil) throws -> String {
    let response = send(command, monitorIndex: monitorIndex)
    #expect(response.ok, "Command '\(command)' failed: \(response.message)")
    return response.message
  }

  func sync(
    nativeFocusChanged: Bool = false,
    externallyChangedFrames: [WindowID: Rect] = [:],
    targetMismatches: [FrameMismatch] = [],
    leftMouseButtonDown: Bool = false,
    mouseResizeGestureObserved: Bool = false,
    mouseFocusIntentWindowID: WindowID? = nil
  ) {
    clock = ProcessInfo.processInfo.systemUptime
    let modelWindows = windowOrder.compactMap { id -> Window? in
      guard let sim = windows[id], !hiddenWindowIDs.contains(id) else { return nil }
      let ownerMonitor = daemon.state.monitorID(containing: id)
        ?? monitorContaining(sim.frame)
        ?? monitors[0].id
      return sim.asModelWindow(monitorID: ownerMonitor)
    }
    daemon.applySnapshot(
      DesktopSnapshot(
        monitors: monitors,
        windows: modelWindows,
        nativeFullscreenWindowIDs: nativeFullscreenWindowIDs,
        focusedWindowID: focusedWindowID,
        nativeFocusChanged: nativeFocusChanged,
        latestUserInputTimestamp: daemon.platform.userInputTracker.latestEventTimestamp,
        latestSwitchInputTimestamp: daemon.platform.userInputTracker.snapshot.latestSwitchInput,
        externallyChangedFrames: externallyChangedFrames,
        leftMouseButtonDown: leftMouseButtonDown,
        mouseResizeGestureObserved: mouseResizeGestureObserved,
        mouseFocusIntentWindowID: mouseFocusIntentWindowID,
        keyboardFocusIntentTimestamp: nativeFocusChanged ? clock : nil,
        targetMismatches: targetMismatches,
        hiddenWindowIDs: hiddenWindowIDs.intersection(windows.keys)
      ),
      nativeFocusWasPending: nativeFocusChanged
    )
  }

  /// A snapshot of what macOS reports natively, with the input and activation the tracker holds.
  /// `focusPending`: macOS announced a focus change that no window answers for yet.
  func syncNative(focused: WindowID?, removing removed: Set<WindowID> = [], focusPending: Bool = false,
    leftMouseButtonDown: Bool = false, inputAfterRemoval: Bool = false, focusEvent: Bool = true, pressedDock: Bool = false, desktopHidden: Bool = false,
    beforeApplying: () -> Void = {}) {
    for id in removed { windows[id] = nil }
    windowOrder.removeAll(where: removed.contains)
    nativeFullscreenWindowIDs.subtract(removed)
    focusedWindowID = focused
    let focusWasPending = focusPending || daemon.platform.nativeFocusEventPending
    daemon.platform.nativeFocusEventPending = focusPending
    let input = daemon.platform.userInputTracker.snapshot
    let frontmost = focused.flatMap { windows[$0]?.processID }
    daemon.platform.presentationStatus.frontmostProcessID = frontmost
    let activation = input.applicationActivation.flatMap { $0.processID == frontmost ? $0 : nil }
    var mouseWindowID: WindowID?
    if case .mouse(let id) = input.latestFocusIntent?.source { mouseWindowID = id }
    let snapshot = DesktopSnapshot(
      monitors: monitors,
      windows: desktopHidden ? [] : windowOrder.filter { !hiddenWindowIDs.contains($0) }.compactMap { id in
        windows[id]?.asModelWindow(monitorID: daemon.state.monitorID(containing: id) ?? monitors[0].id)
      },
      nativeFullscreenWindowIDs: nativeFullscreenWindowIDs,
      activeNativeFullscreenWindowIDs: activeNativeFullscreenWindowIDs,
      focusedWindowID: focused,
      nativeFocusChanged: focusEvent || activation != nil,
      nativeFocusIsApplicationActivation: activation != nil,
      applicationActivationTimestamp: activation?.timestamp,
      removedWindowIDs: removed,
      explicitlyDestroyedWindowIDs: removed,
      latestUserInputTimestamp: input.latestEventTimestamp,
      latestSwitchInputTimestamp: input.latestSwitchInput,
      userInputAfterWindowTopology: inputAfterRemoval,
      leftMouseButtonDown: leftMouseButtonDown,
      mouseFocusIntentWindowID: mouseWindowID,
      mouseFocusIntentTimestamp: mouseWindowID == nil ? nil : input.latestFocusIntent?.timestamp,
      mousePressedDock: pressedDock,
      keyboardFocusIntentTimestamp: input.latestFocusIntent?.source == .keyboard ? input.latestFocusIntent?.timestamp : nil,
      pendingWindowIDs: desktopHidden ? Set(windows.keys) : [],
      hiddenWindowIDs: hiddenWindowIDs.intersection(windows.keys),
      frontmostProcessID: frontmost
    )
    beforeApplying()
    daemon.applySnapshot(snapshot, nativeFocusWasPending: focusWasPending)
  }

  /// Drags `windowID` to `pointer`, checking preview state while held, then releases.
  func drag(_ windowID: WindowID, to pointer: CGPoint, workspaceID: String) -> SimulatedDragResult {
    previews.removeAll()
    daemon.activelyResizedWindowID = windowID
    daemon.presentMouseDropPreview(windowID, pointer: (Double(pointer.x), Double(pointer.y)), force: true)
    let heldColumns = columns(of: workspaceID)
    let previewTarget = daemon.proxyPreviewTarget
    let lastPreview = previews.last
    daemon.dropPreviewedWindowOnRelease()
    sync()
    return SimulatedDragResult(
      heldColumns: heldColumns,
      previewTarget: previewTarget,
      previewedFrames: lastPreview?.frames,
      rejectedFrame: lastPreview?.rejectedFrame
    )
  }

  /// Presses inside `windowID` with the modifier held and carries it by the pointer to `pointer`.
  func holdModDrag(_ windowID: WindowID, from start: CGPoint? = nil, to pointer: CGPoint) throws {
    let frame = try #require(frame(of: windowID))
    let start = start ?? CGPoint(x: frame.midX, y: frame.midY)
    previews.removeAll()
    daemon.handleModDrag(.pressed(windowID, at: start, timestamp: clock))
    daemon.handleModDrag(.began)
    if daemon.state.windows[windowID]?.floating == false {
      daemon.presentMouseDropPreview(windowID, pointer: (Double(pointer.x), Double(pointer.y)))
    }
  }

  func modDrag(_ windowID: WindowID, from start: CGPoint? = nil, to pointer: CGPoint) throws {
    try holdModDrag(windowID, from: start, to: pointer)
    sync(leftMouseButtonDown: true)
    daemon.handleModDrag(.ended(at: pointer))
    sync()
  }

  @discardableResult
  func beginSwipe(vertical: Bool = false, at location: CGPoint? = nil) -> UInt64 {
    let id = nextGestureID
    nextGestureID &+= 1
    let monitor = monitors.first { $0.id == daemon.activeMonitorID } ?? monitors[0]
    let point = location ?? CGPoint(x: monitor.frame.midX, y: monitor.frame.midY)
    clock += 0.01
    daemon.handleScrollGesture(.panBegan(id: id, vertical: vertical, location: point, timestamp: clock))
    return id
  }

  /// Runs a simulated two-finger scroll pan gesture and returns every detent haptic landing.
  @discardableResult
  func swipe(
    vertical: Bool = false,
    steps: Int,
    deltaPerStep: Double,
    velocity: Double = 0,
    at location: CGPoint? = nil
  ) -> [Int] {
    let id = beginSwipe(vertical: vertical, at: location)
    var taps: [Int] = []
    var travel = 0.0
    for _ in 0..<steps {
      travel += deltaPerStep
      clock += 0.016
      if let landing = activeDetentLanding?(travel), landing != lastDetentLanding {
        lastDetentLanding = landing
        taps.append(landing)
        scrollPanHapticLandings.append(landing)
      }
    }
    clock += 0.016
    daemon.handleScrollGesture(.panEnded(id: id, travel: travel, velocity: velocity, timestamp: clock))
    sync()
    return taps
  }

  // MARK: Inspection helpers

  func frame(of id: WindowID) -> Rect? { windows[id]?.frame }

  func isParked(_ id: WindowID, on monitorID: MonitorID? = nil) -> Bool {
    guard let rect = windows[id]?.frame else { return false }
    let display = (monitors.first { $0.id == (monitorID ?? self.monitorID(containing: id)) } ?? monitors[0]).physicalFrame
    let overlapX = max(0, min(rect.maxX, display.maxX) - max(rect.x, display.x))
    let overlapY = max(0, min(rect.maxY, display.maxY) - max(rect.y, display.y))
    return overlapX <= 2 || overlapY <= 2
  }

  func columns(of workspaceID: String) -> [[WindowID]] {
    let target = WorkspaceID(rawValue: workspaceID)
    return daemon.state.monitors
      .flatMap(\.workspaces)
      .first { $0.id == target }?
      .columns.map(\.windows) ?? []
  }

  func members(of workspaceID: String) -> [WindowID] {
    let target = WorkspaceID(rawValue: workspaceID)
    guard let ws = daemon.state.monitors.flatMap(\.workspaces).first(where: { $0.id == target }) else {
      return []
    }
    return ws.columns.flatMap(\.windows) + ws.floatingWindows + (ws.scratchpadWindows ?? [])
  }

  func activeWorkspaceID(on monitorID: MonitorID? = nil) -> String? {
    let target = monitorID ?? daemon.activeMonitorID
    return daemon.state.monitors.first { $0.id == target }?.activeWorkspace.rawValue
  }

  func selectedWindowID(on monitorID: MonitorID? = nil) -> WindowID? {
    let target = monitorID ?? daemon.activeMonitorID
    return target.flatMap { daemon.state.selectedWindowID(on: $0) }
  }

  func monitorID(containing id: WindowID) -> MonitorID? {
    daemon.state.monitorID(containing: id)
  }

  func writeCount(to id: WindowID, since index: Int = 0) -> Int {
    writes.dropFirst(index).count { $0.windowID == id }
  }

  private func monitorContaining(_ rect: Rect) -> MonitorID? {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    return monitors.first {
      center.x >= $0.physicalFrame.x && center.x <= $0.physicalFrame.maxX
        && center.y >= $0.physicalFrame.y && center.y <= $0.physicalFrame.maxY
    }?.id
  }
}

/// Apps answering Accessibility behind the real frame and focus writers, so the daemon's own tick loop
/// decides when a window gets the keyboard. A held app keeps its write in flight until released.
final class SimulatedApps: Sendable {
  struct State {
    var windows: [CFHashCode: (id: WindowID, position: CGPoint)] = [:]
    var held: Set<WindowID> = []
    var refusing: Set<WindowID> = []
    var focused: [WindowID] = []
    var overlayMoving = true
    /// Where WindowServer shows a window, when not where its app put it.
    var native: [WindowID: CGPoint] = [:]
    var windowServerUnreadable = false
    /// The dispatch queue of each WindowServer read.
    var readQueues: [String] = []
  }
  private let state = OSAllocatedUnfairLock(uncheckedState: State())
  private let released = NSCondition()

  func with<T>(_ body: (inout State) -> T) -> T { state.withLockUnchecked { body(&$0) } }

  func hold(_ ids: WindowID...) { with { $0.held.formUnion(ids) } }

  func release(_ ids: WindowID...) {
    released.withLock {
      with { $0.held.subtract(ids) }
      released.broadcast()
    }
  }

  @NavigationActor
  func makePlatform() -> MacOSPlatform { MacOSPlatform(frameCoordinator: frameCoordinator(), focusWriter: focusWriter()) }

  private nonisolated func frameCoordinator() -> AXFrameCoordinator {
    AXFrameCoordinator(accessibilityWriter: AXFrameAccessibilityWriter(
      positionWriter: { [self] write, point in
        let hash = CFHash(write.element)
        guard let id = with({ $0.windows[hash]?.id }) else { return false }
        released.withLock { while with({ $0.held.contains(id) }) { released.wait() } }
        return with {
          guard !$0.refusing.contains(id) else { return false }
          $0.windows[hash]?.position = point
          return true
        }
      },
      sizeWriter: { _, _ in true },
      sizeReader: { _ in nil },
      positionReader: { [self] element in with { $0.windows[CFHash(element)]?.position } },
      frameReader: { _ in nil },
      enhancedUIWriter: { _, _ in true }))
  }

  private nonisolated func focusWriter() -> AXFocusWriter {
    var operations = AXFocusOperations()
    operations.targetIsFocused = { [self] element, _ in
      with { state in
        guard let id = state.windows[CFHash(element)]?.id else { return false }
        if state.focused.last != id { state.focused.append(id) }
        return true
      }
    }
    operations.setMain = { _ in .success }
    operations.raise = { _ in .success }
    operations.applicationIsActive = { _ in false }
    operations.awaitFrontmostProcess = { _, _, _ in }
    operations.prepareActivation = { { _ in .success } }
    operations.activateApplication = { _ in true }
    operations.withTimeout = { _, _, perform in perform() }
    return AXFocusWriter(operations: operations)
  }

  /// Hands the opened windows to the real writers. The overlay stays off: only its motion is simulated.
  @NavigationActor
  func attach(to desktop: SimulatedDesktop) {
    let platform = desktop.daemon.platform, engine = platform.snapshotEngine
    platform.simulatedBackend = nil
    platform.suppressesPresentation.store(true, ordering: .relaxed)
    engine.overlayMoving = { [self] in with { $0.overlayMoving } }
    for (index, id) in desktop.windowOrder.enumerated() {
      guard let window = desktop.windows[id] else { continue }
      let element = AXUIElementCreateApplication(-70_000 - Int32(index))
      with { $0.windows[CFHash(element)] = (id, CGPoint(x: window.frame.x, y: window.frame.y)) }
      engine.elements[id] = element
      engine.processIDs[id] = window.processID
      engine.applications[window.processID] = AXUIElementCreateApplication(-window.processID)
      engine.enhancedUIByProcess[window.processID] = false
    }
    engine.lastMonitorFrames = desktop.monitors.map(\.physicalFrame)
    platform.frameCoordinator.borderNativeFrameReader = { [self] id in
      let queue = String(cString: __dispatch_queue_get_label(nil))
      return with { state in
        state.readQueues.append(queue)
        guard !state.windowServerUnreadable else { return nil }
        let position = state.native[id] ?? state.windows.values.first { $0.id == id }?.position
        return position.map { Rect(x: $0.x, y: $0.y, width: 100, height: 100) }
      }
    }
  }

  /// Lets every released write land and the daemon tick on it.
  @NavigationActor
  func settle(_ desktop: SimulatedDesktop) async {
    let platform = desktop.daemon.platform, held = with { $0.held }
    // A frame still waiting on a held app does not end.
    if held.isEmpty { platform.frameCoordinator.queue.sync {} }
    for (id, processID) in platform.processIDs where !held.contains(id) {
      platform.frameCoordinator.processWriteQueue(for: processID).sync {}
    }
    for _ in 0..<3 {
      await withCheckedContinuation { continuation in NavigationActor.enqueue { continuation.resume() } }
      await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
      platform.focusWriter.queue.sync {}
    }
  }
}
