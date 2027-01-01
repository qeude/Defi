import CoreGraphics
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import DefiUI

struct OverviewToggleRequest: Equatable, Sendable {
  let generation: UInt64
  let isOpen: Bool
}

struct OverviewToggleSnapshot: Equatable, Sendable {
  let generation: UInt64
  let actualIsOpen: Bool
  let sessionGeneration: UInt64?
  let desiredIsOpen: Bool?
}

/// Synchronous bridge for navigation requests and main-actor presentation callbacks.
final class OverviewToggleState: @unchecked Sendable {
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var actualIsOpen = false
  private var sessionGeneration: UInt64?
  private var completedSelectionSession: UInt64?
  private var desiredIsOpen: Bool?
  private var applyingGeneration: UInt64?

  func toggle() -> OverviewToggleRequest {
    lock.lock()
    defer { lock.unlock() }
    let targetIsOpen = !(desiredIsOpen ?? actualIsOpen)
    completedSelectionSession = nil
    generation &+= 1
    desiredIsOpen = targetIsOpen
    return OverviewToggleRequest(generation: generation, isOpen: targetIsOpen)
  }

  func requestClose() -> OverviewToggleRequest {
    lock.lock()
    defer { lock.unlock() }
    completedSelectionSession = nil
    generation &+= 1
    desiredIsOpen = false
    return OverviewToggleRequest(generation: generation, isOpen: false)
  }

  func isCurrent(_ request: OverviewToggleRequest) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return generation == request.generation
  }

  func beginApplying(_ request: OverviewToggleRequest) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard generation == request.generation else { return false }
    applyingGeneration = request.generation
    return true
  }

  func finishApplying(_ request: OverviewToggleRequest, actualIsOpen: Bool) {
    lock.lock()
    defer { lock.unlock() }
    guard applyingGeneration == request.generation else { return }
    applyingGeneration = nil
    self.actualIsOpen = actualIsOpen
    if generation == request.generation {
      desiredIsOpen = nil
    }
  }

  func recordControllerState(_ isOpen: Bool, sessionGeneration: UInt64? = nil) {
    lock.lock()
    defer { lock.unlock() }
    actualIsOpen = isOpen
    if isOpen { completedSelectionSession = nil }
    self.sessionGeneration = sessionGeneration
    guard let applyingGeneration else {
      generation &+= 1
      desiredIsOpen = nil
      return
    }
    guard generation == applyingGeneration, desiredIsOpen == isOpen else { return }
    desiredIsOpen = nil
  }

  func isCurrentSession(_ session: UInt64?) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return session != nil && session == sessionGeneration
      && actualIsOpen && desiredIsOpen != false
  }

  func completeSelectionExit(_ session: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard actualIsOpen, desiredIsOpen != false, sessionGeneration == session else { return }
    completedSelectionSession = session
  }

  func selectionWarpIsCurrent(_ session: UInt64?) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let session else { return false }
    return completedSelectionSession == session
      || (actualIsOpen && desiredIsOpen != false && sessionGeneration == session)
  }

  func snapshot() -> OverviewToggleSnapshot {
    lock.lock()
    defer { lock.unlock() }
    return OverviewToggleSnapshot(
      generation: generation,
      actualIsOpen: actualIsOpen,
      sessionGeneration: sessionGeneration,
      desiredIsOpen: desiredIsOpen
    )
  }
}

@NavigationActor
extension Daemon {
  func toggleOverview() -> CommandResponse {
    guard !state.monitors.isEmpty else {
      return .failure("overview unavailable before monitor discovery")
    }
    applyOverviewToggle(overviewToggleState.toggle())
    return .success()
  }

  func updateOverviewIfOpen() {
    presentOverview()
    refreshRecentWindowsIfOpen()
  }

  private func applyOverviewToggle(_ request: OverviewToggleRequest) {
    if request.isOpen { cancelModDrag() }
    if platform.simulatedBackend != nil {
      guard overviewToggleState.beginApplying(request) else { return }
      overviewState.isOpen = request.isOpen
      overviewState.usesWorkspaceParking = false
      overviewToggleState.finishApplying(request, actualIsOpen: request.isOpen)
      publishWorkspaceStateIfNeeded()
      return
    }
    let snapshot = makeOverviewSnapshot(), config = config, layout = state.layout
    let monitorLayouts = Dictionary(
      uniqueKeysWithValues: state.monitors.map { ($0.id, state.layout(on: $0.id)) })
    DispatchQueue.main.async { [self] in
      guard overviewToggleState.beginApplying(request) else { return }
      let controller = overviewController ?? makeOverviewController()
      overviewController = controller
      controller.showsSearchBar = config.overview.searchBar
      controller.freeScroll = config.overview.freeScroll
      controller.swipeFocusesHoveredWindow = config.input.overviewGestureFocusesHovered
      if request.isOpen {
        if controller.isOpen {
          controller.update(snapshot: snapshot, layout: layout, monitorLayouts: monitorLayouts,
            borders: config.decorations.borders, animation: config.animation,
            zoom: config.overview.zoom,
            windowCornerRadius: config.overview.windowCornerRadius,
            windowPreviewsEnabled: config.overview.windowPreviews)
        } else {
          controller.toggle(snapshot: snapshot, layout: layout, monitorLayouts: monitorLayouts,
            borders: config.decorations.borders, animation: config.animation,
            zoom: config.overview.zoom,
            windowCornerRadius: config.overview.windowCornerRadius,
            windowPreviewsEnabled: config.overview.windowPreviews)
        }
      } else {
        controller.close()
      }
      overviewToggleState.finishApplying(request, actualIsOpen: controller.isOpen)
      publishOverviewState()
    }
  }

  private func presentOverview(droppedWindowID: WindowID? = nil) {
    guard platform.simulatedBackend == nil else { return }
    let snapshot = makeOverviewSnapshot(), config = config, layout = state.layout
    let monitorLayouts = Dictionary(
      uniqueKeysWithValues: state.monitors.map { ($0.id, state.layout(on: $0.id)) })
    DispatchQueue.main.async { [self] in
      let controller = overviewController ?? makeOverviewController()
      overviewController = controller
      controller.showsSearchBar = config.overview.searchBar
      controller.freeScroll = config.overview.freeScroll
      controller.swipeFocusesHoveredWindow = config.input.overviewGestureFocusesHovered
      if controller.isOpen {
        controller.update(snapshot: snapshot, layout: layout, monitorLayouts: monitorLayouts,
          borders: config.decorations.borders, animation: config.animation,
          zoom: config.overview.zoom,
          windowCornerRadius: config.overview.windowCornerRadius,
          windowPreviewsEnabled: config.overview.windowPreviews, droppedWindowID: droppedWindowID)
      } else {
        controller.prepare(windowPreviewsEnabled: config.overview.windowPreviews,
          snapshot: snapshot, layout: layout, zoom: config.overview.zoom, animation: config.animation)
      }
      publishOverviewState()
    }
  }

  func closeOverview() {
    let request = overviewToggleState.requestClose()
    if platform.simulatedBackend != nil {
      guard overviewToggleState.beginApplying(request) else { return }
      overviewState.isOpen = false
      overviewState.usesWorkspaceParking = false
      overviewToggleState.finishApplying(request, actualIsOpen: false)
      publishWorkspaceStateIfNeeded()
      return
    }
    DispatchQueue.main.async { [self] in
      guard overviewToggleState.beginApplying(request) else { return }
      overviewController?.close()
      overviewToggleState.finishApplying(
        request,
        actualIsOpen: overviewController?.isOpen ?? false
      )
      publishOverviewState()
    }
  }

  @MainActor func handleOverviewSwipe(_ swipe: OverviewSwipeEvent) {
    let controller = overviewController ?? makeOverviewController()
    overviewController = controller
    controller.handleSwipe(swipe)
    // A scroll changes nothing the presentation state reports.
    switch swipe {
    case .scrolled, .magnified: return
    default: break
    }
    publishOverviewState()
  }

  @MainActor private func makeOverviewController() -> OverviewController {
    OverviewController(
      focusWindow: { [weak self] windowID, appID, monitorID, workspaceID in
        let overviewGeneration = self?.overviewController?.sessionGeneration
        let offsets = self?.overviewController?.scrollOffsets ?? [:]
        NavigationActor.enqueue {
          self?.focusFromOverview(windowID: windowID, appID: appID,
            monitorID: monitorID, workspaceID: workspaceID, overviewGeneration: overviewGeneration, offsets: offsets)
        }
      },
      focusWorkspace: { [weak self] monitorID, workspaceID in
        let overviewGeneration = self?.overviewController?.sessionGeneration
        let offsets = self?.overviewController?.scrollOffsets ?? [:]
        NavigationActor.enqueue {
          self?.focusWorkspaceFromOverview(monitorID: monitorID, workspaceID: workspaceID,
            overviewGeneration: overviewGeneration, offsets: offsets)
        }
      },
      drop: { [weak self] windowID, appID, sourceMonitorID, sourceWorkspaceID, target in
        NavigationActor.enqueue {
          self?.dropFromOverview(windowID: windowID, appID: appID,
            sourceMonitorID: sourceMonitorID, sourceWorkspaceID: sourceWorkspaceID, target: target)
        }
      },
      activateMonitor: { [weak self] monitorID in
        NavigationActor.enqueue {
          guard self?.state.monitors.contains(where: { $0.id == monitorID }) == true else { return }
          self?.activeMonitorID = monitorID
        }
      },
      openStateChanged: { [weak self] isOpen in
        guard let self else { return }
        overviewToggleState.recordControllerState(isOpen,
          sessionGeneration: overviewController?.sessionGeneration)
        overviewInputMode(isOpen)
        WindowCaptureCache.shared.overviewIsOpen = isOpen
        if isOpen {
          workspaceNameController?.close()
          fullscreenSwipeHUDController?.close()
        }
        publishOverviewState()
        let parksWindows = overviewController?.usesWorkspaceParking == true
        let timestamp = ProcessInfo.processInfo.systemUptime
        NavigationActor.enqueue { [self] in
          overviewExitPreparationActive = false
          overviewState.isOpen = isOpen
          if isOpen {
            closeRecentWindows()
            overviewEditedMonitorIDs.removeAll()
            overviewFloatingFrameWriteIDs.removeAll()
          }
          overviewState.usesWorkspaceParking = parksWindows
          overviewOpenedAt = isOpen ? timestamp : nil
          platform.setOverviewPresentationActive(isOpen)
          if !isOpen, parksWindows || !overviewEditedMonitorIDs.isEmpty {
            applyCurrentLayout(monitorIDs: parksWindows ? nil : overviewEditedMonitorIDs,
              asynchronousPositions: true, updateVisibility: true,
              positionTimeoutSeconds: 0.05, stagesVisibleBeforeParking: true,
              forcingFloatingFrameWritesFor: overviewFloatingFrameWriteIDs,
              source: "overview-restore")
          }
          if !isOpen {
            overviewEditedMonitorIDs.removeAll()
            overviewFloatingFrameWriteIDs.removeAll()
          }
          publishWorkspaceStateIfNeeded()
        }
      },
      presentationChanged: { [weak self] in self?.publishOverviewState() },
      idlePreparationRequested: { [weak self] in
        NavigationActor.enqueue { [weak self] in self?.updateOverviewIfOpen() }
      },
      windowsCovered: { [weak self] in
        NavigationActor.enqueue { [weak self] in
          guard let self, overviewState.isOpen, overviewState.usesWorkspaceParking,
            !overviewExitPreparationActive else { return }
          applyCurrentLayout(asynchronousPositions: true, updateVisibility: true,
            positionTimeoutSeconds: 0.05, source: "overview-park")
        }
      },
      waitsForNativeSelectionCommit: true,
      layoutCommand: { [weak self] command, windowID, appID, monitorID, workspaceID, generation in
        NavigationActor.enqueue { [weak self] in
          guard let self, overviewToggleState.isCurrentSession(generation) else { return }
          _ = editLayoutFromOverview(command, intent: OverviewWindowIntent(
            windowID: windowID, expectedAppID: appID,
            sourceMonitorID: monitorID, sourceWorkspaceID: workspaceID))
        }
      },
      quitApp: { [weak self] windowID, appID, generation in
        NavigationActor.enqueue { [weak self] in
          guard let self, overviewToggleState.isCurrentSession(generation) else { return }
          _ = quitAppFromOverview(windowID, expectedAppID: appID)
        }
      },
      commitScrollOffsets: { [weak self] offsets in
        NavigationActor.enqueue { [weak self] in
          guard let self else { return }
          let changedMonitorIDs = applyOverviewScrollOffsets(offsets, state: &state)
          guard !changedMonitorIDs.isEmpty else { return }
          persistTopology()
          guard !overviewState.usesWorkspaceParking else { return }
          applyCurrentLayout(monitorIDs: changedMonitorIDs, asynchronousPositions: true,
            updateVisibility: false, positionTimeoutSeconds: 0.05, source: "overview-scroll-commit")
        }
      }
    )
  }

  func editLayoutFromOverview(_ command: Command, intent: OverviewWindowIntent) -> CommandResponse {
    guard overviewState.isOpen, !overviewExitPreparationActive else {
      return .failure("overview is closed or committing selection")
    }
    if command == .closeWindow(nil) { return closeWindow(intent.windowID) }
    do {
      let wasFloating = state.windows[intent.windowID]?.floating == true
      let previousFloatingFrame = floatingWindowFrames[intent.windowID]
      let floatingUpdates = try applyOverviewLayoutCommand(command, intent: intent,
        viewports: viewportsByMonitor, displays: physicalMonitorFrames, floatingFrames: floatingWindowFrames,
        state: &state)
      if command == .toggleFloating, wasFloating, let previousFloatingFrame {
        state.lastFloatingFrames[intent.windowID] = previousFloatingFrame
      }
      overviewEditedMonitorIDs.insert(intent.sourceMonitorID)
      noteResizedParkedWindows(around: intent.windowID, from: intent.sourceWorkspaceID)
      floatingWindowFrames.merge(floatingUpdates) { _, new in new }
      overviewFloatingFrameWriteIDs.formUnion(floatingUpdates.keys)
      platform.recordPerformanceTrace("overview-layout window=\(intent.windowID.rawValue) command=\(command)")
      commandGeneration &+= 1
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      snapScrollOffsetsToTargets()
      persistTopology()
      updateOverviewIfOpen()
      return .success()
    } catch {
      platform.recordPerformanceTrace("overview-layout-rejected error=\(error)")
      updateOverviewIfOpen()
      return .failure(String(describing: error))
    }
  }

  /// Asks the app of a card to quit, as its own Command-Q does. Its windows leave the model only once macOS
  /// destroys them, so an app that asks to save first keeps its cards and the selection.
  func quitAppFromOverview(_ windowID: WindowID, expectedAppID: String) -> Bool {
    guard overviewState.isOpen, !overviewExitPreparationActive,
      let window = state.windows[windowID], window.appID == expectedAppID, let processID = window.processID,
      // Defi's Settings has a card too. Finder ignores Command-Q, but would obey this and take the desktop icons away.
      processID != getpid(), window.appID.lowercased() != "com.apple.finder",
      platform.quitApplication(processID)
    else { return false }
    let timestamp = ProcessInfo.processInfo.systemUptime
    platform.userInputTracker.record(timestamp: timestamp, closeIntent: true)
    refreshAfterWindowClose(processID: processID, timestamp: timestamp, trackedWindowID: windowID)
    return true
  }

  /// After an edit of a window, wherever it is: its old and new workspace may both be out of sight.
  func noteResizedParkedWindows(around windowID: WindowID, from sourceWorkspaceID: WorkspaceID) {
    let workspaceIDs = [sourceWorkspaceID, state.location(containing: windowID)?.workspaceID]
    noteResizedParkedWindows { workspaceIDs.contains($0) }
  }

  /// After the usable area or the gaps changed: every window's size may have.
  func noteParkedWindowsResizedByGeometry(viewports: [MonitorID: Rect]) {
    let geometry = viewports.reduce(into: [MonitorID: ParkedGeometry]()) {
      $0[$1.key] = ParkedGeometry(viewport: $1.value, settings: state.layout(on: $1.key))
    }
    guard geometry != parkedGeometry else { return }
    parkedGeometry = geometry
    noteResizedParkedWindows { _ in true }
  }

  private func noteResizedParkedWindows(in includes: (WorkspaceID) -> Bool) {
    resizedParkedWindowIDs.formIntersection(state.windows.keys)
    for monitor in state.monitors {
      guard let viewport = viewportsByMonitor[monitor.id] else { continue }
      for workspace in monitor.workspaces where includes(workspace.id) {
        let windows = workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] }
        for target in computeLayout(workspace: workspace, viewport: viewport, windows: windows, settings: state.layout(on: monitor.id)).map(preserveIntrinsicSize) {
          guard let frame = state.windows[target.windowID]?.frame else { continue }
          if abs(frame.width - target.frame.width) >= 1 || abs(frame.height - target.frame.height) >= 1 {
            resizedParkedWindowIDs.insert(target.windowID)
          } else {
            resizedParkedWindowIDs.remove(target.windowID)
          }
        }
      }
    }
  }

  @MainActor func publishOverviewState() {
    guard let controller = overviewController else { return }
    var projection = OverviewPresentationState(
      isOpen: controller.isOpen, usesWorkspaceParking: controller.usesWorkspaceParking,
      panelCount: controller.panelCount, retainedPanelCount: controller.retainedPanelCount,
      permission: controller.previewPermissionState,
      captures: controller.inFlightPreviewCount, previews: controller.previewCacheCount,
      memoryBytes: controller.captureCacheBytes, failures: controller.previewFailureCount,
      firstPreviewMs: controller.firstPreviewMs, lastPreviewMs: controller.lastPreviewMs,
      receivedPreviews: controller.receivedPreviewCount
    )
    projection.renderPerformance = controller.renderPerformance
    projection.sessionGeneration = controller.sessionGeneration
    projection.captureCache = controller.captureCacheDescription
    projection.surfaceTransitions = controller.surfaceTransitionCount
    projection.surfaceFallbacks = controller.surfaceFallbackCount
    projection.previewClosings = controller.previewClosingCount
    projection.openingTransitionHistory = controller.openingTransitionHistory
    // Every command prepares the closed Overview, which mostly changes nothing here.
    if !projection.isOpen, projection == lastPublishedOverviewState { return }
    lastPublishedOverviewState = projection
    NavigationActor.enqueue { [self] in
      overviewState = projection
      if overviewExitPreparationActive { overviewState.usesWorkspaceParking = false }
    }
  }

  func makeOverviewSnapshot() -> OverviewSnapshot {
    OverviewSnapshot(
      monitors: state.monitors,
      monitorFrames: viewportsByMonitor,
      windows: state.windows,
      floatingFrames: floatingWindowFrames,
      activeMonitorID: activeMonitorID,
      nativeFullscreenWindowIDs: state.nativeFullscreenWindowIDs,
      routingFrames: routingMonitorFrames
    )
  }

  /// Monitor commands follow the desk the user arranged, not the technical staircase.
  var routingMonitorFrames: [MonitorID: Rect] {
    Dictionary(uniqueKeysWithValues: latestMonitors.map {
      ($0.id, displayDeskFrames[$0.id] ?? $0.physicalFrame)
    })
  }

  private func focusFromOverview(
    windowID: WindowID,
    appID: String,
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    overviewGeneration: UInt64?,
    offsets: [MonitorID: [WorkspaceID: Double]]
  ) {
    guard overviewToggleState.isCurrentSession(overviewGeneration) else { return }
    overviewEditedMonitorIDs.formUnion(applyOverviewScrollOffsets(offsets, state: &state))
    let previousSelectedWindowID = activeMonitorID.flatMap {
      state.selectedWindowID(on: $0)
    }
    let inputTimestamp = ProcessInfo.processInfo.systemUptime
    platform.nativeFullscreenActivationWindowID = windowID
    do {
      let focusedMonitorID = try focusOverviewWindow(
        OverviewWindowIntent(
          windowID: windowID,
          expectedAppID: appID,
          sourceMonitorID: monitorID,
          sourceWorkspaceID: workspaceID
        ),
        state: &state
      )
      activeMonitorID = focusedMonitorID
      commandGeneration &+= 1
      latestCommandInputTimestamp = inputTimestamp
      platform.userInputTracker.record(timestamp: inputTimestamp)
      pendingWindowRemovalFocusGuard = nil
      focus.discardDisplacedFocus()
      invalidatePointerFocusIntent(recoveringTo: previousSelectedWindowID)
      focus.queueCommand(nil)
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(nil)
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      if overviewState.isOpen {
        prepareOverviewExit(on: focusedMonitorID, selectedWindowID: windowID,
          inputTimestamp: inputTimestamp, overviewGeneration: overviewGeneration)
        return
      }
      if startScrollAnimationsIfNeeded() {
        dispatchScrollAnimation(monitorIDs: [focusedMonitorID])
      } else {
        applyCurrentLayout(
          monitorIDs: [focusedMonitorID],
          asynchronousPositions: true,
          updateVisibility: true,
          positionTimeoutSeconds: 0.05,
          stagesVisibleBeforeParking: true,
          source: "overview-focus"
        )
      }
      if focusIsReady(windowID) {
        commitCommandFocus(
          windowID,
          previousSelectedWindowID: previousSelectedWindowID,
          monitorID: focusedMonitorID,
          sourceWorkspaceID: workspaceID,
          commandGeneration: commandGeneration,
          focusInputTimestamp: inputTimestamp,
          cursorWarpInputTimestamp: config.input.mouseFollowsFocus
            ? inputTimestamp
            : nil
        )
      } else {
        focus.queueCommand(
          PendingAnimatedFocus(
            windowID: windowID,
            previousSelectedWindowID: previousSelectedWindowID,
            monitorID: focusedMonitorID,
            sourceWorkspaceID: workspaceID,
            commandGeneration: commandGeneration,
            focusInputTimestamp: inputTimestamp,
            cursorWarpInputTimestamp: config.input.mouseFollowsFocus
              ? inputTimestamp
              : nil
          ))
      }
      persistTopology()
      updateMenuBar()
      updateOverviewIfOpen()
    } catch {
      platform.recordPerformanceTrace("overview-focus-rejected error=\(error)")
      updateOverviewIfOpen()
      finishOverviewExit(overviewGeneration: overviewGeneration)
    }
  }

  private func focusWorkspaceFromOverview(
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    overviewGeneration: UInt64?,
    offsets: [MonitorID: [WorkspaceID: Double]]
  ) {
    guard overviewToggleState.isCurrentSession(overviewGeneration) else { return }
    overviewEditedMonitorIDs.formUnion(applyOverviewScrollOffsets(offsets, state: &state))
    let inputTimestamp = ProcessInfo.processInfo.systemUptime
    do {
      let selectedWindowID = try focusOverviewWorkspace(
        monitorID: monitorID,
        workspaceID: workspaceID,
        state: &state
      )
      activeMonitorID = monitorID
      commandGeneration &+= 1
      focus.queueCommand(nil)
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(nil)
      latestCommandInputTimestamp = inputTimestamp
      platform.userInputTracker.record(timestamp: inputTimestamp)
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      prepareOverviewExit(on: monitorID, selectedWindowID: selectedWindowID,
        inputTimestamp: inputTimestamp, overviewGeneration: overviewGeneration)
    } catch {
      platform.recordPerformanceTrace("overview-workspace-rejected error=\(error)")
      updateOverviewIfOpen()
      finishOverviewExit(overviewGeneration: overviewGeneration)
    }
  }

  private func prepareOverviewExit(
    on monitorID: MonitorID, selectedWindowID: WindowID?, inputTimestamp: TimeInterval,
    overviewGeneration: UInt64?
  ) {
    // The overview covers these writes. Prepare final native geometry once,
    // rather than animating or parking real windows on every overview arrow.
    let restoresAllMonitors = overviewState.usesWorkspaceParking
    let affectedMonitorIDs = overviewEditedMonitorIDs.union([monitorID])
    overviewExitPreparationActive = true
    overviewState.usesWorkspaceParking = false
    for index in state.monitors.indices where restoresAllMonitors || affectedMonitorIDs.contains(state.monitors[index].id) {
      for workspaceIndex in state.monitors[index].workspaces.indices {
        state.monitors[index].workspaces[workspaceIndex].scrollOffset =
          state.monitors[index].workspaces[workspaceIndex].targetScrollOffset
      }
    }
    let generation = commandGeneration
    applyCurrentLayout(monitorIDs: restoresAllMonitors ? nil : affectedMonitorIDs, asynchronousPositions: true,
      updateVisibility: true, positionTimeoutSeconds: 0.05,
      stagesVisibleBeforeParking: true,
      postCommitFocus: PostCommitFocus(
        windowID: selectedWindowID,
        inputTimestamp: selectedWindowID == nil ? nil : inputTimestamp,
        cursorWarpWindowID: config.input.mouseFollowsFocus ? selectedWindowID : nil,
        cursorWarpInputTimestamp: config.input.mouseFollowsFocus ? inputTimestamp : nil,
        isCursorWarpCurrent: { [weak self] in
          guard let self else { return false }
          return overviewToggleState.selectionWarpIsCurrent(overviewGeneration)
            && commandGeneration == generation
            && state.selectedWindowID(on: monitorID) == selectedWindowID
        }),
      forcingFloatingFrameWritesFor: overviewFloatingFrameWriteIDs,
      source: "overview-exit-prepare")
    persistTopology()
    updateMenuBar()
    updateOverviewIfOpen()
    // A full-screen window shows alone on its Space: the others there are unreadable
    // through Accessibility and would only time out, losing the zoom.
    let windowIDs = selectedWindowID.map(state.nativeFullscreenWindowIDs.contains) == true ? [] : Set(state.monitors.filter { restoresAllMonitors || affectedMonitorIDs.contains($0.id) }.flatMap {
      $0.workspaces.flatMap { $0.columns.flatMap(\.windows) + $0.floatingWindows }
    })
    Task { @NavigationActor [weak self] in
      for attempt in 0..<150 {
        guard let self, overviewToggleState.isCurrentSession(overviewGeneration) else { return }
        if commandGeneration != generation {
          finishOverviewExit(overviewGeneration: overviewGeneration)
          return
        }
        let ready = platform.overviewExitFramesReady(windowIDs: windowIDs)
        if ready || attempt == 149 {
          if !ready { platform.recordPerformanceTrace("overview-exit-prepare-timeout") }
          finishOverviewExit(overviewGeneration: overviewGeneration, nativeFramesReady: ready)
          return
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
  }

  private func finishOverviewExit(overviewGeneration: UInt64?, nativeFramesReady: Bool = false) {
    DispatchQueue.main.async { [weak self] in
      if nativeFramesReady, let overviewGeneration,
        self?.overviewController?.sessionGeneration == overviewGeneration {
        self?.overviewToggleState.completeSelectionExit(overviewGeneration)
      }
      self?.overviewController?.selectionCommitCompleted(sessionGeneration: overviewGeneration, nativeFramesReady: nativeFramesReady)
    }
  }

  private func dropFromOverview(
    windowID: WindowID,
    appID: String,
    sourceMonitorID: MonitorID,
    sourceWorkspaceID: WorkspaceID,
    target: OverviewDropTarget
  ) {
    let inputTimestamp = ProcessInfo.processInfo.systemUptime
    do {
      let result = try applyOverviewDrop(
        OverviewWindowIntent(
          windowID: windowID,
          expectedAppID: appID,
          sourceMonitorID: sourceMonitorID,
          sourceWorkspaceID: sourceWorkspaceID
        ),
        target: target,
        viewports: viewportsByMonitor,
        floatingFrames: floatingWindowFrames,
        state: &state
      )
      commandGeneration &+= 1
      latestCommandInputTimestamp = inputTimestamp
      activeMonitorID = result.monitorID
      for (windowID, frame) in result.floatingFrameUpdates {
        floatingWindowFrames[windowID] = frame
      }
      focus.queueCommand(nil)
      invalidateSubmittedCommandFocus()
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(nil)
      preemptMouseGesture()
      synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
      snapScrollOffsetsToTargets()
      noteResizedParkedWindows(around: windowID, from: sourceWorkspaceID)
      let affectedMonitorIDs: Set<MonitorID> = [sourceMonitorID, result.monitorID]
      applyCurrentLayout(
        monitorIDs: affectedMonitorIDs,
        asynchronousPositions: true,
        updateVisibility: true,
        positionTimeoutSeconds: 0.05,
        stagesVisibleBeforeParking: true,
        postCommitFocus: PostCommitFocus(
          windowID: result.focusedWindowID, inputTimestamp: inputTimestamp),
        forcingFloatingFrameWritesFor: Set(result.floatingFrameUpdates.keys),
        source: "overview-drop"
      )
      persistTopology()
      updateMenuBar()
      presentOverview(droppedWindowID: windowID)
      refreshRecentWindowsIfOpen()
      needsDesktopSync = true
    } catch {
      platform.recordPerformanceTrace("overview-drop-rejected error=\(error)")
      presentOverview(droppedWindowID: windowID)
      refreshRecentWindowsIfOpen()
    }
  }
}

/// What `status` says of Screen Recording. The Overview learns it when it opens; until then the grant itself answers.
func screenRecordingStatus(
  previewsEnabled: Bool, overview: OverviewPreviewPermissionState?, isGranted: () -> Bool
) -> OverviewPreviewPermissionState {
  guard previewsEnabled else { return .disabled }
  if let overview, overview == .granted || overview == .denied { return overview }
  return isGranted() ? .granted : .notDetermined
}

extension Daemon {
  var screenRecordingStatus: OverviewPreviewPermissionState {
    DefiDaemon.screenRecordingStatus(previewsEnabled: config.overview.windowPreviews, overview: overviewState.permission,
      isGranted: { ScreenCaptureAccess.shared.isGranted() })
  }
}

struct OverviewPresentationState: Equatable, Sendable {
  var sessionGeneration: UInt64 = 0
  var renderPerformance = "none"
  var captureCache = "none"
  var surfaceTransitions = 0
  var surfaceFallbacks = 0
  var previewClosings = 0
  var openingTransitionHistory = "none"
  var isOpen = false
  var usesWorkspaceParking = false
  var panelCount = 0
  var retainedPanelCount = 0
  var permission: OverviewPreviewPermissionState?
  var captures = 0
  var previews = 0
  var memoryBytes = 0
  var failures = 0
  var firstPreviewMs: Double?
  var lastPreviewMs: Double?
  var receivedPreviews = 0
}
