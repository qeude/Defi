import DefiConfig
import DefiCore
import DefiModel
import Foundation
import Testing

@testable import DefiRuntime

struct DynamicWorkspaceTests {
  private let primary = mid(1)
  private let secondary = mid(2)
  private let dev = WorkspaceID(rawValue: "dev")

  @Test
  func `First primary display connection adopts workspaces and remembers affinity`() throws {
    let config = Config(workspaces: WorkspacesConfig(names: ["dev", "web"]))
    var state = makeSingleMonitorState(primary, config: config)
    let w = testWindow(1, monitorID: primary)
    try discoverWindow(w, decision: RuleDecision(workspace: dev), state: &state)
    state.monitors[0].activeWorkspace = dev
    state.monitors[0].workspaces[0].columns[0].width = .pixels(600)
    state.monitors[0].workspaces[0].scrollOffset = 0.2
    let oldVP = Rect(x: 0, y: 0, width: 1_000, height: 700), newVP = Rect(x: 0, y: 0, width: 2_000, height: 1_000)

    state.retainMonitors([secondary, primary], previousViewports: [primary: oldVP], nextViewports: [primary: oldVP, secondary: newVP])
    #expect(state.monitors[0].workspaces.compactMap(\.name) == ["dev", "web"] && state.monitors[0].activeWorkspace == dev)
    #expect(state.monitors[0].workspaces[0].affinity == secondary && state.monitors[0].workspaces[0].columns.first?.width == .pixels(1_200))
    #expect(state.monitors[0].workspaces[0].scrollOffset == 0.2 && state.monitors[1].workspaces.map(\.kind) == [.trailing])
    #expect(state.windows[w.id]?.monitorID == secondary)

    state.retainMonitors([primary])
    state = RuntimeState(config: config, topology: state.topology)
    state.retainMonitors([secondary, primary])
    #expect(state.monitors[0].workspaces.compactMap(\.name) == ["dev", "web"] && state.monitors[0].activeWorkspace == dev)
  }

  @Test(arguments: [false, true])
  func `Secondary or remembered display does not take the existing stack`(remembered: Bool) {
    var state = makeSingleMonitorState(primary, config: Config(workspaces: WorkspacesConfig(names: ["dev"])))
    if remembered { state.attachMonitor(secondary); state.retainMonitors([primary]) }
    state.retainMonitors(remembered ? [secondary, primary] : [primary, secondary])
    #expect(state.monitors.first { $0.id == primary }?.workspaces.compactMap(\.name) == ["dev"])
  }

  @Test
  func configuredDisplayAffinitySurvivesDisplayIDChanges() {
    var state = RuntimeState(config: Config(workspaces: WorkspacesConfig(names: ["remote"], monitorIDs: ["remote": ["display-b"]])))
    let replacement = mid(3), remote = WorkspaceID(rawValue: "remote")
    state.retainMonitors([primary, secondary], stableIDs: [primary: "display-a", secondary: "display-b"])
    #expect(state.monitors.first { $0.id == secondary }?.workspaces.contains { $0.id == remote } == true)
    state.retainMonitors([primary], stableIDs: [primary: "display-a"])
    state.retainMonitors([replacement, primary], stableIDs: [replacement: "display-b", primary: "display-a"])
    #expect(state.monitors.first { $0.id == replacement }?.workspaces.contains { $0.id == remote } == true)
  }

  @Test
  func explicitMonitorMoveOverridesConfiguredDisplayUntilConfigurationChanges() throws {
    var config = Config(workspaces: WorkspacesConfig(names: ["dev"], monitorIDs: ["dev": ["display-a"]]))
    var state = RuntimeState(config: config)
    let ids = [primary: "display-a", secondary: "display-b"]
    state.retainMonitors([primary, secondary], stableIDs: ids)
    state.monitors[0].activeWorkspace = dev
    let frames = [primary: Rect(x: 0, y: 0, width: 1_000, height: 700), secondary: Rect(x: 1_000, y: 0, width: 1_000, height: 700)]
    try reduce(.moveWorkspaceToMonitor(.right), on: primary, state: &state, monitorFrames: frames, viewports: frames)
    state.retainMonitors([primary, secondary], stableIDs: ids)
    #expect(state.monitors[1].workspaces.contains { $0.name == "dev" })
    state.retainMonitors([primary], stableIDs: [primary: "display-a"])
    state = RuntimeState(config: config, topology: state.topology)
    state.retainMonitors([primary, secondary], stableIDs: ids)
    #expect(state.monitors[1].workspaces.contains { $0.name == "dev" })

    let saved = try JSONDecoder().decode(WorkspaceTopology.self, from: JSONEncoder().encode(state.topology))
    let third = mid(3)
    var changed = config; changed.workspaces.monitorIDs["dev"] = ["display-c"]
    var restored = RuntimeState(config: changed, topology: saved)
    restored.retainMonitors([primary], stableIDs: [primary: "display-a"])
    restored.retainMonitors([primary, secondary, third], stableIDs: ids.merging([third: "display-c"]) { _, next in next })
    #expect(restored.monitors[2].workspaces.contains { $0.name == "dev" })
    changed.workspaces.monitorIDs.removeValue(forKey: "dev")
    changed.workspaces.monitors["dev"] = 1
    restored = RuntimeState(config: changed, topology: saved)
    #expect(restored.monitors[0].workspaces.contains { $0.name == "dev" })
    config.workspaces.monitorIDs.removeValue(forKey: "dev")
    state.applyConfiguration(config)
    #expect(state.monitors[0].workspaces.contains { $0.name == "dev" })
  }

  @Test
  func disconnectedDisplayIdentitySurvivesSerializedTopology() throws {
    let config = Config()
    var state = RuntimeState(config: config)
    state.retainMonitors([primary, secondary], stableIDs: [primary: "display-a", secondary: "display-b"])
    let ws = state.monitors[1].activeWorkspace
    try discoverWindow(testWindow(1, monitorID: secondary), decision: RuleDecision(), state: &state)
    state.retainMonitors([primary], stableIDs: [primary: "display-a"])
    let data = try JSONEncoder().encode(state.topology)
    state = RuntimeState(config: config, topology: try JSONDecoder().decode(WorkspaceTopology.self, from: data))
    let replacement = mid(3)
    state.retainMonitors([primary, replacement], stableIDs: [primary: "display-a", replacement: "display-b"])
    #expect(state.monitors[1].activeWorkspace == ws && state.monitors[1].workspaces.contains { $0.id == ws })

    // macOS can give another identifier at each connection.
    let edges = ReservedEdges(top: 12)
    state.reservedEdgesByMonitor[replacement] = edges
    for id in UInt64(4)...8 {
      state.retainMonitors([primary], stableIDs: [primary: "display-a"])
      state.retainMonitors([primary, mid(id)], stableIDs: [primary: "display-a", mid(id): "display-b"])
      #expect(state.monitors[1].activeWorkspace == ws)
    }
    #expect(state.monitorStableIDs == [primary: "display-a", mid(8): "display-b"] && state.disconnectedMonitors.isEmpty)
    #expect(state.reservedEdgesByMonitor == [mid(8): edges])

    var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in ["monitorStableIDs", "workspaceMonitorIDs", "workspaceMonitorPositions"] { legacy.removeValue(forKey: key) }
    let legacyTopology = try JSONDecoder().decode(
      WorkspaceTopology.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(RuntimeState(config: config, topology: legacyTopology).monitorStableIDs.isEmpty)
  }

  @Test(arguments: [false, true])
  func `Displays all replaced for a moment return to the workspaces they showed`(newIdentifiers: Bool) throws {
    var state = RuntimeState(config: Config())
    let placeholder = mid(9)
    let returned = newIdentifiers ? [mid(3), mid(4)] : [primary, secondary]
    state.retainMonitors([primary, secondary], stableIDs: [primary: "display-a", secondary: "display-b"])
    let shown = state.monitors.map(\.activeWorkspace)
    try discoverWindow(testWindow(1, monitorID: primary), decision: RuleDecision(), state: &state)
    try discoverWindow(testWindow(2, monitorID: secondary), decision: RuleDecision(), state: &state)

    for _ in 1...2 {
      state.retainMonitors([placeholder], stableIDs: [placeholder: "placeholder"])
      state.retainMonitors(returned, stableIDs: [returned[0]: "display-a", returned[1]: "display-b"])
      #expect(state.monitors.map(\.activeWorkspace) == shown)
      #expect(state.monitors.map { $0.workspaces.first?.id } == shown)
      #expect(state.monitors.map(\.previousWorkspace) == [nil, nil])
      #expect(state.monitors.map { $0.workspaces.first?.affinity } == returned)
    }
  }

  @Test
  func `Initial primary transfer preserves configured and disconnected affinities`() {
    var state = makeSingleMonitorState(
      primary, config: Config(workspaces: WorkspacesConfig(names: ["dev", "pinned", "returning"], monitors: ["pinned": 1])))
    let absent = mid(3)
    state.monitors[0].workspaces[2].affinity = absent
    state.retainMonitors([secondary, primary])
    #expect(state.monitors[0].workspaces.compactMap(\.name) == ["dev"])
    #expect(state.monitors[1].workspaces.compactMap(\.name) == ["pinned", "returning"])
    #expect(state.monitors[1].workspaces[1].affinity == absent)
  }

  @Test
  func `Workspace monitor command carries tiled and floating windows and updates affinity`() throws {
    var state = makeTwoMonitorState(sourceID: primary, targetID: secondary)
    let tiled = testWindow(1, monitorID: primary)
    let floating = testWindow(2, monitorID: primary, floating: true)
    try discoverWindow(tiled, decision: RuleDecision(workspace: dev), state: &state)
    try discoverWindow(floating, decision: RuleDecision(workspace: dev, floating: true), state: &state)
    state.monitors[0].activeWorkspace = dev
    let frames = [primary: Rect(x: 0, y: 0, width: 1_000, height: 700), secondary: Rect(x: 1_000, y: 0, width: 2_000, height: 1_400)]
    let technical = isolatedDisplayArrangement(frames, primary: primary)
    try reduce(.moveWorkspaceToMonitor(.right), on: primary, state: &state, monitorFrames: frames, viewports: technical)
    #expect(state.monitors[1].activeWorkspace == dev && state.monitors[1].workspaces[0].affinity == secondary)
    #expect(state.location(containing: tiled.id)?.monitorID == secondary)
    #expect(state.location(containing: floating.id)?.monitorID == secondary)
    #expect(state.windows[floating.id]?.frame.x == technical[secondary]?.x)
    state.retainMonitors([primary])
    state.retainMonitors([primary, secondary])
    #expect(state.monitors[1].activeWorkspace == dev)
  }

  @Test
  func `Named workspaces are global and every monitor gets one trailing workspace`() {
    let state = makeTwoMonitorState(
      sourceID: primary, targetID: secondary,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "web", "chat"], monitors: ["chat": 2])))
    #expect(state.monitors[0].workspaces.compactMap(\.name) == ["dev", "web"])
    #expect(state.monitors[1].workspaces.compactMap(\.name) == ["chat"])
    #expect(state.monitors.allSatisfy { m in m.workspaces.filter { $0.kind == .trailing }.count == 1 && m.workspaces.last?.kind == .trailing })
    #expect(Set(state.monitors.flatMap(\.workspaces).map(\.id)).count == 5)
  }

  @Test
  func `Populated trailing workspace becomes ordinary, is replaced, and disappears when inactive`() throws {
    var state = makeSingleMonitorState(primary)
    let originalTrailing = state.monitors[0].activeWorkspace
    try discoverWindow(testWindow(1, monitorID: primary), decision: RuleDecision(), state: &state)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
    #expect(state.monitors[0].workspaces[0].id == originalTrailing && state.monitors[0].activeWorkspace == originalTrailing)
    _ = reconcileWindows([], config: Config(), state: &state)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.ordinary, .trailing])
    try reduce(.focusWorkspace(.relative(.down)), on: primary, state: &state)
    #expect(state.monitors[0].workspaces.map(\.kind) == [.trailing])
    #expect(state.monitors[0].activeWorkspace == state.monitors[0].workspaces[0].id)
  }

  @Test
  func `Workspace positions clamp to trailing and vertical navigation does not wrap`() throws {
    var state = makeSingleMonitorState(primary, config: Config(workspaces: WorkspacesConfig(names: ["dev", "web"])))
    #expect(state.resolveWorkspaceTarget(.position(0), on: 0) == nil)
    try reduce(.focusWorkspace(.position(99)), on: primary, state: &state)
    let trailing = state.monitors[0].activeWorkspace
    #expect(state.monitors[0].workspaces.last?.id == trailing)
    try reduce(.focusWorkspace(.relative(.down)), on: primary, state: &state)
    #expect(state.monitors[0].activeWorkspace == trailing)
    try reduce(.focusWorkspace(.relative(.up)), on: primary, state: &state)
    #expect(state.monitors[0].activeWorkspace == WorkspaceID(rawValue: "web"))
  }

  @Test
  func `Named rule routes a window to the workspace owner`() throws {
    var state = makeTwoMonitorState(
      sourceID: primary, targetID: secondary,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "chat"], monitors: ["chat": 2])))
    let chat = WorkspaceID(rawValue: "chat")
    try discoverWindow(
      testWindow(1, monitorID: primary), decision: RuleDecision(workspace: chat, followFocus: true),
      isNativelyFocused: true, state: &state)
    #expect(state.location(containing: wid(1))?.monitorID == secondary)
    #expect(state.location(containing: wid(1))?.workspaceID == chat && state.monitors[1].activeWorkspace == chat)
  }

  @Test
  func `Display resize and reconnect preserve workspace topology state`() throws {
    var state = makeTwoMonitorState(
      sourceID: primary, targetID: secondary,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "chat"], monitors: ["chat": 2])))
    let chat = WorkspaceID(rawValue: "chat")
    let wsIdx = try #require(state.monitors[1].workspaces.firstIndex { $0.id == chat })
    state.monitors[1].activeWorkspace = chat
    state.monitors[1].workspaces[wsIdx].columns = [Column(window: wid(10), width: .pixels(420)), Column(window: wid(11), width: .pixels(620))]
    state.monitors[1].workspaces[wsIdx].focusedColumn = 1
    state.monitors[1].workspaces[wsIdx].scrollOffset = 0.4
    state.monitors[1].workspaces[wsIdx].targetScrollOffset = 0.6
    for id: UInt64 in [10, 11] { state.windows[wid(id)] = testWindow(id, monitorID: secondary) }
    let pVP = Rect(x: 0, y: 0, width: 1_000, height: 700)
    let sVP = Rect(x: 1_000, y: 0, width: 2_000, height: 1_000)
    let rVP = Rect(x: 1_000, y: 0, width: 1_500, height: 800)

    state.retainMonitors([primary, secondary], previousViewports: [primary: pVP, secondary: sVP], nextViewports: [primary: pVP, secondary: rVP])
    let resized = try #require(state.monitors[1].workspaces.first { $0.id == chat })
    #expect(resized.columns.map(\.width) == [.pixels(315), .pixels(465)])
    #expect(resized.scrollOffset == 0.4 && resized.targetScrollOffset == 0.6 && state.selectedWindowID(on: secondary) == wid(11))

    state.retainMonitors([primary], previousViewports: [primary: pVP, secondary: rVP], nextViewports: [primary: pVP])
    #expect(state.monitors.count == 1 && state.workspaceLocation(for: chat)?.monitorIndex == 0)
    #expect(state.location(containing: wid(11))?.monitorID == primary)
    let migrated = try #require(state.monitors[0].workspaces.first { $0.id == chat })
    #expect(migrated.affinity == secondary && migrated.columns.map(\.width) == [.pixels(210), .pixels(310)])

    state.retainMonitors([primary, secondary], previousViewports: [primary: pVP], nextViewports: [primary: pVP, secondary: rVP])
    #expect(state.monitors[1].workspaces.first { $0.id == chat } == resized)
    #expect(state.monitors[1].activeWorkspace == chat && state.selectedWindowID(on: secondary) == wid(11))
    #expect(state.location(containing: wid(10))?.monitorID == secondary && state.location(containing: wid(11))?.monitorID == secondary)
  }

  @Test
  func `Replacement display identity does not claim an ambiguous workspace`() throws {
    var state = makeTwoMonitorState(
      sourceID: primary, targetID: secondary,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "chat"], monitors: ["chat": 2])))
    let chat = WorkspaceID(rawValue: "chat")
    state.retainMonitors([primary])
    state.retainMonitors([primary, mid(3)])
    let loc = try #require(state.workspaceLocation(for: chat))
    #expect(loc.monitorIndex == 0 && state.monitors[loc.monitorIndex].workspaces[loc.workspaceIndex].affinity == secondary)
  }

  @Test
  func `Named workspace follows display priority as displays connect and disconnect`() throws {
    let chat = WorkspaceID(rawValue: "chat")
    let config = Config(workspaces: WorkspacesConfig(
      names: ["dev", "chat"],
      monitorIDs: ["chat": ["small-a", "small-b", "builtin"]]
    ))
    let laptop = mid(1), deskA = mid(2), deskB = mid(3)
    var state = RuntimeState(config: config)
    state.retainMonitors([laptop], stableIDs: [laptop: "builtin"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)

    state.retainMonitors([laptop, deskB], stableIDs: [laptop: "builtin", deskB: "small-b"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 1)

    state.retainMonitors(
      [laptop, deskB, deskA],
      stableIDs: [laptop: "builtin", deskB: "small-b", deskA: "small-a"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 2)

    state.retainMonitors([laptop, deskB], stableIDs: [laptop: "builtin", deskB: "small-b"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 1)

    let data = try JSONEncoder().encode(state.topology)
    var restored = RuntimeState(
      config: config,
      topology: try JSONDecoder().decode(WorkspaceTopology.self, from: data))
    restored.retainMonitors([laptop, deskB], stableIDs: [laptop: "builtin", deskB: "small-b"])
    #expect(restored.workspaceLocation(for: chat)?.monitorIndex == 1)
  }

  @Test
  func `Unlisted displays never claim a priority workspace and no match keeps its place`() throws {
    let chat = WorkspaceID(rawValue: "chat")
    let config = Config(workspaces: WorkspacesConfig(
      names: ["dev", "chat"], monitorIDs: ["chat": ["small-a", "small-b"]]))
    let laptop = mid(1), deskA = mid(2), unlisted = mid(3)
    var state = RuntimeState(config: config)
    state.retainMonitors([laptop], stableIDs: [laptop: "builtin"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)
    let initial = try #require(state.workspaceLocation(for: chat))
    #expect(state.monitors[0].workspaces[initial.workspaceIndex].affinity == nil)

    state.retainMonitors([laptop, unlisted], stableIDs: [laptop: "builtin", unlisted: "other"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)

    state.retainMonitors(
      [laptop, unlisted, deskA],
      stableIDs: [laptop: "builtin", unlisted: "other", deskA: "small-a"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 2)

    state.retainMonitors([laptop, unlisted], stableIDs: [laptop: "builtin", unlisted: "other"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)
  }

  @Test
  func `Explicit move overrides display priority list until configuration changes`() throws {
    let chat = WorkspaceID(rawValue: "chat")
    var config = Config(workspaces: WorkspacesConfig(
      names: ["dev", "chat"],
      monitorIDs: ["chat": ["small-a", "small-b", "builtin"]]
    ))
    let laptop = mid(1), deskA = mid(2), deskB = mid(3)
    let stableIDs = [laptop: "builtin", deskA: "small-a", deskB: "small-b"]
    var state = RuntimeState(config: config)
    state.retainMonitors([laptop, deskA], stableIDs: [laptop: "builtin", deskA: "small-a"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 1)
    state.monitors[1].activeWorkspace = chat
    let frames = [
      laptop: Rect(x: 0, y: 0, width: 1_000, height: 700),
      deskA: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    try reduce(
      .moveWorkspaceToMonitor(.left), on: deskA, state: &state,
      monitorFrames: frames, viewports: frames)

    state.retainMonitors([laptop, deskA, deskB], stableIDs: stableIDs)
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)

    state = RuntimeState(config: config, topology: state.topology)
    state.retainMonitors([laptop, deskA, deskB], stableIDs: stableIDs)
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 0)

    config.workspaces.monitorIDs["chat"] = ["small-b", "builtin"]
    state.applyConfiguration(config)
    let target = try #require(state.monitors.firstIndex { $0.id == deskB })
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == target)
  }

  @Test
  func `Priority moves scale columns and move windows to the target display`() throws {
    let chat = WorkspaceID(rawValue: "chat")
    let config = Config(workspaces: WorkspacesConfig(
      names: ["dev", "chat"], monitorIDs: ["chat": ["small-a", "small-b"]]))
    let laptop = mid(1), deskA = mid(2), deskB = mid(3)
    let pVP = Rect(x: 0, y: 0, width: 1_000, height: 700)
    let aVP = Rect(x: 1_000, y: 0, width: 2_000, height: 1_000)
    let bVP = Rect(x: 1_000, y: 0, width: 1_500, height: 800)
    var state = RuntimeState(config: config)
    state.retainMonitors(
      [laptop], nextViewports: [laptop: pVP], stableIDs: [laptop: "builtin"])
    state.retainMonitors(
      [laptop, deskA, deskB],
      previousViewports: [laptop: pVP],
      nextViewports: [laptop: pVP, deskA: aVP, deskB: bVP],
      stableIDs: [laptop: "builtin", deskA: "small-a", deskB: "small-b"])
    #expect(state.workspaceLocation(for: chat)?.monitorIndex == 1)
    let chatIndex = try #require(state.monitors[1].workspaces.firstIndex { $0.id == chat })
    state.monitors[1].workspaces[chatIndex].columns = [
      Column(window: wid(10), width: .pixels(420)),
      Column(window: wid(11), width: .pixels(620)),
    ]
    for id: UInt64 in [10, 11] { state.windows[wid(id)] = testWindow(id, monitorID: deskA) }

    state.retainMonitors(
      [laptop, deskB],
      previousViewports: [laptop: pVP, deskA: aVP, deskB: bVP],
      nextViewports: [laptop: pVP, deskB: bVP],
      stableIDs: [laptop: "builtin", deskB: "small-b"])
    let moved = try #require(state.workspaceLocation(for: chat))
    #expect(state.monitors[moved.monitorIndex].id == deskB)
    let columns = state.monitors[moved.monitorIndex].workspaces[moved.workspaceIndex].columns
    #expect(columns.map(\.width) == [.pixels(315), .pixels(465)])
    #expect(state.windows[wid(10)]?.monitorID == deskB && state.windows[wid(11)]?.monitorID == deskB)
  }

  @Test
  func `Legacy topology display IDs decode as single-entry priority lists`() throws {
    let chat = WorkspaceID(rawValue: "chat")
    let config = Config(workspaces: WorkspacesConfig(
      names: ["dev", "chat"], monitorIDs: ["chat": ["display-c"]]))
    var state = makeSingleMonitorState(primary, config: config)
    state.retainMonitors([primary], stableIDs: [primary: "display-c"])
    let data = try JSONEncoder().encode(state.topology)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["workspaceMonitorIDs"] = ["chat", "display-c"]
    let legacy = try JSONDecoder().decode(
      WorkspaceTopology.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(legacy.workspaceMonitorIDs?[chat] == ["display-c"])
  }

  @Test
  func `Moving a column to trailing or remote named workspace follows it`() throws {
    var trailing = makeSingleMonitorState(primary, config: Config(workspaces: WorkspacesConfig(names: ["dev"])))
    try discoverWindow(testWindow(1, monitorID: primary), decision: RuleDecision(workspace: dev), state: &trailing)
    try reduce(.moveColumnToWorkspace(.relative(.down), follow: true), on: primary, state: &trailing)
    #expect(trailing.location(containing: wid(1))?.workspaceID == trailing.monitors[0].activeWorkspace)
    #expect(trailing.monitors[0].workspaces.map(\.kind) == [.named, .ordinary, .trailing])

    var remote = makeTwoMonitorState(
      sourceID: primary, targetID: secondary,
      config: Config(workspaces: WorkspacesConfig(names: ["dev", "chat"], monitors: ["chat": 2])))
    try discoverWindow(testWindow(1, monitorID: primary), decision: RuleDecision(workspace: dev), state: &remote)
    try reduce(.moveColumnToWorkspace(.named("chat"), follow: true), on: primary, state: &remote)
    let chat = WorkspaceID(rawValue: "chat")
    #expect(remote.location(containing: wid(1))?.monitorID == secondary)
    #expect(remote.location(containing: wid(1))?.workspaceID == chat && remote.monitors[1].activeWorkspace == chat)
  }

  @Test
  func `Replacing displays, readding names, and restoring topology preserve workspace state`() throws {
    var replaced = makeSingleMonitorState(primary, config: Config(workspaces: WorkspacesConfig(names: ["dev", "web"])))
    let origNamed = Set(replaced.monitors.flatMap(\.workspaces).filter { $0.kind == .named }.map(\.id))
    replaced.retainMonitors([mid(3)])
    let nextIDs = replaced.monitors.flatMap(\.workspaces).map(\.id)
    #expect(Set(nextIDs).isSuperset(of: origNamed) && Set(nextIDs).count == nextIDs.count && replaced.disconnectedMonitors[primary] != nil)

    var original = makeSingleMonitorState(primary, config: Config(workspaces: WorkspacesConfig(names: ["dev"])))
    original.monitors[0].workspaces[0].columns = [Column(window: wid(1), width: .fraction(0.8))]
    let removed = RuntimeState(config: Config(), topology: original.topology)
    #expect(removed.monitors[0].workspaces[0].kind == .ordinary)
    let readded = RuntimeState(config: Config(workspaces: WorkspacesConfig(names: ["dev"])), topology: removed.topology)
    #expect(readded.monitors[0].workspaces[0].kind == .named && readded.monitors[0].workspaces[0].name == "dev")

    let config = Config(workspaces: WorkspacesConfig(names: ["dev"]))
    var topo = makeSingleMonitorState(primary, config: config)
    try discoverWindow(testWindow(1, monitorID: primary), decision: RuleDecision(workspace: dev), state: &topo)
    topo.monitors[0].workspaces[0].columns[0].width = .pixels(777)
    topo.monitors[0].workspaces[0].scrollOffset = 42
    topo.monitors[0].workspaces[0].targetScrollOffset = 84
    let restored = RuntimeState(config: config, topology: topo.topology)
    #expect(restored.monitors == topo.monitors && restored.windows == topo.windows)
    #expect(restored.location(containing: wid(1))?.workspaceID == dev)
  }
}
