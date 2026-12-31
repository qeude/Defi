import ApplicationServices
import DefiConfig
import DefiCore
import DefiModel
@testable import DefiRuntime
import Foundation
import Synchronization
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiUI

struct DaemonDesktopSynchronizationTests {
  @NavigationActor
  private func attachSingleMonitor(
    _ daemon: Daemon, frame: Rect = Rect(x: 0, y: 0, width: 1_000, height: 700)
  ) -> MonitorSnapshot {
    let monitor = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: frame)
    daemon.latestMonitors = [monitor]
    daemon.activeMonitorID = monitor.id
    daemon.state.attachMonitor(monitor.id)
    return monitor
  }

  @Test("The native events that follow a focus Defi asked for share one read")
  func focusEchoesWaitForEachOther() throws {
    let wait = try #require(focusEchoWait(sinceCommandFocus: 0.01, newerHumanIntent: false))
    #expect(abs(wait - 0.035) < 0.001)
    #expect(focusEchoWait(sinceCommandFocus: 0.045, newerHumanIntent: false) == nil, "a slow app waits no longer")
    #expect(focusEchoWait(sinceCommandFocus: 0.01, newerHumanIntent: true) == nil, "a click came since")
    #expect(focusEchoWait(sinceCommandFocus: -1, newerHumanIntent: false) == nil)
  }

  @Test("Only an app Defi did not ask for counts as a newer choice")
  func ownActivationIsNoNewerIntent() {
    let tracker = UserInputTracker(), command = CommandFocus(at: 10, processID: 7)
    func newer(_ processID: pid_t, at time: TimeInterval) -> Bool {
      hasNewerFocusIntent(than: command, input: tracker.snapshot, activation: .init(processID: processID, timestamp: time))
    }
    #expect(!newer(7, at: 10.01), "the app of the window Defi asked for")
    #expect(newer(8, at: 10.01), "another app came forward")
    #expect(!newer(8, at: 9), "it came forward before the command")
    #expect(!hasNewerFocusIntent(than: command, input: tracker.snapshot, activation: nil))
  }

  @Test(arguments: [
    (CenterFocusedColumn.always, UInt64(2), 0.25),
    (CenterFocusedColumn.always, UInt64(3), 0.75),
    (CenterFocusedColumn.never, UInt64(3), 0.5),
    (CenterFocusedColumn.onOverflow, UInt64(2), 0.0),
    (CenterFocusedColumn.onOverflow, UInt64(3), 0.75),
  ])
  @NavigationActor
  func nativeDesktopFocusRespectsConfiguredScroll(
    centering: CenterFocusedColumn, focusedWindow: UInt64, expectedOffset: Double
  ) async throws {
    let directory = URL(filePath: "/tmp/defi-focus-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appending(path: "config.toml")
    let socketURL = directory.appending(path: "daemon.sock")
    let lockURL = directory.appending(path: "daemon.lock")
    let topologyStore = WorkspaceTopologyStore(url: directory.appending(path: "topology.json"))
    try """
      [layout]
      default_column_width = 0.5
      center_focused_column = "\(centering.rawValue)"
      gaps = 0
      [animation]
      enabled = false
      """.write(to: configURL, atomically: true, encoding: .utf8)
    let menuBar = await MainActor.run { MenuBarState(accessibilityState: { .denied }, detectConflictingWindowManagers: { [] }) }
    let publications = Mutex<[Data]>([])

    func exerciseSnapshot() throws {
      let daemon = try makeTestDaemon(
        in: directory, configURL: configURL, topologyStore: topologyStore, menuBar: menuBar,
        workspaceStatePublisher: { data in publications.withLock { $0.append(data) } }
      )
      defer { daemon.flushPendingTopologyWrite() }
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...4).map { id in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app-\(id)", title: "Window \(id)",
          frame: Rect(x: Double(id - 1) * 500, y: 0, width: 500, height: 700), monitorID: monitor.id)
      }
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      focusWindow(WindowID(rawValue: 1), state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [monitor.id: monitor.frame])
      daemon.state.monitors[0].workspaces[0].scrollOffset = 0
      daemon.state.monitors[0].workspaces[0].targetScrollOffset = 0
      #expect(daemon.state.selectedWindowID(on: monitor.id) == WindowID(rawValue: 1))
      #expect(daemon.state.monitors[0].workspaces[0].columns.map(\.width) == Array(repeating: .fraction(0.5), count: 4))

      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: WindowID(rawValue: focusedWindow),
        nativeFocusChanged: true, keyboardFocusIntentTimestamp: 1
      ), nativeFocusWasPending: true)

      #expect(daemon.state.selectedWindowID(on: monitor.id) == WindowID(rawValue: focusedWindow))
      #expect(daemon.state.monitors[0].workspaces[0].focusedColumn == Int(focusedWindow - 1))
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == expectedOffset)
      #expect(daemon.state.monitors[0].workspaces[0].scrollOffset == expectedOffset)
      #expect(publications.withLock { $0.count } == 1)
      daemon.flushPendingTopologyWrite()
      #expect(try topologyStore.load(sessionID: daemon.topologySessionID) == daemon.sessionTopology)
    }

    try exerciseSnapshot()
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    let releasedLock = try DaemonInstanceLock(url: lockURL)
    withExtendedLifetime(releasedLock) {}
  }

  @Test @NavigationActor
  func releaseDropsThePreviewedWindowWithoutWaitingForASnapshot() async throws {
    try await withTestDaemon(prefix: "defi-drop", config: "[layout]\ngaps = 0\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...2).map { id in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app", title: "Window \(id)",
          frame: Rect(x: Double(id - 1) * 500, y: 0, width: 500, height: 700), monitorID: monitor.id)
      }
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      let dragged = WindowID(rawValue: 1)
      daemon.activelyResizedWindowID = dragged
      daemon.proxyPreviewTarget = .column(index: 1)
      daemon.dropPreviewedWindowOnRelease()
      let order = { daemon.state.monitors[0].workspaces[0].columns.flatMap(\.windows) }
      #expect(order() == [WindowID(rawValue: 2), dragged] && daemon.proxyPreviewTarget == nil)

      // A snapshot read while the button was still down arrives after the drop.
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor],
        windows: [Window(id: dragged, appID: "app", title: "Window 1",
          frame: Rect(x: 700, y: 0, width: 500, height: 700), monitorID: monitor.id), windows[1]],
        focusedWindowID: dragged,
        externallyChangedFrames: [dragged: Rect(x: 700, y: 0, width: 500, height: 700)],
        leftMouseButtonDown: true, mouseResizeGestureObserved: true, mouseFocusIntentWindowID: dragged
      ))
      #expect(daemon.activelyResizedWindowID == nil && daemon.proxyPreviewTarget == nil)
      #expect(order() == [WindowID(rawValue: 2), dragged])
    }
  }

  /// A window whose title arrives just after it opens ends where it would have opened with that title.
  @Test(arguments: [
    "[[rules]]\ntitle = \"Web Inspector\"\nworkspace = \"web\"",
    "[[rules]]\ntitle = \"Web Inspector\"\nwindow = \"force-floating\"\nmonitor = \"Second\"",
    // Already floating when it opens.
    "[[rules]]\napp_id = \"dialog\"\nwindow = \"force-floating\"\n[[rules]]\ntitle = \"Web Inspector\"\nmonitor = \"Second\"",
  ])
  @NavigationActor
  func lateTitleRuleMovesTheWindowAsAnOpeningWould(rules: String) async throws {
    struct Outcome: Equatable {
      var monitorID: MonitorID?
      var workspaceID: WorkspaceID?
      var activeWorkspaceID: WorkspaceID?
      var selected: Bool
      var activeMonitorID: MonitorID?
      var floatingFrame: Rect?
    }
    let config = "[workspaces]\nnames = [\"web\"]\n[animation]\nenabled = false\n\(rules)\n"
    func open(late: Bool) async throws -> Outcome {
      try await withTestDaemon(prefix: "defi-late-title", config: config) { daemon in
        daemon.restorationInFlight = true
        let first = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 0, width: 1_000, height: 700), name: "First")
        let second = MonitorSnapshot(id: MonitorID(rawValue: 2), frame: Rect(x: 1_000, y: 0, width: 1_000, height: 700), name: "Second")
        let editor = Window(id: WindowID(rawValue: 1), appID: "app", title: "Editor",
          frame: Rect(x: 0, y: 0, width: 800, height: 700), monitorID: first.id)
        var opened = Window(id: WindowID(rawValue: 2), appID: "dialog", title: late ? "" : "Web Inspector",
          frame: Rect(x: 100, y: 100, width: 400, height: 300), monitorID: first.id)
        @NavigationActor func apply(_ windows: [Window]) {
          daemon.applySnapshot(DesktopSnapshot(monitors: [first, second], windows: windows,
            focusedWindowID: windows.last?.id, nativeFocusChanged: true))
        }
        apply([editor])
        apply([editor, opened])
        if late { opened.title = "Web Inspector"; apply([editor, opened]) }
        let location = daemon.state.location(containing: opened.id)
        return Outcome(
          monitorID: location?.monitorID, workspaceID: location?.workspaceID,
          activeWorkspaceID: daemon.state.monitors.first { $0.id == location?.monitorID }?.activeWorkspace,
          selected: location.map { daemon.state.selectedWindowID(on: $0.monitorID) == opened.id } ?? false,
          activeMonitorID: daemon.activeMonitorID, floatingFrame: daemon.floatingWindowFrames[opened.id]
        )
      }
    }
    let immediate = try await open(late: false)
    #expect(immediate.workspaceID == WorkspaceID(rawValue: "web") || immediate.monitorID == MonitorID(rawValue: 2))
    #expect(try await open(late: true) == immediate)
  }

  @MainActor private final class ObservationTimers {
    private var now = 0.0
    private var pending: [(at: TimeInterval, run: @MainActor @Sendable () -> Void)] = []

    func attach(to platform: MacOSPlatform) {
      let access = ObservationMeasurementAccess()
      access.now = { self.now }
      access.schedule = { delay, run in
        self.pending.append((self.now + Double(delay) / 1_000, run))
        return {}
      }
      platform.observationMeasurementAccess = access
    }

    func advance(to target: TimeInterval) {
      while let next = pending.firstIndex(where: { $0.at <= target }) {
        let timer = pending.remove(at: next)
        now = timer.at
        timer.run()
      }
      now = target
    }
  }

  /// No event Defi observes reports a title set after its window opened.
  @Test(arguments: [true, false])
  @NavigationActor
  func aNewWindowIsReadAgainWhileALateTitleCanStillPlaceIt(hasTitleRule: Bool) async throws {
    let matcher = hasTitleRule ? "title = \"Web Inspector\"" : "app_id = \"other\""
    let config = "[workspaces]\nnames = [\"web\"]\n[animation]\nenabled = false\n[[rules]]\n\(matcher)\nworkspace = \"web\"\n"
    try await withTestDaemon(prefix: "defi-late-title-read", config: config) { daemon in
      daemon.restorationInFlight = true
      let platform = daemon.platform
      let timers = ObservationTimers()
      await timers.attach(to: platform)
      let monitor = attachSingleMonitor(daemon)
      var window = Window(id: WindowID(rawValue: 1), appID: "app", title: "",
        frame: Rect(x: 0, y: 0, width: 800, height: 700), processID: 42, monitorID: monitor.id)
      @NavigationActor func apply(_ windows: [Window]) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows, focusedWindowID: nil))
      }
      @NavigationActor func readProcessIDs(at time: TimeInterval) async -> Set<pid_t> {
        await timers.advance(to: time)
        return platform.snapshotEngine.consumeObservations().topologyProcessIDs
      }
      apply([])
      apply([window])
      #expect(await readProcessIDs(at: 0.2).isEmpty)
      #expect(await readProcessIDs(at: 0.35) == (hasTitleRule ? [42] : []))
      #expect(await readProcessIDs(at: 0.65) == (hasTitleRule ? [42] : []))
      window.title = "Web Inspector"
      apply([window])
      #expect(await readProcessIDs(at: 1).isEmpty)
    }
  }

  /// A restart hands windows over where they are: a floating window parked on an inactive
  /// workspace keeps the frame it returns to, which only the daemon's memory held.
  @Test @NavigationActor
  func restartHandoffKeepsParkedFloatingFrames() async throws {
    let directory = URL(filePath: "/tmp/defi-handoff-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try "[animation]\nenabled = false\n".write(to: directory.appending(path: "config.toml"), atomically: true, encoding: .utf8)
    let menuBar = await MainActor.run { MenuBarState(accessibilityState: { .denied }, detectConflictingWindowManagers: { [] }) }
    let frame = Rect(x: 300, y: 200, width: 400, height: 300)
    let monitor = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 0, width: 1_000, height: 700))
    // Parked at the screen edge, as on an inactive workspace.
    let parked = Window(id: WindowID(rawValue: 7), appID: "app", title: "Tool",
      frame: Rect(x: 999, y: 200, width: 400, height: 300), monitorID: monitor.id,
      floating: true, floatingOrigin: .automatic)
    let first = try makeTestDaemon(in: directory, socketName: "first.sock", lockName: "first.lock", menuBar: menuBar)
    first.state.attachMonitor(monitor.id)
    try discoverWindow(parked, decision: RuleDecision(), state: &first.state)
    first.floatingWindowFrames[parked.id] = frame
    first.saveTopologyForHandoff()

    let next = try makeTestDaemon(in: directory, socketName: "next.sock", lockName: "next.lock", menuBar: menuBar)
    next.restorationInFlight = true
    next.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [parked], focusedWindowID: nil))
    #expect(next.floatingWindowFrames[parked.id] == frame)
  }

  @Test func restartHandsTheKeyboardBackOnlyToTheSelectedHiddenPlaceholder() {
    let placeholder = WindowID(rawValue: 1), other = WindowID(rawValue: 2)
    let workspaceID = WorkspaceID(rawValue: "active")
    var state = RuntimeState(config: Config())
    state.monitors = [Monitor(id: MonitorID(rawValue: 1), workspaces: [Workspace(id: workspaceID, columns: [
      Column(window: placeholder, width: .fraction(1)), Column(window: other, width: .fraction(1)),
    ])], activeWorkspace: workspaceID)]
    state.nativeFullscreenWindowIDs = [placeholder]
    let key = { keyboardPlaceholderAfterRestart($0, state: state, activeNativeFullscreenWindowIDs: $1) }
    #expect(key(placeholder, []) == placeholder)
    #expect(key(nil, []) == nil)
    #expect(key(placeholder, [placeholder]) == nil, "its Space shows")
    #expect(key(other, []) == nil, "not fullscreen")
    state.monitors[0].workspaces[0].focusedColumn = 1
    #expect(key(placeholder, []) == nil, "no longer selected")
  }

  /// A release over a stack the window cannot join changes nothing, also when a late
  /// mouse event makes the next snapshot look like a release-only gesture.
  @Test @NavigationActor
  func rejectedStackDropSurvivesALateGestureSnapshot() async throws {
    let config = "[layout]\ndefault_column_width = 0.5\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-rejected-drop", config: config) { daemon in
      let monitor = attachSingleMonitor(daemon)
      // Frames at the layout's targets: the drag detection compares sizes with them.
      func window(_ id: UInt64, x: Double) -> Window {
        Window(id: WindowID(rawValue: id), appID: "app-\(id)", title: "Window \(id)",
          frame: Rect(x: x, y: 12, width: 480, height: 676), monitorID: monitor.id)
      }
      let f = WindowID(rawValue: 1), g = WindowID(rawValue: 2)
      for discovered in [window(1, x: 12), window(2, x: 508)] {
        try discoverWindow(discovered, decision: RuleDecision(), isNativelyFocused: false, state: &daemon.state)
      }
      focusWindow(g, state: &daemon.state)
      @NavigationActor func columns() -> [[WindowID]] { daemon.state.monitors[0].workspaces[0].columns.map(\.windows) }
      @NavigationActor func sync(gAt x: Double, buttonDown: Bool, gesture: Bool) {
        daemon.applySnapshot(DesktopSnapshot(
          monitors: [monitor], windows: [window(1, x: 12), window(2, x: x)], focusedWindowID: g,
          externallyChangedFrames: gesture ? [g: window(2, x: x).frame] : [:], leftMouseButtonDown: buttonDown,
          mouseResizeGestureObserved: gesture, mouseFocusIntentWindowID: g))
      }
      leftPressPointerTravelled.store(true, ordering: .relaxed)
      defer { leftPressPointerTravelled.store(false, ordering: .relaxed) }
      sync(gAt: 508, buttonDown: false, gesture: false)
      #expect(columns() == [[f], [g]])
      daemon.beginMouseGesture()
      sync(gAt: 260, buttonDown: true, gesture: true)
      let rejected = MouseStackTarget(monitorID: monitor.id, workspaceID: daemon.state.monitors[0].workspaces[0].id, columnIndex: 0, row: 0)
      daemon.proxyPreviewTarget = .rejectedStack(rejected)
      sync(gAt: 20, buttonDown: false, gesture: true)
      #expect(columns() == [[f], [g]], "The rejected drop must change nothing")
      #expect(daemon.platform.frameCoordinatorTrace.contains("mouse-drop window=2 target=rejectedStack"))
      // The release's own mouse event can land after its snapshot and mark the next one.
      sync(gAt: 10, buttonDown: false, gesture: true)
      #expect(columns() == [[f], [g]], "A late gesture snapshot must not reorder the rejected window natively")
    }
  }

  /// A floating window an app opens on another display, such as Settings where the app last
  /// left it, moves to its app's display or else to the active one, frame included, unless
  /// the active display shows a native fullscreen Space.
  @Test(arguments: [("editor", false, true), ("settings", false, true), ("settings", true, false)])
  @NavigationActor
  func newFloatingWindowOpensOnTheActiveDisplay(
    appID: String, activeDisplayIsFullscreen: Bool, moves: Bool
  ) async throws {
    try await withTestDaemon(prefix: "defi-floating-open", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let first = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 0, width: 1_000, height: 700))
      let second = MonitorSnapshot(id: MonitorID(rawValue: 2), frame: Rect(x: 1_000, y: 0, width: 1_000, height: 700))
      let editor = Window(id: WindowID(rawValue: 1), appID: "editor", title: "Editor",
        frame: Rect(x: 1_000, y: 0, width: 800, height: 700), processID: 1, monitorID: second.id)
      let settings = Window(id: WindowID(rawValue: 2), appID: appID, title: "Settings",
        frame: Rect(x: 100, y: 100, width: 400, height: 300), processID: appID == "editor" ? 1 : 2,
        monitorID: first.id, floating: true, floatingOrigin: .automatic)
      @NavigationActor func apply(_ windows: [Window], focused: WindowID) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [first, second], windows: windows,
          activeNativeFullscreenWindowIDs: activeDisplayIsFullscreen ? [editor.id] : [],
          focusedWindowID: focused, nativeFocusChanged: true, frontmostProcessID: windows.last?.processID))
      }
      apply([editor], focused: editor.id)
      daemon.activeMonitorID = second.id
      apply([editor, settings], focused: settings.id)
      #expect(daemon.state.monitorID(containing: settings.id) == (moves ? second.id : first.id))
      #expect(daemon.floatingWindowFrames[settings.id] == Rect(x: moves ? 1_100 : 100, y: 100, width: 400, height: 300))

      // The app grows the window once it has moved (Finder's Settings): its size is the app's.
      var grown = settings
      grown.frame = Rect(x: moves ? 1_100 : 100, y: 100, width: 400, height: 310)
      grown.monitorID = moves ? second.id : first.id
      // The move's write still waits on a commit that the grown height never matches.
      if moves { daemon.platform.targetFrames[settings.id] = Rect(x: 1_100, y: 100, width: 400, height: 300) }
      apply([editor, grown], focused: settings.id)
      #expect(daemon.floatingWindowFrames[settings.id] == grown.frame)
    }
  }

  /// A close that brings a parked column into view while native focus is pending holds that
  /// column back; the snapshot after the focus resolves must still write it.
  @Test @NavigationActor
  func windowHeldBackForPendingNativeFocusIsWrittenOnceFocusResolves() async throws {
    let config = "[layout]\ndefault_column_width = 0.5\ngaps = 0\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-held-back", config: config) { daemon in
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...4).map { id in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app", title: "Window \(id)",
          frame: Rect(x: Double(id - 1) * 500, y: 0, width: 500, height: 700), monitorID: monitor.id)
      }
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      focusWindow(windows[0].id, state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [monitor.id: monitor.frame])
      daemon.state.monitors[0].workspaces[0].scrollOffset = 0
      daemon.state.monitors[0].workspaces[0].targetScrollOffset = 0
      @NavigationActor func sync(_ windows: [Window], focusPending: Bool) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows,
          focusedWindowID: windows[0].id, nativeFocusChanged: focusPending,
          userInputAfterWindowTopology: focusPending), nativeFocusWasPending: focusPending)
      }
      sync(windows, focusPending: false)
      let third = windows[2].id
      #expect(daemon.platform.lastHiddenWindowIDs == [third, windows[3].id])
      daemon.needsDesktopSync = false
      sync([windows[0], windows[2], windows[3]], focusPending: true)
      #expect(daemon.platform.lastHiddenWindowIDs.contains(third), "Held back while the focus the user asked for resolves")
      #expect(daemon.needsDesktopSync, "Nothing else is coming to write the window that should now show")
      sync([windows[0], windows[2], windows[3]], focusPending: false)
      #expect(daemon.platform.lastHiddenWindowIDs == [windows[3].id])
      #expect((daemon.platform.targetFrames[third]?.x ?? .infinity) < monitor.frame.width)
    }
  }

  /// With the keyboard left in a window parked on another workspace, a background app's window
  /// opening alone into the active workspace is selected and must take the keyboard; one opening
  /// next to a selected window stays unfocused.
  @Test(arguments: [true, false])
  @NavigationActor
  func backgroundWindowOpeningIntoTheEmptyActiveWorkspaceTakesFocus(activeWorkspaceIsEmpty: Bool) async throws {
    try await withTestDaemon(prefix: "defi-empty-open", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let editor = Window(id: WindowID(rawValue: 1), appID: "editor", title: "Editor",
        frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: 1, monitorID: monitor.id)
      let opened = Window(id: WindowID(rawValue: 2), appID: "background", title: "Opened",
        frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: 2, monitorID: monitor.id)
      @NavigationActor func apply(_ windows: [Window]) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows, focusedWindowID: editor.id, frontmostProcessID: 1))
      }
      apply([editor])
      if activeWorkspaceIsEmpty {
        daemon.state.monitors[0].activeWorkspace = try #require(daemon.state.monitors[0].workspaces.last?.id)
      }
      failNativeFocus(on: daemon.platform, except: editor, among: [editor, opened])
      apply([editor, opened])
      await settleNativeFocus(on: daemon.platform)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == (activeWorkspaceIsEmpty ? opened.id : editor.id))
      #expect(daemon.platform.frameCoordinatorTrace.contains("opening-focus window=2") == activeWorkspaceIsEmpty)
      #expect(!daemon.platform.frameCoordinatorTrace.contains("focus-recovery"),
        "A failed opening focus keeps the opened window selected, so native focus stays off the editor")
    }
  }

  /// Six windows an app opens together, listed as macOS returned them in the reported runs: one snapshot, or two,
  /// even with an early window read last, and the app in front only for the second and the keyboard already in its last window.
  @Test(arguments: [
    [[7, 2, 3, 4, 5, 6]], [[2, 7, 6, 5, 4, 3]], [[3, 2], [7, 6, 5, 4]], [[7, 6, 5, 3, 2], [4]],
  ] as [[[UInt64]]], [false, true])
  @NavigationActor
  func windowsOpenedTogetherLineUpInOpeningOrderWithTheKeyboardOnTheLast(
    snapshots: [[UInt64]], appComesToTheFront: Bool
  ) async throws {
    try await withTestDaemon(prefix: "defi-opened-together", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      @NavigationActor func window(_ id: UInt64) -> Window {
        Window(id: WindowID(rawValue: id), appID: id == 1 ? "editor" : "app", title: "Window \(id)",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: id == 1 ? 1 : 2, monitorID: monitor.id)
      }
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [window(1)],
        focusedWindowID: WindowID(rawValue: 1), frontmostProcessID: 1))
      daemon.state.monitors[0].activeWorkspace = try #require(daemon.state.monitors[0].workspaces.last?.id)
      var listed: [UInt64] = [1]
      for (index, opened) in snapshots.enumerated() {
        listed = opened + listed
        let inFront = appComesToTheFront && index > 0
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: listed.map(window),
          focusedWindowID: WindowID(rawValue: inFront ? 7 : 1), frontmostProcessID: inFront ? 2 : 1))
      }
      let workspace = try #require(daemon.state.monitors[0].workspaces.first { $0.id == daemon.state.monitors[0].activeWorkspace })
      #expect(workspace.columns.flatMap(\.windows).map(\.rawValue) == [2, 3, 4, 5, 6, 7])
      #expect(daemon.state.selectedWindowID(on: monitor.id)?.rawValue == 7)
      let requests = daemon.platform.frameCoordinatorTrace.split(separator: "\n").filter { $0.contains("opening-focus window=") }
      #expect(requests.last?.hasSuffix("window=7") == true, "An older request must not keep the keyboard on an earlier window")
    }
  }

  /// The app also opens a window on the other display: the keyboard stays on the one in use.
  @Test @NavigationActor
  func windowsOpenedTogetherOnTwoDisplaysKeepTheKeyboardOnTheActiveOne() async throws {
    try await withTestDaemon(prefix: "defi-opened-two-displays", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitors = [1, 2].map { MonitorSnapshot(id: MonitorID(rawValue: $0), frame: Rect(x: Double($0 - 1) * 1_000, y: 0, width: 1_000, height: 700)) }
      @NavigationActor func window(_ id: UInt64, on monitor: Int) -> Window {
        Window(id: WindowID(rawValue: id), appID: "app\(id)", title: "Window \(id)", frame: monitors[monitor].frame,
          processID: id == 1 ? 1 : 2, monitorID: monitors[monitor].id)
      }
      let editor = window(1, on: 1)
      daemon.applySnapshot(DesktopSnapshot(monitors: monitors, windows: [editor], focusedWindowID: editor.id, frontmostProcessID: 1))
      daemon.activeMonitorID = monitors[0].id
      daemon.applySnapshot(DesktopSnapshot(monitors: monitors, windows: [editor, window(2, on: 0), window(3, on: 1)],
        focusedWindowID: editor.id, frontmostProcessID: 1))
      #expect(daemon.activeMonitorID == monitors[0].id)
      #expect(daemon.platform.frameCoordinatorTrace.contains("opening-focus window=2"))
    }
  }

  /// A rule sends one window of the burst to an inactive workspace, on either display: it opens there unseen.
  @Test(arguments: [true, false]) @NavigationActor
  func windowsOpenedTogetherLeaveOtherWorkspacesInactive(onActiveDisplay: Bool) async throws {
    let config = "[animation]\nenabled = false\n[workspaces]\nnames = [\"side\"]\n[[rules]]\ntitle = \"Window 3\"\nworkspace = \"side\"\n"
    try await withTestDaemon(prefix: "defi-opened-ruled", config: config) { daemon in
      daemon.restorationInFlight = true
      let monitors = [1, 2].map { MonitorSnapshot(id: MonitorID(rawValue: $0), frame: Rect(x: Double($0 - 1) * 1_000, y: 0, width: 1_000, height: 700)) }
      daemon.applySnapshot(DesktopSnapshot(monitors: monitors, windows: [], focusedWindowID: nil, frontmostProcessID: 1))
      let side = WorkspaceID(rawValue: "side")
      let owner = try #require(daemon.state.monitors.firstIndex { $0.workspaces.contains { $0.id == side } })
      daemon.state.monitors[owner].activeWorkspace = try #require(daemon.state.monitors[owner].workspaces.last?.id)
      let used = onActiveDisplay ? owner : 1 - owner
      @NavigationActor func window(_ id: UInt64, on monitor: Int) -> Window {
        Window(id: WindowID(rawValue: id), appID: "app\(id)", title: "Window \(id)", frame: monitors[monitor].frame,
          processID: id == 1 ? 1 : 2, monitorID: monitors[monitor].id)
      }
      let editor = window(1, on: 1 - used)
      daemon.applySnapshot(DesktopSnapshot(monitors: monitors, windows: [editor], focusedWindowID: editor.id, frontmostProcessID: 1))
      daemon.activeMonitorID = monitors[used].id
      let shown = daemon.state.monitors.map(\.activeWorkspace)
      daemon.applySnapshot(DesktopSnapshot(monitors: monitors, windows: [editor, window(2, on: used), window(3, on: used)],
        focusedWindowID: editor.id, frontmostProcessID: 1))
      #expect(daemon.state.location(containing: WindowID(rawValue: 3))?.workspaceID == side)
      #expect(daemon.state.monitors.map(\.activeWorkspace) == shown)
      #expect(daemon.state.selectedWindowID(on: monitors[used].id)?.rawValue == 2)
    }
  }

  /// macOS replaces the first window by a tab of it before the app comes to the front: the next one still follows.
  @Test @NavigationActor
  func windowsOpenedTogetherFollowAWindowReplacedByItsTab() async throws {
    try await withTestDaemon(prefix: "defi-opened-tab", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      @NavigationActor func apply(_ ids: [UInt64], replacing replacements: [WindowID: WindowID] = [:]) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: ids.map { id in
          Window(id: WindowID(rawValue: id), appID: "app", title: "Window \(id)", frame: Rect(x: 0, y: 0, width: 500, height: 700),
            processID: 2, monitorID: monitor.id)
        }, focusedWindowID: nil, windowIDReplacements: replacements, frontmostProcessID: 1))
      }
      apply([])
      apply([2])
      apply([3, 4], replacing: [WindowID(rawValue: 2): WindowID(rawValue: 3)])
      #expect(daemon.state.selectedWindowID(on: monitor.id)?.rawValue == 4)
      #expect(daemon.platform.frameCoordinatorTrace.contains("opening-focus window=4"))
    }
  }

  /// The app comes to the front while macOS still reports the keyboard in the first window of the burst.
  /// After a key press such as Command-`, or a click on it even before Defi found the windows, it is no late report.
  @Test(arguments: [(false, false), (true, false), (false, true)]) @NavigationActor
  func windowsOpenedTogetherOutliveALateReportOfTheFirst(pressed: Bool, clickedBeforeDiscovery: Bool) async throws {
    try await withTestDaemon(prefix: "defi-opened-late-report", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...3).map { id in
        Window(id: WindowID(rawValue: id), appID: "app", title: "Window \(id)", frame: Rect(x: 0, y: 0, width: 500, height: 700),
          processID: 2, monitorID: monitor.id)
      }
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [], focusedWindowID: nil, frontmostProcessID: 1))
      let tracker = daemon.platform.userInputTracker
      tracker.activeProcessID = 2
      tracker.recordApplicationActivation(processID: 2)
      daemon.platform.presentationStatus.frontmostProcessID = 2
      let activation = try #require(tracker.snapshot.applicationActivation)
      @NavigationActor func apply(focused: Window) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows, focusedWindowID: focused.id,
          nativeFocusChanged: true, nativeFocusIsApplicationActivation: true,
          applicationActivationTimestamp: activation.timestamp,
          mouseFocusIntentWindowID: clickedBeforeDiscovery ? windows[0].id : nil, frontmostProcessID: 2))
      }
      if pressed {
        apply(focused: windows[2])
        tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, press: true)
      }
      apply(focused: windows[0])
      #expect(daemon.state.selectedWindowID(on: monitor.id) == windows[pressed || clickedBeforeDiscovery ? 0 : 2].id)
      #expect(daemon.platform.frameCoordinatorTrace.contains("opening-focus window=3") != (pressed || clickedBeforeDiscovery))
    }
  }

  /// An app opens a dialog, then a document, and comes to the front with the keyboard in the dialog: it stays there,
  /// even when Defi was already giving the keyboard to a document the app had just opened in an empty workspace.
  @Test(arguments: [(false, false), (true, false), (true, true)]) @NavigationActor
  func aDialogOpenedWithADocumentKeepsTheKeyboard(together: Bool, afterAnother: Bool) async throws {
    try await withTestDaemon(prefix: "defi-opened-dialog", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      @NavigationActor func window(_ id: UInt64, dialog: Bool = false) -> Window {
        Window(id: WindowID(rawValue: id), appID: id == 1 ? "editor" : "app", title: "Window \(id)",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: id == 1 ? 1 : 2,
          monitorID: monitor.id, floating: dialog, floatingOrigin: dialog ? .automatic : nil)
      }
      let editor = window(1), dialog = window(3, dialog: true), document = window(4)
      @NavigationActor func applyInBackground(_ windows: [Window]) {
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows, focusedWindowID: editor.id, frontmostProcessID: 1))
      }
      var listed = [editor]
      applyInBackground(listed)
      if afterAnother {
        daemon.state.monitors[0].activeWorkspace = try #require(daemon.state.monitors[0].workspaces.last?.id)
        listed.append(window(2))
        applyInBackground(listed)
      }
      if !together { applyInBackground(listed + [dialog]) }
      let tracker = daemon.platform.userInputTracker
      tracker.activeProcessID = 2
      tracker.recordApplicationActivation(processID: 2)
      daemon.platform.presentationStatus.frontmostProcessID = 2
      let activation = try #require(tracker.snapshot.applicationActivation)
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: listed + [dialog, document], focusedWindowID: dialog.id,
        nativeFocusChanged: true, nativeFocusIsApplicationActivation: true,
        applicationActivationTimestamp: activation.timestamp, frontmostProcessID: 2))
      #expect(daemon.state.selectedWindowID(on: monitor.id) == dialog.id)
      #expect(!daemon.platform.frameCoordinatorTrace.contains("opening-focus window=4"))
    }
  }

  /// Reads left for later wait out the overlay motion on the timer: a tick at once would find
  /// them still barred and ask again, over and over until the motion ends.
  @Test(arguments: [true, false])
  @NavigationActor
  func deferredReadsRetryAtOnceOnlyWhenNothingMoves(overlayMoving: Bool) async throws {
    try await withTestDaemon(prefix: "defi-deferred-reads", config: "[animation]\nenabled = false\n") { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      daemon.platform.snapshotEngine.overlayMoving = { overlayMoving }
      daemon.platform.snapshotEngine.deferredFreshReadProcessIDs = [1]
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [], focusedWindowID: nil))
      #expect(daemon.needsDesktopSync)
      #expect(daemon.tickScheduled != overlayMoving)
    }
  }

  /// The end of a motion says so itself: a sync that waits for it leaves the processor asleep meanwhile.
  @Test @NavigationActor
  func aSyncBarredByAMotionDoesNotPoll() async throws {
    try await withTestDaemon(prefix: "defi-barred-sync", config: "[animation]\nenabled = false\n") { daemon in
      daemon.windowManagementStarted = true
      let monitor = attachSingleMonitor(daemon)
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [], focusedWindowID: nil))
      daemon.platform.snapshotEngine.overlayMoving = { true }
      daemon.needsDesktopSync = true
      daemon.tick()
      #expect(daemon.needsDesktopSync)
      #expect(daemon.timerFrequencyHz == 0)
      // A layout applied meanwhile arms the timer again: it must not wait for the idle one.
      let now = ProcessInfo.processInfo.systemUptime
      daemon.nextPeriodicWindowRefreshAt = now + 30
      daemon.nextWindowListRefreshAt = now + 30
      daemon.nextApplicationInventoryRefreshAt = now + 30
      #expect(daemon.idleTickDelay(now: now) <= 0.5)
      #expect(daemon.idleTickDelay(now: now + 1) == 0, "Overdue, the waiting tick still comes first")
    }
  }

  /// The selected window's neighbor takes the reveal after a close; when that write fails, the window
  /// the app chose itself must not get focus back from Defi.
  @Test @NavigationActor
  func failedCloseRevealKeepsNativeFocusOffTheAppsChoice() async throws {
    let config = "[layout]\ndefault_column_width = 0.5\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-close-reveal", config: config) { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...3).map { id in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app\(id)", title: "Window \(id)",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: pid_t(id), monitorID: monitor.id)
      }
      let (closed, neighbor, appChoice) = (windows[0], windows[1], windows[2])
      for window in [neighbor, closed] {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      #expect(daemon.state.selectedWindowID(on: monitor.id) == closed.id)
      failNativeFocus(on: daemon.platform, except: appChoice, among: [neighbor, appChoice])
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [neighbor], focusedWindowID: nil,
        removedWindowIDs: [closed.id], frontmostProcessID: appChoice.processID))
      await settleNativeFocus(on: daemon.platform)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == neighbor.id)
      #expect(daemon.platform.frameCoordinatorTrace.contains("close-focus-reveal window=2"))
      #expect(!daemon.platform.frameCoordinatorTrace.contains("focus-recovery"),
        "A failed reveal keeps the neighbor selected, so native focus stays off the app's choice")
    }
  }

  /// macOS hands the keyboard to a window of its choice in the very snapshot that drops the closed
  /// one. Whichever window Defi selects then must be the one that gets the keyboard.
  @Test(arguments: [
    (nil, false), (.keyboard, false), (.mouse(windowID: WindowID(rawValue: 1)), false), (.mouse(windowID: WindowID(rawValue: 1)), true),
  ] as [(UserInputTracker.FocusIntentSource?, Bool)])
  @NavigationActor
  func closeRevealReclaimsTheKeyboardFromAFocusDefiRefuses(
    intent: UserInputTracker.FocusIntentSource?, clickAlreadyHandled: Bool
  ) async throws {
    let config = "[layout]\ndefault_column_width = 0.5\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-close-contested", config: config) { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let windows = [(1, 1), (2, 2), (3, 1)].map { id, pid in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app\(pid)", title: "Window \(id)",
          frame: Rect(x: 0, y: 0, width: 500, height: 700), processID: pid_t(pid), monitorID: monitor.id)
      }
      let (appChoice, neighbor, closed) = (windows[0], windows[1], windows[2])
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      failNativeFocus(on: daemon.platform, except: appChoice, among: [neighbor, appChoice])
      let asksForNeighbor = Mutex(false)
      daemon.platform.focusWriter.operations.raise = { @Sendable element in
        if CFEqual(element, AXUIElementCreateApplication(-2)) { asksForNeighbor.withLock { $0 = true } }
        return .cannotComplete
      }
      let now = ProcessInfo.processInfo.systemUptime
      var clickedWindowID: WindowID?
      if case .mouse(let windowID) = intent { clickedWindowID = windowID }
      if clickAlreadyHandled { daemon.consumedMouseFocusIntentTimestamp = now }
      daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: [appChoice, neighbor],
        focusedWindowID: appChoice.id, nativeFocusChanged: true, removedWindowIDs: [closed.id],
        leftMouseButtonDown: clickedWindowID != nil && !clickAlreadyHandled, mouseFocusIntentWindowID: clickedWindowID,
        mouseFocusIntentTimestamp: clickedWindowID.map { _ in now }, keyboardFocusIntentTimestamp: intent == .keyboard ? now : nil,
        frontmostProcessID: appChoice.processID), nativeFocusWasPending: true)
      await settleNativeFocus(on: daemon.platform)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == (intent == .keyboard ? appChoice.id : neighbor.id))
      #expect(asksForNeighbor.withLock { $0 } == (intent == nil || clickAlreadyHandled), "Defi asks for the keyboard for the neighbor")
    }
  }

  /// The selected window closes while its own focus event is pending: the neighbor the close
  /// reveals must move with the reveal, not a snapshot later after the hole stayed open.
  @Test @NavigationActor
  func closeRevealWritesTheNeighborWhileTheClosedWindowsFocusEventIsPending() async throws {
    let config = "[layout]\ndefault_column_width = 0.75\ngaps = 0\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-close-reveal-pending", config: config) { daemon in
      let monitor = attachSingleMonitor(daemon)
      let windows = (1...2).map { id in
        Window(id: WindowID(rawValue: UInt64(id)), appID: "app\(id)", title: "Window \(id)",
          frame: Rect(x: 0, y: 0, width: 750, height: 700), processID: pid_t(id), monitorID: monitor.id)
      }
      let (neighbor, closed) = (windows[0], windows[1])
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      failNativeFocus(on: daemon.platform, except: closed, among: windows)
      @NavigationActor func sync(_ windows: [Window], removed: Set<WindowID> = [], focusPending: Bool) {
        daemon.platform.nativeFocusEventPending = focusPending
        daemon.applySnapshot(DesktopSnapshot(monitors: [monitor], windows: windows,
          focusedWindowID: removed.isEmpty ? closed.id : nil, removedWindowIDs: removed,
          frontmostProcessID: closed.processID), nativeFocusWasPending: focusPending)
      }
      sync(windows, focusPending: false)
      #expect(try #require(daemon.platform.targetFrames[neighbor.id]).x < 0)
      sync([neighbor], removed: [closed.id], focusPending: true)
      #expect(daemon.platform.frameCoordinatorTrace.contains("close-focus-reveal window=1"))
      #expect(!daemon.platform.heldBackWindowIDs.contains(neighbor.id),
        "The reveal writes the neighbor at once instead of holding it for the next snapshot")
      #expect((daemon.platform.targetFrames[neighbor.id]?.x ?? -.infinity) >= 0)
    }
  }

  /// Every app activates but never takes the window, as a slow app can; `answering` alone reports focus.
  @NavigationActor
  private func failNativeFocus(on platform: MacOSPlatform, except answering: Window, among windows: [Window]) {
    let answeringElement = AXUIElementCreateApplication(-answering.processID!)
    for window in windows {
      let pid = window.processID!
      platform.elements[window.id] = window.id == answering.id ? answeringElement : AXUIElementCreateApplication(-pid)
      platform.processIDs[window.id] = pid
      platform.applications[pid] = AXUIElementCreateApplication(-pid)
    }
    platform.lastNativeFocusedWindowID = answering.id
    platform.presentationStatus.frontmostProcessID = answering.processID
    platform.focusWriter.operations = AXFocusOperations(
      targetIsFocused: { element, _ in CFEqual(element, answeringElement) },
      setMain: { _ in .cannotComplete }, raise: { _ in .cannotComplete }, applicationIsActive: { _ in true },
      awaitFrontmostProcess: { _, _, _ in }, prepareActivation: { { _ in .success } }, activateApplication: { _ in true },
      withTimeout: { _, _, perform in perform() })
  }

  /// Lets a focus write complete and the recovery its completion may start submit.
  @NavigationActor
  private func settleNativeFocus(on platform: MacOSPlatform) async {
    for _ in 0..<2 {
      platform.focusWriter.queue.sync {}
      await withCheckedContinuation { done in NavigationActor.enqueue { done.resume() } }
    }
  }

  @Test func displayShowingAFullscreenSpaceGetsNoBorderOrDim() {
    let id = { WindowID(rawValue: $0) }
    let monitors: [WindowID: MonitorID] = [id(1): MonitorID(rawValue: 1), id(2): MonitorID(rawValue: 1),
      id(3): MonitorID(rawValue: 2)]
    let assignments = [1, 3].map { FrameAssignment(windowID: id($0), frame: Rect(x: 0, y: 0, width: 10, height: 10)) }
    let shown = borderAssignmentsOutsideFullscreen(
      assignments, fullscreenWindowIDs: [id(2)], monitorOf: { monitors[$0] })
    #expect(shown.map(\.windowID) == [id(3)])
  }

  @Test @NavigationActor
  func sameAppNativeFocusFollowsRecentUserPressWithoutActivationOrCommandTab() async throws {
    try await withTestDaemon(
      prefix: "defi-same-app-focus",
      config: "[layout]\ndefault_column_width = 1.0\ngaps = 0\n[animation]\nenabled = false\n"
    ) { daemon in
      daemon.restorationInFlight = true
      let monitor = attachSingleMonitor(daemon)
      let first = Window(
        id: WindowID(rawValue: 1), appID: "com.apple.TextEdit", title: "Doc 1",
        frame: Rect(x: 0, y: 0, width: 1_000, height: 700), processID: 42, monitorID: monitor.id
      )
      let second = Window(
        id: WindowID(rawValue: 2), appID: "com.apple.TextEdit", title: "Doc 2",
        frame: Rect(x: 1_000, y: 0, width: 1_000, height: 700), processID: 42, monitorID: monitor.id
      )
      let otherApp = Window(
        id: WindowID(rawValue: 3), appID: "com.apple.Safari", title: "Safari",
        frame: Rect(x: 2_000, y: 0, width: 1_000, height: 700), processID: 99, monitorID: monitor.id
      )
      let windows = [first, second, otherApp]
      for window in windows {
        try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      focusWindow(first.id, state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [monitor.id: monitor.frame])
      daemon.state.monitors[0].workspaces[0].scrollOffset = 0
      daemon.state.monitors[0].workspaces[0].targetScrollOffset = 0
      let now = ProcessInfo.processInfo.systemUptime

      // Unsolicited same-app focus without recent user press stays ignored.
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: second.id,
        nativeFocusChanged: true, frontmostProcessID: 42
      ), nativeFocusWasPending: true)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == first.id)

      // Recent key/modifier press (e.g. Command-backtick or rcmd) lets same-app focus scroll to Doc 2.
      daemon.platform.userInputTracker.record(timestamp: now, press: true)
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: second.id,
        nativeFocusChanged: true, frontmostProcessID: 42
      ), nativeFocusWasPending: true)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == second.id)
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == 1.0)

      // Another app without an activation event still stays ignored despite the recent press.
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: otherApp.id,
        nativeFocusChanged: true, frontmostProcessID: 99
      ), nativeFocusWasPending: true)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == second.id)

      // While Overview is open, same-app focus does not steal selection.
      daemon.overviewOpenedAt = now
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: first.id,
        nativeFocusChanged: true, frontmostProcessID: 42
      ), nativeFocusWasPending: true)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == second.id)
      daemon.overviewOpenedAt = nil

      // A stale press older than the last Defi command does not accept same-app focus.
      daemon.latestCommandInputTimestamp = now + 0.1
      daemon.applySnapshot(DesktopSnapshot(
        monitors: [monitor], windows: windows, focusedWindowID: first.id,
        nativeFocusChanged: true, frontmostProcessID: 42
      ), nativeFocusWasPending: true)
      #expect(daemon.state.selectedWindowID(on: monitor.id) == second.id)
    }
  }

  /// An inventory lists every window again, so the window-list watchdog starts over with it.
  @Test @NavigationActor
  func inventoryRefreshRestartsTheWindowListWatchdog() async throws {
    try await withTestDaemon { daemon in
      let snapshot = DesktopSnapshot(monitors: [attachSingleMonitor(daemon)], windows: [], focusedWindowID: nil)
      daemon.nextWindowListRefreshAt = 1
      daemon.applySnapshot(snapshot)
      #expect(daemon.nextWindowListRefreshAt == 1)
      daemon.applySnapshot(snapshot, forceFullWindowRefresh: true, forceApplicationInventoryRefresh: true)
      #expect(daemon.nextWindowListRefreshAt > 1)
    }
  }
}
