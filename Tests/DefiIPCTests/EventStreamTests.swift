import Darwin
import DefiCore
import DefiModel
import Foundation
import Testing

@testable import DefiIPC

struct EventStreamTests {
  private let monitorID = MonitorID(rawValue: 1)
  private let dev = WorkspaceID(rawValue: "dev")
  private let web = WorkspaceID(rawValue: "web")

  private func window(_ id: UInt64, _ title: String = "Window", processID: Int32? = nil) -> Window {
    Window(
      id: WindowID(rawValue: id), appID: "com.example.app", title: title,
      frame: Rect(x: 0, y: 0, width: 800, height: 600), processID: processID
    )
  }

  /// `dev` holds columns [1, 2] then [3], `web` holds floating window 4.
  private func makeState(
    active: WorkspaceID? = nil,
    focusedColumn: Int = 0,
    devColumns: [[UInt64]] = [[1, 2], [3]],
    titles: [UInt64: String] = [:],
    scratchpad: Set<UInt64> = [],
    overviewOpen: Bool = false
  ) -> EventStreamState {
    var devWorkspace = Workspace(
      id: dev,
      columns: devColumns.map {
        Column(windows: $0.map { WindowID(rawValue: $0) }, focusedWindow: 0, width: .fraction(0.5))
      }
    )
    devWorkspace.focusedColumn = focusedColumn
    var webWorkspace = Workspace(id: web)
    webWorkspace.floatingWindows = [WindowID(rawValue: 4)]
    let monitor = Monitor(
      id: monitorID, workspaces: [devWorkspace, webWorkspace], activeWorkspace: active ?? dev
    )
    let ids: [UInt64] = devColumns.flatMap { $0 } + [4]
    let windows = Dictionary(uniqueKeysWithValues: ids.map {
      (WindowID(rawValue: $0), window($0, titles[$0] ?? "Window"))
    })
    let scratchpadWindowIDs = Set(scratchpad.map(WindowID.init(rawValue:)))
    let workspaces = makeWorkspaceStateSnapshot(
      monitors: [monitor], windows: windows, displayOrder: [monitorID], focusedMonitorID: monitorID,
      scratchpadWindowIDs: scratchpadWindowIDs, overviewOpen: overviewOpen
    )
    let list = makeWindowListSnapshot(
      monitors: [monitor], windows: windows, displayOrder: [monitorID],
      focusedMonitorID: monitorID, scratchpadWindowIDs: scratchpadWindowIDs,
      appName: { _ in "Example" }
    )
    return EventStreamState(workspaces: workspaces, windows: list.windows)
  }

  @Test
  func `Window list reports placement and focus`() {
    let state = makeState()
    let windows = state.windows
    #expect(windows.map(\.id) == [1, 2, 3, 4])
    #expect(windows.map(\.column) == [1, 1, 2, nil])
    #expect(windows.map(\.row) == [1, 2, 1, nil])
    #expect(windows.map(\.floating) == [false, false, false, true])
    #expect(windows.map(\.focused) == [true, false, false, false])
    #expect(windows[3].workspace == .init(id: "web", name: "web", position: 2))
    #expect(windows[0].appName == "Example")
    #expect(windows[0].display == 1)

    let workspaces = state.workspaces.monitors[0].workspaces
    #expect(workspaces[0].windows.map(\.column) == [1, 1, 2])
    #expect(workspaces[0].windows.map(\.row) == [1, 2, 1])
    #expect(workspaces[0].windows.map(\.selected) == [true, false, false])
    #expect(workspaces[1].selectedWindowID == nil)
    #expect(workspaces[1].windows.map(\.selected) == [false])
  }

  @Test
  func `Window list reports scratchpad membership`() {
    let shown = WindowID(rawValue: 5)
    let parked = WindowID(rawValue: 6)
    let ordinary = WindowID(rawValue: 7)
    var workspace = Workspace(id: dev, floatingWindows: [shown, ordinary])
    workspace.scratchpadWindows = [parked]
    let monitor = Monitor(id: monitorID, workspaces: [workspace], activeWorkspace: dev)
    let windows = Dictionary(uniqueKeysWithValues: [5, 6, 7].map {
      (WindowID(rawValue: UInt64($0)), window(UInt64($0)))
    })

    let list = makeWindowListSnapshot(
      monitors: [monitor], windows: windows, displayOrder: [monitorID],
      focusedMonitorID: monitorID, scratchpadWindowIDs: [shown, parked]
    )

    #expect(list.windows.map(\.id) == [5, 7, 6])
    #expect(list.windows.map(\.scratchpad) == [true, false, true])
  }

  @Test
  func `Diff reports scratchpad membership toggles without a move`() {
    let old = makeState()
    let toggled = makeState(scratchpad: [4])

    let events = streamEvents(
      from: old, to: EventStreamState(workspaces: old.workspaces, windows: toggled.windows))

    #expect(events.map(\.event) == ["window-changed"])
    #expect(events.first?.window?.id == 4)
    #expect(events.first?.window?.scratchpad == true)
  }

  @Test
  func `Diff reports scratchpad visibility changes`() {
    let old = makeState(active: web)
    let new = makeState(active: web, scratchpad: [4])

    let events = streamEvents(from: old, to: new)

    #expect(events.map(\.event) == ["workspaces-changed", "window-changed"])
    #expect(events.first?.workspaces?.monitors[0].scratchpadShown == true)
    #expect(events.last?.window?.id == 4)
    #expect(events.last?.window?.scratchpad == true)
  }

  @Test
  func `Window list reports process, pinned column, native fullscreen, tabs, and sizes`() {
    let pinnedWindow = WindowID(rawValue: 1)
    let hiddenTab = WindowID(rawValue: 2)
    let shownTab = WindowID(rawValue: 3)
    let stacked = (4...7).map { WindowID(rawValue: UInt64($0)) }
    var pinnedColumn = Column(window: pinnedWindow, width: .fraction(0.55))
    pinnedColumn.pin = .left
    var stack = Column(windows: stacked, focusedWindow: 0, width: .fraction(1.0 / 3))
    // The fullscreen window left the stack; the last one has no stored height yet.
    stack.windowHeights = [stacked[0]: 0.6, stacked[1]: 0.3, stacked[2]: 0.5]
    let workspace = Workspace(id: dev, columns: [
      pinnedColumn,
      Column(
        windows: [hiddenTab, shownTab], focusedWindow: 1, width: .pixels(700),
        display: .tabbed),
      stack,
    ])
    let monitor = Monitor(id: monitorID, workspaces: [workspace], activeWorkspace: dev)
    let windows = Dictionary(uniqueKeysWithValues: [
      (pinnedWindow, window(1, processID: 10)),
      (hiddenTab, window(2, processID: 20)),
      (shownTab, window(3, processID: 30)),
    ] + stacked.map { ($0, window($0.rawValue)) })

    let list = makeWindowListSnapshot(
      monitors: [monitor], windows: windows, displayOrder: [monitorID],
      focusedMonitorID: monitorID, nativeFullscreenWindowIDs: [shownTab, stacked[2]],
      layout: { _ in LayoutSettings(innerHorizontalGap: 10) }
    )

    #expect(list.windows.prefix(3).map(\.pid) == [10, 20, 30])
    #expect(list.windows.prefix(3).map(\.pinned) == [true, false, false])
    #expect(list.windows.prefix(3).map(\.pinEdge) == ["left", nil, nil])
    #expect(list.windows.prefix(3).map(\.nativeFullscreen) == [false, false, true])
    #expect(list.windows.prefix(3).map(\.tab) == [nil, "hidden", "shown"])
    // `set-column-width` takes the window's own width, which leaves out the gaps and the tab indicator.
    let tabWidth = 700 - 20 - Int(tabIndicatorReserve)
    #expect(list.windows.map(\.columnWidth)
      == ["55%", "\(tabWidth)", "\(tabWidth)"] + Array(repeating: "33.3333%", count: 4))
    #expect(list.windows.map(\.windowHeight) == [nil, nil, nil, "44.4444%", "22.2222%", nil, "33.3333%"])
  }

  @Test
  func `Diff reports process, pinned, native fullscreen, tab, and size changes without a move`() {
    let old = makeState()
    let variants = [
      changing(old.windows[0], pid: 7),
      changing(old.windows[0], pinned: true),
      changing(old.windows[0], nativeFullscreen: true),
      changing(old.windows[0], tab: "shown"),
      changing(old.windows[0]) { $0.columnWidth = "60%" },
      changing(old.windows[0]) { $0.windowHeight = "40%" },
      changing(old.windows[0]) { $0.pinEdge = "right" },
    ]

    for variant in variants {
      let events = streamEvents(
        from: old,
        to: EventStreamState(
          workspaces: old.workspaces, windows: [variant] + Array(old.windows.dropFirst()))
      )

      #expect(events.map(\.event) == ["window-changed"])
      #expect(events.first?.window == variant)
    }
  }

  @Test
  func `Diff reports overview open and close as workspace changes and their own events`() {
    let closed = makeState()
    let opened = makeState(overviewOpen: true)

    let opening = streamEvents(from: closed, to: opened)
    #expect(opening.map(\.event) == ["workspaces-changed", "overview-opened"])
    #expect(opening.first?.workspaces?.overviewOpen == true)

    let closing = streamEvents(from: opened, to: closed)
    #expect(closing.map(\.event) == ["workspaces-changed", "overview-closed"])
    #expect(closing.first?.workspaces?.overviewOpen == false)
  }

  private func changing(
    _ window: WindowSnapshot,
    pid: Int32? = nil,
    pinned: Bool = false,
    nativeFullscreen: Bool = false,
    tab: String? = nil,
    _ change: (inout WindowSnapshot) -> Void = { _ in }
  ) -> WindowSnapshot {
    var changed = WindowSnapshot(
      id: window.id, pid: pid, appID: window.appID, appName: window.appName,
      title: window.title, workspace: window.workspace,
      monitorID: window.monitorID, display: window.display,
      column: window.column, row: window.row, floating: window.floating,
      scratchpad: window.scratchpad, pinned: pinned, nativeFullscreen: nativeFullscreen,
      tab: tab, focused: window.focused
    )
    (changed.columnWidth, changed.windowHeight) = (window.columnWidth, window.windowHeight)
    change(&changed)
    return changed
  }

  @Test
  func `Diff reports opened, closed, moved, retitled windows and focus`() {
    let old = makeState()
    let new = makeState(focusedColumn: 1, devColumns: [[2, 5], [3]], titles: [3: "Renamed"])

    let events = streamEvents(from: old, to: new)

    #expect(events.map(\.event) == [
      "workspaces-changed", "window-closed", "window-moved", "window-opened",
      "window-changed", "focus-changed",
    ])
    #expect(events[1].windowID == 1)
    #expect(events[2].window?.id == 2)
    #expect(events[3].window?.id == 5)
    #expect(events[4].window?.title == "Renamed")
    #expect(events[5].windowID == 3)
  }

  @Test
  func `Diff reports windows whose workspace position changed as moved`() {
    let old = makeState()
    let reordered = old.windows.map { window in
      WindowSnapshot(
        id: window.id, pid: window.pid, appID: window.appID, appName: window.appName,
        title: window.title,
        workspace: .init(id: window.workspace.id, name: window.workspace.name,
          position: window.workspace.position + 1),
        monitorID: window.monitorID, display: window.display + 1,
        column: window.column, row: window.row, floating: window.floating,
        scratchpad: window.scratchpad, pinned: window.pinned,
        nativeFullscreen: window.nativeFullscreen, tab: window.tab, focused: window.focused
      )
    }

    let events = streamEvents(from: old, to: EventStreamState(workspaces: old.workspaces, windows: reordered))

    #expect(events.map(\.event) == Array(repeating: "window-moved", count: 4))
  }

  @Test
  func `Diff reports workspace activation once per display`() {
    let events = streamEvents(from: makeState(), to: makeState(active: web))

    let activation = events.filter { $0.event == "workspace-activated" }
    #expect(activation.count == 1)
    #expect(activation.first?.workspace?.id == "web")
    #expect(activation.first?.monitorID == 1)
    #expect(events.last?.event == "focus-changed")
    #expect(events.last?.window == nil)
    #expect(streamEvents(from: makeState(), to: makeState()).isEmpty)
  }

  @Test
  func `Subscriber receives a snapshot then coalesced changes`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(coalescingInterval: .milliseconds(5))
    hub.publish(makeState())
    hub.subscribe(server)

    let snapshot = try readEvents(from: client, count: 1)
    #expect(snapshot.map(\.event) == ["snapshot"])
    #expect(snapshot.first?.windows?.count == 4)
    #expect(snapshot.first?.version == 1)

    // Two quick changes reach the subscriber as one diff from the snapshot.
    hub.publish(makeState(focusedColumn: 1))
    hub.publish(makeState(focusedColumn: 1, titles: [3: "Renamed"]))
    let events = try readEvents(from: client, count: 3)
    #expect(events.map(\.event) == ["workspaces-changed", "window-changed", "focus-changed"])
  }

  @Test
  func `Subscriber learns the idle state after its snapshot, even one published before it`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(coalescingInterval: .milliseconds(1))
    hub.subscribe(server)
    var busy = StreamEvent("busy")
    busy.message = "animation"
    hub.publish(event: busy)
    hub.publish(makeState())
    let events = try readEvents(from: client, count: 2)
    #expect(events.map(\.event) == ["snapshot", "busy"])
    hub.publish(event: StreamEvent("idle"))
    #expect(try readEvents(from: client, count: 1).map(\.event) == ["idle"])
  }

  @Test
  func `A subscriber waiting for its snapshot gets a new idle event once`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(coalescingInterval: .milliseconds(1))
    hub.subscribe(server)
    hub.publish(makeState())
    hub.publish(event: StreamEvent("idle"))
    hub.publish(event: StreamEvent("busy"))
    #expect(try readEvents(from: client, count: 3).map(\.event) == ["snapshot", "idle", "busy"])
  }

  @Test
  func `Subscriber joining during a pending change still starts with its snapshot`() throws {
    let (firstServer, first) = try socketPair()
    let (secondServer, second) = try socketPair()
    defer { Darwin.close(first); Darwin.close(second) }
    let hub = EventStreamHub(coalescingInterval: .seconds(5))
    hub.publish(makeState())
    hub.subscribe(firstServer)
    _ = try readEvents(from: first, count: 1)

    hub.publish(makeState(focusedColumn: 1))
    hub.subscribe(secondServer)

    let joined = try readEvents(from: second, count: 1)
    #expect(joined.map(\.event) == ["snapshot"])
    #expect(joined.first?.windows?.first(where: \.focused)?.id == 3)
    let events = try readEvents(from: first, count: 2)
    #expect(events.map(\.event) == ["workspaces-changed", "focus-changed"])
  }

  @Test
  func `Subscriber joining after changes nobody received starts from the latest state`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(coalescingInterval: .milliseconds(1))
    hub.publish(makeState())
    hub.publish(makeState(focusedColumn: 1))
    hub.subscribe(server)

    let snapshot = try readEvents(from: client, count: 1)
    #expect(snapshot.map(\.event) == ["snapshot"])
    #expect(snapshot.first?.windows?.first(where: \.focused)?.id == 3)
    hub.publish(makeState(focusedColumn: 1, titles: [3: "Renamed"]))
    let events = try readEvents(from: client, count: 1)
    #expect(events.map(\.event) == ["window-changed"])
  }

  @Test
  func `Subscriber after unpublished changes waits for the fresh state`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(coalescingInterval: .milliseconds(1))
    hub.publish(makeState())
    #expect(!hub.hasSubscribers)
    // Nobody listened, so the daemon skipped a change: the kept state is stale.
    hub.forget()
    hub.subscribe(server)
    hub.publish(makeState(focusedColumn: 1))

    let snapshot = try readEvents(from: client, count: 1)
    #expect(snapshot.map(\.event) == ["snapshot"])
    #expect(snapshot.first?.windows?.first(where: \.focused)?.id == 3)
    #expect(hub.hasSubscribers)
  }

  @Test
  func `Subscriber that falls behind is disconnected`() throws {
    let (server, client) = try socketPair()
    defer { Darwin.close(client) }
    let hub = EventStreamHub(maximumPendingBytes: 64)
    hub.publish(makeState())
    hub.subscribe(server)

    var byte: UInt8 = 0
    #expect(Darwin.read(client, &byte, 1) == 0)
  }

  private func socketPair() throws -> (Int32, Int32) {
    var descriptors = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
    try configureNoSigPipe(descriptors[0])
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(descriptors[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    return (descriptors[0], descriptors[1])
  }

  private func readEvents(from descriptor: Int32, count: Int) throws -> [StreamEvent] {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while data.filter({ $0 == 0x0A }).count < count {
      let read = Darwin.read(descriptor, &buffer, buffer.count)
      try #require(read > 0)
      data.append(contentsOf: buffer[..<read])
    }
    return try data.split(separator: 0x0A).map {
      try JSONDecoder().decode(StreamEvent.self, from: Data($0))
    }
  }
}
