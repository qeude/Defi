import DefiConfig
import DefiModel
import Foundation
import Testing

@testable import DefiRuntime

struct WindowFocusHistoryTests {
  private let monitorID = mid(1)
  private let a = wid(1), b = wid(2), c = wid(3), d = wid(4)

  private func makeState() -> RuntimeState {
    var state = makeSingleMonitorState(monitorID, config: Config(workspaces: WorkspacesConfig(names: ["one", "two"])))
    for id in [a, b, c, d] {
      state.windows[id] = testWindow(id.rawValue, title: "", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID)
    }
    state.monitors[0].workspaces[0].columns = [a, b].map { Column(window: $0, width: .fraction(0.5)) }
    state.monitors[0].workspaces[1].columns = [c, d].map { Column(window: $0, width: .fraction(0.5)) }
    state.monitors[0].activeWorkspace = WorkspaceID(rawValue: "one")
    return state
  }

  private func selected(_ state: RuntimeState) -> WindowID? { state.selectedWindowID(on: monitorID) }

  @Test
  func `Previous window crosses workspaces and toggles back`() throws {
    var state = makeState()
    state.recordCommittedFocus(a)
    focusWindow(d, state: &state)
    state.recordCommittedFocus(d)
    try reduce(.focusWindowPrevious, on: monitorID, state: &state)
    #expect(selected(state) == a && state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "one"))
    #expect(state.recentWindowIDs == [d, a])
    state.recordCommittedFocus(a)
    try reduce(.focusWindowPrevious, on: monitorID, state: &state)
    #expect(selected(state) == d && state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "two"))
  }

  @Test
  func `History deduplicates, skips closed or removed windows, and handles missing previous`() throws {
    var state = makeState()
    #expect(try changedState(after: .focusWindowPrevious, on: monitorID, from: state) == nil)
    state.recordCommittedFocus(a); state.recordCommittedFocus(b); state.recordCommittedFocus(b)
    #expect(state.recentWindowIDs == [b, a])
    state.windows[b] = nil
    state.monitors[0].workspaces[0].columns.removeLast()
    state.recordCommittedFocus(c)
    #expect(state.recentWindowIDs == [c, a])
    state.windows[c] = nil
    state.recordCommittedFocus(a)
    #expect(state.recentWindowIDs == [a])

    var dead = makeState()
    dead.recordCommittedFocus(c); dead.recordCommittedFocus(a)
    dead.windows[c] = nil; dead.monitors[0].workspaces[1].columns.removeFirst()
    #expect(dead.previousFocusedWindowTarget == nil)
    #expect(try changedState(after: .focusWindowPrevious, on: monitorID, from: dead) == nil)

    var left = makeState()
    for id in [d, c, b, a] { left.recordCommittedFocus(id) }
    left.monitors[0].workspaces[0].columns.removeLast()
    #expect(left.recentWindowIDs == [a, b, c, d] && left.previousFocusedWindowTarget == c)
  }

  @Test
  func `History survives a round trip and old stores decode without it`() throws {
    var state = makeState()
    state.recordCommittedFocus(c); state.recordCommittedFocus(a)
    let encoded = try JSONEncoder().encode(state.topology)
    let restored = RuntimeState(
      config: Config(workspaces: WorkspacesConfig(names: ["one", "two"])),
      topology: try JSONDecoder().decode(WorkspaceTopology.self, from: encoded))
    #expect(restored.recentWindowIDs == [a, c])
    var topology = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    topology["recentWindowIDs"] = nil
    topology["windowFocusHistory"] = ["current": 1, "previous": 3]
    let old = try JSONDecoder().decode(WorkspaceTopology.self, from: JSONSerialization.data(withJSONObject: topology))
    #expect(RuntimeState(config: Config(), topology: old).recentWindowIDs.isEmpty)
  }

  @Test
  func `Switcher orders recent windows first, steps, wraps, and opens without history`() {
    var state = makeState()
    state.recordCommittedFocus(c); state.recordCommittedFocus(a)
    #expect(state.recentWindowCandidates == [a, c, b, d])

    let before = state
    var brief = RecentWindowsSwitcher()
    brief.step(forward: true, on: monitorID, in: state)
    #expect(brief.selectedWindowID == state.previousFocusedWindowTarget && state == before)
    #expect(brief.close() == c && !brief.isOpen)

    var switcher = RecentWindowsSwitcher()
    switcher.step(forward: false, on: monitorID, in: state); #expect(switcher.selectedWindowID == d)
    switcher.step(forward: true, on: monitorID, in: state); #expect(switcher.selectedWindowID == a)
    switcher.step(forward: true, on: monitorID, in: state); switcher.step(forward: true, on: monitorID, in: state)
    #expect(switcher.selectedWindowID == b)
    switcher.step(forward: false, on: monitorID, in: state); #expect(switcher.selectedWindowID == c)

    var fresh = RecentWindowsSwitcher()
    fresh.step(forward: true, on: monitorID, in: makeState())
    #expect(fresh.windowIDs == [a, b, c, d] && fresh.selectedWindowID == b)
    var empty = RecentWindowsSwitcher()
    empty.step(forward: true, on: monitorID, in: RuntimeState(config: Config()))
    #expect(!empty.isOpen)
  }

  @Test
  func `A window closed while the switcher is open leaves the list`() {
    var state = makeState(), switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, on: monitorID, in: state); switcher.step(forward: true, on: monitorID, in: state)
    #expect(switcher.selectedWindowID == c)
    state.windows[c] = nil; state.monitors[0].workspaces[1].columns.removeFirst()
    switcher.retainManagedWindows(in: state)
    #expect(switcher.windowIDs == [a, b, d] && switcher.selectedWindowID == d)
    state.monitors[0].workspaces[0].columns.removeFirst()
    switcher.retainManagedWindows(in: state)
    #expect(switcher.selectedWindowID == d)
    state.monitors[0].workspaces[1].columns.removeFirst()
    switcher.retainManagedWindows(in: state)
    #expect(switcher.selectedWindowID == b)
    state.monitors[0].workspaces[0].columns.removeFirst()
    switcher.retainManagedWindows(in: state)
    #expect(!switcher.isOpen && switcher.close() == nil)
  }

  /// Display 1 shows a (app x) and b (y), with c (x) on its other workspace; display 2 shows
  /// d (y) and the floating e (x), and holds the hidden scratchpad window f (x).
  private func makeScopedState() -> RuntimeState {
    var state = makeTwoMonitorState(config: Config(workspaces: WorkspacesConfig(names: ["one", "two"])))
    for (id, app) in [(1, "x"), (2, "y"), (3, "x"), (4, "y"), (5, "x"), (6, "x")] as [(UInt64, String)] {
      state.windows[wid(id)] = testWindow(id, appID: app)
    }
    func columns(_ ids: WindowID...) -> [Column] { ids.map { Column(window: $0, width: .fraction(0.5)) } }
    state.monitors[0].workspaces[0].columns = columns(a, b)
    state.monitors[0].workspaces[1].columns = columns(c)
    state.monitors[0].activeWorkspace = state.monitors[0].workspaces[0].id
    state.monitors[1].workspaces[0].columns = columns(d)
    state.monitors[1].workspaces[0].floatingWindows = [wid(5)]
    state.monitors[1].workspaces[0].scratchpadWindows = [wid(6)]
    state.monitors[1].activeWorkspace = state.monitors[1].workspaces[0].id
    for id in [wid(6), wid(5), d, c, b, a] { state.recordCommittedFocus(id) }
    return state
  }

  @Test
  func `Scopes and the current app narrow the list`() {
    let state = makeScopedState(), e = wid(5), f = wid(6)
    func open(_ scope: RecentWindowsScope, on monitor: UInt64, sameApp: Bool = false) -> RecentWindowsSwitcher {
      var switcher = RecentWindowsSwitcher()
      switcher.step(forward: true, sameApp: sameApp, scope: scope, on: mid(monitor), in: state)
      return switcher
    }
    #expect(open(.all, on: 1).windowIDs == [a, b, c, d, e, f])
    #expect(open(.monitor, on: 1).windowIDs == [a, b, c])
    #expect(open(.workspace, on: 1).windowIDs == [a, b] && open(.workspace, on: 1).selectedWindowID == b)
    #expect(open(.workspace, on: 2).windowIDs == [d, e])
    let app = open(.all, on: 1, sameApp: true)
    #expect(app.windowIDs == [a, c, e, f] && app.selectedWindowID == c)
    // Alone in the scope: the window stays selected, and a brief press changes nothing.
    let alone = open(.workspace, on: 1, sameApp: true)
    #expect(alone.windowIDs == [a] && alone.selectedWindowID == a)
  }

  @Test
  func `A scope without the current window opens on its latest, and an empty one stays closed`() {
    var state = makeScopedState()
    // An empty workspace is active on display 1, so nothing listed is current.
    state.monitors[0].workspaces.append(Workspace(id: WorkspaceID(rawValue: "empty")))
    state.monitors[0].activeWorkspace = WorkspaceID(rawValue: "empty")
    var switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, scope: .workspace, on: mid(1), in: state)
    #expect(!switcher.isOpen && switcher.close() == nil)
    state.monitors[1].workspaces[0].columns = []
    state.monitors[1].workspaces[0].focusedLayer = .tiled
    switcher.step(forward: true, scope: .monitor, on: mid(2), in: state)
    #expect(switcher.windowIDs == [wid(5)] && switcher.selectedWindowID == wid(5))
  }

  @Test
  func `Selection ahead of its committed focus is the current window`() {
    var state = makeState()
    state.recordCommittedFocus(c); state.recordCommittedFocus(a)
    focusWindow(d, state: &state)
    var switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, on: monitorID, in: state)
    #expect(switcher.selectedWindowID == a)
  }

  @Test
  func `A selected window that left the scope keeps the list instead of an app with none`() {
    var state = makeScopedState(), switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, scope: .workspace, on: mid(1), in: state)
    #expect(switcher.windowIDs == [a, b] && switcher.selectedWindowID == b)
    let sent = state.monitors[0].workspaces[0].columns.removeLast()
    state.monitors[0].workspaces[1].columns.append(sent)
    switcher.step(forward: true, sameApp: true, on: mid(1), in: state)
    #expect(switcher.windowIDs == [a, b] && switcher.selectedWindowID == b)
    switcher.step(forward: true, on: mid(1), in: state)
    #expect(switcher.selectedWindowID == a)
  }

  @Test
  func `A focus committed while the switcher is open keeps the selection`() {
    var state = makeScopedState(), switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, on: mid(1), in: state)
    state.recordCommittedFocus(b)
    switcher.setScope(.monitor, in: state)
    #expect(switcher.windowIDs == [b, a, c] && switcher.selectedWindowID == b)
  }

  @Test
  func `An open switcher changes scope and app, keeping the selection or the one before it`() {
    var state = makeScopedState()
    var switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, on: mid(1), in: state); switcher.step(forward: true, on: mid(1), in: state)
    #expect(switcher.selectedWindowID == c)
    switcher.setScope(.workspace, in: state)
    #expect(switcher.windowIDs == [a, b] && switcher.selectedWindowID == b)
    switcher.setScope(nil, in: state)
    #expect(switcher.scope == .all && switcher.selectedWindowID == b)
    switcher.setScope(nil, in: state)
    #expect(switcher.scope == .monitor && switcher.windowIDs == [a, b, c])
    // The app of the selected window; plain steps keep the filter.
    switcher.step(forward: true, sameApp: true, on: mid(1), in: state)
    #expect(switcher.windowIDs == [b])
    switcher.setScope(.all, in: state); switcher.step(forward: true, on: mid(1), in: state)
    #expect(switcher.windowIDs == [b, d] && switcher.selectedWindowID == d)
    // Its last window here closed: that scope is passed over.
    state.monitors[0].workspaces[0].columns.removeLast()
    switcher.retainManagedWindows(in: state)
    switcher.setScope(.workspace, in: state); switcher.setScope(nil, in: state)
    #expect(switcher.scope == .all && switcher.windowIDs == [d])
    // The next opening starts over.
    _ = switcher.close()
    switcher.step(forward: true, on: mid(1), in: state)
    #expect(switcher.windowIDs.count == 5)
  }
}
