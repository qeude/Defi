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
    brief.step(forward: true, in: state)
    #expect(brief.selectedWindowID == state.previousFocusedWindowTarget && state == before)
    #expect(brief.close() == c && !brief.isOpen)

    var switcher = RecentWindowsSwitcher()
    switcher.step(forward: false, in: state); #expect(switcher.selectedWindowID == d)
    switcher.step(forward: true, in: state); #expect(switcher.selectedWindowID == a)
    switcher.step(forward: true, in: state); switcher.step(forward: true, in: state)
    #expect(switcher.selectedWindowID == b)
    switcher.step(forward: false, in: state); #expect(switcher.selectedWindowID == c)

    var fresh = RecentWindowsSwitcher()
    fresh.step(forward: true, in: makeState())
    #expect(fresh.windowIDs == [a, b, c, d] && fresh.selectedWindowID == b)
    var empty = RecentWindowsSwitcher()
    empty.step(forward: true, in: RuntimeState(config: Config()))
    #expect(!empty.isOpen)
  }

  @Test
  func `A window closed while the switcher is open leaves the list`() {
    var state = makeState(), switcher = RecentWindowsSwitcher()
    switcher.step(forward: true, in: state); switcher.step(forward: true, in: state)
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
}
