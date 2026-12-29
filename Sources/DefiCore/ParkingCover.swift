import DefiModel

/// A window at the normal level, as WindowServer stacks them front to back.
public struct ParkingStackWindow: Equatable, Sendable {
  public let id: WindowID
  public let frame: Rect
  /// Hidden by the layout: parked, or on its way there.
  public let hidden: Bool

  public init(id: WindowID, frame: Rect, hidden: Bool) {
    self.id = id
    self.frame = frame
    self.hidden = hidden
  }
}

public enum ParkingCoverEdge: CaseIterable, Sendable { case left, right }

/// Where the wallpaper is drawn over the slivers and shadows parked windows leave at one side edge of a display.
public struct ParkingCover: Equatable, Sendable {
  public let area: Rect
  /// The frontmost parked window there: the cover goes right above it, under every window in front of it.
  public let above: WindowID
  /// Visible windows stacked behind that parked one, cut out so the cover never draws over them.
  public let openings: [Rect]
  /// Those, and the ones whose own shadow the cover would hide: raised, they need neither. Back to front.
  public let buried: [WindowID]
  /// Every window parked there.
  public let parked: [WindowID]
}

/// Reach of the shadow macOS 27 draws around a window. Measured: 23 points for an inactive one,
/// 45 for the key one, which a parked window is while its workspace has nothing else to focus.
public let parkingCoverWidth = 48.0
/// Beyond the shadow of an inactive window, over which the guard above every window fades out.
public let parkingCoverFade = 24.0
private let shadowAbove = 28.0 + parkingCoverFade, shadowBelow = 72.0

/// `windows` runs front to back.
public func parkingCovers(windows: [ParkingStackWindow], display: Rect) -> [ParkingCoverEdge: ParkingCover] {
  let bottom = display.y + display.height
  func sliver(_ window: ParkingStackWindow) -> ParkingCoverEdge? {
    guard window.hidden else { return nil }
    let left = max(window.frame.x, display.x)
    let right = min(window.frame.x + window.frame.width, display.x + display.width)
    guard right > left, right - left <= 4, window.frame.width > 8,
      window.frame.y < bottom, window.frame.y + window.frame.height > display.y else { return nil }
    return left - display.x < display.width / 2 ? .left : .right
  }
  var covers: [ParkingCoverEdge: ParkingCover] = [:]
  let slivers = windows.map(sliver)
  for edge in ParkingCoverEdge.allCases {
    let parked = windows.indices.filter { slivers[$0] == edge }
    guard let first = parked.first else { continue }
    let top = max(parked.map { windows[$0].frame.y }.min()! - shadowAbove, display.y)
    let end = min(parked.map { windows[$0].frame.y + windows[$0].frame.height }.max()! + shadowBelow, bottom)
    let area = Rect(x: edge == .left ? display.x : display.x + display.width - parkingCoverWidth, y: top,
      width: parkingCoverWidth, height: end - top)
    let reach = Rect(x: area.x - parkingCoverWidth, y: area.y - shadowBelow,
      width: area.width + 2 * parkingCoverWidth, height: area.height + shadowAbove + shadowBelow)
    let behind = windows[first...].filter { !$0.hidden && intersectionArea($0.frame, reach) > 0 }
    covers[edge] = ParkingCover(area: area, above: windows[first].id,
      openings: behind.map(\.frame).filter { intersectionArea($0, area) > 0 }, buried: behind.reversed().map(\.id),
      parked: parked.map { windows[$0].id })
  }
  return covers
}
