import DefiModel
import Foundation

public struct OverviewPoint: Equatable, Sendable {
  public let x: Double
  public let y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

public struct OverviewSnapshot: Equatable, Sendable {
  public let monitors: [Monitor]
  public let monitorFrames: [MonitorID: Rect]
  public let windows: [WindowID: Window]
  public let floatingFrames: [WindowID: Rect]
  public let activeMonitorID: MonitorID?
  public let nativeFullscreenWindowIDs: Set<WindowID>
  /// The desk the user arranged, which monitor commands follow; empty uses `monitorFrames`.
  public let routingFrames: [MonitorID: Rect]

  public init(
    monitors: [Monitor],
    monitorFrames: [MonitorID: Rect],
    windows: [WindowID: Window],
    floatingFrames: [WindowID: Rect] = [:],
    activeMonitorID: MonitorID? = nil,
    nativeFullscreenWindowIDs: Set<WindowID> = [],
    routingFrames: [MonitorID: Rect] = [:]
  ) {
    self.monitors = monitors
    self.monitorFrames = monitorFrames
    self.windows = windows
    self.floatingFrames = floatingFrames
    self.activeMonitorID = activeMonitorID
    self.nativeFullscreenWindowIDs = nativeFullscreenWindowIDs
    self.routingFrames = routingFrames.isEmpty ? monitorFrames : routingFrames
  }
}

public struct OverviewViewport: Equatable, Sendable {
  public var workspaceOffset: Double
  public var horizontalOffsets: [WorkspaceID: Double]
  /// Moves every ribbon sideways together, in display widths, leaving each strip's scrolling offset alone.
  public var pan: Double

  public init(
    workspaceOffset: Double = 0,
    horizontalOffsets: [WorkspaceID: Double] = [:],
    pan: Double = 0
  ) {
    self.workspaceOffset = workspaceOffset
    self.horizontalOffsets = horizontalOffsets
    self.pan = pan
  }
}

public let overviewDefaultZoom = 0.5
public let overviewDefaultWorkspaceGap = 28.0

public func overviewWorkspaceStride(
  boundsHeight: Double,
  zoom: Double = overviewDefaultZoom,
  workspaceGap: Double = overviewDefaultWorkspaceGap
) -> Double {
  max((boundsHeight - workspaceGap * 2) * zoom, 1) + workspaceGap
}

public func interpolateOverviewViewport(
  from: OverviewViewport,
  to: OverviewViewport,
  progress: Double
) -> OverviewViewport {
  let progress = min(max(progress, 0), 1)
  let workspaceOffset = from.workspaceOffset
    + (to.workspaceOffset - from.workspaceOffset) * progress
  var horizontalOffsets: [WorkspaceID: Double] = [:]
  for workspaceID in Set(from.horizontalOffsets.keys).union(to.horizontalOffsets.keys) {
    let start = from.horizontalOffsets[workspaceID] ?? to.horizontalOffsets[workspaceID] ?? 0
    let end = to.horizontalOffsets[workspaceID] ?? start
    horizontalOffsets[workspaceID] = start + (end - start) * progress
  }
  return OverviewViewport(
    workspaceOffset: workspaceOffset,
    horizontalOffsets: horizontalOffsets,
    pan: from.pan + (to.pan - from.pan) * progress
  )
}

public func overviewProjectionReordersExistingCards(
  from: OverviewProjection, to: OverviewProjection
) -> Bool {
  guard from.monitorID == to.monitorID else { return false }
  let previous = Dictionary(uniqueKeysWithValues: from.workspaces.flatMap { workspace in
    workspace.windows.map { ($0.windowID, (workspace.workspaceID, $0.layer,
      $0.frame.x - workspace.frame.x, $0.frame.y - workspace.frame.y)) }
  })
  return to.workspaces.contains { workspace in
    workspace.windows.contains { card in
      guard let old = previous[card.windowID] else { return false }
      return old.0 != workspace.workspaceID || old.1 != card.layer
        || (card.layer == .floating && (
          abs(old.2 - (card.frame.x - workspace.frame.x)) >= 0.5
          || abs(old.3 - (card.frame.y - workspace.frame.y)) >= 0.5))
    }
  }
}

public func overviewProjectionResizesExistingCards(
  from: OverviewProjection, to: OverviewProjection
) -> Bool {
  guard from.monitorID == to.monitorID else { return false }
  let previous = Dictionary(uniqueKeysWithValues:
    from.workspaces.flatMap(\.windows).map { ($0.windowID, $0.frame) })
  return to.workspaces.flatMap(\.windows).contains { card in
    guard let frame = previous[card.windowID] else { return false }
    return frame.width != card.frame.width || frame.height != card.frame.height
  }
}

public func interpolateOverviewProjection(
  from: OverviewProjection,
  to: OverviewProjection,
  progress: Double,
  foregroundWindowID: WindowID? = nil
) -> OverviewProjection {
  guard from.monitorID == to.monitorID else { return to }
  let progress = min(max(progress, 0), 1)
  let sourceWorkspaces = Dictionary(
    uniqueKeysWithValues: from.workspaces.map { ($0.workspaceID, $0) }
  )
  let sourceWindows = Dictionary(
    uniqueKeysWithValues: from.workspaces.flatMap(\.windows).map { ($0.windowID, $0) }
  )
  let sourceWorkspaceID = from.workspaces.first(where: { workspace in
    workspace.windows.contains(where: { $0.windowID == foregroundWindowID })
  })?.workspaceID
  let targetWorkspaceID = to.workspaces.first(where: { workspace in
    workspace.windows.contains(where: { $0.windowID == foregroundWindowID })
  })?.workspaceID
  let overlayWindowID = sourceWorkspaceID != targetWorkspaceID
    ? foregroundWindowID
    : nil
  // A workspace the source lacks opens from the gap between its neighbors there.
  func opening(_ index: Int) -> OverviewWorkspaceProjection? {
    let target = to.workspaces[index]
    let above = index > 0 ? sourceWorkspaces[to.workspaces[index - 1].workspaceID] : nil
    let below = index + 1 < to.workspaces.count ? sourceWorkspaces[to.workspaces[index + 1].workspaceID] : nil
    let y: Double
    switch (above, below) {
    case let (above?, below?): y = (above.frame.y + above.frame.height + below.frame.y) / 2
    case let (above?, nil): y = above.frame.y + above.frame.height
    case let (nil, below?): y = below.frame.y
    case (nil, nil): return nil
    }
    return OverviewWorkspaceProjection(
      workspaceID: target.workspaceID, label: target.label,
      frame: Rect(x: target.frame.x, y: y, width: target.frame.width, height: 0),
      visibleFrame: Rect(x: target.visibleFrame.x, y: y, width: target.visibleFrame.width, height: 0),
      windows: [], hiddenTiledWindowCountBefore: 0, hiddenTiledWindowCountAfter: 0)
  }
  return OverviewProjection(
    monitorID: to.monitorID,
    workspaces: to.workspaces.indices.map { index in
      let targetWorkspace = to.workspaces[index]
      guard let sourceWorkspace = sourceWorkspaces[targetWorkspace.workspaceID] ?? opening(index)
      else { return targetWorkspace }
      var windows = targetWorkspace.windows.map { targetWindow in
        guard let sourceWindow = sourceWindows[targetWindow.windowID]
        else { return targetWindow }
        return OverviewWindowProjection(
          windowID: targetWindow.windowID,
          frame: interpolateOverviewRect(
            from: sourceWindow.frame,
            to: targetWindow.frame,
            progress: progress
          ),
          layer: targetWindow.layer,
          isNativeFullscreen: targetWindow.isNativeFullscreen,
          canDrag: targetWindow.canDrag,
          tabs: targetWindow.tabs
        )
      }
      if let foregroundWindowID,
        let index = windows.firstIndex(where: { $0.windowID == foregroundWindowID })
      {
        windows.append(windows.remove(at: index))
      }
      return OverviewWorkspaceProjection(
        workspaceID: targetWorkspace.workspaceID,
        label: targetWorkspace.label,
        frame: interpolateOverviewRect(
          from: sourceWorkspace.frame,
          to: targetWorkspace.frame,
          progress: progress
        ),
        visibleFrame: interpolateOverviewRect(
          from: sourceWorkspace.visibleFrame,
          to: targetWorkspace.visibleFrame,
          progress: progress
        ),
        windows: windows,
        hiddenTiledWindowCountBefore: targetWorkspace.hiddenTiledWindowCountBefore,
        hiddenTiledWindowCountAfter: targetWorkspace.hiddenTiledWindowCountAfter
      )
    },
    overlayWindowID: overlayWindowID
  )
}

private func interpolateOverviewRect(
  from: Rect,
  to: Rect,
  progress: Double
) -> Rect {
  Rect(
    x: from.x + (to.x - from.x) * progress,
    y: from.y + (to.y - from.y) * progress,
    width: from.width + (to.width - from.width) * progress,
    height: from.height + (to.height - from.height) * progress
  )
}

public struct OverviewProjection: Equatable, Sendable {
  public let monitorID: MonitorID
  public let workspaces: [OverviewWorkspaceProjection]
  public let overlayWindowID: WindowID?

  public init(
    monitorID: MonitorID,
    workspaces: [OverviewWorkspaceProjection],
    overlayWindowID: WindowID? = nil
  ) {
    self.monitorID = monitorID
    self.workspaces = workspaces
    self.overlayWindowID = overlayWindowID
  }

  public func hitTest(_ point: OverviewPoint) -> OverviewHit? {
    if let overlayWindowID,
      let workspace = workspaces.first(where: { workspace in
        workspace.windows.contains(where: { $0.windowID == overlayWindowID })
      }),
      let window = workspace.windows.first(where: {
        $0.windowID == overlayWindowID && $0.frame.contains(point)
      })
    {
      return .window(
        windowID: window.windowID,
        monitorID: monitorID,
        workspaceID: workspace.workspaceID
      )
    }
    for workspace in workspaces.reversed() {
      for window in workspace.windows.reversed()
      where window.frame.contains(point) && workspace.frame.contains(point) {
        return .window(
          windowID: window.windowID,
          monitorID: monitorID,
          workspaceID: workspace.workspaceID
        )
      }
      if workspace.frame.contains(point) {
        return .workspace(monitorID: monitorID, workspaceID: workspace.workspaceID)
      }
    }
    return nil
  }

  /// This projection with `card` at `frame`, so an interpolation from it starts the card there.
  /// A card the projection lacks joins its first workspace, which interpolation reads but never draws.
  public func placing(_ card: OverviewWindowProjection, at frame: Rect) -> OverviewProjection {
    let placed = OverviewWindowProjection(
      windowID: card.windowID, frame: frame, layer: card.layer,
      isNativeFullscreen: card.isNativeFullscreen, canDrag: card.canDrag, tabs: card.tabs)
    let found = workspaces.contains { $0.windows.contains { $0.windowID == card.windowID } }
    return OverviewProjection(
      monitorID: monitorID,
      workspaces: workspaces.enumerated().map { index, workspace in
        var windows = workspace.windows.map { $0.windowID == card.windowID ? placed : $0 }
        if !found, index == 0 { windows.append(placed) }
        return OverviewWorkspaceProjection(
          workspaceID: workspace.workspaceID, label: workspace.label, frame: workspace.frame,
          visibleFrame: workspace.visibleFrame, windows: windows,
          hiddenTiledWindowCountBefore: workspace.hiddenTiledWindowCountBefore,
          hiddenTiledWindowCountAfter: workspace.hiddenTiledWindowCountAfter)
      },
      overlayWindowID: overlayWindowID)
  }
}

public struct OverviewWorkspaceProjection: Equatable, Sendable {
  public let workspaceID: WorkspaceID
  public let label: String
  public let frame: Rect
  public let visibleFrame: Rect
  public let windows: [OverviewWindowProjection]
  public let hiddenTiledWindowCountBefore: Int
  public let hiddenTiledWindowCountAfter: Int

  public init(
    workspaceID: WorkspaceID,
    label: String? = nil,
    frame: Rect,
    visibleFrame: Rect? = nil,
    windows: [OverviewWindowProjection],
    hiddenTiledWindowCountBefore: Int = 0,
    hiddenTiledWindowCountAfter: Int = 0
  ) {
    self.workspaceID = workspaceID
    self.label = label ?? workspaceID.rawValue
    self.frame = frame
    self.visibleFrame = visibleFrame ?? frame
    self.windows = windows
    self.hiddenTiledWindowCountBefore = hiddenTiledWindowCountBefore
    self.hiddenTiledWindowCountAfter = hiddenTiledWindowCountAfter
  }
}

public enum OverviewWindowLayer: Equatable, Sendable {
  case tiled(columnIndex: Int, windowIndex: Int)
  case floating
}

public struct OverviewWindowProjection: Equatable, Sendable {
  public let windowID: WindowID
  public let frame: Rect
  public let layer: OverviewWindowLayer
  public let isNativeFullscreen: Bool
  public let canDrag: Bool
  /// Every tab of the tabbed column this card shows the selected tab of; empty otherwise.
  public let tabs: [WindowID]

  public init(
    windowID: WindowID,
    frame: Rect,
    layer: OverviewWindowLayer,
    isNativeFullscreen: Bool,
    canDrag: Bool,
    tabs: [WindowID] = []
  ) {
    self.tabs = tabs
    self.windowID = windowID
    self.frame = frame
    self.layer = layer
    self.isNativeFullscreen = isNativeFullscreen
    self.canDrag = canDrag
  }
}

public enum OverviewHit: Equatable, Sendable {
  case window(windowID: WindowID, monitorID: MonitorID, workspaceID: WorkspaceID)
  case workspace(monitorID: MonitorID, workspaceID: WorkspaceID)
}

public enum OverviewDropTarget: Equatable, Sendable {
  case newColumn(
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    columnIndex: Int
  )
  case stack(
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    columnIndex: Int,
    windowIndex: Int
  )
  case floating(
    monitorID: MonitorID,
    workspaceID: WorkspaceID,
    relativeFrame: Rect
  )
  /// A new ordinary workspace at this index of the monitor's stack.
  case newWorkspace(monitorID: MonitorID, index: Int)
}

public func projectOverview(
  snapshot: OverviewSnapshot,
  monitorID: MonitorID,
  bounds: Rect,
  viewport: OverviewViewport,
  layout: LayoutSettings,
  monitorLayouts: [MonitorID: LayoutSettings]? = nil,
  zoom: Double = overviewDefaultZoom,
  workspaceGap: Double = overviewDefaultWorkspaceGap,
  includeOffscreenContent: Bool = false,
  shownTab: WindowID? = nil,
  draggedWindow: WindowID? = nil
) -> OverviewProjection {
  let settings = monitorLayouts?[monitorID] ?? layout
  guard let monitor = snapshot.monitors.first(where: { $0.id == monitorID }),
    let monitorFrame = snapshot.monitorFrames[monitorID],
    monitorFrame.width > 0,
    monitorFrame.height > 0,
    let activeIndex = monitor.workspaces.firstIndex(where: {
      $0.id == monitor.activeWorkspace
    })
  else {
    return OverviewProjection(monitorID: monitorID, workspaces: [])
  }

  let workspaceWidth = bounds.width
  let stride = overviewWorkspaceStride(
    boundsHeight: bounds.height,
    zoom: zoom,
    workspaceGap: workspaceGap
  )
  let workspaceHeight = stride - workspaceGap
  let contentScale = workspaceHeight / monitorFrame.height
  let projectionBounds = Rect(
    x: bounds.x,
    y: bounds.y - stride,
    width: bounds.width,
    height: bounds.height + stride * 2
  )
  let windows = Array(snapshot.windows.values)
  var projected: [OverviewWorkspaceProjection] = []

  for (workspaceIndex, originalWorkspace) in monitor.workspaces.enumerated() {
    let centerY = bounds.y + bounds.height / 2
      + (Double(workspaceIndex - activeIndex) - viewport.workspaceOffset) * stride
    let workspaceFrame = Rect(
      x: bounds.x,
      y: centerY - workspaceHeight / 2,
      width: workspaceWidth,
      height: workspaceHeight
    )
    guard includeOffscreenContent || workspaceFrame.intersects(projectionBounds) else { continue }

    var workspace = originalWorkspace
    // The Overview's selection shows in its tabbed column, so the selected card is on screen.
    if let shownTab, let column = workspace.columns.firstIndex(where: { $0.isTabbed && $0.windows.contains(shownTab) }) {
      workspace.columns[column].focusedWindow = workspace.columns[column].windows.firstIndex(of: shownTab)!
    }
    // A dragged tab has left its column, as in Niri: the column shows the tab it keeps without it.
    if let draggedWindow,
      workspace.columns.contains(where: { $0.isTabbed && $0.windows.count > 1 && $0.windows.contains(draggedWindow) }) {
      _ = removeWindow(draggedWindow, from: &workspace, settings: settings)
    }
    workspace.scrollOffset = viewport.horizontalOffsets[workspace.id]
      ?? originalWorkspace.scrollOffset
    let sourceViewport = Rect(
      x: 0,
      y: 0,
      width: monitorFrame.width,
      height: monitorFrame.height
    )
    let tiledFrames = Dictionary(
      uniqueKeysWithValues: computeLayout(
        workspace: workspace,
        viewport: sourceViewport,
        windows: windows,
        settings: settings
      ).map { ($0.windowID, $0.frame) }
    )
    let visibleFrame = Rect(
      x: workspaceFrame.x
        + (workspaceFrame.width - monitorFrame.width * contentScale) / 2
        - viewport.pan * monitorFrame.width * contentScale,
      y: workspaceFrame.y,
      width: monitorFrame.width * contentScale,
      height: workspaceFrame.height
    )
    let tiledTarget = Rect(
      x: visibleFrame.x,
      y: visibleFrame.y,
      width: workspaceFrame.width,
      height: workspaceFrame.height
    )
    var projectedWindows: [OverviewWindowProjection] = []
    var hiddenTiledWindowCountBefore = 0
    var hiddenTiledWindowCountAfter = 0

    for (columnIndex, column) in workspace.columns.enumerated() {
      for (windowIndex, windowID) in column.windows.enumerated() {
        // A tabbed column shows its selected tab, as on the desktop.
        guard !column.isTabbed || windowIndex == column.focusedWindow,
          let frame = tiledFrames[windowID] else { continue }
        let projectedFrame = transform(
          frame,
          from: sourceViewport,
          to: tiledTarget,
          scale: contentScale
        )
        if projectedFrame.x + projectedFrame.width <= workspaceFrame.x {
          hiddenTiledWindowCountBefore += 1
          if !includeOffscreenContent { continue }
        }
        if projectedFrame.x >= workspaceFrame.x + workspaceFrame.width {
          hiddenTiledWindowCountAfter += 1
          if !includeOffscreenContent { continue }
        }
        guard includeOffscreenContent || projectedFrame.intersects(workspaceFrame) else { continue }
        let isFullscreen = snapshot.nativeFullscreenWindowIDs.contains(windowID)
        projectedWindows.append(
          OverviewWindowProjection(
            windowID: windowID,
            frame: projectedFrame,
            layer: .tiled(columnIndex: columnIndex, windowIndex: windowIndex),
            isNativeFullscreen: isFullscreen,
            canDrag: !isFullscreen && snapshot.windows[windowID]?.transientOwnerID == nil,
            tabs: column.isTabbed ? column.windows : []
          )
        )
      }
    }

    for windowID in originalWorkspace.floatingWindows {
      guard let frame = snapshot.floatingFrames[windowID] ?? snapshot.windows[windowID]?.frame
      else { continue }
      let localFrame = Rect(
        x: frame.x - monitorFrame.x,
        y: frame.y - monitorFrame.y,
        width: frame.width,
        height: frame.height
      )
      let projectedFrame = Rect(
        x: visibleFrame.x + localFrame.x * contentScale,
        y: visibleFrame.y + localFrame.y * contentScale,
        width: localFrame.width * contentScale,
        height: localFrame.height * contentScale
      )
      guard includeOffscreenContent || projectedFrame.intersects(workspaceFrame) else { continue }
      let isFullscreen = snapshot.nativeFullscreenWindowIDs.contains(windowID)
      projectedWindows.append(
        OverviewWindowProjection(
          windowID: windowID,
          frame: projectedFrame,
          layer: .floating,
          isNativeFullscreen: isFullscreen,
          canDrag: !isFullscreen && snapshot.windows[windowID]?.transientOwnerID == nil
        )
      )
    }

    projected.append(
      OverviewWorkspaceProjection(
        workspaceID: originalWorkspace.id,
        label: originalWorkspace.name ?? String(workspaceIndex + 1),
        frame: workspaceFrame,
        visibleFrame: visibleFrame,
        windows: projectedWindows,
        hiddenTiledWindowCountBefore: hiddenTiledWindowCountBefore,
        hiddenTiledWindowCountAfter: hiddenTiledWindowCountAfter
      )
    )
  }

  return OverviewProjection(monitorID: monitorID, workspaces: projected)
}

public func overviewDropTarget(
  at point: OverviewPoint,
  sourceWindowID: WindowID,
  projection: OverviewProjection,
  snapshot: OverviewSnapshot
) -> OverviewDropTarget? {
  guard let workspaceProjection = projection.workspaces.last(where: {
    $0.frame.contains(point)
  }) else {
    return overviewNewWorkspaceTarget(at: point, projection: projection, snapshot: snapshot)
  }
  guard let monitor = snapshot.monitors.first(where: {
      $0.id == projection.monitorID
    }),
    let workspace = monitor.workspaces.first(where: {
      $0.id == workspaceProjection.workspaceID
    }),
    let sourceWindow = snapshot.windows[sourceWindowID]
  else { return nil }

  let sourceIsFloating = snapshot.monitors.contains { monitor in
    monitor.workspaces.contains { $0.floatingWindows.contains(sourceWindowID) }
  }
  if sourceIsFloating {
    guard let monitorFrame = snapshot.monitorFrames[projection.monitorID],
      workspaceProjection.frame.width > 0,
      workspaceProjection.frame.height > 0
    else { return nil }
    let sourceFrame = snapshot.floatingFrames[sourceWindowID] ?? sourceWindow.frame
    let scale = workspaceProjection.frame.height / monitorFrame.height
    let width = max(sourceFrame.width * scale, 1)
    let height = max(sourceFrame.height * scale, 1)
    let horizontalRange = max(workspaceProjection.visibleFrame.width - width, 1)
    let verticalRange = max(workspaceProjection.visibleFrame.height - height, 1)
    let relativeWidth = min(sourceFrame.width / monitorFrame.width, 1)
    let relativeHeight = min(sourceFrame.height / monitorFrame.height, 1)
    return .floating(
      monitorID: projection.monitorID,
      workspaceID: workspace.id,
      relativeFrame: Rect(
        x: min(max(
          (point.x - workspaceProjection.visibleFrame.x - width / 2) / horizontalRange,
          0
        ), 1) * (1 - relativeWidth),
        y: min(max(
          (point.y - workspaceProjection.visibleFrame.y - height / 2) / verticalRange,
          0
        ), 1) * (1 - relativeHeight),
        width: relativeWidth,
        height: relativeHeight
      )
    )
  }

  let tiled = workspaceProjection.windows.filter {
    if case .tiled = $0.layer { return true }
    return false
  }
  var columnFrames: [Int: Rect] = [:]
  for window in tiled {
    guard case .tiled(let columnIndex, _) = window.layer else { continue }
    columnFrames[columnIndex] = columnFrames[columnIndex].map { union($0, window.frame) } ?? window.frame
  }
  func newColumn(_ index: Int) -> OverviewDropTarget {
    .newColumn(monitorID: projection.monitorID, workspaceID: workspace.id, columnIndex: index)
  }
  guard !columnFrames.isEmpty else { return newColumn(0) }

  for columnIndex in workspace.columns.indices {
    guard let frame = columnFrames[columnIndex] else { continue }
    if point.x < frame.x { return newColumn(columnIndex) }
    if point.x <= frame.x + frame.width {
      let newColumnZoneWidth = frame.width / 4
      if point.x <= frame.x + newColumnZoneWidth { return newColumn(columnIndex) }
      if point.x >= frame.x + frame.width - newColumnZoneWidth { return newColumn(columnIndex + 1) }
      let windows = tiled.filter {
        if case .tiled(let index, _) = $0.layer { return index == columnIndex }
        return false
      }.sorted { $0.frame.y < $1.frame.y }
      // A tabbed column shows one card: a drop on it adds the last tab.
      let insertionIndex = workspace.columns[columnIndex].isTabbed
        ? workspace.columns[columnIndex].windows.count
        : windows.firstIndex { point.y < $0.frame.y + $0.frame.height / 2 } ?? windows.count
      return .stack(
        monitorID: projection.monitorID, workspaceID: workspace.id,
        columnIndex: columnIndex, windowIndex: insertionIndex
      )
    }
  }
  return newColumn(workspace.columns.count)
}

/// Outside every strip, as in Niri's `insert_position`: the space above a strip inserts a
/// workspace before it, and the space below the last strip inserts past the trailing one.
private func overviewNewWorkspaceTarget(
  at point: OverviewPoint,
  projection: OverviewProjection,
  snapshot: OverviewSnapshot
) -> OverviewDropTarget? {
  guard let monitor = snapshot.monitors.first(where: { $0.id == projection.monitorID }) else { return nil }
  let strips = projection.workspaces.compactMap { projected in
    monitor.workspaces.firstIndex { $0.id == projected.workspaceID }.map { (index: $0, frame: projected.frame) }
  }
  guard let first = strips.first, point.x >= first.frame.x, point.x <= first.frame.x + first.frame.width
  else { return nil }
  // A strip culled from the projection lies beyond the view, so no visible gap borders it.
  if let next = strips.first(where: { point.y < $0.frame.y }) {
    guard next.index > first.index || next.index == 0 else { return nil }
    return .newWorkspace(monitorID: monitor.id, index: next.index)
  }
  guard strips.last?.index == monitor.workspaces.count - 1 else { return nil }
  return .newWorkspace(monitorID: monitor.id, index: monitor.workspaces.count)
}

private func transform(
  _ frame: Rect,
  from source: Rect,
  to target: Rect,
  scale: Double
) -> Rect {
  Rect(
    x: target.x + (frame.x - source.x) * scale,
    y: target.y + (frame.y - source.y) * scale,
    width: frame.width * scale,
    height: frame.height * scale
  )
}

private func union(_ lhs: Rect, _ rhs: Rect) -> Rect {
  let minX = min(lhs.x, rhs.x)
  let minY = min(lhs.y, rhs.y)
  let maxX = max(lhs.x + lhs.width, rhs.x + rhs.width)
  let maxY = max(lhs.y + lhs.height, rhs.y + rhs.height)
  return Rect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}

private extension Rect {
  func contains(_ point: OverviewPoint) -> Bool {
    point.x >= x && point.x <= x + width
      && point.y >= y && point.y <= y + height
  }

  func intersects(_ other: Rect) -> Bool {
    x < other.x + other.width && x + width > other.x
      && y < other.y + other.height && y + height > other.y
  }
}

/// The card that takes a closed window's selection, as `removeWindow` moves focus: the next
/// window of its layer or column, else the previous one, else the column to the right, else
/// the one to the left. Only windows still in `remaining` qualify.
public func overviewNeighbor(
  ofClosed windowID: WindowID, in workspace: Workspace, remaining: Workspace
) -> WindowID? {
  let survivors = Set(remaining.columns.flatMap(\.windows) + remaining.floatingWindows)
  func after(_ windows: [WindowID], _ index: Int) -> [WindowID] {
    Array(windows[(index + 1)...]) + windows[..<index].reversed()
  }
  func focusedFirst(_ column: Column) -> [WindowID] {
    column.windows.indices.contains(column.focusedWindow)
      ? [column.windows[column.focusedWindow]] + column.windows : column.windows
  }
  let candidates: [WindowID]
  if let index = workspace.floatingWindows.firstIndex(of: windowID) {
    candidates = after(workspace.floatingWindows, index) + workspace.columns.flatMap(focusedFirst)
  } else if let column = workspace.columns.firstIndex(where: { $0.windows.contains(windowID) }),
    let row = workspace.columns[column].windows.firstIndex(of: windowID)
  {
    let columns = workspace.columns
    candidates = after(columns[column].windows, row)
      + (columns[(column + 1)...] + columns[..<column].reversed()).flatMap(focusedFirst)
  } else {
    return nil
  }
  return candidates.first(where: survivors.contains)
}

/// Searchable fields for a window in the Overview type-to-filter query.
public struct OverviewFilterDocument: Equatable, Sendable {
  public let title: String
  public let appNames: [String]
  public let appID: String
  public let keywords: [String]
  public let workspaceName: String?

  public init(
    title: String,
    appNames: [String] = [],
    appID: String = "",
    keywords: [String] = [],
    workspaceName: String? = nil
  ) {
    self.title = title
    self.appNames = appNames
    self.appID = appID
    self.keywords = keywords
    self.workspaceName = workspaceName
  }
}

/// Returns a relevance score (higher is better) when every word in `query` matches `document`,
/// or `nil` when any word does not match.
public func overviewFilterScore(query: String, document: OverviewFilterDocument) -> Int? {
  let terms = query.split(whereSeparator: \.isWhitespace).map { foldFilterText(String($0)) }.filter { !$0.isEmpty }
  guard !terms.isEmpty else { return 0 }

  let appNames = document.appNames.map(PreparedFilterField.init).filter { !$0.folded.isEmpty }
  let title = PreparedFilterField(document.title)
  let keywords = document.keywords.map(PreparedFilterField.init).filter { !$0.folded.isEmpty }
  let workspace = document.workspaceName.map(PreparedFilterField.init)
  let appID = PreparedFilterField(document.appID)

  var total = 0
  for term in terms {
    var best: Int?
    func consider(_ score: Int?) {
      guard let score else { return }
      best = max(best ?? score, score)
    }

    for field in appNames {
      consider(field.score(for: term, exact: 100, prefix: 90, wordPrefix: 80, substring: 65, acronym: 50))
    }
    if !title.folded.isEmpty {
      consider(title.score(for: term, exact: 95, prefix: 85, wordPrefix: 75, substring: 60, acronym: nil))
    }
    for field in keywords {
      consider(field.score(for: term, exact: 75, prefix: 70, wordPrefix: 70, substring: 55, acronym: nil))
    }
    if let workspace, !workspace.folded.isEmpty {
      consider(workspace.score(for: term, exact: 65, prefix: 65, wordPrefix: 60, substring: 50, acronym: nil))
    }
    if !appID.folded.isEmpty {
      consider(appID.score(for: term, exact: 55, prefix: 55, wordPrefix: 55, substring: 40, acronym: nil))
    }

    guard let best else { return nil }
    total += best
  }
  return total
}

private func foldFilterText(_ text: String) -> String {
  text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

private struct PreparedFilterField {
  let folded: String
  let words: [String]
  let acronym: String

  init(_ raw: String) {
    folded = foldFilterText(raw)
    words = Self.splitWords(raw).map(foldFilterText).filter { !$0.isEmpty }
    acronym = String(words.compactMap(\.first))
  }

  func score(
    for term: String,
    exact: Int,
    prefix: Int,
    wordPrefix: Int,
    substring: Int,
    acronym acronymScore: Int?
  ) -> Int? {
    if folded == term { return exact }
    if folded.hasPrefix(term) { return prefix }
    if words.contains(where: { $0.hasPrefix(term) }) { return wordPrefix }
    if folded.contains(term) { return substring }
    if let acronymScore, term.count >= 2, words.count >= 2, acronym.hasPrefix(term) {
      return acronymScore
    }
    return nil
  }

  private static func splitWords(_ text: String) -> [String] {
    var result: [String] = []
    var current = ""
    var previous: Character?
    let characters = Array(text)
    for (index, character) in characters.enumerated() {
      guard character.isLetter || character.isNumber else {
        if !current.isEmpty {
          result.append(current)
          current = ""
        }
        previous = nil
        continue
      }
      if let prev = previous, !current.isEmpty {
        let next = index + 1 < characters.count ? characters[index + 1] : nil
        let camelBoundary = (prev.isLowercase && character.isUppercase)
          || (prev.isUppercase && character.isUppercase && next?.isLowercase == true)
        if camelBoundary {
          result.append(current)
          current = ""
        }
      }
      current.append(character)
      previous = character
    }
    if !current.isEmpty { result.append(current) }
    return result
  }
}
