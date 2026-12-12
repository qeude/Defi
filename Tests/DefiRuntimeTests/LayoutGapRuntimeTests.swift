import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct LayoutGapRuntimeTests {
  private let monitorID = mid(1)

  @Test
  func mapsOuterOverridesAndOutsideBorderWidths() {
    let inside = RuntimeState(config: Config(
      layout: LayoutConfig(gaps: 8, outerTopGap: 1, outerBottomGap: 0),
      decorations: DecorationsConfig(borders: BordersConfig(placement: "inside")))).layout
    #expect(inside.innerHorizontalGap == 4 && inside.innerVerticalGap == 4)
    #expect(inside.outerTopGap == 1 && inside.outerRightGap == 8 && inside.outerBottomGap == 0 && inside.outerLeftGap == 8)

    let outside = RuntimeState(config: Config(
      layout: LayoutConfig(gaps: 4, outerTopGap: 1, outerRightGap: 2, outerBottomGap: 0, outerLeftGap: 3),
      decorations: DecorationsConfig(borders: BordersConfig(width: 4, placement: "outside")))).layout
    #expect(outside.innerHorizontalGap == 6 && outside.innerVerticalGap == 6)
    #expect(outside.outerTopGap == 5 && outside.outerRightGap == 6 && outside.outerBottomGap == 4 && outside.outerLeftGap == 7)
  }

  @Test
  func outsideBorderStaysInsideViewportAtScrolledEdges() {
    var state = makeSingleMonitorState(monitorID, config: Config(
      layout: LayoutConfig(gaps: 4),
      decorations: DecorationsConfig(borders: BordersConfig(width: 4, placement: "outside"))))
    state.monitors[0].workspaces[0].columns = (1...3 as ClosedRange<UInt64>).map { Column(window: wid($0), width: .fraction(0.5)) }
    state.monitors[0].workspaces[0].focusedColumn = 1
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
    func settleFrame() -> Rect {
      synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
      state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
      return computeLayout(workspace: state.monitors[0].workspaces[0], viewport: viewport, settings: state.layout)[1].frame
    }
    let frame = settleFrame()
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0 && frame.x + frame.width == 992)
    state.monitors[0].workspaces[0].scrollOffset = 0.5
    let leftAligned = settleFrame()
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0.5 && leftAligned.x == 8)
  }

  @Test
  func outsideBorderHalfColumnsFillViewportWithoutFocusScroll() {
    var state = makeSingleMonitorState(monitorID, config: Config(
      layout: LayoutConfig(gaps: 0),
      decorations: DecorationsConfig(borders: BordersConfig(width: 4, placement: "outside"))))
    state.monitors[0].workspaces[0].columns = (1...4 as ClosedRange<UInt64>).map { Column(window: wid($0), width: .fraction(0.5)) }
    state.monitors[0].workspaces[0].scrollOffset = 0.5
    let viewport = Rect(x: 0, y: 0, width: 2_560, height: 1_368)
    var frames: [[Rect]] = []
    for col in [1, 2, 1] {
      state.monitors[0].workspaces[0].focusedColumn = col
      synchronizeScrollOffsets(state: &state, viewports: [monitorID: viewport])
      state.monitors[0].workspaces[0].scrollOffset = state.monitors[0].workspaces[0].targetScrollOffset
      frames.append(computeLayout(workspace: state.monitors[0].workspaces[0], viewport: viewport, settings: state.layout).map(\.frame))
    }
    #expect(frames[0] == frames[1] && frames[1] == frames[2])
    #expect(frames[0][1] == Rect(x: 4, y: 4, width: 1_272, height: 1_360))
    #expect(frames[0][2] == Rect(x: 1_284, y: 4, width: 1_272, height: 1_360))
  }

  @Test
  func configReloadPreservesLayoutStateAndOnlyRequestsNecessaryReflows() {
    var state = makeSingleMonitorState(monitorID, config: Config(workspaces: WorkspacesConfig(names: ["dev"])))
    state.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .pixels(640))]
    state.monitors[0].workspaces[0].scrollOffset = 0.25
    state.windows[wid(1)] = testWindow(1, appID: "test", title: "Test", frame: Rect(x: 0, y: 0, width: 640, height: 800), monitorID: nil)
    let unchanged = state.applyConfiguration(Config(
      layout: LayoutConfig(defaultColumnWidth: 0.5, presetColumnWidths: [0.5, 1]),
      workspaces: WorkspacesConfig(names: ["dev"])))
    #expect(!unchanged)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(640) && state.monitors[0].workspaces[0].scrollOffset == 0.25)

    let changed = state.applyConfiguration(Config(
      layout: LayoutConfig(gaps: 20), workspaces: WorkspacesConfig(names: ["dev", "web"])))
    #expect(changed)
    #expect(state.monitors[0].workspaces[0].columns[0].width == .pixels(640))
    #expect(state.monitors[0].workspaces[0].columns[0].windows == [wid(1)] && state.monitors[0].workspaces[0].scrollOffset == 0.25)
    #expect(state.monitors[0].workspaces.contains { $0.id == WorkspaceID(rawValue: "web") })
  }
}
