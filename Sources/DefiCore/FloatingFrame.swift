import DefiModel

public func constrainedFloatingFrame(_ frame: Rect, to viewport: Rect) -> Rect {
  let width = min(frame.width, viewport.width)
  let height = min(frame.height, viewport.height)
  return Rect(
    x: min(max(frame.x, viewport.x), viewport.x + viewport.width - width),
    y: min(max(frame.y, viewport.y), viewport.y + viewport.height - height),
    width: width,
    height: height
  )
}

public func centeredFloatingFrame(_ frame: Rect, in viewport: Rect) -> Rect {
  let width = min(frame.width, viewport.width)
  let height = min(frame.height, viewport.height)
  return Rect(
    x: viewport.x + (viewport.width - width) / 2,
    y: viewport.y + (viewport.height - height) / 2,
    width: width,
    height: height
  )
}

/// `frame` centered over its owner and moved inside `viewport` at its own size, showing its
/// top-left corner when it is larger, as Niri places a dialog that opens.
public func dialogFrame(_ frame: Rect, centeredOver owner: Rect, in viewport: Rect) -> Rect {
  func placed(_ center: Double, _ length: Double, from start: Double, _ available: Double) -> Double {
    max(min(center - length / 2, start + available - length), start)
  }
  return Rect(
    x: placed(owner.x + owner.width / 2, frame.width, from: viewport.x, viewport.width),
    y: placed(owner.y + owner.height / 2, frame.height, from: viewport.y, viewport.height),
    width: frame.width,
    height: frame.height
  )
}

/// Restores a window's last floating frame on the same display; otherwise centers the tiled
/// layout frame it leaves the strip with.
public func toggledFloatingFrame(
  currentFrame: Rect,
  tiledFrame: Rect?,
  lastFloatingFrame: Rect?,
  viewport: Rect
) -> Rect {
  if let lastFloatingFrame, viewport.contains(centerOf: lastFloatingFrame) {
    return constrainedFloatingFrame(lastFloatingFrame, to: viewport)
  }
  return centeredFloatingFrame(tiledFrame ?? currentFrame, in: viewport)
}

/// How far one move command takes a floating window, as in Niri.
private let floatingMoveStep = 50.0

/// `frame` one step further. As in Niri, it may leave the usable area until 75 points of it, or
/// a quarter of a small window, remain. Its title bar stays where macOS keeps one, below the
/// menu bar and above the visible bottom, and it never spills onto another display.
public func movedFloatingFrame(
  _ frame: Rect, toward direction: Direction, in viewport: Rect, otherDisplays: [Rect]
) -> Rect {
  let step: (x: Double, y: Double)
  switch direction {
  case .left: step = (-floatingMoveStep, 0)
  case .right: step = (floatingMoveStep, 0)
  case .up: step = (0, -floatingMoveStep)
  case .down: step = (0, floatingMoveStep)
  case .previous, .next, .first, .last: return frame
  }
  func onScreen(_ length: Double) -> Double { min(max(length / 4, 10), 75) }
  let right = viewport.x + viewport.width, bottom = viewport.y + viewport.height
  func placed(_ x: Double, _ y: Double) -> Rect { Rect(x: x, y: y, width: frame.width, height: frame.height) }
  let target = placed(
    min(max(frame.x + step.x, viewport.x - frame.width + onScreen(frame.width)), right - onScreen(frame.width)),
    min(max(frame.y + step.y, viewport.y), bottom - max(onScreen(frame.height), shortestTitleBarHeight)))
  let inside = constrainedFloatingFrame(target, to: viewport)
  // Stopping at the edge must not send a window already past it, under a Dock, backwards.
  func stop(_ from: Double, _ edge: Double, _ step: Double) -> Double { step > 0 ? max(from, edge) : min(from, edge) }
  let stopped = step.x != 0
    ? placed(stop(frame.x, inside.x, step.x), target.y) : placed(target.x, stop(frame.y, inside.y, step.y))
  let fallback = placed(inside.x, inside.y)
  // A window wider than its display clears a neighbor on the right only by its right edge.
  return [target, stopped, frame, fallback, placed(right - frame.width, inside.y)].first { candidate in
    otherDisplays.allSatisfy { intersectionArea(candidate, $0) == 0 }
  } ?? fallback
}
