import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Testing

struct MouseReorderingTests {
  private let monitorID = mid(1)
  private let secondMonitorID = mid(2)
  private let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
  private let secondViewport = Rect(x: 1_000, y: 0, width: 1_000, height: 700)
  private var vp: [MonitorID: Rect] { [monitorID: viewport] }

  @Test(arguments: [700.0, 500.0])
  func completedDragTilesOnDestinationMonitor(height: Double) throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let initial = try targetFrame(1, state)
    let target = Rect(x: 1_000, y: -height, width: 800, height: height)
    let workspaceID = state.monitors[1].activeWorkspace
    let released = Rect(
      x: target.x + 30, y: target.y + 20, width: initial.width, height: min(initial.height, height - 20))
    let vps = [monitorID: viewport, secondMonitorID: target]
    #expect(translated([1], frames: [wid(1): released], state: state, viewports: vps) == wid(1))
    #expect(completeDrag(1, frame: released, initial: initial, state: &state, viewports: vps))
    #expect(state.location(containing: wid(1))?.monitorID == secondMonitorID)
    #expect(state.location(containing: wid(1))?.workspaceID == workspaceID)
    #expect(state.selectedWindowID(on: secondMonitorID) == wid(1))
    #expect(state.windows[wid(1)]?.floating == false)
    #expect(state.monitors[1].workspaces.filter { $0.kind == .trailing }.count == 1)
    #expect(state.monitors[0].workspaces.flatMap(\.columns).flatMap(\.windows) == [wid(2)])
  }

  @Test
  func completedDragUsesCurrentLayoutAfterFrameDrift() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let target = try targetFrame(1, state)
    let initial = Rect(x: 400, y: target.y, width: 1_000, height: target.height)
    let released = Rect(x: 1_000, y: target.y, width: 400, height: target.height)
    let vps = [monitorID: viewport, secondMonitorID: secondViewport]
    #expect(translated([1], frames: [wid(1): released], state: state, viewports: vps) == wid(1))
    #expect(completeDrag(1, frame: released, initial: initial, state: &state, viewports: vps))
    #expect(state.monitorID(containing: wid(1)) == secondMonitorID)
  }

  @Test
  func completedDragResolvesWorkspaceIndicesAfterFocusPrunesEmptyWorkspaces() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let destIdx = try #require(state.monitors.firstIndex { $0.id == secondMonitorID })
    let trailing = try #require(state.monitors[destIdx].workspaces.last)
    let activeID = WorkspaceID(rawValue: "fixture-active")
    state.monitors[destIdx].workspaces = [
      Workspace(id: WorkspaceID(rawValue: "fixture-empty-ordinary"), kind: .ordinary),
      Workspace(id: WorkspaceID(rawValue: "fixture-inactive"), kind: .named),
      Workspace(id: activeID, kind: .named),
      trailing,
    ]
    state.monitors[destIdx].activeWorkspace = activeID
    let initial = try targetFrame(1, state)
    let released = Rect(x: 1_030, y: 20, width: initial.width, height: initial.height - 40)
    let vps = [monitorID: viewport, secondMonitorID: secondViewport]
    #expect(completeDrag(1, frame: released, initial: initial, state: &state, viewports: vps))
    #expect(state.location(containing: wid(1))?.monitorID == secondMonitorID)
    #expect(state.location(containing: wid(1))?.workspaceID == activeID)
  }

  @Test
  func completedDragTransfersFromDestinationReservedBand() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let initial = try targetFrame(1, state)
    let destVP = Rect(x: 1_000, y: 0, width: 1_000, height: 650)
    let released = Rect(
      x: 1_100, y: 690 - (initial.height - 20) / 2, width: initial.width, height: initial.height - 20)
    let vps = [monitorID: viewport, secondMonitorID: destVP]
    let mfs = [monitorID: viewport, secondMonitorID: secondViewport]
    #expect(translated([1], frames: [wid(1): released], state: state, viewports: vps, monitorFrames: mfs) == wid(1))
    #expect(completeDrag(1, frame: released, initial: initial, state: &state, viewports: vps, monitorFrames: mfs))
    #expect(state.monitorID(containing: wid(1)) == secondMonitorID)
  }

  @Test
  func `Dragging a tiled dialog to its owner's display leaves the owner's tab and place alone`() throws {
    var state = try makeState(1)
    state.attachMonitor(secondMonitorID)
    let strip = [Column(windows: [wid(2), wid(3)], focusedWindow: 1, width: .fraction(0.5)), Column(window: wid(4), width: .fraction(0.5))]
    state.monitors[1].workspaces[0].columns = strip
    state.monitors[1].workspaces[0].focusedColumn = 1
    for id: UInt64 in 2...4 { state.windows[wid(id)] = testWindow(id, monitorID: secondMonitorID) }
    state.windows[wid(1)]?.transientOwnerID = wid(2)
    let vps = [monitorID: viewport, secondMonitorID: Rect(x: 1_000, y: 0, width: 1_000, height: 800)]
    let initial = try targetFrame(1, state)
    let released = Rect(x: 1_300, y: initial.y, width: initial.width, height: initial.height)
    #expect(completeDrag(1, frame: released, initial: initial, state: &state, viewports: vps, monitorFrames: vps))
    let landed = state.monitors[1].workspaces[0].columns
    #expect(Array(landed.prefix(2)) == strip && landed.last?.windows == [wid(1)])
  }

  @Test
  func resizingAcrossMonitorBoundaryDoesNotTransferWindow() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    state.monitors[0].workspaces[0].scrollOffset = 0.3
    let sourceVP = Rect(x: 0, y: 0, width: 1_300, height: 700)
    let destVP = Rect(x: 1_300, y: 0, width: 1_000, height: 700)
    let initial = try #require(layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: sourceVP)[wid(2)])
    let released = Rect(x: initial.x + initial.width - 250, y: initial.y, width: 250, height: initial.height)
    let vps = [monitorID: sourceVP, secondMonitorID: destVP]
    #expect(initial.x + initial.width / 2 < destVP.x)
    #expect(released.x + released.width / 2 >= destVP.x)
    #expect(translated([2], frames: [wid(2): released], state: state, viewports: vps) == nil)
    #expect(!completeDrag(2, frame: released, initial: initial, state: &state, viewports: vps))
    #expect(state.monitorID(containing: wid(2)) == monitorID)
  }

  @Test
  func `Horizontal drag reorders columns after crossing neighbor center`() throws {
    var state = try makeState(3)
    let target = try targetFrame(1, state)
    #expect(drag(1, frame: Rect(x: 900, y: target.y, width: target.width, height: target.height), state: &state))
    #expect(colIDs(state) == [[2], [1], [3]])
    #expect(state.monitors[0].workspaces[0].focusedColumn == 1)
  }

  @Test
  func `Vertical drag reorders windows within stack`() throws {
    var state = try makeState(2)
    try reduce(.joinWindow(.left), on: monitorID, state: &state)
    let target = try targetFrame(1, state)
    #expect(drag(1, frame: Rect(x: target.x, y: 500, width: target.width, height: target.height), state: &state))
    #expect(state.monitors[0].workspaces[0].columns[0].windows == [wid(2), wid(1)])
    #expect(state.monitors[0].workspaces[0].columns[0].focusedWindow == 1)
  }

  @Test
  func `Horizontal drag left reorders with offscreen previous column`() throws {
    var state = try makeState(2)
    state.monitors[0].workspaces[0].scrollOffset = 0.8
    let target = try targetFrame(2, state)
    #expect(drag(2, frame: shift(target, dx: -900), state: &state))
    #expect(colIDs(state) == [[2], [1]])
  }

  // A small drag, and a resize that also moves the window, both keep the order.
  @Test(arguments: [(100.0, 0.0), (500.0, 100.0)])
  func `Small drags and resizes keep column order`(dx: Double, grow: Double) throws {
    var state = try makeState(2)
    let target = try targetFrame(1, state)
    #expect(!drag(1, frame: shift(target, dx: dx, dw: grow), state: &state))
    #expect(colIDs(state) == [[1], [2]])
  }

  @Test
  func `Live horizontal swap does not oscillate at same pointer position`() throws {
    var state = try makeState(2)
    let target = try targetFrame(1, state)
    let dragged = shift(target, dx: 900)
    #expect(drag(1, frame: dragged, initial: target, state: &state))
    #expect(!drag(1, frame: dragged, initial: target, state: &state))
  }

  @Test
  func `Unequal width columns do not oscillate at same pointer position`() throws {
    var state = try makeState(2)
    state.monitors[0].workspaces[0].columns[0].width = .pixels(300)
    state.monitors[0].workspaces[0].columns[1].width = .pixels(700)
    let initial = try targetFrame(1, state)
    let neighbor = try targetFrame(2, state)
    let dragged = Rect(
      x: neighbor.x + neighbor.width / 2 - initial.width / 2 + 1,
      y: initial.y, width: initial.width, height: initial.height)
    #expect(drag(1, frame: dragged, initial: initial, state: &state))
    #expect(!drag(1, frame: dragged, initial: initial, state: &state))
  }

  @Test
  func `Scroll anchor preserves viewport after reorder focus changes`() throws {
    var state = try makeState(2)
    state.monitors[0].workspaces[0].scrollOffset = 0.25
    state.monitors[0].workspaces[0].targetScrollOffset = 0.25
    let anchor = try #require(workspaceScrollAnchor(containing: wid(1), state: state))
    focusWindow(wid(2), state: &state)
    synchronizeScrollOffsets(state: &state, viewports: vp)
    restoreWorkspaceScroll(anchor, state: &state)
    #expect(state.monitors[0].workspaces[0].scrollOffset == 0.25)
    #expect(state.monitors[0].workspaces[0].targetScrollOffset == 0.25)
  }

  @Test
  func `Mouse gesture scroll anchor survives non crossing updates`() throws {
    var state = try makeState(2)
    state.monitors[0].workspaces[0].scrollOffset = 0.25
    state.monitors[0].workspaces[0].targetScrollOffset = 0.25
    let initial = resolvedMouseGestureScrollAnchor(
      current: nil, gestureWindowID: wid(2), mouseGestureActive: true, state: state)
    state.monitors[0].workspaces[0].scrollOffset = 0.8
    state.monitors[0].workspaces[0].targetScrollOffset = 0.8
    let preserved = resolvedMouseGestureScrollAnchor(
      current: initial, gestureWindowID: wid(2), mouseGestureActive: true, state: state)
    #expect(preserved?.scrollOffset == 0.25)
    #expect(resolvedMouseGestureScrollAnchor(
      current: preserved, gestureWindowID: wid(2), mouseGestureActive: false, state: state) == nil)
  }

  @Test
  func `Focused tiled window starts mouse gesture before frame moves`() throws {
    let state = try makeState(2)
    #expect(mouseGestureTiledWindowID(
      translatedWindowID: nil, activeWindowID: nil,
      mouseFocusIntentWindowID: wid(2), focusedWindowID: wid(2), state: state) == wid(2))
  }

  @Test
  func `Active gesture window rejects unrelated translated candidate`() throws {
    let state = try makeState(2)
    #expect(mouseGestureTiledWindowID(
      translatedWindowID: wid(2), activeWindowID: wid(1),
      mouseFocusIntentWindowID: wid(1), focusedWindowID: wid(1), state: state) == wid(1))
  }

  @Test
  func `Release only gesture recovers previous observed frame`() {
    let previous = Rect(x: 800, y: 0, width: 784, height: 684)
    let released = Rect(x: 200, y: 0, width: 784, height: 684)
    #expect(resolvedMouseGestureInitialFrame(
      currentInitialFrame: nil, gestureWindowID: wid(2), activeWindowID: nil,
      translatedWindowID: wid(2), leftMouseButtonDown: false,
      previousObservedFrames: [wid(2): previous], actualFrame: released) == previous)
  }

  @Test
  func `Live drag can cross multiple columns across updates`() throws {
    var state = try makeState(3)
    let target = try targetFrame(1, state)
    let dragged = Rect(x: 1_700, y: target.y, width: target.width, height: target.height)
    #expect(drag(1, frame: dragged, initial: target, state: &state))
    #expect(drag(1, frame: dragged, initial: target, state: &state))
    #expect(colIDs(state) == [[2], [3], [1]])
  }

  @Test
  func `Release only drag crosses multiple columns in one sync`() throws {
    var state = try makeState(4)
    let target = try targetFrame(1, state)
    let released = Rect(x: 2_500, y: target.y, width: target.width, height: target.height)
    #expect(completeDrag(1, frame: released, initial: target, state: &state))
    #expect(colIDs(state) == [[2], [3], [4], [1]])
  }

  @Test
  func `Post release settlement waits for a stable late frame, else its deadline, and learns from it`() {
    let initial = Rect(x: 0, y: 0, width: 500, height: 700)
    let released = Rect(x: 300, y: 0, width: 500, height: 700)
    let late = Rect(x: 700, y: 0, width: 500, height: 700)
    let fast = mouseGestureSettlementMaximumDuration(latencySensitive: false)
    #expect(mouseGestureSettlementMaximumDuration(latencySensitive: true) > fast, "slow apps get longer")
    func settlement(_ duration: Double) -> MouseGestureSettlement {
      MouseGestureSettlement(
        generation: 4, windowID: wid(1), initialFrame: initial,
        releasedFrame: released, now: 10, maximumDuration: duration)
    }
    let changed = advanceMouseGestureSettlement(settlement(0.8), actualFrame: late, now: 10.1)
    #expect(!changed.shouldFinish)
    #expect(changed.settlement.observedPostReleaseChange)
    #expect(advanceMouseGestureSettlement(changed.settlement, actualFrame: late, now: 10.16).shouldFinish)
    #expect(!advanceMouseGestureSettlement(settlement(fast), actualFrame: released, now: 10 + fast / 2).shouldFinish)
    #expect(advanceMouseGestureSettlement(settlement(fast), actualFrame: released, now: 10 + fast).shouldFinish)
    let external = Rect(x: 0, y: 0, width: 600, height: 700)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: external, actualFrame: late, postReleaseSettlementActive: true) == external)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: nil, actualFrame: late, postReleaseSettlementActive: true) == late)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: nil, actualFrame: late, postReleaseSettlementActive: false) == nil)
  }

  @Test
  func `Post release settlement ignores a late frame matching a Defi write`() {
    let external = Rect(x: 0, y: 0, width: 600, height: 700)
    let delayed = Rect(x: 0, y: 0, width: 800, height: 700)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: nil, actualFrame: delayed,
      postReleaseSettlementActive: true, actualFrameMatchesRecentDefiWrite: true) == nil)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: external, actualFrame: delayed,
      postReleaseSettlementActive: true, actualFrameMatchesRecentDefiWrite: true) == external)
  }

  @Test
  func `Overlay stretch learns the width once, on release`() {
    let dragged = Rect(x: 0, y: 0, width: 600, height: 700)
    let released = Rect(x: 0, y: 0, width: 640, height: 700)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: dragged, actualFrame: dragged,
      postReleaseSettlementActive: false, overlayHoldsGesture: true) == nil)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: nil, actualFrame: released,
      postReleaseSettlementActive: false, releasedResizeFrame: released) == released)
    #expect(mouseGestureWidthLearningFrame(
      externallyChangedFrame: dragged, actualFrame: dragged,
      postReleaseSettlementActive: false) == dragged)
  }

  // A moved tiled window is a translation; a resized one is not.
  @Test(arguments: [(100.0, 0.0, true), (0.0, 100.0, false)])
  func `Translation candidate finds a moved tiled window, not a resized one`(
    dx: Double, grow: Double, isTranslated: Bool
  ) throws {
    let state = try makeState(1)
    let target = try targetFrame(1, state)
    let moved = shift(target, dx: dx, dw: grow)
    #expect(translated([1], frames: [wid(1): moved], state: state) == (isTranslated ? wid(1) : nil))
  }

  @Test
  func `Translation candidate ignores unrelated mismatch`() throws {
    let state = try makeState(2)
    let frames = [wid(1): shift(try targetFrame(1, state), dx: 300), wid(2): shift(try targetFrame(2, state), dx: -300)]
    #expect(translated([2], frames: frames, state: state) == wid(2))
  }

  @Test
  func `Translation candidate ignores floating windows`() throws {
    var state = try makeState(1)
    try reduce(.toggleFloating, on: monitorID, state: &state)
    let frames = [wid(1): Rect(x: 200, y: 100, width: 600, height: 500)]
    #expect(translated([1], frames: frames, state: state) == nil)
  }

  @Test
  func `Dropping near the bottom of another column's window stacks the window below it`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let host = try heldFrame(wid(2), holding: wid(1), state: state)
    let target = try #require(mouseStackTarget(
      wid(1), pointer: (host.x + host.width / 2, host.y + host.height - 20), state: state, viewports: vp))
    #expect(target.row == 1)
    #expect(stackTiledWindow(wid(1), into: target, state: &state, viewports: vp))
    #expect(colIDs(state) == [[2, 1], [3]])
    #expect(state.monitors[0].workspaces[0].focusedColumn == 0)
    #expect(state.monitors[0].workspaces[0].columns[0].focusedWindow == 1)
  }

  @Test
  func `A fullscreen window's placeholder is never a stack target`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    state.nativeFullscreenWindowIDs = [wid(2)]
    let host = try heldFrame(wid(2), holding: wid(1), state: state)
    let target = dropTarget(1, host.x + host.width / 2, y: host.y + host.height - 20, state: state)
    guard case .column = target else {
      Issue.record("expected a column target, got \(String(describing: target))")
      return
    }
  }

  @Test
  func `The stack preview keeps the dragged window's minimum height`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    state.windows[wid(1)]?.minimumTiledHeight = 450
    let host = try heldFrame(wid(2), holding: wid(1), state: state)
    let target = try #require(mouseStackTarget(
      wid(1), pointer: (host.x + host.width / 2, host.y + host.height - 20), state: state, viewports: vp))
    #expect(stackTiledWindow(wid(1), into: target, state: &state, viewports: vp))
    let held = try #require(mouseDropPreviewFrames(in: state, viewports: vp)[wid(1)])
    #expect(held.height >= 450)
    #expect(abs(held.y + held.height - (host.y + host.height)) < 0.001)
  }

  @Test
  func `The closest edge decides, and another column's top counts once pushed above it`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let host = try heldFrame(wid(2), holding: wid(1), state: state)
    func target(_ y: Double) -> MouseDropTarget? {
      mouseDropTarget(
        wid(1), pointer: (host.x + host.width / 2, y), state: state, viewports: vp, monitorFrames: menuBarScreens)
    }
    guard case .column = target(host.y + 10) else { Issue.record("expected a new column on the title row"); return }
    guard case .stack(let below) = target(host.y + host.height - 10),
      case .stack(let above) = target(viewport.y - 20)
    else { Issue.record("expected stacks at the bottom and pushed above"); return }
    #expect(below.row == 1 && above.row == 0)
    guard case .stack(let edge) = mouseDropTarget(
      wid(1), pointer: (host.x + host.width / 2, viewport.y), state: state, viewports: vp, monitorFrames: vp),
      edge.row == 0
    else { Issue.record("expected the screen's top edge to stack above"); return }
  }

  @Test
  func `While held the strip closes up once and the slot waits for the drop`() throws {
    var state = try makeState(4)
    narrowColumns(&state)
    let before = mouseDropPreviewFrames(in: state, viewports: vp)
    let closed = mouseDropPreviewFrames(in: mouseDropHeldState(wid(1), state: state), viewports: vp)
    let host = try #require(closed[wid(2)])
    let open = try #require(before[wid(2)])
    #expect(closed[wid(1)] == nil && host.x < open.x)
    let below = try #require(mouseStackTarget(
      wid(1), pointer: (host.x + host.width / 2, host.y + host.height - 20), state: state, viewports: vp))
    let stacked = mouseDropHeldFrames(wid(1), .stack(below), state: state, viewports: vp)
    for id in [wid(2), wid(3), wid(4)] { #expect(stacked[id] == closed[id]) }
    let slot = try #require(stacked[wid(1)])
    #expect(slot.y > host.y)
    let hint = try #require(mouseDropHintFrame(wid(1), .stack(below), state: state, viewports: vp))
    #expect(hint.x == host.x && hint.width == host.width && hint.y + hint.height == host.y + host.height)
  }

  @Test
  func `A drop keeps the strip still while the dropped window stays in view`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let ws = state.monitors[0].workspaces[0].id
    let still = WorkspaceScrollAnchor(monitorID: monitorID, workspaceID: ws, scrollOffset: 0)
    #expect(windowStaysInView(wid(2), holding: still, state: state, viewports: vp))
    let past = WorkspaceScrollAnchor(monitorID: monitorID, workspaceID: ws, scrollOffset: 0.4)
    #expect(!windowStaysInView(wid(1), holding: past, state: state, viewports: vp))
  }

  @Test
  func `The edges of a column reorder instead of stacking`() throws {
    let state = try makeState(3)
    let host = try targetFrame(2, state)
    #expect(mouseStackTarget(
      wid(1), pointer: (host.x + 10, host.y + host.height / 2), state: state, viewports: vp) == nil)
  }

  @Test
  func `Dropping on the middle of a tabbed column adds a tab, its edges a column`() throws {
    var state = try stackedState(stackSize: 2)
    state.monitors[0].workspaces[0].columns[0].display = .tabbed
    let host = try heldFrame(wid(1), holding: wid(3), state: state)
    #expect(dropTarget(3, host.x + 10, y: host.y + host.height / 2, state: state) == .column(index: 0))
    let target = try #require(dropTarget(3, host.x + host.width / 2, y: host.y + host.height / 2, state: state))
    guard case .stack(let stack) = target else { Issue.record("expected a tab, got \(target)"); return }
    #expect(stack.row == 2)
    #expect(mouseDropHintFrame(wid(3), target, state: state, viewports: vp) == host)
    #expect(applyDrop(3, target, state: &state))
    let column = try #require(state.monitors[0].workspaces[0].columns.first)
    #expect(state.monitors[0].workspaces[0].columns.count == 1)
    #expect(column.windows.map(\.rawValue) == [1, 2, 3])
    #expect(column.isTabbed)
    #expect(column.focusedWindow == 2)
  }

  @Test
  func `Pulling a stacked window sideways out of its column unstacks it`() throws {
    var state = try makeState(3)
    try reduce(.joinWindow(.left), on: monitorID, state: &state)
    let columns = state.monitors[0].workspaces[0].columns.map(\.windows)
    let stacked = try #require(columns.first { $0.count == 2 })
    let dragged = stacked[1]
    let frame = try targetFrame(dragged.rawValue, state)
    #expect(drag(dragged.rawValue, frame: shift(frame, dx: frame.width * 0.7), state: &state))
    let after = state.monitors[0].workspaces[0].columns.map(\.windows)
    #expect(after.count == columns.count + 1)
    #expect(after.contains([dragged]))
    #expect(after.contains([stacked[0]]))
  }

  @Test
  func `The drop target follows the pointer and applies exactly what it previews`() throws {
    var state = try makeState(3)
    let first = try targetFrame(1, state)
    let own = try #require(dropTarget(1, first.x + 5, y: first.y + 5, state: state))
    #expect(own == .column(index: 0))
    var untouched = state
    #expect(!applyDrop(1, own, state: &untouched))

    let target = try #require(dropTarget(2, first.x + 5, y: first.y + 5, state: state))
    #expect(target == .column(index: 0))
    #expect(applyDrop(2, target, state: &state))
    #expect(colIDs(state) == [[2], [1], [3]])
  }

  @Test
  func `The drop slot moves only when a target leaves or reaches another place`() throws {
    let state = try makeState(3)
    let own = MouseDropTarget.column(index: 0)
    let other = MouseDropTarget.column(index: 1)
    let moved = { (from: MouseDropTarget?, to: MouseDropTarget?) in
      mouseDropSlotMoved(wid(1), from: from, to: to, state: state, viewports: vp)
    }
    #expect(!moved(nil, own) && !moved(own, nil) && !moved(other, other))
    #expect(moved(own, other) && moved(other, own) && moved(nil, other))
  }

  @Test
  func `A drag inside its own stack previews the row it would take`() throws {
    var state = try makeState(3)
    try reduce(.joinWindow(.left), on: monitorID, state: &state)
    narrowColumns(&state)
    let stacked = try #require(state.monitors[0].workspaces[0].columns.first { $0.windows.count == 2 })
    let lower = stacked.windows[1]
    let upper = try heldFrame(stacked.windows[0], holding: lower, state: state)
    let own = try #require(dropTarget(lower.rawValue, upper.x + upper.width / 2, y: upper.y + upper.height - 10, state: state))
    #expect(!applyDrop(lower.rawValue, own, state: &state))
    let above = try #require(dropTarget(lower.rawValue, upper.x + upper.width / 2, y: upper.y + 10, state: state))
    #expect(applyDrop(lower.rawValue, above, state: &state))
    let column = try #require(state.monitors[0].workspaces[0].columns.first { $0.windows.contains(lower) })
    #expect(column.windows == [lower, stacked.windows[0]])
    #expect(column.windows[column.focusedWindow] == lower)
  }

  @Test(arguments: [2, 3, 4])
  func `A drop lands at each row of a stack`(stackSize: Int) throws {
    for expectedRow in 0..<stackSize {
      var state = try stackedState(stackSize: stackSize)
      let dragged = wid(UInt64(stackSize + 1))
      let hostWindows = state.monitors[0].workspaces[0].columns[0].windows
      let frames = try hostWindows.map { try targetFrame($0.rawValue, state) }
      let y = expectedRow == 0 ? viewport.y - 20 : frames[expectedRow].y + frames[expectedRow].height * 0.3
      let target = try #require(mouseDropTarget(
        dragged, pointer: (frames[0].x + frames[0].width / 2, y), state: state,
        viewports: vp, monitorFrames: menuBarScreens))
      #expect(applyDrop(dragged.rawValue, target, state: &state))
      var expected = hostWindows
      expected.insert(dragged, at: expectedRow)
      #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [expected])
    }
  }

  @Test(arguments: [2, 3, 4])
  func `A drop after the last window of a stack lands at its end`(stackSize: Int) throws {
    var state = try stackedState(stackSize: stackSize)
    let dragged = wid(UInt64(stackSize + 1))
    let hostWindows = state.monitors[0].workspaces[0].columns[0].windows
    let last = try targetFrame(try #require(hostWindows.last).rawValue, state)
    let target = try #require(dropTarget(
      dragged.rawValue, last.x + last.width / 2, y: last.y + last.height - 1, state: state))
    #expect(applyDrop(dragged.rawValue, target, state: &state))
    #expect(state.monitors[0].workspaces[0].columns.map(\.windows) == [hostWindows + [dragged]])
  }

  @Test(arguments: [2, 3, 4])
  func `Pulling a window out of a stack moves only that window`(stackSize: Int) throws {
    var state = try stackedState(stackSize: stackSize)
    let hostWindows = state.monitors[0].workspaces[0].columns[0].windows
    let dragged = hostWindows[0]
    #expect(applyDrop(dragged.rawValue, .column(index: 2), state: &state))
    let cols = state.monitors[0].workspaces[0].columns.map(\.windows)
    #expect(cols.contains([dragged]))
    #expect(cols.contains(Array(hostWindows.dropFirst())))
  }

  @Test
  func `A stack that cannot fit is a rejected target and its drop changes nothing`() throws {
    var state = try makeState(3)
    state.windows[wid(1)]?.minimumTiledHeight = 400
    state.windows[wid(2)]?.minimumTiledHeight = 500
    narrowColumns(&state)
    let host = try targetFrame(2, state)
    let aimed = try heldFrame(wid(2), holding: wid(1), state: state)
    let target = try #require(dropTarget(1, aimed.x + aimed.width / 2, y: aimed.y + aimed.height - 20, state: state))
    guard case .rejectedStack = target else { Issue.record("expected a rejected stack, got \(target)"); return }
    let before = state
    #expect(!applyDrop(1, target, state: &state))
    #expect(state == before)
    #expect(!mouseDropSlotMoved(wid(1), from: .column(index: 0), to: target, state: state, viewports: vp))
    let marked = try #require(mouseDropRejectedFrame(target, state: state, viewports: vp))
    #expect(marked.x == host.x && marked.width == host.width)
    #expect(mouseDropRejectedFrame(.column(index: 0), state: state, viewports: vp) == nil)
  }

  @Test
  func `A closed dragged window has no drop target`() throws {
    var state = try makeState(3)
    let host = try targetFrame(2, state)
    state.monitors[0].workspaces[0].columns.removeAll { $0.windows.contains(wid(1)) }
    #expect(dropTarget(1, host.x + host.width / 2, y: host.y + 5, state: state) == nil)
  }

  @Test
  func `A monitor gone during the drag leaves no drop target`() throws {
    let state = try makeState(3)
    let host = try targetFrame(2, state)
    #expect(mouseDropTarget(wid(1), pointer: (host.x + host.width / 2, host.y + 5), state: state, viewports: [:]) == nil)
  }

  @Test
  func `A stale stack target changes nothing`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let host = try heldFrame(wid(3), holding: wid(1), state: state)
    let target = try #require(mouseStackTarget(
      wid(1), pointer: (host.x + host.width / 2, host.y + host.height - 20), state: state, viewports: vp))
    state.monitors[0].workspaces[0].columns.removeAll { $0.windows.contains(wid(3)) }
    let before = state
    #expect(!stackTiledWindow(wid(1), into: target, state: &state, viewports: vp))
    #expect(state == before)
  }

  @Test
  func `Leaving a stack keeps the same window focused in it`() throws {
    var state = try makeState(4)
    var ws = state.monitors[0].workspaces[0]
    ws.columns = [Column(window: wid(1), width: ws.columns[0].width)] + ws.columns.dropFirst(3)
    ws.columns[0].windows = [wid(1), wid(2), wid(3)]
    ws.columns[0].focusedWindow = 1
    state.monitors[0].workspaces[0] = ws
    #expect(applyDrop(1, .column(index: ws.columns.count), state: &state))
    let column = try #require(state.monitors[0].workspaces[0].columns.first { $0.windows.contains(wid(2)) })
    #expect(column.windows[column.focusedWindow] == wid(2))
  }

  @Test
  func `A pointer resting on a boundary keeps the previewed target`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let second = try heldFrame(wid(2), holding: wid(1), state: state)
    let third = try heldFrame(wid(3), holding: wid(1), state: state)
    let gapX = (second.x + second.width + third.x) / 2, y = third.y + third.height - 40
    let gap = try #require(dropTarget(1, gapX, y: y, state: state))
    guard case .column = gap else { Issue.record("expected the gap at the gap"); return }
    let boundary = try #require((0..<200).first {
      if case .stack = dropTarget(1, gapX + Double($0), y: y, state: state) { return true }
      return false
    })
    #expect(dropTarget(1, gapX + Double(boundary), y: y, previous: gap, state: state) == gap)
    guard case .stack = dropTarget(1, gapX + Double(boundary) + 20, y: y, previous: gap, state: state) else {
      Issue.record("a clear move past the boundary changes the target"); return
    }
  }

  @Test
  func `No target under the pointer is never held by the hysteresis`() throws {
    var state = try makeState(3)
    narrowColumns(&state)
    let edge = viewport.x + viewport.width
    let inside = try #require(dropTarget(1, edge - 10, state: state))
    #expect(dropTarget(1, edge + 10, state: state) == nil)
    #expect(dropTarget(1, edge + 10, previous: inside, state: state) == nil)
  }

  @Test
  func `A pointer resting on the edge of a stacked display keeps the previewed target`() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let below = Rect(x: 0, y: viewport.height, width: viewport.width, height: viewport.height)
    let vps = [monitorID: viewport, secondMonitorID: below]
    func target(_ y: Double, previous: MouseDropTarget? = nil) -> MouseDropTarget? {
      mouseDropTarget(
        wid(1), pointer: (viewport.width / 2, y), previous: previous, state: state, viewports: vps, monitorFrames: vps)
    }
    let above = try #require(target(viewport.height - 4))
    guard case .display = target(viewport.height + 4) else {
      Issue.record("past the edge, the pointer targets the display below"); return
    }
    #expect(target(viewport.height + 4, previous: above) == above)
  }

  @Test
  func `A drop on another display lands at the gap under the pointer`() throws {
    var (state, vps) = try makeTwoDisplayState()
    state.monitors[0].workspaces[0].columns[0].width = .pixels(300)
    let destination = state.monitors[1].workspaces[0]
    let third = try #require(layoutFrames(for: destination, in: state, viewport: secondViewport)[wid(3)])
    let target = try #require(mouseDropTarget(
      wid(1), pointer: (third.x + third.width / 2 + 10, 350), state: state, viewports: vps, monitorFrames: vps))
    #expect(target == .display(secondMonitorID, workspaceID: destination.id, gap: 1))
    #expect(applyDrop(1, target, state: &state, viewports: vps, monitorFrames: vps))
    #expect(colIDs(state, monitor: 0) == [[2]])
    #expect(colIDs(state, monitor: 1) == [[3], [1], [4]])
    #expect(state.monitors[1].workspaces[0].columns[1].width == .pixels(300))
    #expect(state.selectedWindowID(on: secondMonitorID) == wid(1))
    let after = mouseDropPreviewFrames(in: state, viewports: vps)
    let held = try #require(after[wid(1)])
    let second = try #require(after[wid(2)])
    let fourth = try #require(after[wid(4)])
    #expect(held.x >= secondViewport.x && held.x < secondViewport.x + secondViewport.width)
    #expect(second.x >= viewport.x && second.x + second.width <= viewport.x + viewport.width)
    #expect(fourth.x >= held.x + held.width)
  }

  @Test
  func `A display drop keeps its gap when transient columns move along`() throws {
    var (state, vps) = try makeTwoDisplayState()
    state.windows[wid(2)]?.transientOwnerID = wid(1)
    state.monitors[1].workspaces[0].focusedColumn = 0
    let target = MouseDropTarget.display(secondMonitorID, workspaceID: state.monitors[1].workspaces[0].id, gap: 2)
    #expect(applyDrop(1, target, state: &state, viewports: vps, monitorFrames: vps))
    #expect(colIDs(state, monitor: 1) == [[3], [2], [4], [1]])
  }

  @Test
  func `An empty display workspace takes the window at gap zero`() throws {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    let vps = [monitorID: viewport, secondMonitorID: secondViewport]
    let target = try #require(mouseDropTarget(
      wid(1), pointer: (1_500, 350), state: state, viewports: vps, monitorFrames: vps))
    #expect(target == .display(secondMonitorID, workspaceID: state.monitors[1].activeWorkspace, gap: 0))
    #expect(applyDrop(1, target, state: &state, viewports: vps, monitorFrames: vps))
    #expect(state.monitorID(containing: wid(1)) == secondMonitorID)
  }

  @Test
  func `A display drop onto a workspace no longer active changes nothing`() throws {
    var (state, vps) = try makeTwoDisplayState()
    let target = MouseDropTarget.display(secondMonitorID, workspaceID: state.monitors[1].workspaces[0].id, gap: 1)
    state.monitors[1].activeWorkspace = try #require(state.monitors[1].workspaces.last?.id)
    let before = state
    #expect(!applyDrop(1, target, state: &state, viewports: vps, monitorFrames: vps))
    #expect(state == before)
  }

  private func makeTwoDisplayState() throws -> (RuntimeState, [MonitorID: Rect]) {
    var state = try makeState(2)
    state.attachMonitor(secondMonitorID)
    for rawID: UInt64 in 3...4 {
      try discoverWindow(
        testWindow(rawID, appID: "editor", frame: Rect(x: 1_000, y: 0, width: 784, height: 684), monitorID: secondMonitorID),
        decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
    }
    state.monitors[1].workspaces[0].scrollOffset = 0
    state.monitors[1].workspaces[0].targetScrollOffset = 0
    return (state, [monitorID: viewport, secondMonitorID: secondViewport])
  }

  private func stackedState(stackSize: Int) throws -> RuntimeState {
    var state = try makeState(stackSize + 1)
    var ws = state.monitors[0].workspaces[0]
    let stack = (1...stackSize).map { wid(UInt64($0)) }
    var col = Column(window: stack[0], width: .pixels(300))
    col.windows = stack
    ws.columns = [col, Column(window: wid(UInt64(stackSize + 1)), width: .pixels(300))]
    ws.focusedColumn = 1
    ws.scrollOffset = 0
    ws.targetScrollOffset = 0
    state.monitors[0].workspaces[0] = ws
    return state
  }

  private func narrowColumns(_ state: inout RuntimeState) {
    for i in state.monitors[0].workspaces[0].columns.indices {
      state.monitors[0].workspaces[0].columns[i].width = .pixels(300)
    }
    state.monitors[0].workspaces[0].scrollOffset = 0
    state.monitors[0].workspaces[0].targetScrollOffset = 0
  }

  private var menuBarScreens: [MonitorID: Rect] {
    [monitorID: Rect(x: viewport.x, y: viewport.y - 25, width: viewport.width, height: viewport.height + 25)]
  }

  private func heldFrame(_ windowID: WindowID, holding held: WindowID, state: RuntimeState) throws -> Rect {
    try #require(mouseDropPreviewFrames(in: mouseDropHeldState(held, state: state), viewports: vp)[windowID])
  }

  private func dropTarget(
    _ rawID: UInt64, _ pointerX: Double, y: Double? = nil, previous: MouseDropTarget? = nil, state: RuntimeState
  ) -> MouseDropTarget? {
    mouseDropTarget(wid(rawID), pointer: (pointerX, y ?? viewport.height / 2), previous: previous, state: state, viewports: vp)
  }

  private func applyDrop(
    _ rawID: UInt64, _ target: MouseDropTarget, state: inout RuntimeState,
    viewports: [MonitorID: Rect]? = nil, monitorFrames: [MonitorID: Rect]? = nil
  ) -> Bool {
    applyMouseDrop(wid(rawID), target, state: &state, viewports: viewports ?? vp, monitorFrames: monitorFrames ?? [:])
  }

  private func drag(_ rawID: UInt64, frame: Rect, initial: Rect? = nil, state: inout RuntimeState) -> Bool {
    reorderTiledWindowAfterMouseDrag(wid(rawID), actualFrame: frame, initialFrame: initial, state: &state, viewports: vp)
  }

  private func completeDrag(
    _ rawID: UInt64, frame: Rect, initial: Rect? = nil, state: inout RuntimeState,
    viewports: [MonitorID: Rect]? = nil, monitorFrames: [MonitorID: Rect]? = nil
  ) -> Bool {
    let vps = viewports ?? vp
    return reorderTiledWindowAfterCompletedMouseDrag(
      wid(rawID), actualFrame: frame, initialFrame: initial, state: &state, viewports: vps, monitorFrames: monitorFrames ?? vps)
  }

  private func translated(
    _ candidates: [UInt64], frames: [WindowID: Rect], state: RuntimeState,
    viewports: [MonitorID: Rect]? = nil, monitorFrames: [MonitorID: Rect]? = nil
  ) -> WindowID? {
    let vps = viewports ?? vp
    return mouseTranslatedTiledWindowID(
      candidateWindowIDs: candidates.map(wid), externallyChangedFrames: frames,
      state: state, viewports: vps, monitorFrames: monitorFrames ?? vps)
  }

  private func shift(_ r: Rect, dx: Double = 0, dy: Double = 0, dw: Double = 0, dh: Double = 0) -> Rect {
    Rect(x: r.x + dx, y: r.y + dy, width: r.width + dw, height: r.height + dh)
  }

  private func colIDs(_ state: RuntimeState, monitor: Int = 0) -> [[UInt64]] {
    state.monitors[monitor].workspaces[0].columns.map { $0.windows.map(\.rawValue) }
  }

  private func makeState(_ count: Int) throws -> RuntimeState {
    try makeRuntimeState(windowCount: count, monitorID: monitorID)
  }

  private func targetFrame(_ rawID: UInt64, _ state: RuntimeState) throws -> Rect {
    try #require(layoutFrames(for: state.monitors[0].workspaces[0], in: state, viewport: viewport)[wid(rawID)])
  }
}

struct DesktopSynchronizationTests {
  @Test
  func desktopSynchronizationWaitsForPendingWorkToSettle() {
    func ready(
      quiet: Bool = false, lifecycle: Bool = false, nativeFocus: Bool = false,
      frameDebt: Bool = false, needsSync: Bool = true, periodic: Bool = false
    ) -> Bool {
      desktopSynchronizationIsReady(
        mouseGestureSyncPending: false, needsDesktopSync: needsSync, periodicSyncDue: periodic,
        commandQuietPeriodElapsed: quiet, nativeFocusSyncPending: nativeFocus,
        frameDebtPending: frameDebt, lifecycleEventPending: lifecycle)
    }
    #expect(!ready(), "a sync hangs back while the command quiet period runs")
    #expect(ready(quiet: true))
    #expect(ready(lifecycle: true), "a lifecycle event bypasses the command quiet period")
    #expect(ready(frameDebt: true), "frame debt bypasses the command quiet period")
    #expect(ready(nativeFocus: true))
    #expect(!ready(quiet: true, needsSync: false), "nothing to synchronize stays idle")
    #expect(ready(quiet: true, needsSync: false, periodic: true))
    #expect(!ready(needsSync: false, periodic: true), "a periodic sync waits for the quiet period")
  }
}

private func mouseStackTarget(
  _ windowID: WindowID, pointer: (x: Double, y: Double), state: RuntimeState, viewports: [MonitorID: Rect]
) -> MouseStackTarget? {
  guard case .stack(let target) = mouseDropTarget(windowID, pointer: pointer, state: state, viewports: viewports)
  else { return nil }
  return target
}
