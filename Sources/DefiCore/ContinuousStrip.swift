import DefiModel

public enum WindowVisibilityState: Equatable, Sendable {
  case visible
  case parked
}

public struct ContinuousStripPlan: Equatable, Sendable {
  public let frames: [FrameAssignment]
  public let visibilityByWindowID: [WindowID: WindowVisibilityState]

  public init(
    frames: [FrameAssignment],
    visibilityByWindowID: [WindowID: WindowVisibilityState]
  ) {
    self.frames = frames
    self.visibilityByWindowID = visibilityByWindowID
  }

  public var parkedWindowIDs: Set<WindowID> {
    Set(
      visibilityByWindowID.compactMap {
        $0.value == .visible ? nil : $0.key
      }
    )
  }
}

/// Columns that show more than a sliver of the viewport stay in place; `park`
/// places the others, and every `hidden` window. `pinned` windows always show, and the
/// others count only what they show of `viewport` beside them.
public func continuousStripFramesForActiveWorkspace(
  _ frames: [FrameAssignment],
  viewport: Rect,
  pinned: Set<WindowID> = [],

  hidden: Set<WindowID> = [],
  park: (FrameAssignment) -> Rect
) -> ContinuousStripPlan {
  var visibility: [WindowID: WindowVisibilityState] = [:]

  let planned = frames.map { assignment in
    let frame = assignment.frame
    let visibleWidth =
      min(frame.x + frame.width, viewport.x + viewport.width) - max(frame.x, viewport.x)

    guard hidden.contains(assignment.windowID)
      || visibleWidth <= parkedSliverWidth && !pinned.contains(assignment.windowID)
    else {
      visibility[assignment.windowID] = .visible
      return assignment
    }
    visibility[assignment.windowID] = .parked
    return FrameAssignment(windowID: assignment.windowID, frame: park(assignment))
  }
  return ContinuousStripPlan(frames: planned, visibilityByWindowID: visibility)
}

/// The `pinned` windows that a visible window of the strip reaches under, and those windows:
/// macOS has to keep the first above the second.
public func pinnedWindowsOverStrip(
  _ plan: ContinuousStripPlan, pinned: Set<WindowID>
) -> (pinned: Set<WindowID>, beneath: Set<WindowID>) {
  let visible = plan.frames.filter { plan.visibilityByWindowID[$0.windowID] == .visible }
  var over = Set<WindowID>(), beneath = Set<WindowID>()
  for pin in visible where pinned.contains(pin.windowID) {
    for window in visible where !pinned.contains(window.windowID)
      && min(window.frame.x + window.frame.width, pin.frame.x + pin.frame.width)
        > max(window.frame.x, pin.frame.x) + 0.5
    {
      over.insert(pin.windowID)
      beneath.insert(window.windowID)
    }
  }
  return (over, beneath)
}
