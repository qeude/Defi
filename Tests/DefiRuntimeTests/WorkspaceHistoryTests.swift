import DefiConfig
import DefiModel
import Foundation
import Testing

@testable import DefiRuntime

struct WorkspaceHistoryTests {
  private let monitorID = mid(1), other = mid(2)
  private let one = WorkspaceID(rawValue: "one"), two = WorkspaceID(rawValue: "two"), three = WorkspaceID(rawValue: "three")

  private func makeState() -> RuntimeState {
    var state = makeSingleMonitorState(monitorID, config: Config(workspaces: WorkspacesConfig(names: ["one", "two", "three"])))
    for i in 0..<3 {
      let id = wid(UInt64(i + 1))
      state.windows[id] = testWindow(id.rawValue, appID: "app-\(i + 1)", frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: monitorID)
      state.monitors[0].workspaces[i].columns = [Column(window: id, width: .fraction(0.5))]
    }
    state.monitors[0] = Monitor(id: monitorID, workspaces: state.monitors[0].workspaces, activeWorkspace: one)
    return state
  }

  private func run(_ cmd: Command, on id: MonitorID? = nil, _ state: inout RuntimeState) throws {
    try reduce(cmd, on: id ?? monitorID, state: &state)
  }
  private func active(_ state: RuntimeState) -> WorkspaceID { state.monitors[0].activeWorkspace }

  @Test
  func `Previous returns to the last workspace, toggles back, and follows visit order`() throws {
    var state = makeState()
    #expect(try changedState(after: .focusWorkspace(.lastActive), on: monitorID, from: state) == nil)
    try run(.focusWorkspace(.named("two")), &state)
    #expect(state.monitors[0].previousWorkspace == one)
    state.monitors[0].activeWorkspace = two
    #expect(state.monitors[0].previousWorkspace == one, "writing the active workspace again leaves the history alone")
    try run(.focusWorkspace(.lastActive), &state)
    #expect(active(state) == one && state.monitors[0].previousWorkspace == two)
    try run(.focusWorkspace(.lastActive), &state)
    #expect(active(state) == two)

    try run(.focusWorkspace(.named("three")), &state)
    try run(.focusWorkspace(.lastActive), &state); #expect(active(state) == two)
    try run(.focusWorkspace(.lastActive), &state); #expect(active(state) == three)
  }

  @Test
  func `A native focus change counts as a visit`() throws {
    var state = makeState()
    #expect(focusWindow(wid(3), state: &state) && active(state) == three)
    try run(.focusWorkspace(.lastActive), &state)
    #expect(active(state) == one)
  }

  @Test
  func `A removed or moved workspace is not a destination`() throws {
    var removed = makeSingleMonitorState(monitorID)
    let first = removed.monitors[0].activeWorkspace
    removed.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.5))]
    removed.maintainWorkspaceLifecycle()
    try run(.focusWorkspace(.relative(.down)), &removed)
    #expect(removed.monitors[0].previousWorkspace == first)
    removed.monitors[0].workspaces[0].columns = []
    removed.maintainWorkspaceLifecycle()
    #expect(!removed.monitors[0].workspaces.contains { $0.id == first })
    let before = removed
    try run(.focusWorkspace(.lastActive), &removed)
    #expect(removed == before)

    var moved = makeState(); moved.attachMonitor(other)
    try run(.focusWorkspace(.named("two")), &moved)
    #expect(moved.monitors[0].previousWorkspace == one)
    let ws = moved.monitors[0].workspaces.remove(at: 0)
    moved.monitors[1].workspaces.insert(ws, at: 0)
    let otherActive = moved.monitors[1].activeWorkspace
    try run(.focusWorkspace(.lastActive), &moved)
    #expect(active(moved) == two && moved.monitors[1].activeWorkspace == otherActive)
    #expect(moved.workspaceLocation(for: one)?.monitorIndex == 1)
  }

  @Test
  func `Monitors keep independent history and reconnect restores without recording a visit`() throws {
    var state = makeState(); state.attachMonitor(other)
    state.monitors[1].workspaces[0].columns = [Column(window: wid(7), width: .fraction(0.5))]
    state.maintainWorkspaceLifecycle()
    let origOther = state.monitors[1].activeWorkspace
    try run(.focusWorkspace(.relative(.down)), on: other, &state)
    #expect(state.monitors[1].previousWorkspace == origOther && state.monitors[0].previousWorkspace == nil && active(state) == one)

    var recon = makeTwoMonitorState(
      sourceID: monitorID, targetID: other,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "chat"], monitors: ["chat": 2])))
    let chat = WorkspaceID(rawValue: "chat")
    recon.monitors[1].activeWorkspace = chat
    recon.retainMonitors([monitorID])
    recon.attachMonitor(other)
    let reconnected = recon.monitors.first { $0.id == other }
    #expect(reconnected?.activeWorkspace == chat && reconnected?.previousWorkspace == nil)
  }

  @Test
  func `History survives a round trip and old stores decode without it`() throws {
    var state = makeState()
    try run(.focusWorkspace(.named("two")), &state)
    state.monitors[0].workspaces[1].scrollFocus = ScrollFocus(windowID: wid(2), centered: false, pinned: true)
    let restored = try JSONDecoder().decode(WorkspaceTopology.self, from: JSONEncoder().encode(state.topology))
    #expect(restored.monitors[0].previousWorkspace == one && restored.monitors[0].workspaces[1].scrollFocus?.pinned == true)

    var monitor = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.monitors[0])) as? [String: Any])
    monitor["previousWorkspace"] = nil
    var workspaces = try #require(monitor["workspaces"] as? [[String: Any]])
    var focus = try #require(workspaces[1]["scrollFocus"] as? [String: Any])
    focus["pinned"] = nil
    workspaces[1]["scrollFocus"] = focus
    monitor["workspaces"] = workspaces
    let old = try JSONDecoder().decode(Monitor.self, from: JSONSerialization.data(withJSONObject: monitor))
    #expect(old.previousWorkspace == nil && old.workspaces[1].scrollFocus?.pinned == nil)
  }
}
