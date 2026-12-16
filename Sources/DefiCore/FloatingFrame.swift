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

/// Restores a window's last floating frame on the same display; otherwise centers the frame it
/// leaves the strip with. A stale out-of-viewport frame falls back to the tiled layout size.
public func toggledFloatingFrame(
  currentFrame: Rect,
  tiledFrame: Rect?,
  lastFloatingFrame: Rect?,
  viewport: Rect
) -> Rect {
  if let lastFloatingFrame, viewport.contains(centerOf: lastFloatingFrame) {
    return constrainedFloatingFrame(lastFloatingFrame, to: viewport)
  }
  let source: Rect
  if currentFrame.width > 0, currentFrame.height > 0,
    currentFrame.width <= viewport.width, currentFrame.height <= viewport.height
  {
    source = currentFrame
  } else if let tiledFrame {
    source = tiledFrame
  } else {
    source = currentFrame
  }
  return centeredFloatingFrame(source, in: viewport)
}
