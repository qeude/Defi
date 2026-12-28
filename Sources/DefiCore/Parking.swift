import DefiModel

/// How much higher than predicted an app with a tall title bar may stop.
public let parkingVerticalSlack = 60.0

/// The shortest title bar macOS keeps above the visible bottom.
let shortestTitleBarHeight = 32.0

/// Where a hidden window waits: at its own size and height, one point inside
/// the side edge of its display nearest to it, so any uncovered motion is a
/// short horizontal slide. Corners, then the bottom edge, are the fallback when
/// both side edges touch another display, and spots on a side Dock's edge come
/// just before the bottom edge; the first spot clear of every other display wins.
///
/// macOS keeps a window's title bar between the menu bar and the visible bottom
/// of the display under most of its width, so a spot under another display that
/// shares its rows would be pulled onto it. Measured: a spot wholly above
/// or below that display, such as beside a display centered under a wider one, stays.
///
/// `inCorners` takes the bottom corners first: macOS shades the screen beside every parked window,
/// and the shadows of a stack of them add up to a dark band along a whole side edge.
public func parkedFrame(
  _ frame: Rect, display: Rect, visibleFrame: Rect, otherDisplays: [Rect], inCorners: Bool = false
) -> Rect {
  let sliver = parkedSliverWidth
  let left = display.x, right = display.x + display.width
  let top = visibleFrame.y
  let bottom = visibleFrame.y + visibleFrame.height - shortestTitleBarHeight
  let width = frame.width, height = frame.height
  let y = min(max(frame.y, top), bottom)
  let rightX = right - sliver, leftX = left - width + sliver
  let sides = frame.x + width / 2 < left + display.width / 2 ? [leftX, rightX] : [rightX, leftX]
  // macOS pulls a window out from under a side Dock until part of it shows, so that side
  // waits until every other free spot is taken, though it still beats the bottom edge.
  let dockX: Double? =
    if visibleFrame.x > left { leftX } else if visibleFrame.x + visibleFrame.width < right { rightX } else { nil }
  let corners = [(rightX, bottom), (leftX, bottom), (rightX, top), (leftX, top)]
  let spots = (inCorners ? sides.map { ($0, bottom) } : []) + sides.map { ($0, y) } + corners
  let candidates = (spots.filter { $0.0 != dockX } + spots.filter { $0.0 == dockX } + [(left, bottom)])
    .map { Rect(x: $0.0, y: $0.1, width: width, height: height) }
  func overlap(_ candidate: Rect) -> Double {
    // Only a spot near the visible bottom may stop higher, for an app with a tall title bar.
    let highest = min(candidate.y, bottom - parkingVerticalSlack)
    let probe = Rect(x: candidate.x, y: highest, width: width, height: candidate.y + height - highest)
    let own = horizontalOverlap(candidate, display)
    return otherDisplays.reduce(0) { total, other in
      let shared = horizontalOverlap(candidate, other)
      // A display under most of the width pulls the window onto it, unless the window sits wholly above or below it.
      let pulled = shared > own && probe.y + probe.height > other.y && probe.y < other.y + other.height
      return total + (pulled ? shared * height : intersectionArea(probe, other))
    }
  }
  return candidates.min { overlap($0) < overlap($1) }!
}

private func horizontalOverlap(_ lhs: Rect, _ rhs: Rect) -> Double {
  max(min(lhs.x + lhs.width, rhs.x + rhs.width) - max(lhs.x, rhs.x), 0)
}

func intersectionArea(_ lhs: Rect, _ rhs: Rect) -> Double {
  let height = min(lhs.y + lhs.height, rhs.y + rhs.height) - max(lhs.y, rhs.y)
  return horizontalOverlap(lhs, rhs) * max(height, 0)
}
