import AppKit
import DefiConfig
import DefiCore
import DefiModel
import Testing

@testable import DefiMacOS
@testable import DefiUI

@Suite
struct OverviewScrollTests {
  private let workspaceID = WorkspaceID(rawValue: "web")
  private let viewSize = NSSize(width: 1_512, height: 900)

  private func scroll(
    _ viewport: OverviewViewport = OverviewViewport(), delta: NSPoint, zoom: Double = 0.25,
    horizontal: Bool = true, maxHorizontal: Double = 2
  ) -> OverviewViewport {
    overviewViewportAfterScroll(
      viewport, delta: delta, hasPreciseScrollingDeltas: true, viewSize: viewSize, monitorSize: viewSize, zoom: zoom,
      activeWorkspaceIndex: 1, workspaceCount: 9,
      horizontalWorkspaceID: horizontal ? workspaceID : nil,
      maximumHorizontalOffset: horizontal ? maxHorizontal : nil)
  }

  @Test
  func `Precise deltas remain continuous on either axis`() {
    var viewport = OverviewViewport()
    let stride = overviewWorkspaceStride(boundsHeight: 900, zoom: 0.25)
    let workspaceHeight = stride - 28
    for _ in 0..<100 {
      viewport = scroll(viewport, delta: NSPoint(x: 0, y: -1))
      viewport = scroll(viewport, delta: NSPoint(x: -1, y: 0))
    }
    #expect(abs(viewport.workspaceOffset - 100 / stride) < 0.000_001)
    #expect(abs(viewport.horizontalOffsets[workspaceID, default: 0] - 100.0 / (1_512 * workspaceHeight / 900)) < 0.000_001)
  }

  @Test
  func `A strip swipe moves the Overview as many columns and workspaces as the strip`() {
    let viewport = scroll(
      delta: overviewScrollDelta(travelX: -scrollPanWidthTravel, travelY: 0, viewSize: viewSize, monitorSize: viewSize, zoom: 0.5), zoom: 0.5)
    #expect(abs(viewport.horizontalOffsets[workspaceID, default: 0] - 1) < 1e-9)
    let below = scroll(
      delta: overviewScrollDelta(travelX: 0, travelY: -scrollPanWorkspaceTravel, viewSize: viewSize, monitorSize: viewSize, zoom: 0.5),
      zoom: 0.5, horizontal: false)
    #expect(abs(below.workspaceOffset - 1) < 1e-9)
  }

  @Test
  func `Cards follow the fingers and the pan stops at the last one between reserved edges`() {
    let monitorID = MonitorID(rawValue: 1), windowID = WindowID(rawValue: 1)
    let free = NSSize(width: 1_512, height: 600)
    let workspace = Workspace(id: workspaceID, columns: [Column(window: windowID, width: .fraction(1))])
    let snapshot = OverviewSnapshot(
      monitors: [Monitor(id: monitorID, workspaces: [workspace], activeWorkspace: workspaceID)],
      monitorFrames: [monitorID: Rect(x: 0, y: 300, width: free.width, height: free.height)],
      windows: [windowID: Window(id: windowID, appID: "app", title: "window",
        frame: Rect(x: 0, y: 300, width: free.width, height: free.height))])
    func strip(pan: Double) -> OverviewWorkspaceProjection {
      projectOverview(snapshot: snapshot, monitorID: monitorID,
        bounds: Rect(x: 0, y: 0, width: viewSize.width, height: viewSize.height),
        viewport: OverviewViewport(pan: pan), layout: LayoutSettings(), zoom: 0.5, includeOffscreenContent: true
      ).workspaces[0]
    }
    let panned = overviewViewportAfterScroll(OverviewViewport(), delta: NSPoint(x: -100, y: 0),
      hasPreciseScrollingDeltas: true, viewSize: viewSize, monitorSize: free, zoom: 0.5, activeWorkspaceIndex: 0,
      workspaceCount: 1, horizontalWorkspaceID: nil, maximumHorizontalOffset: nil, panStrips: [(0, 0)])
    #expect(abs(strip(pan: 0).windows[0].frame.x - strip(pan: panned.pan).windows[0].frame.x - 100) < 1e-9)
    let farthest = overviewPanRange(strips: [(0, 0)], workspaceOffset: 0, activeWorkspaceIndex: 0,
      viewSize: viewSize, monitorSize: free, zoom: 0.5).upperBound
    #expect(abs(strip(pan: farthest).visibleFrame.x) < 1e-9)
  }

  @Test
  func `A viewport spring moves every axis, keeps offsets only one end knows, and never flies past a short travel`() {
    let second = WorkspaceID(rawValue: "second"), third = WorkspaceID(rawValue: "third")
    let spring = AnimationConfig(dampingRatio: 1)
    let motion = OverviewViewportAnimation(
      from: OverviewViewport(horizontalOffsets: [workspaceID: 0, second: 2], pan: 1),
      to: OverviewViewport(workspaceOffset: 2, horizontalOffsets: [workspaceID: 4, third: 3], pan: -1),
      startedAt: 1, spring: spring)
    let half = motion.viewport(at: 1.06), progress = half.workspaceOffset / 2
    #expect(progress > 0.4 && progress < 0.6)
    #expect(abs(half.horizontalOffsets[workspaceID, default: 0] - 4 * progress) < 1e-9 && abs(half.pan - (1 - 2 * progress)) < 1e-9)
    #expect(half.horizontalOffsets[second] == 2 && half.horizontalOffsets[third] == 3)
    #expect(motion.viewport(at: 0) == motion.viewport(at: 1), "A frame due before the launch shows the start")
    #expect(!motion.isSettled(at: 1.1) && motion.isSettled(at: 1.5))

    // An arrow back, just before arriving at full speed: the view turns around within reach of the target.
    let reversal = OverviewViewportAnimation(from: OverviewViewport(workspaceOffset: 0.1), to: OverviewViewport(),
      velocity: OverviewViewport(workspaceOffset: 40), startedAt: 0, spring: spring)
    let farthest = (0..<60).map { reversal.viewport(at: Double($0) / 120).workspaceOffset }.max() ?? 0
    #expect(farthest > 0.1 && farthest < 0.13)
  }

  @Test
  func `Vertical trackpad movement does not leak into the horizontal ribbon`() {
    let viewport = scroll(delta: NSPoint(x: -3, y: -20))
    #expect(viewport.workspaceOffset > 0)
    #expect(viewport.horizontalOffsets[workspaceID, default: 0] == 0)
  }

  @Test
  func `A free pan moves both axes at once and stays on the strips in view`() {
    let size = viewSize
    // The first strip is long, the second short, the third empty; the second is active.
    func scrolled(_ delta: NSPoint, precise: Bool = true, from start: OverviewViewport = OverviewViewport(
      horizontalOffsets: [workspaceID: 0.5])) -> OverviewViewport {
      overviewViewportAfterScroll(start, delta: delta, hasPreciseScrollingDeltas: precise, viewSize: size, monitorSize: size,
        zoom: 0.5, activeWorkspaceIndex: 1, workspaceCount: 3, horizontalWorkspaceID: nil,
        maximumHorizontalOffset: nil, panStrips: [(0, 3), (0.5, 1), (0, 0)])
    }
    func travel(x: Double = 0, y: Double = 0) -> NSPoint {
      overviewScrollDelta(travelX: x * scrollPanWidthTravel, travelY: y * scrollPanWorkspaceTravel,
        viewSize: size, monitorSize: size, zoom: 0.5)
    }
    let diagonal = scrolled(travel(x: -0.25, y: -0.5))
    #expect(abs(diagonal.pan - 0.25) < 1e-9)
    #expect(abs(diagonal.workspaceOffset - 0.5) < 1e-9)
    #expect(diagonal.horizontalOffsets == [workspaceID: 0.5])
    // Zoomed out, a strip's frame is the middle of the screen: windows may go on to its edges.
    let margin = (900.0 / 422 - 1) / 2
    func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 1e-9 }
    // A wheel, with no lift to spring back on, stops where the windows end; the half-shown long strip
    // above lets the view go further than the short one.
    #expect(near(scrolled(NSPoint(x: -100_000, y: 0), precise: false).pan, (3 + margin) / 2))
    #expect(near(scrolled(NSPoint(x: 100_000, y: 0), precise: false).pan, -(1 + margin)))
    // Fingers go past the windows freely; the view springs back once they lift.
    #expect(near(scrolled(travel(x: -3)).pan, 3))
    // The range follows the strips on screen: the long one gone, the short one bounds the view.
    func range(at workspaceOffset: Double) -> ClosedRange<Double> {
      overviewPanRange(strips: [(0, 3), (0.5, 1), (0, 0)], workspaceOffset: workspaceOffset,
        activeWorkspaceIndex: 1, viewSize: size, monitorSize: size, zoom: 0.5)
    }
    #expect(near(range(at: 0).lowerBound, -(1 + margin)) && near(range(at: 0).upperBound, (3 + margin) / 2))
    #expect(near(range(at: 1).lowerBound, -(0.5 + margin)) && near(range(at: 1).upperBound, margin))
    // A wheel keeps to one axis per notch.
    let wheel = scrolled(NSPoint(x: -3, y: -20), precise: false)
    #expect(wheel.pan == 0 && wheel.workspaceOffset > 0)
  }

  @Test(arguments: [(0.5, 0.25), (0.5, 0.75), (0.3, 0.6)])
  func `A pinch keeps the card under the pointer in place`(zoom: (from: Double, to: Double)) {
    let monitorID = MonitorID(rawValue: 1), display = Rect(x: 0, y: 0, width: 1_512, height: 900)
    let ids = (1...6).map { WindowID(rawValue: UInt64($0)) }
    let workspaces = (0..<3).map { index in
      Workspace(id: WorkspaceID(rawValue: "\(index)"), columns: ids[(index * 2)..<(index * 2 + 2)]
        .map { Column(window: $0, width: .fraction(0.6)) })
    }
    let snapshot = OverviewSnapshot(
      monitors: [Monitor(id: monitorID, workspaces: workspaces, activeWorkspace: workspaces[1].id)],
      monitorFrames: [monitorID: display],
      windows: Dictionary(uniqueKeysWithValues: ids.map {
        ($0, Window(id: $0, appID: "app", title: "window", frame: display))
      }))
    let bounds = NSRect(x: 0, y: 60, width: 1_512, height: 840)
    func project(_ viewport: OverviewViewport, _ zoom: Double) -> OverviewProjection {
      projectOverview(snapshot: snapshot, monitorID: monitorID,
        bounds: Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
        viewport: viewport, layout: LayoutSettings(), zoom: zoom, includeOffscreenContent: true)
    }
    let before = OverviewViewport(workspaceOffset: 0.3, pan: 0.1)
    let card = project(before, zoom.from).workspaces[2].windows[1]
    let pointer = NSPoint(x: card.frame.x + card.frame.width * 0.3, y: card.frame.y + card.frame.height * 0.7)
    let after = overviewViewportAfterZoom(before, from: zoom.from, to: zoom.to, anchor: pointer, bounds: bounds,
      monitorSize: NSSize(width: display.width, height: display.height), activeWorkspaceIndex: 1, workspaceCount: 3)
    let zoomed = project(after, zoom.to).workspaces[2].windows[1]
    #expect(abs((pointer.x - zoomed.frame.x) / zoomed.frame.width - 0.3) < 1e-9)
    #expect(abs((pointer.y - zoomed.frame.y) / zoomed.frame.height - 0.7) < 1e-9)
  }

  @Test
  func `Moving a selection clamps its source ribbon and discards the stale target`() {
    let source = WorkspaceID(rawValue: "dev")
    let initial = OverviewViewport(horizontalOffsets: [workspaceID: 0, source: 2])
    let transition = overviewViewportTransitionAfterSelectionAlignment(
      current: initial, pendingTarget: initial, animationTarget: nil, workspaceID: workspaceID, scrollOffset: 1,
      sourceWorkspaceID: source, sourceMaximumHorizontalOffset: 1, movedSelection: true)
    #expect(transition.current.horizontalOffsets[workspaceID] == 1)
    #expect(transition.current.horizontalOffsets[source] == 1)
    #expect(transition.target == nil)
  }

  @Test
  func `A strip centered with edge space does not jump inward when scrolled outward`() {
    let step = 1.0 / (1_512 * (overviewWorkspaceStride(boundsHeight: 900, zoom: 0.25) - 28) / 900)
    func scrolled(from start: Double, byX x: Double, maximum: Double) -> Double {
      scroll(OverviewViewport(horizontalOffsets: [workspaceID: start]), delta: NSPoint(x: x, y: 0),
        maxHorizontal: maximum).horizontalOffsets[workspaceID, default: 0]
    }
    #expect(scrolled(from: -0.25, byX: 1, maximum: 1) == -0.25)
    #expect(abs(scrolled(from: -0.25, byX: -1, maximum: 1) - (-0.25 + step)) < 0.000_001)
    #expect(scrolled(from: 1.25, byX: -1, maximum: 1) == 1.25)
    #expect(abs(scrolled(from: 1.25, byX: 1, maximum: 1) - (1.25 - step)) < 0.000_001)
    #expect(scrolled(from: 0.5, byX: 100_000, maximum: 1) == 0)
    #expect(scrolled(from: 0.5, byX: -100_000, maximum: 1) == 1)
  }

  @Test
  func `Moving a selection keeps a centered source ribbon with edge space`() {
    let source = WorkspaceID(rawValue: "dev")
    let transition = overviewViewportTransitionAfterSelectionAlignment(
      current: OverviewViewport(horizontalOffsets: [workspaceID: 0, source: -0.25]), pendingTarget: nil,
      animationTarget: nil, workspaceID: workspaceID, scrollOffset: 0, sourceWorkspaceID: source,
      sourceMaximumHorizontalOffset: 1, movedSelection: true)
    #expect(transition.current.horizontalOffsets[source] == -0.25)
  }

  @Test
  func `Choosing a window after a free pan brings the view back to it`() {
    let transition = overviewViewportTransitionAfterSelectionAlignment(
      current: OverviewViewport(horizontalOffsets: [workspaceID: 0.5], pan: 1.2),
      pendingTarget: nil, animationTarget: nil, workspaceID: workspaceID, scrollOffset: 0.5,
      sourceWorkspaceID: nil, sourceMaximumHorizontalOffset: nil, movedSelection: false)
    #expect(transition.current.pan == 1.2)
    #expect(transition.target?.pan == 0)
  }
}
