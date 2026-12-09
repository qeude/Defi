import AppKit
import DefiCore
import DefiModel
import Testing

@testable import DefiMacOS
@testable import DefiUI

@Suite
struct OverviewScrollTests {
  private let workspaceID = WorkspaceID(rawValue: "web")

  @Test
  func `Precise deltas remain continuous on either axis`() {
    var viewport = OverviewViewport()
    let zoom = 0.25
    let stride = overviewWorkspaceStride(boundsHeight: 900, zoom: zoom)
    let workspaceHeight = stride - 28

    for _ in 0..<100 {
      viewport = overviewViewportAfterScroll(
        viewport,
        delta: NSPoint(x: 0, y: -1),
        hasPreciseScrollingDeltas: true,
        viewSize: NSSize(width: 1_512, height: 900),
        zoom: zoom,
        activeWorkspaceIndex: 1,
        workspaceCount: 9,
        horizontalWorkspaceID: workspaceID,
        maximumHorizontalOffset: 2
      )
      viewport = overviewViewportAfterScroll(
        viewport,
        delta: NSPoint(x: -1, y: 0),
        hasPreciseScrollingDeltas: true,
        viewSize: NSSize(width: 1_512, height: 900),
        zoom: zoom,
        activeWorkspaceIndex: 1,
        workspaceCount: 9,
        horizontalWorkspaceID: workspaceID,
        maximumHorizontalOffset: 2
      )
    }

    #expect(abs(viewport.workspaceOffset - 100 / stride) < 0.000_001)
    #expect(
      abs(
        viewport.horizontalOffsets[workspaceID, default: 0]
          - 100.0 / (1_512 * workspaceHeight / 900)
      ) < 0.000_001
    )
  }

  @Test
  func `A strip swipe moves the Overview as many columns and workspaces as the strip`() {
    let size = NSSize(width: 1_512, height: 900)
    let viewport = overviewViewportAfterScroll(
      OverviewViewport(),
      delta: overviewScrollDelta(travelX: -scrollPanWidthTravel, travelY: 0, viewSize: size, zoom: 0.5),
      hasPreciseScrollingDeltas: true, viewSize: size, zoom: 0.5, activeWorkspaceIndex: 1, workspaceCount: 9,
      horizontalWorkspaceID: workspaceID, maximumHorizontalOffset: 2)
    #expect(abs(viewport.horizontalOffsets[workspaceID, default: 0] - 1) < 1e-9)
    let below = overviewViewportAfterScroll(
      OverviewViewport(),
      delta: overviewScrollDelta(travelX: 0, travelY: -scrollPanWorkspaceTravel, viewSize: size, zoom: 0.5),
      hasPreciseScrollingDeltas: true, viewSize: size, zoom: 0.5, activeWorkspaceIndex: 1, workspaceCount: 9,
      horizontalWorkspaceID: nil, maximumHorizontalOffset: nil)
    #expect(abs(below.workspaceOffset - 1) < 1e-9)
  }

  @Test
  func `Vertical trackpad movement does not leak into the horizontal ribbon`() {
    let viewport = overviewViewportAfterScroll(
      OverviewViewport(),
      delta: NSPoint(x: -3, y: -20),
      hasPreciseScrollingDeltas: true,
      viewSize: NSSize(width: 1_512, height: 900),
      activeWorkspaceIndex: 1,
      workspaceCount: 9,
      horizontalWorkspaceID: workspaceID,
      maximumHorizontalOffset: 2
    )

    #expect(viewport.workspaceOffset > 0)
    #expect(viewport.horizontalOffsets[workspaceID, default: 0] == 0)
  }

  @Test
  func `A free pan moves both axes at once and leaves every strip where it is`() {
    let size = NSSize(width: 1_512, height: 900)
    func scrolled(_ delta: NSPoint, precise: Bool = true, from start: OverviewViewport = OverviewViewport(
      horizontalOffsets: [workspaceID: 0.5])) -> OverviewViewport {
      overviewViewportAfterScroll(start, delta: delta, hasPreciseScrollingDeltas: precise, viewSize: size,
        activeWorkspaceIndex: 1, workspaceCount: 9, horizontalWorkspaceID: nil, maximumHorizontalOffset: nil,
        panRange: -0.5...2)
    }
    let diagonal = scrolled(overviewScrollDelta(travelX: -scrollPanWidthTravel / 2,
      travelY: -scrollPanWorkspaceTravel, viewSize: size, zoom: 0.5))
    #expect(abs(diagonal.pan - 0.5) < 1e-9)
    #expect(abs(diagonal.workspaceOffset - 1) < 1e-9)
    #expect(diagonal.horizontalOffsets == [workspaceID: 0.5])
    #expect(scrolled(NSPoint(x: 100_000, y: 0)).pan == -0.5)
    #expect(scrolled(NSPoint(x: -100_000, y: 0)).pan == 2)
    // A wheel keeps to one axis per notch.
    let wheel = scrolled(NSPoint(x: -3, y: -20), precise: false)
    #expect(wheel.pan == 0 && wheel.workspaceOffset > 0)
    // Out of range after a layout change, it only moves inward.
    #expect(scrolled(NSPoint(x: -1, y: 0), from: OverviewViewport(pan: 3)).pan == 3)
    #expect(overviewPanRange(strips: [(offset: 0.5, maximum: 2), (offset: 0, maximum: 0.25)]) == -0.5...1.5)
    #expect(overviewPanRange(strips: []) == 0...0)
  }

  @Test(arguments: [(0.5, 0.25), (0.5, 0.8), (0.3, 0.6)])
  func `A pinch keeps the card under the pointer in place`(zoom: (from: Double, to: Double)) {
    let monitorID = MonitorID(rawValue: 1)
    let display = Rect(x: 0, y: 0, width: 1_512, height: 900)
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
      monitorSize: NSSize(width: display.width, height: display.height), activeWorkspaceIndex: 1,
      workspaceCount: 3, panRange: -10...10)
    let zoomed = project(after, zoom.to).workspaces[2].windows[1]
    #expect(abs((pointer.x - zoomed.frame.x) / zoomed.frame.width - 0.3) < 1e-9)
    #expect(abs((pointer.y - zoomed.frame.y) / zoomed.frame.height - 0.7) < 1e-9)
  }

  @Test
  func `Moving a selection clamps its source ribbon and discards the stale target`() {
    let sourceWorkspaceID = WorkspaceID(rawValue: "dev")
    let transition = overviewViewportTransitionAfterSelectionAlignment(
      current: OverviewViewport(horizontalOffsets: [workspaceID: 0, sourceWorkspaceID: 2]),
      pendingTarget: OverviewViewport(
        horizontalOffsets: [workspaceID: 0, sourceWorkspaceID: 2]
      ),
      animationTarget: nil,
      workspaceID: workspaceID,
      scrollOffset: 1,
      sourceWorkspaceID: sourceWorkspaceID,
      sourceMaximumHorizontalOffset: 1,
      movedSelection: true
    )

    #expect(transition.current.horizontalOffsets[workspaceID] == 1)
    #expect(transition.current.horizontalOffsets[sourceWorkspaceID] == 1)
    #expect(transition.target == nil)
  }

  @Test
  func `A strip centered with edge space does not jump inward when scrolled outward`() {
    let step = 1.0 / (1_512 * (overviewWorkspaceStride(boundsHeight: 900, zoom: 0.25) - 28) / 900)
    func scrolled(from start: Double, byX x: Double, maximum: Double) -> Double {
      overviewViewportAfterScroll(
        OverviewViewport(horizontalOffsets: [workspaceID: start]),
        delta: NSPoint(x: x, y: 0),
        hasPreciseScrollingDeltas: true,
        viewSize: NSSize(width: 1_512, height: 900),
        zoom: 0.25,
        activeWorkspaceIndex: 1,
        workspaceCount: 9,
        horizontalWorkspaceID: workspaceID,
        maximumHorizontalOffset: maximum
      ).horizontalOffsets[workspaceID, default: 0]
    }

    #expect(scrolled(from: -0.25, byX: 1, maximum: 1) == -0.25)
    #expect(abs(scrolled(from: -0.25, byX: -1, maximum: 1) - (-0.25 + step)) < 0.000_001)
    #expect(scrolled(from: 1.25, byX: -1, maximum: 1) == 1.25)
    #expect(abs(scrolled(from: 1.25, byX: 1, maximum: 1) - (1.25 - step)) < 0.000_001)
    #expect(scrolled(from: 0.5, byX: 100_000, maximum: 1) == 0)
    #expect(scrolled(from: 0.5, byX: -100_000, maximum: 1) == 1)
  }

  @Test
  func `Paging keeps a strip outside the normal range where it is`() {
    #expect(overviewHorizontalOffset(-0.25 - 1, from: -0.25, maximum: 1) == -0.25)
    #expect(overviewHorizontalOffset(-0.25 + 1, from: -0.25, maximum: 1) == 0.75)
    #expect(overviewHorizontalOffset(1.25 + 1, from: 1.25, maximum: 1) == 1.25)
    #expect(overviewHorizontalOffset(1.25 - 1, from: 1.25, maximum: 1) == 0.25)
    #expect(overviewHorizontalOffset(0.5 + 1, from: 0.5, maximum: 1) == 1)
  }

  @Test
  func `Moving a selection keeps a centered source ribbon with edge space`() {
    let sourceWorkspaceID = WorkspaceID(rawValue: "dev")
    let transition = overviewViewportTransitionAfterSelectionAlignment(
      current: OverviewViewport(horizontalOffsets: [workspaceID: 0, sourceWorkspaceID: -0.25]),
      pendingTarget: nil,
      animationTarget: nil,
      workspaceID: workspaceID,
      scrollOffset: 0,
      sourceWorkspaceID: sourceWorkspaceID,
      sourceMaximumHorizontalOffset: 1,
      movedSelection: true
    )

    #expect(transition.current.horizontalOffsets[sourceWorkspaceID] == -0.25)
  }
}
