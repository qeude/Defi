import AppKit
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import DefiUI
import Foundation

/// How long Defi must stay idle before `wait-idle` answers, so motion a command enqueued
/// on the main queue has a chance to start first.
private let idleSettleSeconds = 0.05
private let idlePollSeconds = 0.016

/// Why Defi leaves windows alone.
enum WindowManagementBlocker: String, Encodable {
  /// The first-launch welcome window is open. Reopened later, it only suspends shortcuts.
  case welcomeWindow = "welcome-window"
  case accessibility
}

struct StatusReport: Encodable {
  struct Drift: Encodable {
    let windowID: UInt64
    let appID: String
    let dx: Int, dy: Int, dw: Int, dh: Int
  }

  let version: VersionInfo
  let session: String
  /// Whether Defi arranges windows now; when false, `windowManagementBlockedBy` says why.
  let windowManagement: Bool
  let windowManagementBlockedBy: WindowManagementBlocker?
  let accessibility: String
  let screenRecording: String
  let displayArrangement: String
  let configPath: String
  let configError: String?
  /// Keys of the config file that Defi does not read, as dotted paths.
  let configUnknownKeys: [String]
  let monitors: Int
  let windows: Int
  let floating: Int
  let focusedMonitorID: UInt64?
  let focusedWindowID: UInt64?
  let activeWorkspace: String?
  let overviewOpen: Bool
  let cheatsheetOpen: Bool
  let hotkeys: Bool
  let bindings: Int
  let conflictingWindowManagers: [String]
  let idle: Bool
  let pending: [String]
  let drift: [Drift]
  /// The counters `status` prints, by name; names and formats may change between releases.
  let metrics: [String: String]
}

@NavigationActor
extension Daemon {
  /// What keeps Defi from being idle, by name; empty once windows stopped moving and no
  /// write, focus, or desktop sync is pending.
  var pendingWork: [String] {
    guard windowManagementStarted else { return [] }
    var work: [String] = []
    if !desktopSessionActive { work.append("session-inactive") }
    if needsDesktopSync || desktopSnapshotInFlight { work.append("desktop-sync") }
    if platform.windowProxiesMoving { work.append("animation") }
    // Position debt only: a size an app refuses stays debt but never settles.
    if platform.hasPendingFrameWrites || !platform.pendingFrameWindowIDs.isEmpty { work.append("frame-writes") }
    if platform.hasPendingFocusWrite || focus.pendingAnimatedFocus != nil || focus.pendingWorkspaceFocus != nil
      || focus.pendingPointerFocus != nil
    {
      work.append("focus")
    }
    if !pendingHotKeyCommands.isEmpty || commandFrameReadTask != nil { work.append("commands") }
    if scheduledWidthRetry != nil || activeWidthRetry != nil || openingWidthWaits > 0 || openingWidthTask != nil {
      work.append("width-retry")
    }
    if mouseGestureSettlement != nil || titleBarZoom?.settlement != nil || scrollPan != nil { work.append("gesture") }
    if !pendingDisplaySyncDeadlines.isEmpty || displayReconciliationInFlight { work.append("displays") }
    if platform.hasPendingTransientOwnerResolution { work.append("transient-windows") }
    return work
  }

  func handleScriptingVerb(
    _ verb: DaemonVerb, monitorIndex: Int?, deferredResponse: DeferredCommandReply?
  ) -> CommandResponse? {
    switch verb {
    case .version:
      return encoded(VersionInfo())
    case .status(json: true):
      return encoded(statusReport())
    case .waitIdle(let seconds):
      return waitForIdle(timeoutSeconds: seconds, deferredResponse: deferredResponse)
    case .onWindow(let windowID, let command):
      guard monitorIndex == nil else {
        return .failure("--window already picks the display; drop --monitor", code: "usage")
      }
      return handleOnWindow(windowID, rawCommand: command)
    case .placeWindow(let windowID, let placement):
      return placeWindow(windowID, placement, monitorIndex: monitorIndex)
    case .checkForUpdates:
      return checkForUpdates(deferredResponse: deferredResponse)
    case .installUpdate:
      return installUpdate(deferredResponse: deferredResponse)
    case .quitConflictingWindowManagers:
      let managers = ConflictingWindowManager.running()
      guard !managers.isEmpty else { return .success("no conflicting window manager is running") }
      DispatchQueue.main.async { [menuBar] in managers.forEach(menuBar.quitConflictingWindowManager) }
      return .success("quitting \(managers.map(\.name).joined(separator: ", "))")
    default:
      return nil
    }
  }

  private func encoded(_ value: some Encodable) -> CommandResponse {
    do { return .success(try sortedJSON(value)) } catch { return .failure(String(describing: error)) }
  }

  // MARK: - Idle

  private func waitForIdle(timeoutSeconds: Double, deferredResponse: DeferredCommandReply?) -> CommandResponse {
    guard let deferredResponse else {
      let pending = pendingWork
      return pending.isEmpty ? .success("idle") : .failure("busy: \(pending.joined(separator: ", "))", code: "busy")
    }
    deferredResponse.deferResponse()
    let startedAt = ProcessInfo.processInfo.systemUptime
    // One main-queue round trip first, so an animation the last command enqueued has started.
    DispatchQueue.main.async { [weak self] in
      NavigationActor.enqueue { [weak self] in
        self?.pollIdle(deferredResponse, startedAt: startedAt, deadline: startedAt + timeoutSeconds, idleSince: nil)
      }
    }
    return .success("deferred")
  }

  private func pollIdle(
    _ reply: DeferredCommandReply, startedAt: TimeInterval, deadline: TimeInterval, idleSince: TimeInterval?
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    let pending = pendingWork
    var nextIdleSince: TimeInterval?
    if pending.isEmpty {
      let since = idleSince ?? now
      if now - since >= idleSettleSeconds {
        let waited = Int(((now - startedAt) * 1_000).rounded())
        reply.perform { .success("idle after \(waited) ms") }
        return
      }
      nextIdleSince = since
    }
    if now >= deadline {
      let waited = String(format: "%.1f", now - startedAt)
      let reason = pending.isEmpty ? "windows were still settling" : pending.joined(separator: ", ")
      reply.perform { .failure("still busy after \(waited) s: \(reason)", code: "timeout") }
      return
    }
    NavigationActor.shared.queue.asyncAfter(deadline: .now() + idlePollSeconds) { [weak self] in
      NavigationActor.assumeIsolated {
        self?.pollIdle(reply, startedAt: startedAt, deadline: deadline, idleSince: nextIdleSince)
      }
    }
  }

  /// Sends an `idle` event each time Defi becomes idle or busy, to stream subscribers only.
  func publishIdleTransition() {
    guard eventStreamHub.hasSubscribers else {
      publishedIdle = nil
      return
    }
    let pending = pendingWork
    let idle = pending.isEmpty
    guard idle != publishedIdle else { return }
    publishedIdle = idle
    var event = StreamEvent(idle ? "idle" : "busy")
    if !idle { event.message = pending.joined(separator: ",") }
    eventStreamHub.publish(event: event)
  }

  func publishConfigReload(error: String?) {
    var event = StreamEvent("config-reloaded")
    event.ok = error == nil
    event.message = error
    eventStreamHub.publish(event: event)
  }

  // MARK: - Status

  func windowManagementBlocker(accessibility: AccessibilityPermissionState) -> WindowManagementBlocker? {
    if deferringWindowManagementForOnboarding { return .welcomeWindow }
    // Management stays started after the permission is revoked or narrowed to some apps.
    return windowManagementStarted && accessibility == .granted ? nil : .accessibility
  }

  func statusReport() -> StatusReport {
    let text = status()
    var metrics: [String: String] = [:]
    for token in text.split(separator: " ") {
      guard let equals = token.firstIndex(of: "=") else { continue }
      metrics[String(token[..<equals])] = String(token[token.index(after: equals)...])
    }
    let focusedWindowID = activeMonitorID.flatMap { state.selectedWindowID(on: $0) }
    let managed = state.windows.values.filter { !$0.floating || $0.forceTiling }.count
    let pending = pendingWork
    let accessibility = platform.accessibilityStateForStatus
    let blocker = windowManagementBlocker(accessibility: accessibility)
    return StatusReport(
      version: VersionInfo(),
      session: desktopSessionActive ? "active" : "inactive",
      windowManagement: blocker == nil,
      windowManagementBlockedBy: blocker,
      accessibility: accessibility.statusName,
      screenRecording: screenRecordingStatus.rawValue,
      displayArrangement: displayArrangementStatus,
      configPath: configURL.path,
      configError: configError,
      configUnknownKeys: configUnknownKeys,
      monitors: latestMonitors.count,
      windows: managed,
      floating: state.windows.count - managed,
      focusedMonitorID: activeMonitorID?.rawValue,
      focusedWindowID: focusedWindowID?.rawValue,
      activeWorkspace: activeMonitorID.flatMap { id in state.monitors.first { $0.id == id } }?.activeWorkspace.rawValue,
      overviewOpen: overviewState.isOpen,
      cheatsheetOpen: cheatsheetState.isVisible,
      hotkeys: hotKeys?.isHotKeyCaptureEnabled == true,
      bindings: hotKeys?.bindingCount ?? 0,
      conflictingWindowManagers: ConflictingWindowManager.running().map(\.name),
      idle: pending.isEmpty,
      pending: pending,
      drift: targetMismatches.map { mismatch in
        StatusReport.Drift(
          windowID: mismatch.windowID.rawValue, appID: state.windows[mismatch.windowID]?.appID ?? "unknown",
          dx: Int((mismatch.actual.x - mismatch.target.x).rounded()),
          dy: Int((mismatch.actual.y - mismatch.target.y).rounded()),
          dw: Int((mismatch.actual.width - mismatch.target.width).rounded()),
          dh: Int((mismatch.actual.height - mismatch.target.height).rounded()))
      },
      metrics: metrics
    )
  }

  // MARK: - Geometry

  func workspaceGeometry() -> WorkspaceGeometry {
    let viewports = viewportsByMonitor
    return WorkspaceGeometry(
      names: Dictionary(latestMonitors.compactMap { monitor in monitor.name.map { (monitor.id, $0) } },
        uniquingKeysWith: { first, _ in first }),
      frames: Dictionary(latestMonitors.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first }),
      visibleFrames: viewports)
  }

  func windowGeometry() -> (WindowID) -> WindowGeometry {
    let frames = platform.windowFrameState
    return { windowID in
      WindowGeometry(
        frame: frames.targets[windowID], observedFrame: frames.observed[windowID],
        visible: !frames.hidden.contains(windowID))
    }
  }

  // MARK: - Targeted edits

  private func handleOnWindow(_ windowID: WindowID, rawCommand: String) -> CommandResponse {
    let command: Command
    do {
      command = try parseCommand(rawCommand)
    } catch let error as CommandParseError {
      return .failure(error.description, code: error.code)
    } catch {
      return .failure(String(describing: error), code: "invalid-argument")
    }
    guard let window = state.windows[windowID], let location = state.location(containing: windowID) else {
      return .failure("no managed window \(windowID.rawValue); see defi list-windows", code: "not-found")
    }
    if command == .closeWindow(nil) { return closeWindow(windowID) }
    // The scratchpad commits its membership outside the layout edit.
    guard command.editsSelectedLayout, command != .toggleScratchpadWindow, !state.scratchpadWindowIDs.contains(windowID)
    else {
      return .failure(
        "on-window runs layout edits only; run focus-window-id \(windowID.rawValue) first", code: "unsupported")
    }
    // An Overview edit selects the edited window, so it cannot keep the selection.
    guard !overviewState.isOpen else {
      return .failure("the Overview is open; edit the window there or close it first", code: "overview-open")
    }
    guard !shouldShutdown, !restorationInFlight else { return .failure("window restoration in progress", code: "busy") }
    let previousFloatingFrame = floatingWindowFrames[windowID]
    do {
      let floatingUpdates = try applyLayoutCommand(
        command, toWindow: windowID, viewports: viewportsByMonitor, displays: physicalMonitorFrames,
        floatingFrames: floatingWindowFrames, state: &state)
      if command == .toggleFloating, window.floating, let previousFloatingFrame {
        state.lastFloatingFrames[windowID] = previousFloatingFrame
      }
      floatingWindowFrames.merge(floatingUpdates) { _, new in new }
      commandGeneration &+= 1
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      noteResizedParkedWindows(around: windowID, from: location.workspaceID)
      let forced = Set(floatingUpdates.keys)
      if !dispatchManagedLayoutAnimation(monitorIDs: [location.monitorID], forcingFloatingFrameWritesFor: forced) {
        snapScrollOffsetsToTargets()
        applyCurrentLayout(
          monitorIDs: [location.monitorID], asynchronousPositions: true, updateVisibility: true,
          forcingFloatingFrameWritesFor: forced, source: "on-window")
      }
      persistTopology()
      updateMenuBar()
      scheduleTick()
      return .success()
    } catch OverviewRuntimeError.invalidDropTarget {
      return .failure("\(rawCommand) does not apply to this window", code: "refused")
    } catch let error as OverviewRuntimeError {
      return .failure(placementMessage(error), code: "refused")
    } catch {
      return .failure("\(rawCommand) changed nothing: \(error)", code: "refused")
    }
  }

  /// A workspace by ID, name, or `current` for the active one on the command's display.
  private func resolveWorkspace(_ reference: String, monitorIndex: Int?) -> (MonitorID, WorkspaceID)? {
    if reference == "current" {
      guard let monitorID = monitorID(atAppKitIndex: monitorIndex),
        let monitor = state.monitors.first(where: { $0.id == monitorID })
      else { return nil }
      return (monitorID, monitor.activeWorkspace)
    }
    for monitor in state.monitors {
      if let workspace = monitor.workspaces.first(where: { $0.id.rawValue == reference })
        ?? monitor.workspaces.first(where: { $0.name == reference })
      {
        return (monitor.id, workspace.id)
      }
    }
    return nil
  }

  private func placeWindow(
    _ requestedWindowID: WindowID?, _ placement: WindowPlacement, monitorIndex: Int?
  ) -> CommandResponse {
    guard !shouldShutdown, !restorationInFlight else { return .failure("window restoration in progress", code: "busy") }
    guard !overviewState.isOpen else {
      return .failure("the Overview is open; drag the window there or close it first", code: "overview-open")
    }
    guard let commandMonitorID = monitorID(atAppKitIndex: monitorIndex) else {
      return .failure("unknown monitor index: \(monitorIndex ?? 0)", code: "not-found")
    }
    guard let windowID = requestedWindowID ?? state.selectedWindowID(on: commandMonitorID) else {
      return .failure("no window is selected", code: "not-found")
    }
    guard let window = state.windows[windowID], let source = state.location(containing: windowID) else {
      return .failure("no managed window \(windowID.rawValue); see defi list-windows", code: "not-found")
    }
    let sourceColumns = state.workspaceLocation(for: source.workspaceID)
      .map { state.monitors[$0.monitorIndex].workspaces[$0.workspaceIndex].columns } ?? []
    let sourceColumnIndex = sourceColumns.firstIndex { $0.windows.contains(windowID) }
    let sourceColumn = sourceColumnIndex.map { sourceColumns[$0] }
    let sourceRowIndex = sourceColumn?.windows.firstIndex(of: windowID)
    func workspace(_ reference: String) throws -> (MonitorID, WorkspaceID) {
      guard let resolved = resolveWorkspace(reference, monitorIndex: monitorIndex) else {
        throw PlacementError.unknownWorkspace(reference)
      }
      return resolved
    }
    let target: OverviewDropTarget
    do {
      switch placement {
      // Drop targets count gaps before the window leaves its place; positions here are final ones.
      case .column(let reference, let index):
        let (monitorID, workspaceID) = try workspace(reference)
        let leavesColumn = workspaceID == source.workspaceID && sourceColumn?.windows.count == 1
        let gap = leavesColumn && (sourceColumnIndex ?? .max) <= index - 1 ? index : index - 1
        target = .newColumn(monitorID: monitorID, workspaceID: workspaceID, columnIndex: gap)
      case .stack(let reference, let column, let row):
        let (monitorID, workspaceID) = try workspace(reference)
        let staysInColumn = workspaceID == source.workspaceID && sourceColumnIndex == column - 1
          && (sourceColumn?.windows.count ?? 0) > 1
        if staysInColumn, sourceColumn?.isTabbed == true, sourceRowIndex != row - 1 {
          return .failure("place-window cannot reorder tabs", code: "unsupported")
        }
        let gap = staysInColumn && (sourceRowIndex ?? .max) <= row - 1 ? row : row - 1
        target = .stack(monitorID: monitorID, workspaceID: workspaceID, columnIndex: column - 1, windowIndex: gap)
      case .floating(let reference, let frame):
        let (monitorID, workspaceID) = try workspace(reference)
        guard let viewport = viewportsByMonitor[monitorID], viewport.width > 0, viewport.height > 0 else {
          throw PlacementError.unknownWorkspace(reference)
        }
        target = .floating(monitorID: monitorID, workspaceID: workspaceID, relativeFrame: Rect(
          x: frame.x / viewport.width, y: frame.y / viewport.height,
          width: frame.width / viewport.width, height: frame.height / viewport.height))
      case .newWorkspace(let display, let position):
        guard latestMonitors.indices.contains(display - 1) else { throw PlacementError.unknownDisplay(display) }
        target = .newWorkspace(monitorID: latestMonitors[display - 1].id, index: position - 1)
      }
    } catch {
      return .failure(String(describing: error), code: "not-found")
    }
    let inputTimestamp = ProcessInfo.processInfo.systemUptime
    do {
      let result = try applyOverviewDrop(
        OverviewWindowIntent(
          windowID: windowID, expectedAppID: window.appID,
          sourceMonitorID: source.monitorID, sourceWorkspaceID: source.workspaceID),
        target: target, viewports: viewportsByMonitor, floatingFrames: floatingWindowFrames, state: &state)
      commandGeneration &+= 1
      latestCommandInputTimestamp = inputTimestamp
      activeMonitorID = result.monitorID
      floatingWindowFrames.merge(result.floatingFrameUpdates) { _, new in new }
      focus.queueCommand(nil)
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(nil)
      preemptMouseGesture()
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      snapScrollOffsetsToTargets()
      noteResizedParkedWindows(around: windowID, from: source.workspaceID)
      applyCurrentLayout(
        monitorIDs: [source.monitorID, result.monitorID], asynchronousPositions: true, updateVisibility: true,
        positionTimeoutSeconds: 0.05, stagesVisibleBeforeParking: true,
        postCommitFocus: PostCommitFocus(windowID: result.focusedWindowID, inputTimestamp: inputTimestamp),
        forcingFloatingFrameWritesFor: Set(result.floatingFrameUpdates.keys), source: "place-window")
      persistTopology()
      updateMenuBar()
      refreshRecentWindowsIfOpen()
      needsDesktopSync = true
      scheduleTick()
      return .success()
    } catch let error as OverviewRuntimeError {
      return .failure(placementMessage(error), code: "refused")
    } catch {
      return .failure(String(describing: error), code: "refused")
    }
  }

  private func placementMessage(_ error: OverviewRuntimeError) -> String {
    switch error {
    case .classificationChanged: "a floating window takes a floating place, and a tiled window a column or stack"
    case .transientWindow: "a dialog or sheet moves with the window that owns it"
    case .nativeFullscreen: "the window is in native fullscreen"
    case .invalidDropTarget: "no such column or row on that workspace"
    default: String(describing: error)
    }
  }

  // MARK: - Updates

  private func checkForUpdates(deferredResponse: DeferredCommandReply?) -> CommandResponse {
    deferredResponse?.deferResponse()
    Task { @MainActor in
      let updater = AppUpdater.shared
      guard updater.isEligible else {
        deferredResponse?.fail("updates are off for development builds")
        return
      }
      await updater.check(manually: true)
      let message: String
      switch updater.status {
      case .failed(let reason): message = "update check failed: \(reason)"
      default:
        message = updater.availableVersion.map { "Defi \($0) is available; run defi install-update" }
          ?? "Defi \(VersionInfo().version) is up to date"
      }
      let failed = if case .failed = updater.status { true } else { false }
      NavigationActor.enqueue {
        deferredResponse?.perform { failed ? .failure(message) : .success(message) }
      }
    }
    return .success("checking for updates")
  }

  private func installUpdate(deferredResponse: DeferredCommandReply?) -> CommandResponse {
    deferredResponse?.deferResponse()
    Task { @MainActor in
      let updater = AppUpdater.shared
      let version = updater.availableVersion
      if version != nil { updater.install() }
      NavigationActor.enqueue {
        deferredResponse?.perform {
          version.map { .success("installing Defi \($0); Defi restarts when it is done") }
            ?? .failure("no update found; run defi check-for-updates first", code: "not-found")
        }
      }
    }
    return .success("installing")
  }
}

private enum PlacementError: Error, CustomStringConvertible {
  case unknownWorkspace(String)
  case unknownDisplay(Int)

  var description: String {
    switch self {
    case .unknownWorkspace(let name): "no workspace '\(name)'; see defi list-workspaces"
    case .unknownDisplay(let display): "no display \(display)"
    }
  }
}
