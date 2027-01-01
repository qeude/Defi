import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Foundation
import Testing

/// Minimized windows and those of hidden apps leave the strip, and return to their place.
struct HiddenWindowTests {
  private struct Desk {
    var config = Config(workspaces: WorkspacesConfig(names: ["a", "b"]))
    var state: RuntimeState
    var windows: [Window]
    var hidden: Set<WindowID> = []
    var fullscreen: Set<WindowID> = []
    var viewports: [MonitorID: Rect] = [:]

    init(windowCount: UInt64, config: Config? = nil, monitors: [MonitorID] = [mid(1)]) {
      if let config { self.config = config }
      state = RuntimeState(config: self.config)
      for monitor in monitors { state.attachMonitor(monitor) }
      windows = (0..<windowCount).map { testWindow($0 + 1, processID: Int32($0) + 1) }
      sync(opening: true)
    }

    mutating func sync(opening: Bool = false) {
      for window in windows where !hidden.contains(window.id) {
        guard opening else { break }
        reconcileWindows(
          windows.filter { $0.id.rawValue <= window.id.rawValue }, config: config,
          frontmostProcessID: window.processID, state: &state)
      }
      reconcileWindows(
        windows.filter { !hidden.contains($0.id) }, config: config,
        nativeFullscreenWindowIDs: fullscreen, hiddenWindowIDs: hidden, viewports: viewports, state: &state)
    }

    mutating func hide(_ ids: UInt64...) {
      hidden.formUnion(ids.map(wid))
      sync()
    }

    mutating func restore(_ ids: UInt64...) {
      hidden.subtract(ids.map(wid))
      sync()
    }

    mutating func run(_ commands: Command..., on monitorID: MonitorID = mid(1)) throws {
      for command in commands { try reduce(command, on: monitorID, state: &state) }
    }

    func workspace(_ id: String) -> Workspace? {
      state.monitors.flatMap(\.workspaces).first { $0.id.rawValue == id }
    }

    func columns(_ id: String) -> [[UInt64]]? { workspace(id)?.columns.map { $0.windows.map(\.rawValue) } }

    func home(of id: UInt64) -> String? { state.location(containing: wid(id))?.workspaceID.rawValue }
  }

  private func focus(_ name: String) -> Command { .focusWorkspace(.named(name)) }

  @Test
  func `A restored window returns to its workspace, column, and width without moving the view`() throws {
    var desk = Desk(windowCount: 3)
    #expect(focusWindow(wid(2), state: &desk.state) == false)
    try desk.run(.setColumnWidth(.set(.fraction(0.7))))
    let before = try #require(desk.workspace("a")?.columns)
    desk.hide(2)
    #expect(desk.columns("a") == [[1], [3]])
    try desk.run(focus("b"))
    desk.restore(2)
    #expect(desk.workspace("a")?.columns == before)
    #expect(desk.state.monitors[0].activeWorkspace.rawValue == "b" && desk.columns("b") == [])
    #expect(desk.state.hiddenWindows.isEmpty)
  }

  @Test
  func `The workspace a hidden window returns to shows before it, unless it is a guess`() throws {
    var desk = Desk(windowCount: 4)
    desk.windows[3].processID = desk.windows[2].processID
    desk.sync()
    try desk.run(.moveWindowToWorkspaceTarget(.named("b"), follow: false), focus("a"))
    desk.hide(2)
    #expect(desk.state.showReturningWorkspace(of: 2) == mid(1) && desk.columns("a") == [[1], [3]])
    try desk.run(focus("b"))
    #expect(desk.state.showReturningWorkspace(of: 2) == mid(1))
    #expect(desk.state.monitors[0].activeWorkspace.rawValue == "a" && desk.columns("a") == [[1], [3]])

    // Windows 3 and 4 share an app: one still shows, then both return to different workspaces.
    try desk.run(focus("b"))
    desk.hide(3)
    #expect(desk.state.showReturningWorkspace(of: 3) == nil)
    desk.hide(4)
    #expect(desk.state.showReturningWorkspace(of: 3) == nil)
    #expect(desk.state.monitors[0].activeWorkspace.rawValue == "b")
  }

  @Test
  func `A workspace that went away with its only window comes back before the window`() throws {
    var desk = Desk(windowCount: 1, config: Config())
    let home = try #require(desk.home(of: 1))
    desk.hide(1)
    try desk.run(.focusWorkspace(.relative(.down)))
    #expect(desk.workspace(home) == nil)
    #expect(desk.state.showReturningWorkspace(of: 1) == mid(1))
    #expect(desk.state.monitors[0].activeWorkspace.rawValue == home)
    desk.restore(1)
    #expect(desk.home(of: 1) == home)
  }

  @Test(arguments: [[1, 2, 3, 4], [4, 3, 2, 1], [3, 1, 4, 2], [2, 4, 1, 3]] as [[UInt64]])
  func `Windows hidden one by one return in any order to the same strip`(order: [UInt64]) throws {
    var desk = Desk(windowCount: 5)
    try desk.run(.joinWindow(.left))
    let before = desk.columns("a")
    #expect(before == [[1], [2], [3], [4, 5]])
    for id in [2, 4, 1, 3] as [UInt64] { desk.hide(id) }
    #expect(desk.columns("a") == [[5]])
    for id in order { desk.restore(id) }
    #expect(desk.columns("a") == before)
  }

  @Test
  func `A column with a pixel width leaves and returns without moving the view`() throws {
    var desk = Desk(windowCount: 4)
    desk.viewports = [mid(1): Rect(x: 0, y: 0, width: 1_728, height: 900)]
    desk.state.monitors[0].workspaces[0].columns[1].width = .pixels(416)
    #expect(focusWindow(wid(3), state: &desk.state) == false)
    let before = try #require(desk.workspace("a")).scrollOffset
    desk.hide(2)
    desk.restore(2)
    #expect(abs(try #require(desk.workspace("a")).scrollOffset - before) < 1e-9)
  }

  @Test
  func `A stack hidden whole returns with its order, heights, and tabs`() throws {
    var desk = Desk(windowCount: 4)
    try desk.run(.joinWindow(.left))
    let index = 2
    desk.state.monitors[0].workspaces[0].columns[index].windowHeights = [wid(3): 2, wid(4): 1]
    desk.state.monitors[0].workspaces[0].columns[index].display = .tabbed
    let before = try #require(desk.workspace("a")?.columns)
    desk.hide(3, 4)
    desk.restore(4)
    desk.restore(3)
    var after = try #require(desk.workspace("a")?.columns)
    after[index].focusedWindow = before[index].focusedWindow
    #expect(after == before)
  }

  @Test
  func `A stacked window follows the sibling that moved and survives lost neighbours`() throws {
    var desk = Desk(windowCount: 4)
    try desk.run(.joinWindow(.left))
    desk.hide(4)
    try desk.run(.moveColumn(.first))
    #expect(desk.columns("a") == [[3], [1], [2]])
    desk.restore(4)
    #expect(desk.columns("a") == [[3, 4], [1], [2]])

    // Both neighbours of 1 close: it lands beside the nearest window still there.
    desk.hide(1)
    desk.windows.removeAll { $0.id == wid(2) }
    desk.sync()
    desk.restore(1)
    #expect(desk.columns("a") == [[3, 4], [1]])
  }

  @Test
  func `A pinned window returns to its edge on the workspace in view`() throws {
    var desk = Desk(windowCount: 3)
    #expect(focusWindow(wid(1), state: &desk.state) == false)
    try desk.run(.pinColumn(.left))
    desk.hide(1)
    try desk.run(focus("b"))
    desk.restore(1)
    #expect(desk.workspace("b")?.columns.first?.pin == .left && desk.columns("b") == [[1]])
    #expect(desk.columns("a") == [[2], [3]])

    // Another column pinned meanwhile keeps the edge.
    desk.hide(1)
    try desk.run(focus("a"))
    _ = focusWindow(wid(3), state: &desk.state)
    try desk.run(.pinColumn(.left))
    desk.restore(1)
    #expect(desk.state.monitors[0].workspaces.flatMap(\.columns).filter { $0.pin != nil }.map(\.windows) == [[wid(3)]])
    #expect(desk.home(of: 1) == "b")
  }

  @Test
  func `A workspace that emptied gets its floating selection and its scroll back`() throws {
    var desk = Desk(windowCount: 3)
    try desk.run(.toggleFloating)
    let before = try #require(desk.workspace("a"))
    #expect(before.selectedWindowID == wid(3) && before.focusedLayer == .floating)
    desk.hide(1, 2, 3)
    desk.restore(1, 2, 3)
    let after = try #require(desk.workspace("a"))
    #expect(after.selectedWindowID == wid(3) && after.focusedLayer == .floating)
    #expect(after.targetScrollOffset == before.targetScrollOffset)

    // A floating window that stayed keeps the selection.
    _ = focusWindow(wid(1), state: &desk.state)
    desk.hide(1, 2)
    _ = focusWindow(wid(3), state: &desk.state)
    desk.restore(1, 2)
    #expect(desk.workspace("a")?.selectedWindowID == wid(3) && desk.workspace("a")?.focusedLayer == .floating)
  }

  @Test
  func `A workspace that emptied gets its centered column back`() throws {
    var desk = Desk(windowCount: 3)
    desk.viewports = [mid(1): Rect(x: 0, y: 0, width: 1_000, height: 800)]
    _ = focusWindow(wid(1), state: &desk.state)
    try desk.run(.setColumnWidth(.set(.fraction(0.5))), .centerColumn)
    synchronizeScrollOffsets(state: &desk.state, viewports: desk.viewports)
    let before = try #require(desk.workspace("a")?.targetScrollOffset)
    #expect(before < 0)
    desk.hide(1, 2, 3)
    synchronizeScrollOffsets(state: &desk.state, viewports: desk.viewports)
    desk.restore(1, 2, 3)
    synchronizeScrollOffsets(state: &desk.state, viewports: desk.viewports)
    #expect(desk.workspace("a")?.targetScrollOffset == before)
  }

  @Test
  func `A floating window returns floating, and a scratchpad window to the scratchpad`() throws {
    var desk = Desk(windowCount: 3)
    try desk.run(.toggleFloating)
    desk.hide(3)
    try desk.run(focus("b"))
    desk.restore(3)
    #expect(desk.workspace("a")?.floatingWindows == [wid(3)])
    #expect(desk.state.windows[wid(3)]?.floatingOrigin == .user)

    try desk.run(focus("a"), .activateFloating, .toggleScratchpadWindow)
    desk.hide(3)
    #expect(desk.state.scratchpadWindowIDs.isEmpty)
    desk.restore(3)
    #expect(desk.state.scratchpadWindowIDs == [wid(3)])
    #expect(desk.workspace("a")?.scratchpadWindows == [wid(3)])

    // Shown when it was hidden, it shows again on the workspace in view.
    try desk.run(.toggleScratchpad)
    desk.hide(3)
    try desk.run(focus("b"))
    desk.restore(3)
    #expect(desk.workspace("b")?.floatingWindows == [wid(3)] && desk.state.scratchpadWindowIDs == [wid(3)])
  }

  @Test
  func `A scratchpad window minimized and back still returns to the strip`() throws {
    var desk = Desk(windowCount: 3)
    try desk.run(.toggleScratchpadWindow, .toggleScratchpad)
    desk.hide(3)
    desk.restore(3)
    try desk.run(.focusWindowID(wid(3)), .toggleScratchpadWindow)
    #expect(desk.state.scratchpadWindowIDs.isEmpty)
    #expect(desk.workspace("a")?.columns.flatMap(\.windows).contains(wid(3)) == true)
  }

  @Test(arguments: [[1, 2], [2, 1]] as [[UInt64]])
  func `Workspaces that went away empty come back in order`(order: [UInt64]) throws {
    var desk = Desk(windowCount: 1, config: Config())
    for id in 2...3 as ClosedRange<UInt64> {
      try desk.run(.focusWorkspace(.relative(.down)))
      desk.windows.append(testWindow(id, processID: Int32(id)))
      reconcileWindows(desk.windows, config: desk.config, frontmostProcessID: Int32(id), state: &desk.state)
    }
    let homes = (1...3).map { desk.home(of: $0) }
    let before = desk.state.monitors[0].workspaces.map(\.id)
    desk.hide(1)
    desk.hide(2)
    #expect(desk.state.monitors[0].workspaces.count == 2)
    for id in order { desk.restore(id) }
    #expect((1...3).map { desk.home(of: $0) } == homes)
    #expect(desk.state.monitors[0].workspaces.map(\.id) == before)
  }

  @Test
  func `A window whose display left returns to a connected one, then home`() throws {
    var desk = Desk(windowCount: 1, config: Config(), monitors: [mid(1), mid(2)])
    try desk.run(.focusWorkspace(.relative(.down)), on: mid(2))
    let wide = Rect(x: 0, y: 0, width: 2_000, height: 900), narrow = Rect(x: 0, y: 0, width: 1_000, height: 900)
    desk.viewports = [mid(1): narrow, mid(2): wide]
    desk.windows.append(testWindow(2, processID: 2, monitorID: mid(2)))
    desk.sync()
    #expect(desk.state.monitorID(containing: wid(2)) == mid(2))
    desk.state.monitors[1].workspaces[0].columns[0].width = .pixels(1_200)
    desk.hide(2)

    desk.state.retainMonitors([mid(1)], previousViewports: desk.viewports, nextViewports: [mid(1): narrow])
    desk.viewports = [mid(1): narrow]
    desk.restore(2)
    #expect(desk.state.monitorID(containing: wid(2)) == mid(1))
    let column = desk.state.monitors[0].workspaces.flatMap(\.columns).first { $0.windows == [wid(2)] }
    #expect(column?.width == .pixels(600))

    desk.state.retainMonitors([mid(1), mid(2)], previousViewports: desk.viewports, nextViewports: [mid(1): narrow, mid(2): wide])
    #expect(desk.state.monitorID(containing: wid(2)) == mid(2))
  }

  @Test
  func `A closed window leaves no place for a reused ID`() throws {
    var desk = Desk(windowCount: 2)
    desk.hide(2)
    try desk.run(focus("b"))
    desk.hidden = []
    desk.windows.removeLast()
    desk.sync()
    #expect(desk.state.hiddenWindows.isEmpty)
    desk.windows.append(testWindow(2, processID: 2))
    desk.sync()
    #expect(desk.home(of: 2) == "b")

    // The ID comes back in another app before the close was seen.
    desk.state.lastFloatingFrames[wid(2)] = Rect(x: 5, y: 5, width: 300, height: 200)
    desk.hide(2)
    try desk.run(focus("a"))
    desk.windows[1] = testWindow(2, appID: "other", processID: 9)
    desk.restore(2)
    #expect(desk.home(of: 2) == "a" && desk.state.hiddenWindows.isEmpty)
    #expect(desk.state.lastFloatingFrames[wid(2)] == nil)
  }

  @Test
  func `A window still hidden across a restart keeps its place`() throws {
    var desk = Desk(windowCount: 2)
    desk.hide(1)
    try desk.run(focus("b"))
    let stored = try JSONDecoder().decode(
      WorkspaceTopology.self, from: JSONEncoder().encode(desk.state.topology))
    desk.state = RuntimeState(config: desk.config, topology: stored)
    desk.sync()
    desk.restore(1)
    #expect(desk.columns("a") == [[1], [2]] && desk.columns("b") == [])
  }

  @Test
  func `A window hidden while another is fullscreen leaves no blank column, and returns to its place`() throws {
    var desk = Desk(windowCount: 3)
    desk.fullscreen = [wid(3)]
    desk.sync()
    desk.hide(1)
    #expect(desk.columns("a") == [[2], [3]])
    desk.restore(1)
    #expect(desk.columns("a") == [[1], [2], [3]])

    desk.hide(1)
    desk.fullscreen = []
    desk.sync()
    desk.restore(1)
    #expect(desk.columns("a") == [[1], [2], [3]])
  }

  @Test(arguments: [true, false])
  func `A stacked window hidden while its sibling is fullscreen returns to the stack`(fullscreenEndsFirst: Bool) throws {
    var desk = Desk(windowCount: 3)
    #expect(focusWindow(wid(2), state: &desk.state) == false)
    try desk.run(.joinWindow(.left))
    desk.fullscreen = [wid(2)]
    desk.sync()
    desk.hide(1)
    if fullscreenEndsFirst {
      desk.fullscreen = []
      desk.sync()
      desk.restore(1)
    } else {
      desk.restore(1)
      desk.fullscreen = []
      desk.sync()
    }
    #expect(desk.columns("a") == [[1, 2], [3]])
  }

  @Test
  func `A window floated out of a fullscreen sibling's stack returns floating`() throws {
    var desk = Desk(windowCount: 3)
    #expect(focusWindow(wid(2), state: &desk.state) == false)
    try desk.run(.joinWindow(.left))
    desk.fullscreen = [wid(2)]
    desk.sync()
    #expect(focusWindow(wid(1), state: &desk.state) == false)
    try desk.run(.toggleFloating)
    desk.hide(1)
    desk.restore(1)
    #expect(desk.columns("a")?.joined().contains(1) == false)
    #expect(desk.state.monitors[0].workspaces.contains { $0.floatingWindows == [wid(1)] })
  }

  enum StackChange: CaseIterable { case joinsAnother, unjoined, resized }

  @Test(arguments: StackChange.allCases)
  func `A window rearranged beside its fullscreen sibling returns as it was left`(change: StackChange) throws {
    var desk = Desk(windowCount: 4)
    for id: UInt64 in [2, 3] where id == 2 || change == .unjoined {
      #expect(focusWindow(wid(id), state: &desk.state) == false)
      try desk.run(.joinWindow(.left))
    }
    desk.fullscreen = [wid(2)]
    desk.sync()
    #expect(focusWindow(wid(change == .joinsAnother ? 3 : 1), state: &desk.state) == false)
    switch change {
    case .joinsAnother:
      try desk.run(.moveColumn(.left))
      try desk.run(.joinWindow(.left))
    case .unjoined:
      try desk.run(.unjoinWindows)
    case .resized:
      desk.state.monitors[0].workspaces[0].columns[0].width = .fraction(0.3)
    }
    let columns = desk.state.monitors[0].workspaces.map(\.columns)
    let place = try #require(columns.joined().first { $0.windows.contains(wid(1)) }).windows
    #expect(place == (change == .joinsAnother ? [wid(1), wid(3)] : [wid(1)]))
    desk.hide(1)
    desk.restore(1)
    #expect(desk.state.monitors[0].workspaces.map(\.columns) == columns)
  }

  @Test
  func `A native tab switch beside a hidden window keeps its place`() throws {
    var desk = Desk(windowCount: 3)
    desk.hide(2)
    var tab = desk.windows[0]
    tab = testWindow(9, processID: tab.processID)
    desk.windows[0] = tab
    reconcileWindows(
      [tab, desk.windows[2]], config: desk.config, windowIDReplacements: [wid(1): wid(9)],
      hiddenWindowIDs: desk.hidden, state: &desk.state)
    try desk.run(.focusColumn(.last), .moveColumn(.first))
    desk.restore(2)
    #expect(desk.columns("a") == [[3], [9], [2]])
  }
}
