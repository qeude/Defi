import DefiCore
import DefiMacOS
import DefiModel
import DefiRuntime
import DefiUI
import Foundation

/// A scroll gesture moving one monitor's strip (sideways) or workspace stack (vertical),
/// as Niri's touchpad swipes do. Shifts are in points along the axis, in global
/// coordinates: positive moves content right, or down.
struct ScrollPan {
  let id: UInt64
  let vertical: Bool
  let fullscreenStep: Bool
  let monitorID: MonitorID
  let workspaceID: WorkspaceID
  let viewport: Rect
  /// Where the overlay drew the content when the gesture began, from rest.
  let start: Double
  let scale: Double
  let bounds: ClosedRange<Double>
  let dimension: Double
  let stiffness: Double
  /// Sideways: the resting offset, and the strip width offsets are measured in.
  let rest: Double
  let stripWidth: Double
  /// Vertical, or a fullscreen single-step swipe: the distance of one step.
  let stepSize: Double
  /// Vertical, or a fullscreen single-step swipe: how many steps back (negative) or forward (positive) it may reach.
  let steps: ClosedRange<Int>
  /// The focus a shortcut had asked for when the fingers took over.
  var interruptedFocus: PendingAnimatedFocus?

  func shift(travel: Double) -> Double {
    rubberBanded(start + travel * scale, bounds: bounds, dimension: dimension, stiffness: stiffness)
  }

  /// How fast the drawn content moves as the fingers lift at `velocity` travel per second, so the
  /// release continues it: past an end, at the rubber band's slope, which fades an outward flick
  /// with the stretch and keeps an inward one pulling back.
  func releaseSpeed(travel: Double, velocity: Double) -> Double {
    let raw = start + travel * scale
    let overshoot = max(bounds.lowerBound - raw, raw - bounds.upperBound, 0)
    let slope = overshoot > 0 ? stiffness / pow(overshoot * stiffness / dimension + 1, 2) : 1
    return min(max(velocity * scale * slope, -10_000), 10_000)
  }

  /// Vertical, or a fullscreen single-step swipe: the step a release lands on, rounded to the
  /// nearest step in reach.
  func step(travel: Double, momentum: Double = 0) -> Int {
    min(max(Int(((start + (travel + momentum) * scale) / -stepSize).rounded()), steps.lowerBound),
      steps.upperBound)
  }

  /// Fullscreen single-step release: commits once past the threshold (matching the HUD and
  /// haptic detent), or on a deliberate flick continuing in the swipe direction; slowing down
  /// or pulling back below the threshold cancels.
  func fullscreenReleaseStep(travel: Double, velocity: Double) -> Int {
    let settled = step(travel: travel)
    if settled != 0 { return settled }
    let scaledTravel = travel * scale
    let scaledVelocity = velocity * scale
    guard scaledTravel * scaledVelocity > 0,
      abs(scaledTravel) >= stepSize * 0.15,
      abs(scaledVelocity) >= 450
    else { return 0 }
    let direction = scaledTravel < 0 ? 1 : -1
    return min(max(direction, steps.lowerBound), steps.upperBound)
  }

  /// Sideways: where a release at `travel` settles, carrying on by `momentum` travel.
  func landing(travel: Double, momentum: Double = 0, workspace: Workspace, windows: [Window],
    settings: LayoutSettings, snaps: Bool) -> (column: Int, offset: Double, focus: ScrollFocus?)? {
    let current = rest - shift(travel: travel) / stripWidth
    let projected = rest - (start + (travel + momentum) * scale) / stripWidth
    return snaps
      ? scrollGestureSnap(workspace: workspace, viewport: viewport, windows: windows, settings: settings,
        rest: rest, current: current, projected: projected)
      : scrollGestureFreeRest(workspace: workspace, viewport: viewport, windows: windows, settings: settings,
        current: current, projected: projected)
  }
}

/// How far a released flick carries, as seconds of its speed: Niri's deceleration (0.997/ms).
let scrollPanProjection = -1 / (1_000 * log(0.997))
/// One full step for a blind fullscreen swipe (commits at half this distance, 120 pts at speed 1).
let fullscreenStepTravel = 240.0

/// The display under the pointer when the gesture starts, as Niri's output under the cursor.
func scrollPanMonitorID(at location: CGPoint, displays: [(MonitorID, Rect)]) -> MonitorID? {
  let point = Rect(x: Double(location.x), y: Double(location.y), width: 0, height: 0)
  return displays.first { $0.1.contains(centerOf: point) }?.0
}

/// Resolves the column `focus-column` will select, matching pinned-column navigation so the
/// fullscreen HUD previews the exact column a release commits to.
func fullscreenColumnDestination(
  _ direction: Direction,
  in workspace: Workspace,
  viewport: Rect,
  windows: [Window],
  settings: LayoutSettings
) -> Int? {
  var copy = workspace
  try? focusColumn(direction, in: &copy, viewport: viewport, windows: windows, settings: settings)
  return copy.focusedColumn == workspace.focusedColumn ? nil : copy.focusedColumn
}

@NavigationActor
extension Daemon {
  func handleScrollGesture(_ action: ScrollGestureAction) {
    guard desktopSessionActive, !shouldShutdown, !restorationInFlight, !overviewState.isOpen else {
      cancelScrollPan()
      return
    }
    switch action {
    case .panBegan(let id, let vertical, let location, _):
      beginScrollPan(id, vertical: vertical, at: location)
    case .panEnded(let id, let travel, let velocity, let timestamp):
      endScrollPan(id, travel: travel, velocity: velocity, timestamp: timestamp)
    case .panCancelled(let id):
      guard let pan = scrollPan, pan.id == id else { return }
      returnScrollPan()
      resumeInterruptedFocus(pan)
    case .focusColumn(let direction, let timestamp):
      _ = handle("focus-column \(direction.rawValue)", inputTimestamp: timestamp, fromGesture: true)
    case .focusWorkspace(let direction, let timestamp):
      _ = handle("focus-workspace \(direction.rawValue)", inputTimestamp: timestamp, fromGesture: true)
    }
  }

  /// Another input took over: the windows show where they really are.
  func cancelScrollPan() {
    guard let pan = scrollPan else { return }
    scrollPan = nil
    platform.cancelScrollPan()
    if pan.fullscreenStep { closeFullscreenSwipeHUD() }
  }

  /// A command took over: its layout glides the windows from where the gesture drew them.
  /// Returns the display that layout must settle.
  func releaseScrollPan() -> MonitorID? {
    guard let pan = scrollPan, !pan.fullscreenStep else {
      cancelScrollPan()
      return nil
    }
    scrollPan = nil
    platform.endScrollPan(velocity: 0, vertical: pan.vertical)
    return pan.monitorID
  }

  /// The focus left for another display, or a finger more made it another gesture: the content glides
  /// back to rest, and lifting the fingers does nothing.
  func returnScrollPan() {
    guard let pan = scrollPan, viewportsByMonitor[pan.monitorID] == pan.viewport,
      state.monitors.first(where: { $0.id == pan.monitorID })?.activeWorkspace == pan.workspaceID
    else { return cancelScrollPan() }
    guard let monitorID = releaseScrollPan() else { return }
    platform.recordPerformanceTrace("scroll-pan-return id=\(pan.id) vertical=\(pan.vertical)")
    settleScrollPan(on: monitorID)
  }

  /// The swipe changed nothing: the shortcut before it still gets its focus.
  private func resumeInterruptedFocus(_ pan: ScrollPan) {
    guard let interrupted = pan.interruptedFocus, state.selectedWindowID(on: pan.monitorID) == interrupted.windowID
    else { return }
    focus.queueCommand(PendingAnimatedFocus(
      windowID: interrupted.windowID,
      previousSelectedWindowID: interrupted.previousSelectedWindowID,
      monitorID: interrupted.monitorID,
      sourceWorkspaceID: interrupted.sourceWorkspaceID,
      commandGeneration: commandGeneration,
      focusInputTimestamp: interrupted.focusInputTimestamp,
      cursorWarpInputTimestamp: interrupted.cursorWarpInputTimestamp
    ))
    scheduleTick()
  }

  private func closeFullscreenSwipeHUD() {
    guard platform.simulatedBackend == nil else { return }
    DispatchQueue.main.async { [self] in
      fullscreenSwipeHUDController?.close()
    }
  }

  private func fullscreenSwipeColumnTarget(
    _ columnIndex: Int, direction: FullscreenSwipeTarget.Direction, in workspace: Workspace
  ) -> FullscreenSwipeTarget? {
    guard workspace.columns.indices.contains(columnIndex) else { return nil }
    let column = workspace.columns[columnIndex]
    let windowID = column.windows.indices.contains(column.focusedWindow)
      ? column.windows[column.focusedWindow]
      : column.windows.first
    guard let windowID, let window = state.windows[windowID] else { return nil }
    let fallback = window.title.isEmpty ? window.appID : window.title
    return FullscreenSwipeTarget(
      direction: direction,
      label: fallback,
      processID: window.processID,
      isWorkspace: false
    )
  }

  private func fullscreenSwipeWorkspaceTarget(
    _ workspaceIndex: Int, direction: FullscreenSwipeTarget.Direction, in workspaces: [Workspace]
  ) -> FullscreenSwipeTarget? {
    guard workspaces.indices.contains(workspaceIndex) else { return nil }
    let workspace = workspaces[workspaceIndex]
    let label = workspace.name ?? String(localized: "Workspace \(workspaceIndex + 1)")
    return FullscreenSwipeTarget(direction: direction, label: label, isWorkspace: true)
  }

  private func beginScrollPan(_ id: UInt64, vertical: Bool, at location: CGPoint) {
    cancelScrollPan()
    guard
      let monitorID = scrollPanMonitorID(at: location, displays: latestMonitors.map { ($0.id, $0.physicalFrame) })
        ?? activeMonitorID,
      let display = latestMonitors.first(where: { $0.id == monitorID })?.physicalFrame,
      let viewport = viewportsByMonitor[monitorID]
    else { return }
    // The gesture overrides any motion or focus still on its way.
    let interruptedFocus = focus.pendingAnimatedFocus ?? focus.submittedCommandFocus
    commandGeneration &+= 1
    focus.queueCommand(nil)
    invalidateSubmittedCommandFocus()
    preemptMouseGesture()
    snapScrollOffsetsToTargets()
    guard let monitor = state.monitors.first(where: { $0.id == monitorID }),
      let index = monitor.workspaces.firstIndex(where: { $0.id == monitor.activeWorkspace })
    else { return }
    let workspace = monitor.workspaces[index]
    let settings = state.layout(on: monitorID)
    let fullscreenStep = nativeFullscreenReturnTarget(
      on: monitorID,
      shownWindowIDs: platform.activeNativeFullscreenWindowIDs
        .subtracting(platform.returnedNativeFullscreenWindowIDs),
      state: state) != nil
    let stripWidth = scrollingStripWidth(
      workspace.columns, viewport: viewport, windowsByID: state.windows, settings: settings)
    let tiled = workspace.columns.flatMap(\.windows)
    // Pinned columns hold their edge while the strip scrolls and stay for every workspace.
    var moving = Set(tiled).subtracting(pinnedWindowIDs(workspace.columns))
      .subtracting(inactiveTabWindowIDs(workspace.columns))
    var neighbors: [WindowID: Rect] = [:]
    let resting: ClosedRange<Double>, scale: Double, dimension: Double, stiffness: Double
    var stepSize = display.height
    var steps = 0...0
    var negativeTarget: FullscreenSwipeTarget?
    var positiveTarget: FullscreenSwipeTarget?
    if fullscreenStep {
      // A fullscreen Space hides the strip: step at most one column or workspace on release,
      // sharing the distance threshold with the HUD and haptic detent (a forward flick also commits).
      if vertical {
        let lowest = max(index - 1, 0), highest = min(index + 1, monitor.workspaces.count - 1)
        steps = (lowest - index)...(highest - index)
        if lowest < index {
          negativeTarget = fullscreenSwipeWorkspaceTarget(index - 1, direction: .up, in: monitor.workspaces)
        }
        if highest > index {
          positiveTarget = fullscreenSwipeWorkspaceTarget(index + 1, direction: .down, in: monitor.workspaces)
        }
      } else {
        guard !workspace.columns.isEmpty else { return }
        let windows = tiled.compactMap { state.windows[$0] }
        var minStep = 0, maxStep = 0
        if let leftColumn = fullscreenColumnDestination(
          .left, in: workspace, viewport: viewport, windows: windows, settings: settings)
        {
          minStep = -1
          negativeTarget = fullscreenSwipeColumnTarget(leftColumn, direction: .left, in: workspace)
        }
        if let rightColumn = fullscreenColumnDestination(
          .right, in: workspace, viewport: viewport, windows: windows, settings: settings)
        {
          maxStep = 1
          positiveTarget = fullscreenSwipeColumnTarget(rightColumn, direction: .right, in: workspace)
        }
        steps = minStep...maxStep
      }
      resting = 0...0
      scale = config.input.scrollGestureSpeed
      stepSize = fullscreenStepTravel
      dimension = vertical ? 0.05 * display.height : viewport.width
      stiffness = vertical ? 0.5 : 0.55
    } else if vertical {
      // Niri's switch: one workspace either way, past which a stiff rubber band holds.
      let height = display.height
      let lowest = max(index - 1, 0), highest = min(index + 1, monitor.workspaces.count - 1)
      resting = Double(index - highest) * height...Double(index - lowest) * height
      steps = (lowest - index)...(highest - index)
      scale = height / scrollPanWorkspaceTravel * config.input.scrollGestureSpeed
      dimension = 0.05 * height
      stiffness = 0.5
      moving.formUnion(workspace.floatingWindows)
      // A workspace's own pinned columns leave with it; the display's stay.
      let pinnedWindows = displayPinnedWindowIDs(workspace.columns)
      moving.formUnion(pinnedWindowIDs(workspace.columns).subtracting(pinnedWindows)
        .subtracting(inactiveTabWindowIDs(workspace.columns)))
      let pinned = ColumnPin.display.compactMap { pinnedColumnIndices(workspace.columns)[$0] }.map { workspace.columns[$0] }
      for neighbor in [lowest, highest] where neighbor != index {
        var other = monitor.workspaces[neighbor]
        // Laid out as it will show, beside the pinned columns that stay put.
        for column in pinned { insertPinnedColumn(column, into: &other, settings: settings) }
        let shift = Double(neighbor - index) * height
        let frames = computeLayout(workspace: other, viewport: viewport,
          windows: other.columns.flatMap(\.windows).compactMap { state.windows[$0] },
          settings: settings)
          + floatingAssignments(in: other)
        let inactiveTabs = inactiveTabWindowIDs(other.columns)
        for assignment in frames where !pinnedWindows.contains(assignment.windowID)
          && !inactiveTabs.contains(assignment.windowID) {
          var frame = assignment.frame
          frame.y += shift
          neighbors[assignment.windowID] = frame
        }
      }
      moving.formUnion(neighbors.keys)
    } else {
      guard !workspace.columns.isEmpty else { return }
      // The native fullscreen placeholders end the strip, as for key presses.
      let extents = scrollGestureExtents(workspace: workspace, viewport: viewport,
        windows: tiled.compactMap { state.windows[$0] }, settings: settings)
      guard let lowest = extents.map(\.lowerBound).min(), let highest = extents.map(\.upperBound).max()
      else { return }
      let rest = workspace.targetScrollOffset
      resting = min((rest - highest) * stripWidth, 0)...max((rest - lowest) * stripWidth, 0)
      scale = viewport.width / scrollPanWidthTravel * config.input.scrollGestureSpeed
      dimension = viewport.width
      stiffness = 0.55
    }
    let start = fullscreenStep ? nil : platform.beginScrollPan(id, viewport: viewport, vertical: vertical,
      moving: moving, neighbors: neighbors, scale: scale, bounds: resting, dimension: dimension,
      stiffness: stiffness)
    if start == nil { platform.refuseScrollPan(id) }
    scrollPan = ScrollPan(id: id, vertical: vertical, fullscreenStep: fullscreenStep, monitorID: monitorID,
      workspaceID: workspace.id, viewport: viewport, start: start ?? 0, scale: scale,
      bounds: ribbonPanBounds(resting, start: start ?? 0), dimension: dimension, stiffness: stiffness,
      rest: workspace.targetScrollOffset, stripWidth: stripWidth, stepSize: stepSize, steps: steps,
      interruptedFocus: interruptedFocus)
    if let pan = scrollPan, config.input.haptics || fullscreenStep {
      // The resting places, read once here: each frame of the gesture then only looks its landing up.
      let windows = tiled.compactMap { state.windows[$0] }
      let snapped = vertical || fullscreenStep || !config.input.scrollGestureSnap ? nil
        : ScrollGestureSnapRests(workspace: workspace, viewport: viewport, windows: windows, settings: settings,
          rest: pan.rest)
      let free = vertical || fullscreenStep || config.input.scrollGestureSnap ? nil
        : ScrollGestureFreeRests(workspace: workspace, viewport: viewport, windows: windows, settings: settings)
      var onTravel: (@MainActor @Sendable (Double) -> Void)?
      if fullscreenStep, platform.simulatedBackend == nil {
        let scale = pan.scale, stepSize = pan.stepSize, monitorID = pan.monitorID
        onTravel = { @MainActor [weak self, negativeTarget, positiveTarget] travel in
          guard let self, self.overviewController?.isOpen != true else { return }
          let hudState = fullscreenSwipeHUDState(
            travel: travel, scale: scale, stepSize: stepSize,
            negative: negativeTarget, positive: positiveTarget)
          let controller = self.fullscreenSwipeHUDController ?? FullscreenSwipeHUDController()
          self.fullscreenSwipeHUDController = controller
          controller.update(hudState, on: monitorID)
        }
      }
      platform.beginScrollPanDetents(
        id,
        haptics: config.input.haptics,
        strongHaptics: fullscreenStep,
        landing: { travel in
          if vertical || pan.fullscreenStep { return pan.step(travel: travel) }
          let current = pan.rest - pan.shift(travel: travel) / pan.stripWidth
          let projected = pan.rest - (pan.start + travel * pan.scale) / pan.stripWidth
          return snapped?.landing(current: current) ?? free?.column(current: current, projected: projected)
        },
        onTravel: onTravel
      )
    }
    platform.recordPerformanceTrace(
      "scroll-pan-begin id=\(id) vertical=\(vertical) monitor=\(monitorID.rawValue) overlay=\(start != nil)")
  }

  private func endScrollPan(_ id: UInt64, travel: Double, velocity: Double, timestamp: TimeInterval) {
    guard let pan = scrollPan, pan.id == id else { return }
    scrollPan = nil
    guard viewportsByMonitor[pan.monitorID] == pan.viewport,
      let monitor = state.monitors.first(where: { $0.id == pan.monitorID }),
      monitor.activeWorkspace == pan.workspaceID,
      let workspace = monitor.workspaces.first(where: { $0.id == pan.workspaceID })
    else {
      platform.cancelScrollPan()
      if pan.fullscreenStep { closeFullscreenSwipeHUD() }
      return
    }
    if pan.fullscreenStep {
      let target = pan.fullscreenReleaseStep(travel: travel, velocity: velocity)
      platform.recordPerformanceTrace(
        "scroll-pan-end id=\(id) vertical=\(pan.vertical) fullscreenStep=\(target)")
      platform.endScrollPan(velocity: 0, vertical: pan.vertical)
      closeFullscreenSwipeHUD()
      if target != 0 {
        activeMonitorID = pan.monitorID
        let command = pan.vertical
          ? "focus-workspace \(target > 0 ? "down" : "up")"
          : "focus-column \(target > 0 ? "right" : "left")"
        _ = handle(command, inputTimestamp: timestamp, fromGesture: true)
        // Start macOS's Space switch right away in parallel with AX unparking when switching workspaces.
        if pan.vertical,
          let selected = state.selectedWindowID(on: pan.monitorID),
          !state.nativeFullscreenWindowIDs.contains(selected)
        {
          _ = platform.focus(selected, unlessUserInputAfter: timestamp)
        }
      } else {
        resumeInterruptedFocus(pan)
      }
      return
    }
    let shift = pan.shift(travel: travel)
    let speed = pan.releaseSpeed(travel: travel, velocity: velocity)
    let momentum = velocity * scrollPanProjection
    if pan.vertical {
      let target = pan.step(travel: travel, momentum: momentum)
      platform.recordPerformanceTrace("scroll-pan-end id=\(id) vertical=true shift=\(Int(shift)) speed=\(Int(speed)) step=\(target)")
      platform.endScrollPan(velocity: speed, vertical: true)
      if target != 0 {
        // The command acts on the active display: make it the one the swipe moved.
        activeMonitorID = pan.monitorID
        _ = handle("focus-workspace \(target > 0 ? "down" : "up")", inputTimestamp: timestamp, fromGesture: true)
      } else {
        settleScrollPan(on: pan.monitorID)
        resumeInterruptedFocus(pan)
      }
      return
    }
    let previouslySelectedWindowID = state.selectedWindowID(on: pan.monitorID)
    let offset = pan.rest - shift / pan.stripWidth
    let windows = workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] }
    guard let snap = pan.landing(travel: travel, momentum: momentum, workspace: workspace, windows: windows,
        settings: state.layout(on: pan.monitorID), snaps: config.input.scrollGestureSnap),
      settleScrollGesture(monitorID: pan.monitorID, workspaceID: pan.workspaceID,
        column: snap.column, offset: snap.offset, focus: snap.focus, state: &state)
    else {
      platform.cancelScrollPan()
      return
    }
    synchronizeScrollOffsets(state: &state, viewports: viewportsByMonitor)
    platform.recordPerformanceTrace(
      "scroll-pan-end id=\(id) offset=\(offset) speed=\(Int(speed)) column=\(snap.column) target=\(snap.offset)")
    platform.endScrollPan(velocity: speed, vertical: false)
    commandGeneration &+= 1
    activeMonitorID = pan.monitorID
    settleScrollPan(on: pan.monitorID)
    // A swipe only selects a placeholder: focusing its window would switch to its Space.
    if let selected = state.selectedWindowID(on: pan.monitorID),
      !state.nativeFullscreenWindowIDs.contains(selected)
    {
      focus.queueCommand(PendingAnimatedFocus(
        windowID: selected,
        previousSelectedWindowID: previouslySelectedWindowID,
        monitorID: pan.monitorID,
        sourceWorkspaceID: pan.workspaceID,
        commandGeneration: commandGeneration,
        focusInputTimestamp: timestamp,
        cursorWarpInputTimestamp: nil
      ))
    }
    persistTopology()
    updateMenuBar()
  }

  /// The released content glides from where it is drawn to the layout's resting place.
  private func settleScrollPan(on monitorID: MonitorID) {
    beginFrameAnimationActivity()
    applyCurrentLayout(
      monitorIDs: [monitorID],
      asynchronousPositions: true,
      updateVisibility: true,
      positionTimeoutSeconds: 0.05,
      animated: true,
      positionsOnly: true,
      source: "command-animation"
    )
    needsDesktopSync = true
    scheduleTick()
  }
}
