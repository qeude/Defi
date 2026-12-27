import AppKit
import DefiConfig
import DefiCore
import DefiModel
import OSLog
import QuartzCore
import DefiMacOS
import DefiRuntime

let overviewTransitionDuration: TimeInterval = 0.16
let overviewOpenFadeDuration: TimeInterval = 0.14
let overviewDesktopFadeDuration: TimeInterval = 0.25
let overviewEdgeScrollSpeed = 0.2 / 0.15
/// Points from the screen's edge where a dragged card scrolls the Overview.
let overviewEdgeScrollMargin = 56.0

/// Screen widths per second a card held at `x` scrolls sideways: faster nearer the edge, as on the desktop.
func overviewSideScrollSpeed(x: Double, width: Double) -> Double {
  let depth = max(overviewEdgeScrollMargin - x, x - (width - overviewEdgeScrollMargin))
  guard depth > 0 else { return 0 }
  let speeds = DragEdgeScroll.speeds
  let speed = speeds.lowerBound + (speeds.upperBound - speeds.lowerBound) * min(depth / overviewEdgeScrollMargin, 1)
  return x < width / 2 ? -speed : speed
}

/// The strip's spring, on each of the viewport's axes.
struct OverviewViewportAnimation {
  var from: OverviewViewport
  var to: OverviewViewport
  /// Per second: what the motion it replaces was doing.
  var velocity = OverviewViewport()
  let startedAt: TimeInterval
  let spring: AnimationConfig

  func viewport(at time: TimeInterval) -> OverviewViewport {
    axes(at: time) { travel, to, elapsed, launch in to - travel * spring.remaining(after: elapsed, velocity: launch) }
  }

  func velocity(at time: TimeInterval) -> OverviewViewport {
    axes(at: time) { travel, _, elapsed, launch in travel * spring.rate(after: elapsed, velocity: launch) }
  }

  /// Within half a point of its target, where a workspace or a display width is about a thousand, and nearly still.
  func isSettled(at time: TimeInterval) -> Bool {
    let left = viewport(at: time), speed = velocity(at: time)
    func still(_ left: Double, _ speed: Double) -> Bool { abs(left) < 0.000_5 && abs(speed) < 0.000_5 * spring.omega }
    return still(left.workspaceOffset - to.workspaceOffset, speed.workspaceOffset)
      && still(left.pan - to.pan, speed.pan)
      && left.horizontalOffsets.allSatisfy { id, offset in
        still(offset - to.horizontalOffsets[id, default: offset], speed.horizontalOffsets[id, default: 0])
      }
  }

  private func axes(
    at time: TimeInterval, _ value: (_ travel: Double, _ to: Double, _ elapsed: Double, _ launch: Double) -> Double
  ) -> OverviewViewport {
    let elapsed = max(time - startedAt, 0)
    func axis(_ from: Double, _ to: Double, _ velocity: Double) -> Double {
      // Launched as the ribbon is: no faster than the spring's own rate, so a short travel never flies past its end.
      let launch = from == to ? 0 : min(max(velocity / (to - from), -spring.omega), spring.omega)
      return value(to - from, to, elapsed, launch)
    }
    return OverviewViewport(
      workspaceOffset: axis(from.workspaceOffset, to.workspaceOffset, velocity.workspaceOffset),
      horizontalOffsets: from.horizontalOffsets.merging(to.horizontalOffsets) { from, _ in from }
        .reduce(into: [:]) { offsets, start in
          offsets[start.key] = axis(start.value, to.horizontalOffsets[start.key] ?? start.value,
            velocity.horizontalOffsets[start.key] ?? 0)
        },
      pan: axis(from.pan, to.pan, velocity.pan))
  }
}

/// When a viewport motion of one workspace or display width visibly stops, for the closing that waits for it.
func overviewViewportStop(_ spring: AnimationConfig) -> TimeInterval {
  let step = 1.0 / 120
  return step * Double((0..<120).last { abs(spring.remaining(after: Double($0) * step)) > 0.003 } ?? 0) + step
}

struct OverviewProjectionAnimation {
  let from: OverviewProjection
  let to: OverviewProjection
  let startedAt: TimeInterval
  let duration: TimeInterval
}



enum OverviewScrollAxis: Equatable {
  case horizontal
  case vertical
}

func overviewScrollAxis(for delta: NSPoint) -> OverviewScrollAxis? {
  guard delta.x != 0 || delta.y != 0 else { return nil }
  return abs(delta.y) >= abs(delta.x) ? .vertical : .horizontal
}

/// The Overview covers the windows with a picture of the desktop. Without one, or with nothing that
/// takes pictures, its panel stays transparent and the windows are parked out from behind it.
func overviewUsesWorkspaceParking(
  windowPreviewsEnabled: Bool,
  animationsEnabled: Bool,
  screenCaptureAccessGranted: @autoclosure () -> Bool
) -> Bool {
  !((windowPreviewsEnabled || animationsEnabled) && screenCaptureAccessGranted())
}

func overviewShouldRequestCapturePermission(
  screenCaptureAccessGranted: Bool,
  hasRequestedPermission: Bool
) -> Bool {
  !screenCaptureAccessGranted && !hasRequestedPermission
}

/// The overview's look. Its defaults are the configuration's own, so the panel and the config
/// cannot disagree about the zoom, the corner radius, or the previews.
public struct OverviewStyle: Sendable {
  public var borders: BordersConfig
  public var animation: AnimationConfig
  public var zoom: Double
  public var cornerRadius: Double
  public var previewsEnabled: Bool

  public static let standard = OverviewStyle()

  public init(
    borders: BordersConfig = BordersConfig(),
    animation: AnimationConfig = AnimationConfig(),
    overview: OverviewConfig = OverviewConfig(),
    previewsEnabled: Bool? = nil
  ) {
    self.borders = borders
    self.animation = animation
    self.zoom = overview.zoom
    self.cornerRadius = overview.windowCornerRadius
    self.previewsEnabled = previewsEnabled ?? overview.windowPreviews
  }

  var borderStyle: WindowBorderStyle { WindowBorderStyle(config: borders) }
  var animationsEnabled: Bool { animation.enabled }
}

func overviewViewportAfterScroll(
  _ viewport: OverviewViewport,
  delta: NSPoint,
  hasPreciseScrollingDeltas: Bool,
  viewSize: NSSize,
  monitorSize: NSSize,
  zoom: Double = OverviewStyle.standard.zoom,
  activeWorkspaceIndex: Int,
  workspaceCount: Int,
  horizontalWorkspaceID: WorkspaceID?,
  maximumHorizontalOffset: Double?,
  panStrips: [(offset: Double, maximum: Double)]? = nil
) -> OverviewViewport {
  var viewport = viewport
  let deltaScale = hasPreciseScrollingDeltas ? 1.0 : 16.0
  let axis = overviewScrollAxis(for: delta)
  // A pan over the whole Overview takes both axes of a trackpad scroll at once.
  let pansFreely = panStrips != nil && hasPreciseScrollingDeltas
  if axis == .vertical || pansFreely && delta.y != 0 {
    let stride = overviewWorkspaceStride(boundsHeight: viewSize.height, zoom: zoom)
    viewport.workspaceOffset = min(
      max(
        viewport.workspaceOffset - delta.y * deltaScale / max(stride, 1),
        Double(-activeWorkspaceIndex)
      ),
      Double(workspaceCount - activeWorkspaceIndex - 1)
    )
  }
  let moves = axis == .horizontal || pansFreely && delta.x != 0
  let width = max(overviewProjectedWidth(viewSize: viewSize, monitorSize: monitorSize, zoom: zoom), 1)
  let travel = moves ? delta.x * deltaScale / width : 0
  if let panStrips {
    let range = overviewPanRange(strips: panStrips, workspaceOffset: viewport.workspaceOffset,
      activeWorkspaceIndex: activeWorkspaceIndex, viewSize: viewSize, monitorSize: monitorSize, zoom: zoom)
    // Fingers move freely, and the view springs back if they lift over no window; a wheel has no lift.
    viewport.pan = hasPreciseScrollingDeltas
      ? viewport.pan - travel
      : min(max(viewport.pan - travel, range.lowerBound), range.upperBound)
  } else if moves, let horizontalWorkspaceID, let maximumHorizontalOffset {
    let start = viewport.horizontalOffsets[horizontalWorkspaceID, default: 0]
    viewport.horizontalOffsets[horizontalWorkspaceID] = overviewHorizontalOffset(
      start - travel,
      from: start,
      maximum: maximumHorizontalOffset
    )
  }
  return viewport
}

/// The pans that keep a column on screen: a strip's last column may reach the screen's left edge, and its
/// first column half a display width short of the right one. The strip's own frame is only the middle of the
/// screen when zoomed out. Each strip, in workspace order, counts as much as its ribbon shows, so the range
/// follows a vertical scroll without jumps. `maximum` puts a strip's last column at the left of its frame.
func overviewPanRange(
  strips: [(offset: Double, maximum: Double)],
  workspaceOffset: Double,
  activeWorkspaceIndex: Int,
  viewSize: NSSize,
  monitorSize: NSSize,
  zoom: Double
) -> ClosedRange<Double> {
  let stride = overviewWorkspaceStride(boundsHeight: viewSize.height, zoom: zoom)
  let ribbon = max(stride - overviewDefaultWorkspaceGap, 1)
  // Display widths between a strip's frame and the screen's edge, on each side.
  let width = max(overviewProjectedWidth(viewSize: viewSize, monitorSize: monitorSize, zoom: zoom), 1)
  let margin = max(viewSize.width / width - 1, 0) / 2
  var lower = 0.0, upper = 0.0
  for (index, strip) in strips.enumerated() {
    let distance = abs(Double(index - activeWorkspaceIndex) - workspaceOffset) * stride
    let shown = min(max((viewSize.height / 2 + ribbon / 2 - distance) / ribbon, 0), 1)
    lower = min(lower, -(strip.offset + margin + 0.5) * shown)
    upper = max(upper, (strip.maximum - strip.offset + margin) * shown)
  }
  return lower...upper
}

/// How far a pinch may zoom the Overview out and in: `overview.zoom`'s range, short of nothing.
let overviewPinchZoomRange = 0.1...0.75

/// The viewport that keeps the point under `anchor` in place while the zoom changes.
/// `bounds` are the projection bounds, `monitorSize` the strip's display.
func overviewViewportAfterZoom(
  _ viewport: OverviewViewport,
  from oldZoom: Double,
  to newZoom: Double,
  anchor: NSPoint,
  bounds: NSRect,
  monitorSize: NSSize,
  activeWorkspaceIndex: Int,
  workspaceCount: Int
) -> OverviewViewport {
  var viewport = viewport
  let oldStride = overviewWorkspaceStride(boundsHeight: bounds.height, zoom: oldZoom)
  let newStride = overviewWorkspaceStride(boundsHeight: bounds.height, zoom: newZoom)
  let gap = overviewDefaultWorkspaceGap
  let dy = anchor.y - bounds.midY
  // The ribbon nearest the pointer and where in its height the pointer is: the gaps keep their size.
  let position = dy / oldStride + viewport.workspaceOffset
  let ribbon = position.rounded()
  let withinRibbon = (position - ribbon) * oldStride / max(oldStride - gap, 1)
  viewport.workspaceOffset = min(
    max(ribbon - (dy - withinRibbon * (newStride - gap)) / newStride, Double(-activeWorkspaceIndex)),
    Double(workspaceCount - activeWorkspaceIndex - 1)
  )
  // Display widths per point at each zoom: the cards scale with the ribbon's height.
  let oldWidth = max(monitorSize.width * (oldStride - gap) / max(monitorSize.height, 1), 1)
  let newWidth = max(monitorSize.width * (newStride - gap) / max(monitorSize.height, 1), 1)
  let dx = anchor.x - bounds.midX
  viewport.pan += dx / oldWidth - dx / newWidth
  return viewport
}

/// The width a strip's viewport takes in the Overview. `monitorSize` is the part of the display it fills.
func overviewProjectedWidth(viewSize: NSSize, monitorSize: NSSize, zoom: Double) -> Double {
  let workspaceHeight = overviewWorkspaceStride(boundsHeight: viewSize.height, zoom: zoom) - 28
  return monitorSize.width * workspaceHeight / max(monitorSize.height, 1)
}

/// Overview scroll points for a strip swipe's travel: as many columns and workspaces as on the strip.
func overviewScrollDelta(travelX: Double, travelY: Double, viewSize: NSSize, monitorSize: NSSize, zoom: Double) -> NSPoint {
  NSPoint(
    x: travelX * overviewProjectedWidth(viewSize: viewSize, monitorSize: monitorSize, zoom: zoom) / scrollPanWidthTravel,
    y: travelY * overviewWorkspaceStride(boundsHeight: viewSize.height, zoom: zoom) / scrollPanWorkspaceTravel)
}

/// Clamps a strip offset to `0...maximum`, except that a strip already outside that
/// range, as a centered column leaves it, may stay and may only move inward.
func overviewHorizontalOffset(_ offset: Double, from start: Double, maximum: Double) -> Double {
  min(max(offset, min(start, 0)), max(maximum, start))
}

func overviewViewportTransitionAfterSelectionAlignment(
  current: OverviewViewport,
  pendingTarget: OverviewViewport?,
  animationTarget: OverviewViewport?,
  workspaceID: WorkspaceID,
  scrollOffset: Double,
  sourceWorkspaceID: WorkspaceID?,
  sourceMaximumHorizontalOffset: Double?,
  movedSelection: Bool
) -> (current: OverviewViewport, target: OverviewViewport?) {
  var aligned = pendingTarget ?? animationTarget ?? current
  aligned.horizontalOffsets[workspaceID] = scrollOffset
  aligned.pan = 0
  if let sourceWorkspaceID, let sourceMaximumHorizontalOffset {
    aligned.horizontalOffsets[sourceWorkspaceID] = min(
      aligned.horizontalOffsets[sourceWorkspaceID, default: 0],
      sourceMaximumHorizontalOffset
    )
  }
  return movedSelection
    ? (current: aligned, target: nil)
    : (current: current, target: aligned)
}


enum OverviewSelection: Equatable {
  case window(windowID: WindowID, monitorID: MonitorID, workspaceID: WorkspaceID)
  case workspace(monitorID: MonitorID, workspaceID: WorkspaceID)

  var location: (monitorID: MonitorID, workspaceID: WorkspaceID) {
    switch self {
    case .window(_, let monitorID, let workspaceID),
      .workspace(let monitorID, let workspaceID):
      (monitorID, workspaceID)
    }
  }

  var windowID: WindowID? {
    if case .window(let windowID, _, _) = self { return windowID }
    return nil
  }

  func isValid(in snapshot: OverviewSnapshot) -> Bool {
    guard let workspace = snapshot.monitors.first(where: {
        $0.id == location.monitorID
      })?.workspaces.first(where: { $0.id == location.workspaceID })
    else { return false }
    switch self {
    case .window(let windowID, _, _):
      return snapshot.windows[windowID] != nil
        && (workspace.columns.contains(where: { $0.windows.contains(windowID) })
          || workspace.floatingWindows.contains(windowID))
    case .workspace:
      return true
    }
  }
}

struct OverviewLocation: Equatable {
  let monitorID: MonitorID
  let workspaceID: WorkspaceID
}

struct OverviewTiledPosition: Equatable {
  let monitorID: MonitorID
  let workspaceID: WorkspaceID
  let columnIndex: Int
  let windowIndex: Int
}

extension OverviewSnapshot {
  func workspace(_ workspaceID: WorkspaceID, on monitorID: MonitorID) -> Workspace? {
    monitors.first { $0.id == monitorID }?.workspaces.first { $0.id == workspaceID }
  }

  func location(of windowID: WindowID) -> OverviewLocation? {
    for monitor in monitors {
      for workspace in monitor.workspaces
      where workspace.columns.contains(where: { $0.windows.contains(windowID) })
        || workspace.floatingWindows.contains(windowID)
      {
        return OverviewLocation(monitorID: monitor.id, workspaceID: workspace.id)
      }
    }
    return nil
  }

  func tiledPosition(of windowID: WindowID) -> OverviewTiledPosition? {
    for monitor in monitors {
      for workspace in monitor.workspaces {
        for (columnIndex, column) in workspace.columns.enumerated() {
          guard let windowIndex = column.windows.firstIndex(of: windowID) else { continue }
          return OverviewTiledPosition(
            monitorID: monitor.id,
            workspaceID: workspace.id,
            columnIndex: columnIndex,
            windowIndex: windowIndex
          )
        }
      }
    }
    return nil
  }
}

struct OverviewDrag {
  let windowID: WindowID
  let appID: String
  let sourceMonitorID: MonitorID
  let sourceWorkspaceID: WorkspaceID
  var screenPoint: NSPoint
  let cardSize: NSSize
  var target: OverviewDropTarget?
  var targetMonitorID: MonitorID?

  @MainActor
  func presentation(
    on monitorID: MonitorID,
    panel: OverviewPanel
  ) -> OverviewDragPresentation {
    let localPoint = targetMonitorID == monitorID
      ? panel.localPoint(fromScreen: screenPoint)
      : nil
    return OverviewDragPresentation(
      windowID: windowID,
      localPoint: localPoint,
      cardSize: cardSize,
      target: targetMonitorID == monitorID ? target : nil
    )
  }
}

struct OverviewDragPresentation: Equatable {
  let windowID: WindowID
  let localPoint: NSPoint?
  let cardSize: NSSize
  let target: OverviewDropTarget?
}

extension OverviewHit {
  var workspaceID: WorkspaceID {
    switch self {
    case .window(_, _, let workspaceID), .workspace(_, let workspaceID):
      workspaceID
    }
  }
}

extension OverviewDropTarget {
  /// A new workspace has no ID until the runtime creates it.
  var location: (monitorID: MonitorID, workspaceID: WorkspaceID?) {
    switch self {
    case .newColumn(let monitorID, let workspaceID, _),
      .stack(let monitorID, let workspaceID, _, _),
      .floating(let monitorID, let workspaceID, _):
      (monitorID, workspaceID)
    case .newWorkspace(let monitorID, _):
      (monitorID, nil)
    }
  }
}

struct OverviewAppMetadataKey: Hashable {
  let processID: Int32?
  let appID: String
}

struct OverviewAppSearchMetadata: Equatable {
  let names: [String]
  let keywords: [String]

  static func resolve(processID: Int32?, appID: String) -> OverviewAppSearchMetadata {
    let running = processID.flatMap { NSRunningApplication(processIdentifier: $0) }
    var names: [String] = []
    var keywords: [String] = []

    if let localized = running?.localizedName, !localized.isEmpty {
      names.append(localized)
    }
    let bundleURL = running?.bundleURL
      ?? (appID.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID))
    if let bundleURL {
      let filename = bundleURL.deletingPathExtension().lastPathComponent
      if !filename.isEmpty { names.append(filename) }
      if let bundle = Bundle(url: bundleURL) {
        let dictionaries = [bundle.localizedInfoDictionary, bundle.infoDictionary].compactMap { $0 }
        for dictionary in dictionaries {
          for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = dictionary[key] as? String, !value.isEmpty {
              names.append(value)
            }
          }
          if let value = dictionary["MDItemKeywords"] as? String, !value.isEmpty {
            keywords.append(value)
          }
        }
        if let alternatives = bundle.infoDictionary?["INAlternativeAppNames"] as? [[String: Any]] {
          for entry in alternatives {
            if let key = entry["INAlternativeAppName"] as? String, !key.isEmpty {
              let resolved = bundle.localizedString(forKey: key, value: "", table: "InfoPlist")
              if !resolved.isEmpty {
                keywords.append(resolved)
              }
            }
          }
        }
      }
    }

    return OverviewAppSearchMetadata(
      names: deduplicated(names),
      keywords: deduplicated(keywords)
    )
  }

  private static func deduplicated(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.filter { seen.insert($0.lowercased()).inserted }
  }
}


/// The window focused once the desktop is back: the chosen one, or after a cancel the one that kept the focus.
func overviewLandingFocus(chosen: OverviewSelection?, in snapshot: OverviewSnapshot?) -> WindowID? {
  if let chosen { return chosen.windowID }
  let monitor = snapshot?.monitors.first { $0.id == snapshot?.activeMonitorID }
  return monitor?.workspaces.first { $0.id == monitor?.activeWorkspace }?.selectedWindowID
}
