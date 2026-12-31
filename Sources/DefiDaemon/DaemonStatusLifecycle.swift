import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog
import DefiUI

@NavigationActor
extension Daemon {
  /// Records the `diagnostic-mark` payload when a slow interaction was just
  /// observed; rate-limited so it cannot cost the input path or the disk.
  func autoMark(reason: String) {
    guard diagnostics.reserveAutoMark() else { return }
    diagnostics.mark(
      status: status(),
      trace: platform.frameCoordinatorTrace,
      autoReason: reason
    )
  }

  func status() -> String {
    let managedCount = state.windows.values.filter { !$0.floating || $0.forceTiling }.count
    let floatingCount = state.windows.count - managedCount
    let workspace =
      activeMonitorID
      .flatMap { id in state.monitors.first(where: { $0.id == id }) }
      .map(\.activeWorkspace.rawValue)
      ?? "none"
    let hotKeyState =
      hotKeys?.isHotKeyCaptureEnabled == true
      ? "enabled"
      : "disabled"
    let bindingCount = hotKeys?.bindingCount ?? 0
    let capturedHotKeyCount = hotKeys?.capturedKeyCount ?? 0
    let tapReenableCount = hotKeys?.tapReenableCount ?? 0
    let pointerTransitionCount = hotKeys?.pointerTransitionCount ?? 0
    let overviewOpen = overviewState.isOpen
    let overviewPanels = overviewState.panelCount
    let overviewPermission = screenRecordingStatus.rawValue
    let overviewCaptures = overviewState.captures
    let overviewPreviews = overviewState.previews
    let overviewPreviewCacheMiB = String(
      format: "%.2f",
      Double(overviewState.memoryBytes) / 1_048_576
    )
    let overviewPreviewFailures = overviewState.failures
    let overviewFirstPreviewMs = overviewState.firstPreviewMs.map { String(format: "%.0f", $0) } ?? "none"
    let overviewLastPreviewMs = overviewState.lastPreviewMs.map { String(format: "%.0f", $0) } ?? "none"
    let cursorWarps = platform.cursorWarpPerformance
    let resize =
      activelyResizedWindowID.map { String($0.rawValue) }
      ?? "none"
    let focused =
      activeMonitorID
      .flatMap { state.selectedWindowID(on: $0) }
      .map { String($0.rawValue) }
      ?? "none"
    let fullscreenWindowIDs = state.nativeFullscreenWindowIDs.sorted {
      $0.rawValue < $1.rawValue
    }.map { String($0.rawValue) }.joined(separator: ",")
    let viewports = viewportsByMonitor
    var oversizedWindowIDs: [WindowID] = []
    for monitor in state.monitors {
      guard let viewport = viewports[monitor.id] else { continue }
      let settings = state.layout(on: monitor.id)
      for workspace in monitor.workspaces {
        oversizedWindowIDs += oversizedStackWindowIDs(
          in: workspace, windowsByID: state.windows, viewport: viewport, settings: settings)
      }
    }
    let oversizedWindows = oversizedWindowIDs
      .filter { !state.nativeFullscreenWindowIDs.contains($0) }
      .map(\.rawValue).sorted().map(String.init).joined(separator: ",")
    let driftDetails = targetMismatches.prefix(6).map { mismatch in
      let dx = Int((mismatch.actual.x - mismatch.target.x).rounded())
      let dy = Int((mismatch.actual.y - mismatch.target.y).rounded())
      let dw = Int((mismatch.actual.width - mismatch.target.width).rounded())
      let dh = Int((mismatch.actual.height - mismatch.target.height).rounded())
      let app = state.windows[mismatch.windowID]?.appID ?? "unknown"
      return "\(mismatch.windowID.rawValue)@\(app):\(dx),\(dy),\(dw),\(dh)"
    }.joined(separator: ";")
    let parking = platform.parkingPerformance
    let initialSettlement = platform.initialSettlementPerformance
    let frameCommit = platform.frameCommitPerformance
    let borders = platform.windowBorderPerformance
    let borderOpacity = String(format: "%.2f", borders.activeOpacity)
    let borderSurfaceMiB = String(
      format: "%.2f",
      Double(borders.estimatedSurfacePixels * 4) / 1_048_576
    )
    let commandMS = String(format: "%.2f", lastCommandDurationMS)
    let commandLatency = platform.commandLatencyPerformance
    func latencyStatus(_ value: LatencyPercentiles) -> String {
      let p50 = String(format: "%.2f", value.p50MS)
      let p95 = String(format: "%.2f", value.p95MS)
      let p99 = String(format: "%.2f", value.p99MS)
      return "\(value.count)/\(p50)/\(p95)/\(p99)"
    }
    let frameMS = String(format: "%.2f", platform.frameApplyDurationMS)
    let snapshotPerformance = platform.windowSnapshotPerformance
    let attributeReads = platform.windowAttributeReadPerformance
    let observationCoverage = platform.desktopObservationCoverage
    let snapshotMS = String(
      format: "%.2f",
      snapshotPerformance.lastDurationMS
    )
    let snapshotMaxMS = String(
      format: "%.2f",
      snapshotPerformance.maximumDurationMS
    )
    let snapshotP50MS = String(
      format: "%.2f",
      snapshotPerformance.p50DurationMS
    )
    let snapshotP95MS = String(
      format: "%.2f",
      snapshotPerformance.p95DurationMS
    )
    let snapshotCGMS = String(
      format: "%.2f",
      snapshotPerformance.lastCGCopyDurationMS
    )
    let snapshotCGMaxMS = String(
      format: "%.2f",
      snapshotPerformance.maximumCGCopyDurationMS
    )
    let applicationInventoryP50MS = String(
      format: "%.2f",
      snapshotPerformance.applicationInventoryP50MS
    )
    let applicationInventoryP95MS = String(
      format: "%.2f",
      snapshotPerformance.applicationInventoryP95MS
    )
    let applicationWindowListP50MS = String(
      format: "%.2f",
      snapshotPerformance.applicationWindowListP50MS
    )
    let applicationWindowListP95MS = String(
      format: "%.2f",
      snapshotPerformance.applicationWindowListP95MS
    )
    let focusPerformance = platform.focusPerformance
    let focusMS = String(format: "%.2f", focusPerformance.durationMS)
    let focusMainMS = String(
      format: "%.2f",
      focusPerformance.mainDurationMS
    )
    let focusRaiseMS = String(
      format: "%.2f",
      focusPerformance.raiseDurationMS
    )
    let focusActivateMS = String(
      format: "%.2f",
      focusPerformance.activationDurationMS
    )
    let axFramePerformance = platform.frameCoordinatorPerformance
    let axFrameMS = String(format: "%.2f", axFramePerformance.lastDurationMS)
    let axFrameMaxMS = String(format: "%.2f", axFramePerformance.maximumDurationMS)
    let displayHz = Int(activeDisplayRefreshRate.rounded())
    let timerHz = Int(timerFrequencyHz.rounded())
    let observedCommitMaxMS = String(
      format: "%.2f",
      frameCommit.maximumObservedLatencyMS
    )
    let focusedColumnState: String = {
      guard let monitorID = activeMonitorID,
        let monitor = state.monitors.first(where: { $0.id == monitorID }),
        let workspace = monitor.workspaces.first(
          where: { $0.id == monitor.activeWorkspace }
        ),
        workspace.columns.indices.contains(workspace.focusedColumn)
      else {
        return "none"
      }
      let column = workspace.columns[workspace.focusedColumn]
      return
        "\(columnWidthStatus(column.width))/pre-max:\(column.preMaximizedWidth.map(columnWidthStatus) ?? "none")/pin:\(column.pin?.rawValue ?? "none")"
    }()
    let bundle = DiagnosticRecorder.bundleVersion
    let accessibility = platform.accessibilityStateForStatus
    let blocker = windowManagementBlocker(accessibility: accessibility)
    let displaySizes = displaySizeDescription(latestMonitors)
    let conflictingWindowManagers = ConflictingWindowManager.running()
      .map(\.name)
      .joined(separator: ",")
    return
      "running session=\(desktopSessionActive ? "active" : "inactive") monitors=\(latestMonitors.count)[\(displaySizes)] windows=\(managedCount) floating=\(floatingCount) workspace=\(workspace) focused=\(focused) fullscreenSuspended=\(state.nativeFullscreenWindowIDs.count)[\(fullscreenWindowIDs)] columnWidth=\(focusedColumnState) menuBar=\(config.menuBar.enabled ? "installed" : "missing") hotkeys=\(hotKeyState) bindings=\(bindingCount) captured=\(capturedHotKeyCount) processed=\(processedHotKeyCount) queued=\(pendingHotKeyCommands.count) tapReenables=\(tapReenableCount) cheatsheet=\(cheatsheetState.isVisible ? "open" : "closed") overview=\(overviewOpen ? "open" : "closed") overviewPanels=\(overviewPanels) overviewRetainedPanels=\(overviewState.retainedPanelCount) overviewPreviewConfig=\(config.overview.windowPreviews) overviewPermission=\(overviewPermission) overviewCaptures=\(overviewCaptures) overviewPreviews=\(overviewPreviews) windowCaptureMiB=\(overviewPreviewCacheMiB) overviewPreviewFailures=\(overviewPreviewFailures) overviewFirstPreviewMs=\(overviewFirstPreviewMs) overviewLastPreviewMs=\(overviewLastPreviewMs) overviewReceivedPreviews=\(overviewState.receivedPreviews) events=\(observedPlatformEventCount) focusDedup=\(ignoredRedundantNativeFocusCount) closeFocusPreserved=\(preservedWindowRemovalFocusCount) displayEvents=\(displayConfigurationEventCount) displayRetries=\(pendingDisplaySyncDeadlines.count) drift=\(targetMismatches.count)[\(driftDetails)] resize=\(resize) visibility=topology-parking hidden=\(platform.hiddenWindowCount) borders=\(borders.visible) borderNodes=\(borders.allocated) borderDormant=\(borders.dormant) borderOpacity=\(borderOpacity) borderSurfaceMiB=\(borderSurfaceMiB) borderCapture=\(borders.captureEnabled) borderPlans=\(borders.appliedPlans) borderSkips=\(borders.skippedPlans) borderGeometry=\(borders.geometryUpdates) snapshots=\(snapshotPerformance.full)/\(snapshotPerformance.incremental)/\(snapshotPerformance.cached) appInventories=\(snapshotPerformance.applicationInventories) snapshotMs=\(snapshotMS) snapshotMaxMs=\(snapshotMaxMS) snapshotCG=\(snapshotPerformance.cgCopies)/\(snapshotCGMS)/\(snapshotCGMaxMS) axReads=\(attributeReads.batched)/\(attributeReads.fallback) parkingChecks=\(parking.checks) parkingRepairs=\(parking.repairs) initialChecks=\(initialSettlement.checks) initialRepairs=\(initialSettlement.repairs) settling=\(frameCommit.settling) deferredCommits=\(frameCommit.deferred) observedCommits=\(frameCommit.observed) observedCommitMaxMs=\(observedCommitMaxMS) slowApps=\(platform.latencySensitiveProcessCount) slowAppDetails=[\(platform.latencySensitiveProcessDescription)] axAppDetails=[\(platform.processLatencyDescription)] posWrites=\(platform.successfulPositionWriteCount) stalePos=\(platform.skippedStalePositionWriteCount) droppedFrames=\(platform.droppedPositionFrameCount) sizeWrites=\(platform.successfulSizeWriteCount) displayHz=\(displayHz) timerHz=\(timerHz) axPending=\(platform.windowProxiesMoving) axFrameMs=\(axFrameMS) axFrameMaxMs=\(axFrameMaxMS) axSlowFrames=\(axFramePerformance.slowFrames) focusPending=\(platform.hasPendingFocusWrite) focusFast=\(focusPerformance.fastPaths) focusCancelled=\(focusPerformance.cancelled) focusRetries=\(focusPerformance.retries) focusMainMs=\(focusMainMS) focusRaiseMs=\(focusRaiseMS) focusActivateMs=\(focusActivateMS) animating=\(platform.windowProxiesMoving) commandMs=\(commandMS) frameMs=\(frameMS) focusMs=\(focusMS)"
      + " oversized-stack-windows=\(oversizedWindows.isEmpty ? "none" : oversizedWindows)"
      + " displayArrangement=\(displayArrangementStatus) displayPointerWarps=\(displayPointerRouter.warpCount)"
      + " overviewRender=\(overviewState.renderPerformance) windowCaptures=\(overviewState.captureCache) overviewSurfaceTransitions=\(overviewState.surfaceTransitions) overviewSurfaceFallbacks=\(overviewState.surfaceFallbacks) overviewPreviewClosings=\(overviewState.previewClosings)"
      + " overviewOpening=\(overviewState.openingTransitionHistory)"
      + " topologyObservers=\(platform.hasReliableWindowTopologyObservation) appWindowLists=\(snapshotPerformance.applicationWindowListReads)"
      + " appLifecycleObservers=\(platform.hasReliableApplicationLifecycleObservation) appInventoryInterval=\(Int(platform.recommendedApplicationInventoryRefreshInterval))"
      + " desktopObservers=\(platform.hasReliableDesktopObservation)"
      + " observationFailures=\(platform.notificationObservationFailureSummary)"
      + " observerCoverage=\(observationCoverage.applicationObservers)/\(observationCoverage.applications):\(observationCoverage.topologyWindows)/\(observationCoverage.requiredTopologyWindows):\(observationCoverage.frameWindows)/\(observationCoverage.requiredFrameWindows)"
      + " windowMetadata=\(attributeReads.metadata)/\(attributeReads.metadataReuses)"
      + " windowIDs=private:\(platform.successfulPrivateWindowIDLookupCount)/fallback:\(platform.publicWindowIDLookupFallbackCount)/available:\(platform.privateWindowIDLookupStatus)"
      + " windowBounds=private:\(platform.successfulPrivateWindowBoundsLookupCount)/fallback:\(platform.privateWindowBoundsLookupFallbackCount)/available:\(platform.isPrivateWindowBoundsLookupAvailable)"
      + " windowConstraints=private:\(platform.successfulPrivateWindowConstraintLookupCount)/fallback:\(platform.privateWindowConstraintLookupFallbackCount)/available:\(platform.isPrivateWindowConstraintLookupAvailable)"
      + " snapshotP50/P95=\(snapshotP50MS)/\(snapshotP95MS)"
      + " snapshotComponents=\(applicationInventoryP50MS)/\(applicationInventoryP95MS):\(applicationWindowListP50MS)/\(applicationWindowListP95MS)"
      + " focusFollowsMouse=\(config.input.focusFollowsMouse) mouseFollowsFocus=\(config.input.mouseFollowsFocus) pointerTransitions=\(pointerTransitionCount) pointerFocus=\(pointerFocusAppliedCount)/\(pointerFocusObservedCount) pointerIgnored=\(pointerFocusIgnoredCount) cursorWarps=\(cursorWarps.applied)/\(cursorWarps.skipped)/\(cursorWarps.failed)"
      + " commandLatency=started:\(commandLatency.started)/superseded:\(commandLatency.superseded)"
      + " inputPlanN/P50/P95/P99=\(latencyStatus(commandLatency.plan))"
      + " inputWriteN/P50/P95/P99=\(latencyStatus(commandLatency.firstWrite))"
      + " inputObservedN/P50/P95/P99=\(latencyStatus(commandLatency.firstObservation))"
      + " inputConvergedN/P50/P95/P99=\(latencyStatus(commandLatency.convergence))"
      + " inputFocusN/P50/P95/P99=\(latencyStatus(commandLatency.focus))"
      + " windowDiscovery{\(platform.windowDiscoveryStatus)}"
      + " version=\(bundle.version)+\(bundle.build)"
      + " accessibility=\(accessibility.statusName)"
      + " windowManagement=\(blocker == nil)" + (blocker.map { " windowManagementBlockedBy=\($0.rawValue)" } ?? "")
      + " conflictingWindowManagers=[\(conflictingWindowManagers)]"
  }

  private func columnWidthStatus(_ width: ColumnWidth) -> String {
    switch width {
    case .fraction(let fraction):
      "fraction:\(String(format: "%.3f", fraction))"
    case .pixels(let pixels):
      "pixels:\(String(format: "%.1f", pixels))"
    }
  }

  func updateMenuBar() {
    let deskFrames = routingMonitorFrames
    let focusedID = activeMonitorID ?? state.monitors.first?.id
    let monitors = state.monitors
      .sorted { (deskFrames[$0.id]?.x ?? 0) < (deskFrames[$1.id]?.x ?? 0) }
      .map { monitor in
        let strip = config.menuBar.columns && monitor.id == focusedID ? menuStrip(monitor) : nil
        return MenuMonitor(
          id: monitor.id.rawValue, isFocused: monitor.id == focusedID,
          activeWorkspace: monitor.activeWorkspace.rawValue,
          workspaces: monitor.workspaces.enumerated().map { offset, workspace in
            MenuWorkspace(id: workspace.id.rawValue, label: workspace.name ?? String(offset + 1),
              icon: workspace.name.map { config.workspaces.icons[$0] ?? "square.grid.2x2" },
              position: offset + 1, isEmpty: state.holdsOnlyCarriedWindows(workspace))
          },
          columns: strip?.columns ?? [], focusedColumn: strip?.focused, screenWidth: strip?.width ?? 0)
      }
    let menuBarConfig = config.menuBar
    // Most commands leave the menu bar as it was: no main-thread hop for them.
    if lastMenuBarUpdate?.monitors != monitors || lastMenuBarUpdate?.config != menuBarConfig {
      lastMenuBarUpdate = (monitors, menuBarConfig)
      DispatchQueue.main.async { [menuBar] in
        menuBar.update(monitors: monitors, config: menuBarConfig)
      }
    }
    announceWorkspaceSwitch()
    publishWorkspaceStateIfNeeded()
  }

  /// The active workspace's columns where its scroll is heading, so the item never redraws per animation frame.
  private func menuStrip(_ monitor: Monitor) -> (columns: [MenuColumn], focused: Int?, width: Double)? {
    guard let viewport = viewportsByMonitor[monitor.id],
      let workspace = monitor.workspaces.first(where: { $0.id == monitor.activeWorkspace })
    else { return nil }
    let settings = state.layout(on: monitor.id)
    let inner = max(settings.innerHorizontalGap, 0)
    var heading = workspace
    heading.scrollOffset = workspace.targetScrollOffset
    let slots = columnSlots(heading, viewport: viewport, windowsByID: state.windows, settings: settings)
    var columns: [MenuColumn] = []
    var focused: Int?
    for (index, (column, slot)) in zip(workspace.columns, slots).enumerated() {
      // Slots include the gaps; the menu bar maps the windows onto the screen.
      let (x, columnWidth) = (slot.x + inner - viewport.x, max(slot.width - 2 * inner, 1))
      guard let windowID = column.windows.indices.contains(column.focusedWindow)
        ? column.windows[column.focusedWindow] : column.windows.first
      else { continue }
      if index == workspace.focusedColumn, workspace.focusedLayer == .tiled { focused = columns.count }
      let shown = column.isTabbed ? [windowID] : column.windows
      columns.append(MenuColumn(x: x, width: columnWidth,
        windows: shown.map { MenuWindow(id: $0.rawValue, processID: state.windows[$0]?.processID) },
        focusedWindow: shown.firstIndex(of: windowID) ?? 0, tabbed: column.isTabbed))
    }
    return (columns, focused, viewport.width)
  }

  var activeDisplayRefreshRate: Double {
    let refreshRate =
      activeMonitorID
      .flatMap { monitorID in
        latestMonitors.first(where: { $0.id == monitorID })?.refreshRateHz
      }
      ?? latestMonitors.first?.refreshRateHz
      ?? 60
    return min(max(refreshRate, 30), 240)
  }

  /// Puts off due watchdogs while the Mac is left alone. The tick itself stays, to notice its return.
  func restWatchdogs(now: TimeInterval) {
    let due = min(nextPeriodicWindowRefreshAt, nextWindowListRefreshAt, nextApplicationInventoryRefreshAt)
    guard now >= due, platform.hasReliableDesktopObservation,
      platform.hasReliableApplicationLifecycleObservation,
      platform.recommendedGlobalWindowListRefreshInterval >= 1,
      watchdogRest.holds(
        at: now, eventCount: observedPlatformEventCount, latestInputAt: platform.latestHumanInputAt)
    else { return }
    let next = now + reliableObservationRefreshInterval(reliableObservation: true)
    nextPeriodicWindowRefreshAt = max(nextPeriodicWindowRefreshAt, next)
    nextWindowListRefreshAt = max(nextWindowListRefreshAt, next)
    nextApplicationInventoryRefreshAt = max(nextApplicationInventoryRefreshAt, next)
  }

  func scheduleIdleTick() {
    let delay = idleTickDelay(now: ProcessInfo.processInfo.systemUptime)
    scheduleTimer(after: delay, leeway: max(0.03, delay / 10))
  }

  func idleTickDelay(now: TimeInterval) -> TimeInterval {
    let userInputAt = platform.userInputTracker.latestEventTimestamp
    let delay = idleDesktopRefreshDelay(
      now: now,
      latestInputAt: userInputAt,
      deadlinesAndIntervals: [
        (nextPeriodicWindowRefreshAt, reliableObservationRefreshInterval(
          reliableObservation: platform.hasReliableDesktopObservation)),
        (nextWindowListRefreshAt, platform.recommendedGlobalWindowListRefreshInterval),
        (platform.nextWindowDiscoveryRetryAt ?? .infinity, 0.1),
        (platform.nextFrameCommitVerificationAt ?? .infinity, 0.1),
        (nextApplicationInventoryRefreshAt,
          platform.recommendedApplicationInventoryRefreshInterval),
      ]
    )
    // A layout applied while a sync waits must not put its wake-up off.
    return followUpWakeAt.map { min(delay, max($0 - now, 0)) } ?? delay
  }

  /// One tick, then none until something asks for more.
  func scheduleTimer(after delay: TimeInterval, leeway: TimeInterval = 0.004) {
    timer?.schedule(deadline: .now() + delay, leeway: .milliseconds(Int(leeway * 1_000)))
    timerFrequencyHz = 0
  }

  func setTimerFrequency(_ frequencyHz: Double) {
    let frequencyHz = min(max(frequencyHz, 1), 240)
    guard abs(timerFrequencyHz - frequencyHz) >= 0.5 else { return }
    replaceTimer(frequencyHz: frequencyHz)
  }

  func replaceTimer(frequencyHz: Double) {
    let frequencyHz = desktopTimerFrequency(
      requested: frequencyHz, sessionActive: desktopSessionActive
    )
    guard frequencyHz > 0 else {
      timer?.schedule(deadline: .distantFuture)
      timerFrequencyHz = 0
      return
    }
    let intervalNanoseconds = max(Int(1_000_000_000 / frequencyHz), 1)
    let leewayNanoseconds = frequencyHz <= 10
      ? intervalNanoseconds / 10
      : max(intervalNanoseconds / 20_000, 250_000)
    // The first tick waits one interval: callers that need one now call scheduleTick().
    if let timer {
      timer.schedule(
        deadline: .now() + .nanoseconds(intervalNanoseconds),
        repeating: .nanoseconds(intervalNanoseconds),
        leeway: .nanoseconds(leewayNanoseconds)
      )
      timerFrequencyHz = frequencyHz
      return
    }
    let timer = DispatchSource.makeTimerSource(queue: NavigationActor.shared.queue)
    timer.schedule(
      deadline: .now() + .nanoseconds(intervalNanoseconds),
      repeating: .nanoseconds(intervalNanoseconds),
      leeway: .nanoseconds(leewayNanoseconds)
    )
    timer.setEventHandler { [weak self] in
      NavigationActor.assumeIsolated { self?.tick() }
    }
    timer.resume()
    self.timer = timer
    timerFrequencyHz = frequencyHz
  }

  func installSignalHandlers() {
    for signalNumber in [SIGINT, SIGTERM] {
      signal(signalNumber, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: NavigationActor.shared.queue)
      let handler = DispatchWorkItem(qos: .userInitiated, flags: []) { [weak self] in
        NavigationActor.assumeIsolated {
          self?.requestShutdown()
        }
      }
      source.setEventHandler(handler: handler)
      source.resume()
      signalSources.append(source)
    }
  }

  @discardableResult
  func beginWindowRestoration() -> Bool {
    guard !restorationInFlight else { return false }
    restorationInFlight = true
    cancelPendingCommandFrameRead()
    commandGeneration &+= 1
    desktopSessionGeneration &+= 1
    pointerHitTestTask?.cancel()
    pointerHitTestTask = nil
    pointerResumeTask?.cancel()
    pointerResumeTask = nil
    focus.interrupt()
    invalidateSubmittedCommandFocus()
    invalidateSubmittedWorkspaceFocus()
    cancelSubmittedPointerFocus()
    platform.invalidateFocusStateForDisplayChange()
    pendingHotKeyCommands.removeAll(keepingCapacity: true)
    return true
  }

  func restoreAllWindows(restoringDisplays: Bool = false, alreadyClaimed: Bool = false) async {
    if !alreadyClaimed {
      while !beginWindowRestoration() { try? await Task.sleep(for: .milliseconds(10)) }
    }
    defer {
      restorationInFlight = false
      if !shouldShutdown, desktopSessionActive {
        needsDesktopSync = true
        synchronizeDesktop(forceFullWindowRefresh: true, forceWindowListRefresh: true,
          forceApplicationInventoryRefresh: true)
        scheduleTick()
        if timerFrequencyHz == 0 { scheduleIdleTick() }
      }
    }

    await platform.prepareForRestore()
    let restoredDisplayFrames = restoringDisplays
      ? await displayArrangement.restore()
      : Dictionary(uniqueKeysWithValues: latestMonitors.map { ($0.id, $0.physicalFrame) })
    let assignments = windowRestorationAssignments(
      state: state,
      monitors: latestMonitors,
      restoredDisplayFrames: restoredDisplayFrames,
      floatingFrames: floatingWindowFrames,
      originalFrameEdges: restoringDisplays
        ? Dictionary(uniqueKeysWithValues: latestMonitors.map { ($0.id, effectiveReservedEdges(for: $0.id)) }) : nil
    )
    platform.apply(assignments, skipping: state.nativeFullscreenWindowIDs)
    // Drain terminal effects before the process exits; do not occupy the navigation executor.
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while platform.hasPendingFrameWrites && ProcessInfo.processInfo.systemUptime < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    guard restoringDisplays else { return }
    // A window its application did not move is still tiled: the next daemon needs its own frame.
    state.forgetOriginalFrames(of: assignments.map(\.windowID).filter { !platform.frameWriteIsUnanswered(for: $0) })
    saveTopology(sessionTopology)
  }

  func requestShutdown() {
    guard !shouldShutdown else { return }
    shouldShutdown = true
    shutdown()
  }

  func shutdown() {
    guard shutdownTask == nil else { return }
    shutdownTask = Task { await finishShutdown() }
  }

  /// A parked floating window's frame lives only in memory; without it the next daemon pins the
  /// window to the screen edge where it is parked.
  func saveTopologyForHandoff() {
    var topology = sessionTopology
    topology.floatingWindowFrames = floatingWindowFrames
    if platform.frontmostProcessID == getpid() {
      topology.keyedNativeFullscreenWindowID = activeMonitorID.flatMap { state.selectedWindowID(on: $0) }
    }
    saveTopology(topology)
  }

  private func saveTopology(_ topology: WorkspaceTopology) {
    do { try topologyStore.save(topology, sessionID: topologySessionID) } catch {
      log("workspace topology persistence failed: \(error)")
    }
  }

  private func finishShutdown() async {
    platform.enqueuePresentation { $0.presentStopReadingScreen() }
    await accessibilityPermissionMonitor.stop()
    handleCheatsheetInput(.dismiss)
    closeRecentWindows()
    configReloadTask?.cancel()
    configWatcher?.stop()
    timer?.cancel()
    ipcSource?.cancel()
    flushPendingTopologyWrite()
    platform.finishCommandDiagnostics()
    diagnostics.flush()
    platform.enqueuePresentation { $0.presentHideWindowBorders() }
    platform.enqueuePresentation { $0.presentHideNativeFullscreenPlaceholders() }
    if handsOffWindows {
      saveTopologyForHandoff()
      await platform.prepareForRestore()
      _ = await displayArrangement.restore()
    } else {
      await restoreAllWindows(restoringDisplays: true)
    }
    server.removeSocketFile()
    log(handsOffWindows ? "stopped; windows left for the next daemon" : "stopped; windows restored")
    endScreenReads()
    exit(0)
  }

  func log(_ message: String) {
    FileHandle.standardError.write(Data("[defi] \(message)\n".utf8))
  }
}

/// Event callbacks wake the daemon immediately; this deadline only drives
/// watchdog discovery when the desktop has no work in flight.
func idleDesktopRefreshDelay(
  now: TimeInterval,
  latestInputAt: TimeInterval,
  deadlinesAndIntervals: [(deadline: TimeInterval, interval: TimeInterval)]
) -> TimeInterval {
  let deadline = deadlinesAndIntervals.map { entry in
    observationWatchdogReadyAt(deadline: entry.deadline, interval: entry.interval, latestInputAt: latestInputAt)
  }.min() ?? now + 30
  return max(deadline - now, 0.3)
}

func followUpTimerFrequency(
  backoffSteps: Int, unchangedDuration: TimeInterval, focusPending: Bool
) -> Double {
  if !focusPending && unchangedDuration >= 2 { return 2 }
  return [60.0, 30.0, 15.0][min(max(backoffSteps, 0), 2)]
}

/// How long a desktop sync stays quiet after a command.
let desktopSyncCommandQuietPeriod: TimeInterval = 0.3

/// How long a desktop sync has to wait before a tick can start it, or nil when one can now. A motion's end
/// ticks by itself; half a second is only a safety net.
func desktopSyncWait(
  moving: Bool, frameDebtPending: Bool, sinceLatestCommand: TimeInterval
) -> TimeInterval? {
  if moving { return 0.5 }
  guard !frameDebtPending, sinceLatestCommand < desktopSyncCommandQuietPeriod else { return nil }
  return max(desktopSyncCommandQuietPeriod - max(sinceLatestCommand, 0), 0.001)
}

/// The last command that asked for a focus: its input time, and the app of its window.
struct CommandFocus {
  let at: TimeInterval, processID: pid_t?
}

/// How long the native focus events that follow a focus Defi asked for wait for each other, or nil when there is
/// nothing to wait for: an app answers a read some 35 ms late while it takes the focus, and the events of
/// meanwhile then cost a second one. Under the 50 ms of `nativeFocusRefreshDelays`, which asks for a read too.
func focusEchoWait(sinceCommandFocus: TimeInterval, newerHumanIntent: Bool) -> TimeInterval? {
  let wait = 0.045 - sinceCommandFocus
  return newerHumanIntent || sinceCommandFocus < 0 || wait <= 0 ? nil : max(wait, 0.001)
}

/// A click or another choice since a focus Defi asked for. The activation of the app it asked for is Defi's own doing.
func hasNewerFocusIntent(than command: CommandFocus, input: UserInputTracker.Snapshot, activation: UserInputTracker.ApplicationActivation?) -> Bool {
  (input.latestFocusIntent?.timestamp ?? 0) > command.at
    || activation.map { $0.timestamp > command.at && $0.processID != command.processID } == true
}

func desktopTimerFrequency(requested: Double, sessionActive: Bool) -> Double {
  sessionActive ? min(max(requested, 1), 240) : 0
}

/// Use CoreGraphics' observed post-restore origins; NSScreen may still cache the
/// technical arrangement until its next notification. Preserve the known insets.
/// With `originalFrameEdges`, tiled windows return to the frames they had before Defi.
func windowRestorationAssignments(
  state: RuntimeState,
  monitors: [MonitorSnapshot],
  restoredDisplayFrames: [MonitorID: Rect],
  floatingFrames: [WindowID: Rect],
  originalFrameEdges: [MonitorID: ReservedEdges]? = nil
) -> [FrameAssignment] {
  var assignments: [FrameAssignment] = []
  for monitor in state.monitors {
    guard let previous = monitors.first(where: { $0.id == monitor.id }),
      let physical = restoredDisplayFrames[monitor.id]
    else { continue }
    var viewport = previous.frame
    viewport.x += physical.x - previous.physicalFrame.x
    viewport.y += physical.y - previous.physicalFrame.y
    viewport.width += physical.width - previous.physicalFrame.width
    viewport.height += physical.height - previous.physicalFrame.height
    let settings = state.layout(on: monitor.id)
    let originalViewport = originalFrameEdges.map {
      viewportByApplyingReservedEdges(viewport, edges: $0[monitor.id] ?? ReservedEdges())
    }
    for var workspace in monitor.workspaces {
      workspace.scrollOffset = 0
      let windows = workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] }
      assignments.append(contentsOf: computeLayout(
        workspace: workspace, viewport: viewport, windows: windows,
        settings: settings
      ).filter { !state.nativeFullscreenWindowIDs.contains($0.windowID) }.map { tiled in
        guard let originalViewport, let original = state.originalFrames[tiled.windowID] else { return tiled }
        return FrameAssignment(windowID: tiled.windowID, frame: original.frame(in: originalViewport))
      })
      for windowID in workspace.floatingWindows + (workspace.scratchpadWindows ?? []) {
        guard !state.nativeFullscreenWindowIDs.contains(windowID),
          let frame = floatingFrames[windowID] ?? state.windows[windowID]?.frame
        else { continue }
        assignments.append(FrameAssignment(
          windowID: windowID,
          frame: rebasedFloatingFrame(frame, from: previous.frame, to: viewport)
        ))
      }
    }
  }
  return assignments
}
