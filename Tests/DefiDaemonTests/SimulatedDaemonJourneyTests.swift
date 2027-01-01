import ApplicationServices
import DefiConfig
import DefiCore
import DefiIPC
import DefiModel
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiRuntime
@testable import DefiUI

/// Headless end-to-end journeys exercising the real `Daemon`, `RuntimeState`, layout engine,
/// parking, focus, drag preview, scroll gestures, and overview against `SimulatedDesktop`.
/// Overview steps in simulated mode drive `Daemon.editLayoutFromOverview` directly without
/// ordering `OverviewPanel` on screen.
struct SimulatedDaemonJourneyTests {
  private func monitor(_ id: UInt64, x: Double = 0, y: Double = 0, width: Double = 1_440, height: Double = 900,
    name: String) -> MonitorSnapshot {
    MonitorSnapshot(id: MonitorID(rawValue: id), frame: Rect(x: x, y: y + 25, width: width, height: height - 25),
      physicalFrame: Rect(x: x, y: y, width: width, height: height), name: name)
  }

  /// A desk as arranged in System Settings, the main display first, and what the daemon lays out in: the
  /// staircase, or the desk itself while System Settings is open.
  struct Desk: CustomTestStringConvertible, Sendable {
    let name: String
    let displays: [Rect]
    /// Where the second display is, seen from the main one.
    let direction: String
    var staircase = true
    var testDescription: String { name + (staircase ? "" : ", no staircase") }

    static let all: [Desk] = [
      Desk(name: "same size, right", displays: [size(1_440, 900), size(1_440, 900, x: 1_440)], direction: "right"),
      Desk(name: "taller, right", displays: [size(1_440, 900), size(2_560, 1_440, x: 1_440, y: -300)], direction: "right"),
      Desk(name: "smaller, left", displays: [size(2_560, 1_440), size(1_280, 800, x: -1_280, y: 400)], direction: "left"),
      Desk(name: "narrower, centered below", displays: [size(3_200, 1_800), size(1_920, 860, x: 640, y: 1_800)], direction: "down"),
      Desk(name: "wider, above", displays: [size(1_440, 900), size(2_560, 1_440, x: -560, y: -1_440)], direction: "up"),
      Desk(name: "one on each side",
        displays: [size(1_440, 900), size(1_440, 900, x: 1_440), size(1_440, 900, x: -1_440)], direction: "right"),
    ].flatMap { desk in
      var unisolated = desk
      unisolated.staircase = false
      return [desk, unisolated]
    }

    private static func size(_ width: Double, _ height: Double, x: Double = 0, y: Double = 0) -> Rect {
      Rect(x: x, y: y, width: width, height: height)
    }
  }

  @NavigationActor
  private func withDesktop(_ desk: Desk, config: String = "", _ body: (SimulatedDesktop) async throws -> Void) async throws {
    let frames = Dictionary(uniqueKeysWithValues: desk.displays.enumerated().map { (MonitorID(rawValue: UInt64($0 + 1)), $1) })
    let technical = desk.staircase ? isolatedDisplayArrangement(frames, primary: MonitorID(rawValue: 1)) : frames
    let monitors = technical.sorted { $0.key.rawValue < $1.key.rawValue }.map { id, frame in
      monitor(id.rawValue, x: frame.x, y: frame.y, width: frame.width, height: frame.height, name: "Display \(id.rawValue)")
    }
    try await withDesktop(config: config, monitors: monitors) { desktop in
      desktop.daemon.displayDeskFrames = frames
      try await body(desktop)
    }
  }

  /// Every hidden window waits outside all displays but its own.
  @NavigationActor
  private func expectNoLeak(_ desktop: SimulatedDesktop, _ step: String, sourceLocation: SourceLocation = #_sourceLocation) {
    for window in desktop.windows.values where window.isHidden {
      for monitor in desktop.monitors where monitor.id != desktop.monitorID(containing: window.id) {
        let other = monitor.physicalFrame, frame = window.frame
        #expect(frame.maxX <= other.x || frame.x >= other.maxX || frame.maxY <= other.y || frame.y >= other.maxY,
          "\(step): hidden window \(frame) leaked onto \(monitor.name ?? "") \(other)", sourceLocation: sourceLocation)
      }
    }
  }

  @NavigationActor
  private func withDesktop(
    config: String = "", monitors: [MonitorSnapshot]? = nil,
    _ body: (SimulatedDesktop) async throws -> Void
  ) async throws {
    let desktop = if let monitors { try await SimulatedDesktop.make(config: config, monitors: monitors) }
      else { try await SimulatedDesktop.make(config: config) }
    defer { desktop.cleanup() }
    try await body(desktop)
  }

  @Test @NavigationActor
  func mouseButtonsNavigateTheActiveMonitorThroughTheHotKeyCommandPath() async throws {
    let displays = [monitor(1, name: "left"), monitor(2, x: 1_440, name: "right")]
    try await withDesktop(config: "[keys]\nmouseback = \"focus-column left\"\nmouseforward = \"focus-column right\"\n",
      monitors: displays) { desktop in
      let a = desktop.openWindow(on: displays[0].id)
      let b = desktop.openWindow(on: displays[0].id)
      let other = desktop.openWindow(on: displays[1].id)
      desktop.daemon.activeMonitorID = displays[0].id
      try desktop.run("focus-column first")
      #expect(desktop.selectedWindowID() == a)
      let bindings = Dictionary(uniqueKeysWithValues: desktop.daemon.config.mouseBindings.compactMap { accelerator, command in
        MouseButtonKey(accelerator: accelerator, aliases: [:]).map { ($0, command) }
      })
      let input = InputMonitor(bindings: [:], mouseBindings: bindings,
        userInputTracker: desktop.daemon.platform.userInputTracker, pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false,
        deliver: { invocation in NavigationActor.assumeIsolated { desktop.daemon.enqueueHotKey(invocation) } },
        deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
      for (button, selected) in [(4, b), (3, a)] {
        let event = try #require(CGEvent(source: nil))
        event.type = .otherMouseDown
        event.flags = []
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        event.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        #expect(input.intercept(type: .otherMouseDown, event: event) == nil)
        #expect(input.intercept(type: .otherMouseUp, event: event) == nil)
        #expect(desktop.selectedWindowID() == selected)
        #expect(desktop.selectedWindowID(on: displays[1].id) == other)
      }
      #expect(desktop.daemon.processedHotKeyCount == 2)
    }
  }

  @Test(arguments: ["", "alt-"]) @NavigationActor
  func mouseRecentWindowsConfirmsTheSelectedWindowOnRelease(modifier: String) async throws {
    let accelerator = modifier + "mouseback"
    try await withDesktop(config: "[keys]\n\(accelerator) = \"recent-windows next\"\n") { desktop in
      let a = desktop.openWindow(), b = desktop.openWindow()
      try desktop.run("focus-window-id \(a.rawValue)")
      try desktop.run("focus-window-id \(b.rawValue)")
      #expect(desktop.selectedWindowID() == b)
      let key = try #require(MouseButtonKey(accelerator: accelerator, aliases: [:]))
      let input = InputMonitor(bindings: [:], mouseBindings: [key: "recent-windows next"],
        userInputTracker: desktop.daemon.platform.userInputTracker, pointerMotionTracker: PointerMotionTracker(),
        tracksPointerWindowTransitions: false,
        deliver: { invocation in NavigationActor.assumeIsolated { desktop.daemon.enqueueHotKey(invocation) } },
        deliverOverview: { _ in }, deliverPointerMotion: { _ in }, tapReenabled: { _ in })
      let event = try #require(CGEvent(source: nil))
      event.type = .otherMouseDown
      event.flags = CGEventFlags(rawValue: key.modifierBits)
      event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(key.buttonNumber))
      event.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
      #expect(input.intercept(type: event.type, event: event) == nil)
      #expect(desktop.daemon.recentWindows.isOpen)
      #expect(desktop.selectedWindowID() == b)
      event.type = .otherMouseUp
      #expect(input.intercept(type: event.type, event: event) == nil)
      if !modifier.isEmpty {
        #expect(desktop.daemon.recentWindows.isOpen)
        let flags = try #require(CGEvent(source: nil))
        flags.type = .flagsChanged
        flags.flags = []
        flags.timestamp = event.timestamp
        _ = input.handle(type: flags.type, event: flags)
      }
      #expect(!desktop.daemon.recentWindows.isOpen)
      #expect(desktop.selectedWindowID() == a)
      #expect(desktop.daemon.processedHotKeyCount == 2)
    }
  }

  @Test @NavigationActor
  func `Window drag previews drop targets while held and commits once on release`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\ngaps = 8\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(), b = desktop.openWindow(), c = desktop.openWindow()
      try desktop.run("focus-column first")
      try desktop.run("focus-column right")
      try desktop.run("join-window left")
      #expect(desktop.columns(of: "a") == [[a, b], [c]])

      @NavigationActor func frame(_ id: WindowID) throws -> Rect { try #require(desktop.frame(of: id)) }
      @NavigationActor func closedUp(_ x: Double, carrying id: WindowID) throws -> Double {
        let carried = try frame(id), cols = desktop.columns(of: "a")
        guard cols.contains([id]), x > carried.maxX else { return x }
        let next = try cols.joined().map(frame).map(\.x).filter { $0 > carried.maxX }.min()
        return next.map { x - carried.width - ($0 - carried.maxX) } ?? x
      }
      let titleY = try frame(a).y + 12

      // Release over its own column leaves membership unchanged.
      let selfDrop = desktop.drag(c, to: CGPoint(x: try closedUp(frame(c).midX + 40, carrying: c), y: titleY), workspaceID: "a")
      #expect(selfDrop.heldColumns == [[a, b], [c]] && selfDrop.previewTarget == .column(index: 1))
      #expect(desktop.columns(of: "a") == [[a, b], [c]])

      // Extract b from a stack into a new trailing column.
      let extract = desktop.drag(b, to: CGPoint(x: try closedUp(frame(c).midX + 0.35 * frame(c).width, carrying: b), y: titleY), workspaceID: "a")
      #expect(extract.heldColumns == [[a, b], [c]] && extract.previewTarget == .column(index: 2))
      #expect(desktop.columns(of: "a") == [[a], [c], [b]])

      // Move column b across two columns to index 0.
      let moveLeft = desktop.drag(b, to: CGPoint(x: try closedUp(frame(a).midX - 0.35 * frame(a).width, carrying: b), y: titleY), workspaceID: "a")
      #expect(moveLeft.heldColumns == [[a], [c], [b]] && moveLeft.previewTarget == .column(index: 0))
      #expect(desktop.columns(of: "a") == [[b], [a], [c]])

      // Stack a into column c under the pointer.
      let stack = desktop.drag(a, to: CGPoint(x: try closedUp(frame(c).midX, carrying: a), y: try frame(c).maxY - 40), workspaceID: "a")
      #expect(stack.heldColumns == [[b], [a], [c]])
      if case .stack(let stackTarget) = stack.previewTarget { #expect(stackTarget.row == 1) }
      else { Issue.record("Expected stack preview, got \(String(describing: stack.previewTarget))") }
      #expect(desktop.columns(of: "a") == [[b], [c, a]])

      // Two windows that each need over half the height reject stacking.
      try desktop.run("workspace b")
      let tall = 0.6 * desktop.monitors[0].frame.height
      let f = desktop.openWindow(minimumHeight: tall), g = desktop.openWindow(minimumHeight: tall)
      #expect(desktop.columns(of: "b") == [[f], [g]])
      let rejected = desktop.drag(g, to: CGPoint(x: try frame(f).midX, y: try frame(f).maxY - 40), workspaceID: "b")
      #expect(rejected.rejectedFrame != nil && desktop.columns(of: "b") == [[f], [g]])
    }
  }

  @Test @NavigationActor
  func `Dragging with the modifier drops where a title-bar drag would and writes each window once`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\ngaps = 8\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(), b = desktop.openWindow(), c = desktop.openWindow()
      @NavigationActor func frame(_ id: WindowID) throws -> Rect { try #require(desktop.frame(of: id)) }
      #expect(desktop.selectedWindowID() == c)

      // A click without a drag only focuses.
      desktop.writes.removeAll(); desktop.focusRequests.removeAll()
      desktop.daemon.handleModDrag(.pressed(a, at: CGPoint(x: try frame(a).midX, y: 300), timestamp: ProcessInfo.processInfo.systemUptime))
      #expect(desktop.selectedWindowID() == a && desktop.focusRequests.map(\.windowID) == [a])
      desktop.daemon.handleModDrag(.ended(at: CGPoint(x: try frame(a).midX, y: 300)))
      desktop.sync()
      #expect(desktop.columns(of: "a") == [[a], [b], [c]] && desktop.writes.isEmpty)

      // Held, nothing moves for real; the release writes each window once.
      let bottomOfC = CGPoint(x: try frame(b).midX, y: try frame(c).maxY - 40)
      try desktop.holdModDrag(a, to: bottomOfC)
      desktop.sync(leftMouseButtonDown: true)
      #expect(!desktop.previews.isEmpty && desktop.writes.isEmpty)
      #expect(desktop.columns(of: "a") == [[a], [b], [c]])
      desktop.daemon.handleModDrag(.ended(at: bottomOfC))
      desktop.sync()
      #expect(desktop.columns(of: "a") == [[b], [c, a]] || desktop.columns(of: "a") == [[b, a], [c]])
      #expect(Set(desktop.writes.map(\.windowID)).count == desktop.writes.count, "\(desktop.writes)")
      #expect(desktop.selectedWindowID() == a && desktop.daemon.modDrag == nil)
    }
  }

  @Test @NavigationActor
  func `A drop that scrolls the strip moves each window once`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.6\ngaps = 8\n[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(), b = desktop.openWindow(), c = desktop.openWindow()
      try desktop.run("focus-column first")
      desktop.sync()
      desktop.writes.removeAll()
      // Without a, half of c shows: a lands after it, past the right edge.
      let drop = desktop.drag(a, to: CGPoint(x: 1_300, y: 400), workspaceID: "a")
      #expect(drop.previewTarget == .column(index: 2) && desktop.columns(of: "a") == [[b], [c], [a]])
      let shown = try #require(desktop.frame(of: a))
      #expect(shown.x >= 0 && shown.maxX <= 1_440, "The drop scrolled to show the window")
      let moves = Dictionary(grouping: desktop.writes, by: \.windowID).mapValues { $0.map(\.actual.x) }
      #expect(moves[a]?.count == 1 && moves.values.allSatisfy { $0.count == 1 }, "\(moves)")
    }
  }

  @Test @NavigationActor
  func `Without an overlay the window follows the modifier drag, then drops or goes back`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    let config = "[animation]\nenabled = false\n[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n"
    try await withDesktop(config: config, monitors: [left, right]) { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(on: left.id), b = desktop.openWindow(on: left.id)
      let floating = desktop.openWindow(on: left.id)
      try desktop.run("toggle-floating")
      let columns = desktop.columns(of: "a")
      @NavigationActor func follow(_ id: WindowID, by delta: CGPoint) throws -> CGPoint {
        let from = try #require(desktop.frame(of: id))
        let start = CGPoint(x: from.midX, y: from.midY)
        try desktop.holdModDrag(id, from: start, to: start)
        desktop.writes.removeAll()
        // A read of the desktop between two moves neither puts it back nor moves another window.
        for step in [0.5, 1] {
          desktop.daemon.followModDrag(at: (start.x + delta.x * step, start.y + delta.y * step))
          desktop.sync(leftMouseButtonDown: true)
          #expect(desktop.frame(of: id) == Rect(x: (from.x + delta.x * step).rounded(), y: from.y + delta.y * step,
            width: from.width, height: from.height))
        }
        #expect(desktop.writes.map(\.windowID) == [id, id])
        return CGPoint(x: start.x + delta.x, y: start.y + delta.y)
      }

      for (id, delta) in [(a, CGPoint(x: 200, y: 40)), (a, CGPoint(x: 1_500, y: 40)), (floating, CGPoint(x: 1_500, y: 40))] {
        let place = desktop.frame(of: id)
        _ = try follow(id, by: delta)
        if id == floating {
          // The simulated desktop never reports a window on another display.
          var over = try #require(desktop.daemon.state.windows[id])
          over.monitorID = right.id
          #expect(desktop.daemon.updateFloatingWindowFrames(from: [over], externallyChangedFrames: [:],
            displayGeometryChanged: false, mouseResizeGestureActive: true).isEmpty)
        }
        desktop.daemon.handleModDrag(.cancelled)
        desktop.sync()
        #expect(desktop.frame(of: id) == place && desktop.monitorID(containing: id) == left.id)
        #expect(desktop.daemon.activeMonitorID == left.id)
        #expect(desktop.columns(of: "a") == columns)
      }

      let bFrame = try #require(desktop.frame(of: b)), aFrame = try #require(desktop.frame(of: a))
      let end = try follow(a, by: CGPoint(x: bFrame.maxX - 10 - aFrame.midX, y: 0))
      desktop.daemon.handleModDrag(.ended(at: end))
      desktop.sync()
      #expect(desktop.columns(of: "a") == [[b], [a]])
      #expect(desktop.frame(of: b)?.x == aFrame.x)
      let dropped = try #require(desktop.frame(of: a))
      #expect(dropped.y == aFrame.y && dropped.x > aFrame.x)
    }
  }

  @Test @NavigationActor
  func `Dragging the edge of a background window gives it the keyboard once released`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n") { desktop in
      let a = desktop.openWindow(), b = desktop.openWindow()
      try desktop.run("focus-column first")
      // macOS leaves the keyboard with the app that had it.
      desktop.focusedWindowID = b
      desktop.focusRequests.removeAll()
      desktop.daemon.beginMouseGesture()
      let start = try #require(desktop.frame(of: a))
      let wider = Rect(x: start.x, y: start.y, width: start.width + 80, height: start.height)
      desktop.sync(leftMouseButtonDown: true, mouseResizeGestureObserved: true, mouseFocusIntentWindowID: a)
      desktop.windows[a]?.frame = wider
      desktop.sync(externallyChangedFrames: [a: wider], leftMouseButtonDown: true,
        mouseResizeGestureObserved: true, mouseFocusIntentWindowID: a)
      #expect(desktop.focusRequests.isEmpty)
      desktop.windows[a]?.frame = wider
      desktop.sync(externallyChangedFrames: [a: wider], mouseResizeGestureObserved: true, mouseFocusIntentWindowID: a)
      #expect(desktop.focusRequests.map(\.windowID) == [a])
      #expect(desktop.selectedWindowID() == a)
      #expect(desktop.frame(of: a)?.width == wider.width)
    }
  }

  /// Firefox and Chrome cover the display with the window itself; Safari resizes the page's window behind its video.
  @Test(arguments: [true, false], [false, true]) @NavigationActor
  func `A video entering full screen on a double-click keeps the column maximized`(coversDisplay: Bool, jitters: Bool) async throws {
    let display = monitor(1, name: "main")
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.5\n", monitors: [display]) { desktop in
      let id = desktop.openWindow()
      try desktop.run("maximize-column")
      @NavigationActor func doubleClick(yOffset: Double) throws {
        let frame = try #require(desktop.frame(of: id))
        desktop.daemon.beginMouseGesture()
        desktop.daemon.beginTitleBarZoom(id, at: CGPoint(x: frame.midX, y: frame.y + yOffset))
        desktop.windows[id]?.frame = coversDisplay ? display.physicalFrame : Rect(x: 544, y: 0, width: 700, height: 600)
        if !coversDisplay { desktop.offScreenWindowIDs = [id] }
        desktop.sync(externallyChangedFrames: [id: desktop.windows[id]!.frame], mouseResizeGestureObserved: jitters)
      }
      try doubleClick(yOffset: 300)
      desktop.nativeFullscreenWindowIDs = [id]
      desktop.sync()
      desktop.nativeFullscreenWindowIDs = []
      desktop.offScreenWindowIDs = []
      desktop.sync()
      let column = try #require(desktop.daemon.state.monitors[0].workspaces.first?.columns.first)
      #expect(column.width == .fraction(1) && column.preMaximizedWidth == .fraction(0.5))

      // With the menu bar and the Dock hidden, macOS zooms a window over the whole display.
      guard coversDisplay else { return }
      try doubleClick(yOffset: 10)
      #expect(desktop.daemon.state.monitors[0].workspaces.first?.columns.first?.width == .fraction(0.5))
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `A title bar double-click that zooms the window toggles the maximized column`(jitters: Bool) async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.4\ngaps = 8\n") { desktop in
      let id = desktop.openWindow(), other = desktop.openWindow()
      try desktop.run("focus-column first")
      let start = try #require(desktop.frame(of: id)), neighbour = try #require(desktop.frame(of: other))
      try desktop.run("maximize-column")
      let maximized = try #require(desktop.frame(of: id))
      try desktop.run("maximize-column")
      #expect(desktop.frame(of: id) == start && maximized.width > start.width)
      @NavigationActor func doubleClick(yOffset: Double = 10, zoomingTo frames: [Rect]) throws {
        let frame = try #require(desktop.frame(of: id))
        desktop.daemon.beginMouseGesture()
        desktop.daemon.beginTitleBarZoom(id, at: CGPoint(x: frame.midX, y: frame.y + yOffset))
        desktop.sync(mouseResizeGestureObserved: jitters, mouseFocusIntentWindowID: id)
        for (step, frame) in frames.enumerated() {
          desktop.windows[id]?.frame = frame
          desktop.writes.removeAll()
          desktop.sync(externallyChangedFrames: [id: frame],
            targetMismatches: [FrameMismatch(windowID: id, actual: frame, target: start)])
          if desktop.daemon.titleBarZoom != nil {
            #expect(desktop.writes.contains { $0.windowID == id } == (step == 0), "Maximized once, at the first resize")
          }
        }
        if desktop.daemon.titleBarZoom?.settlement != nil {
          desktop.daemon.titleBarZoom?.settlement?.stableSince = 0
          desktop.sync()
        }
        desktop.sync()
      }
      let zoomed = Rect(x: 0, y: 25, width: 1_440, height: 875)
      let halfway = Rect(x: 4, y: 28, width: 1_000, height: 868)

      try doubleClick(zoomingTo: [halfway, zoomed])
      #expect(desktop.frame(of: id) == maximized)
      let column = try #require(desktop.daemon.state.monitors[0].workspaces.first?.columns.first)
      #expect(column.width == .fraction(1) && column.preMaximizedWidth == .fraction(0.4))

      try doubleClick(zoomingTo: [zoomed])
      #expect(desktop.frame(of: id) == start && desktop.frame(of: other) == neighbour)

      // A command during the zoom takes over, and the size the app still applies is corrected after it.
      desktop.daemon.beginTitleBarZoom(id, at: CGPoint(x: start.midX, y: start.y + 10))
      desktop.windows[id]?.frame = halfway
      desktop.sync(externallyChangedFrames: [id: halfway])
      try desktop.run("maximize-column")
      desktop.sync()
      #expect(desktop.daemon.titleBarZoom?.settlement != nil)
      desktop.daemon.titleBarZoom?.settlement?.stableSince = 0
      desktop.sync()
      desktop.sync()
      #expect(desktop.daemon.titleBarZoom == nil && desktop.frame(of: id) == start)

      // Selecting a word resizes nothing, and an edge only extends itself.
      try doubleClick(yOffset: 300, zoomingTo: [])
      #expect(desktop.frame(of: id) == start)
      try doubleClick(yOffset: 1, zoomingTo: [])
      #expect(desktop.daemon.titleBarZoom == nil)
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `A held window that moves or changes height lifts the idle drag limit`(floating: Bool) async throws {
    try await withDesktop { desktop in
      let id = desktop.openWindow()
      if floating { try desktop.run("toggle-floating") }
      let platform = desktop.daemon.platform
      func lifted() -> Bool { platform.leftPressChangedFrame.load(ordering: .relaxed) }
      desktop.daemon.beginMouseGesture()
      desktop.sync(leftMouseButtonDown: true, mouseFocusIntentWindowID: id)
      desktop.sync(leftMouseButtonDown: true, mouseFocusIntentWindowID: id)
      #expect(!lifted(), "A selection moves no window")

      let start = try #require(desktop.frame(of: id))
      desktop.windows[id]?.frame = floating
        ? Rect(x: start.x + 1, y: start.y, width: start.width, height: start.height)
        : Rect(x: start.x, y: start.y, width: start.width, height: start.height - 40)
      desktop.sync(leftMouseButtonDown: true, mouseFocusIntentWindowID: id)
      #expect(lifted())
    }
  }

  @Test @NavigationActor
  func `A resized window asks for the keyboard again when a newer layout replaced its focus`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n") { desktop in
      let a = desktop.openWindow(), b = desktop.openWindow()
      try desktop.run("focus-column first")
      desktop.focusedWindowID = b
      desktop.focusRequests.removeAll()
      desktop.defersFocus = true
      desktop.daemon.beginMouseGesture()
      let start = try #require(desktop.frame(of: a))
      let wider = Rect(x: start.x, y: start.y, width: start.width + 80, height: start.height)
      desktop.sync(leftMouseButtonDown: true, mouseResizeGestureObserved: true, mouseFocusIntentWindowID: a)
      desktop.windows[a]?.frame = wider
      desktop.sync(externallyChangedFrames: [a: wider], mouseResizeGestureObserved: true, mouseFocusIntentWindowID: a)
      #expect(desktop.focusRequests.map(\.windowID) == [a])
      desktop.resolvePendingFocus(result: .frameSuperseded)
      desktop.sync()
      #expect(desktop.focusRequests.map(\.windowID) == [a, a])
      desktop.resolvePendingFocus()
      desktop.sync()
      #expect(desktop.focusRequests.count == 2 && desktop.selectedWindowID() == a)
    }
  }

  @Test @NavigationActor
  func `Escape, a command, a closed window, a lost display, and the Overview end a modifier drag`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    let config = "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n"
    try await withDesktop(config: config, monitors: [left, right]) { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(on: left.id), b = desktop.openWindow(on: left.id), c = desktop.openWindow(on: left.id)
      let columns = desktop.columns(of: "a")
      #expect(columns == [[a], [b], [c]])
      let away = CGPoint(x: 1_300, y: 300)
      @NavigationActor func ends(_ label: String, columns expected: [[WindowID]]? = nil, _ end: () throws -> Void) throws {
        try desktop.holdModDrag(a, to: away)
        #expect(desktop.daemon.modDrag?.moving == true, "\(label)")
        try end()
        #expect(desktop.daemon.modDrag == nil && desktop.daemon.activelyResizedWindowID == nil, "\(label)")
        // The button comes up later and drops nothing.
        desktop.daemon.handleModDrag(.ended(at: away))
        desktop.sync()
        #expect(desktop.columns(of: "a") == expected ?? columns, "\(label)")
      }
      let place = desktop.frame(of: a)
      try ends("Escape") { desktop.daemon.handleModDrag(.cancelled) }
      #expect(desktop.frame(of: a) == place)
      try ends("command") { _ = desktop.daemon.handle("focus-column right", receivedAt: 0) }
      try ends("Overview") { try desktop.run("toggle-overview") }
      desktop.daemon.handleModDrag(.pressed(a, at: away, timestamp: 0))
      #expect(desktop.daemon.modDrag == nil, "The Overview has its own drag")
      try desktop.run("toggle-overview")
      try ends("display lost") { desktop.monitors = [left]; desktop.sync(leftMouseButtonDown: true) }
      try ends("session") {
        desktop.daemon.handleDesktopSessionActivity(false)
        desktop.daemon.desktopSessionActive = true
      }
      try ends("window closed", columns: [[b], [c]]) {
        desktop.windows[a] = nil
        desktop.windowOrder.removeAll { $0 == a }
        desktop.sync(leftMouseButtonDown: true)
      }
    }
  }

  @Test @NavigationActor
  func `The modifier drags floating, scratchpad, and pinned windows, across displays too`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    let config = "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n"
    try await withDesktop(config: config, monitors: [left, right]) { desktop in
      try desktop.run("workspace a")
      let pinned = desktop.openWindow(on: left.id), tiled = desktop.openWindow(on: left.id)
      let floating = desktop.openWindow(on: left.id)
      try desktop.run("toggle-floating")
      let before = try #require(desktop.frame(of: floating))
      let start = CGPoint(x: before.midX, y: before.midY)

      desktop.writes.removeAll()
      try desktop.modDrag(floating, from: start, to: CGPoint(x: start.x + 60, y: start.y + 30))
      #expect(desktop.frame(of: floating) == Rect(x: before.x + 60, y: before.y + 30, width: before.width, height: before.height))
      #expect(desktop.writes.map(\.windowID) == [floating])

      // It stops at the menu bar, and joins the display it is dropped on.
      try desktop.modDrag(floating, to: CGPoint(x: 2_100, y: 5))
      #expect(desktop.frame(of: floating)?.y == 25 && desktop.monitorID(containing: floating) == right.id)

      // Nor below the last place macOS accepts: the overlay would wait for a window that never gets there.
      let grabbed = try #require(desktop.frame(of: floating))
      try desktop.modDrag(floating, from: CGPoint(x: grabbed.midX, y: grabbed.y + 5), to: CGPoint(x: grabbed.midX, y: right.frame.y + right.frame.height - 2))
      #expect(desktop.frame(of: floating)?.y == right.frame.y + right.frame.height - 32)

      // The shown scratchpad is a floating window.
      try desktop.run("focus-window-id \(tiled.rawValue)")
      try desktop.run("toggle-scratchpad-window")
      try desktop.run("toggle-scratchpad")
      let shown = try #require(desktop.frame(of: tiled))
      try desktop.modDrag(tiled, to: CGPoint(x: shown.midX - 50, y: shown.midY + 20))
      #expect(desktop.frame(of: tiled)?.x == shown.x - 50)
      try desktop.run("toggle-scratchpad")
      #expect(desktop.isParked(tiled))

      // Dropped into the strip, a pinned column comes loose, as from its title bar.
      let other = desktop.openWindow(on: left.id)
      try desktop.run("focus-window-id \(pinned.rawValue)")
      try desktop.run("pin-column left")
      let otherFrame = try #require(desktop.frame(of: other))
      try desktop.modDrag(pinned, to: CGPoint(x: otherFrame.maxX - 20, y: 200))
      #expect(desktop.columns(of: "a") == [[other], [pinned]])
      #expect(desktop.daemon.state.monitors[0].workspaces.flatMap(\.columns).allSatisfy { $0.pin == nil })
    }
  }

  @Test @NavigationActor
  func `Stack constraints reject impossible joins and oversized windows stop resizing`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.4\ngaps = 0\n[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      let plain = desktop.openWindow()
      let lone = try #require(desktop.frame(of: plain)?.height)
      let tall1 = desktop.openWindow(minimumHeight: 0.6 * lone)
      let tall2 = desktop.openWindow(minimumHeight: 0.6 * lone)
      let join = desktop.send("join-window left")
      #expect(!join.ok && join.message.hasPrefix("cannot join: stack needs"))
      #expect(desktop.columns(of: "a") == [[plain], [tall1], [tall2]])

      // An oversized window sits at its minimum height and does not trigger repeated resize loops.
      try desktop.run("set-reserved-area bottom \(Int((lone / 2).rounded()))")
      let huge = desktop.openWindow(minimumHeight: 0.9 * lone)
      #expect(abs(try #require(desktop.frame(of: huge)).height - 0.9 * lone) <= 2)
      let writesBefore = desktop.writes.count
      for _ in 0..<5 { desktop.sync() }
      #expect(desktop.writeCount(to: huge, since: writesBefore) == 0)
    }
  }

  private struct RefusedColumn {
    let window: WindowID
    let neighbour: WindowID
    /// The window's width at 30%, before its app refused it.
    let narrow: Double
    let gap: Double
  }

  /// A focused column at the 700 pt its app enforces and Defi learned, with a neighbour on its right.
  @NavigationActor
  private func openRefusingWindow(in desktop: SimulatedDesktop, declaredMinimum: Double? = 316) throws -> RefusedColumn {
    let window = desktop.openWindow(minimumWidth: declaredMinimum)
    let neighbour = desktop.openWindow()
    try desktop.run("focus-column left")
    try desktop.run("set-column-width 30%")
    let narrow = try #require(desktop.frame(of: window))
    let gap = try #require(desktop.frame(of: neighbour)).x - narrow.maxX
    desktop.windows[window]?.enforcedMinimumWidth = 700
    var refused = try #require(desktop.frame(of: window))
    refused.width = 700
    _ = learnTiledWindowWidthConstraint(
      window, actualFrame: refused, state: &desktop.daemon.state, viewports: desktop.daemon.viewportsByMonitor)
    desktop.daemon.applyCurrentLayout()
    desktop.sync()
    // The column now rests at the refused width, so a narrower one changes nothing.
    try desktop.run("set-column-width 30%")
    desktop.daemon.cancelWidthRetry()
    desktop.daemon.lastWidthCommand = nil
    #expect(desktop.frame(of: window)?.width == 700)
    return RefusedColumn(window: window, neighbour: neighbour, narrow: narrow.width, gap: gap)
  }

  @NavigationActor
  private func expectNarrowed(_ column: RefusedColumn, in desktop: SimulatedDesktop) throws {
    let frame = try #require(desktop.frame(of: column.window))
    #expect(frame.width == column.narrow)
    #expect(desktop.frame(of: column.neighbour)?.x == frame.maxX + column.gap)
    #expect(desktop.daemon.state.windows[column.window]?.minimumTiledWidth == 316)
  }

  @Test @NavigationActor
  func `A width command below a refused width narrows a window that now accepts it`() async throws {
    try await withDesktop { desktop in
      let column = try openRefusingWindow(in: desktop)
      desktop.windows[column.window]?.enforcedMinimumWidth = nil
      // Another app that keeps refusing its size must not hold this one's question back.
      desktop.daemon.platform.pendingFrameDebtWindowIDs = [column.neighbour]
      let reply = DeferredCommandReply()
      _ = desktop.daemon.handle("set-column-width 30%", deferredResponse: reply)
      #expect(reply.wasDeferred && desktop.frame(of: column.window)?.width == 700)
      desktop.answerWidthRequests()
      #expect(reply.wait(timeout: .now()) == .success("ok"))
      try expectNarrowed(column, in: desktop)
    }
  }

  @Test @NavigationActor
  func `A window that still refuses is asked once and nothing in the strip moves`() async throws {
    try await withDesktop { desktop in
      let column = try openRefusingWindow(in: desktop)
      let state = desktop.daemon.state, writes = desktop.writes.count
      let reply = DeferredCommandReply()
      _ = desktop.daemon.handle("set-column-width 30%", deferredResponse: reply)
      desktop.sync()
      desktop.answerWidthRequests()
      #expect(reply.wait(timeout: .now()) == .success(ResizeRefusal.windowWidth.rawValue))
      #expect(desktop.widthRequests.map(\.windowID) == [column.window])
      #expect(desktop.writes.count == writes)
      #expect(desktop.daemon.state.monitors == state.monitors)
      #expect(desktop.daemon.state.windows[column.window]?.minimumTiledWidth == 700)
    }
  }

  @Test @NavigationActor
  func `An app still answering keeps its width until it does, and another command calls the question off`() async throws {
    for superseded in [false, true] {
      try await withDesktop { desktop in
        let column = try openRefusingWindow(in: desktop)
        desktop.windows[column.window]?.enforcedMinimumWidth = nil
        let reply = DeferredCommandReply()
        _ = desktop.daemon.handle("set-column-width 30%", deferredResponse: reply)
        // The app has taken the width, but its answer has not arrived: a layout must not undo it.
        desktop.windows[column.window]?.frame.width = column.narrow
        desktop.daemon.applyCurrentLayout()
        #expect(desktop.frame(of: column.window)?.width == column.narrow)
        if superseded { try desktop.run("focus-column right") }
        desktop.answerWidthRequests()
        guard superseded else { return try expectNarrowed(column, in: desktop) }
        #expect(reply.wait(timeout: .now()) == .success(ResizeRefusal.windowWidth.rawValue))
        #expect(desktop.frame(of: column.window)?.width == 700)
        #expect(desktop.daemon.state.windows[column.window]?.minimumTiledWidth == 700)
      }
    }
  }

  @Test @NavigationActor
  func `A size still asked of an app keeps Defi busy`() async throws {
    try await withDesktop { desktop in
      let window = desktop.openWindow(), platform = desktop.daemon.platform
      #expect(!desktop.daemon.pendingWork.contains("frame-writes"))
      platform.latestObservedFrames[window]?.width += 100
      platform.pendingFrameDebtWindowIDs = [window]
      #expect(desktop.daemon.pendingWork.contains("frame-writes"))
    }
  }

  /// A loading app shows a wrong width too, so only an answer counts, and it is asked again once open.
  @Test(arguments: [(answered: false, accepts: false), (true, false), (true, true)]) @NavigationActor
  func `A width refused while a window opens moves its neighbours only once the app answered`(
    answered: Bool, accepts: Bool
  ) async throws {
    try await withDesktop { desktop in
      let window = desktop.openWindow(), neighbour = desktop.openWindow()
      let platform = desktop.daemon.platform
      let asked = try #require(desktop.frame(of: window)), before = try #require(desktop.frame(of: neighbour))
      var kept = asked
      kept.width += 100
      desktop.windows[window]?.enforcedMinimumWidth = kept.width
      desktop.windows[window]?.frame = kept
      platform.snapshotEngine.initialFrameSettlementDeadlines[window] = ProcessInfo.processInfo.systemUptime + 60
      if answered {
        platform.frameCoordinator.refusedSizes[window] = (
          CGSize(width: asked.width, height: asked.height), CGSize(width: kept.width, height: kept.height))
      }
      let mismatch = FrameMismatch(windowID: window, actual: kept, target: asked)
      desktop.sync(targetMismatches: [mismatch])
      #expect(desktop.frame(of: neighbour) == before)
      desktop.daemon.targetMismatchObservationState.observedSince[window]? -= widthMismatchStabilityDuration
      desktop.sync(targetMismatches: [mismatch])
      let gap = { try #require(desktop.frame(of: neighbour)).x - (try #require(desktop.frame(of: window)).maxX) }
      #expect(try gap() == before.x - asked.maxX - (answered ? 0 : 100))
      #expect(desktop.daemon.state.windows[window]?.minimumTiledWidth == (answered ? kept.width : nil))
      #expect(desktop.daemon.pendingWork.contains("width-retry") == answered)
      guard answered else { return }

      if accepts { desktop.windows[window]?.enforcedMinimumWidth = nil }
      // An unrelated window without an owner is looked up again for up to 25 s.
      platform.transientOwnerResolutionRetryAfter[neighbour] = .infinity
      #expect(desktop.daemon.askOpeningWidth(of: window))
      desktop.answerWidthRequests()
      #expect(desktop.widthRequests.map(\.width) == [asked.width])
      #expect(desktop.frame(of: window)?.width == (accepts ? asked.width : kept.width))
      #expect(try gap() == before.x - asked.maxX)
      #expect(desktop.daemon.state.windows[window]?.minimumTiledWidth == (accepts ? nil : kept.width))
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `A width refused while a window opens is asked again even if its first question is lost`(
    calledOff: Bool
  ) async throws {
    try await withDesktop { desktop in
      let window = desktop.openWindow(), daemon = desktop.daemon
      let asked = try #require(desktop.frame(of: window)).width
      daemon.state.windows[window]?.minimumTiledWidth = asked + 100
      desktop.windows[window]?.frame.width = asked + 100
      if !calledOff { try desktop.run("focus-workspace down") }
      daemon.openingWidthQuestions[window] = asked + 100
      desktop.sync()
      if calledOff {
        await untilAsked(in: desktop)
        daemon.cancelWidthRetry()
        desktop.pendingWidthAnswers.removeAll()
        desktop.widthRequests.removeAll()
        daemon.openingWidthTask?.cancel()
        await daemon.openingWidthTask?.value
      } else {
        await Task.yield()
        #expect(desktop.widthRequests.isEmpty)
        try desktop.run("focus-workspace up")
      }
      desktop.sync()
      await untilAsked(in: desktop)
      desktop.answerWidthRequests()
      #expect(daemon.state.windows[window]?.minimumTiledWidth == nil && daemon.openingWidthQuestions.isEmpty)
    }
  }

  @NavigationActor
  private func untilAsked(in desktop: SimulatedDesktop) async {
    for _ in 0..<100 where desktop.widthRequests.isEmpty { await Task.yield() }
    #expect(desktop.widthRequests.count == 1)
  }

  @Test @NavigationActor
  func `A window without an owner is looked up again without polling the desktop`() async throws {
    try await withDesktop { desktop in
      let window = desktop.openWindow(), daemon = desktop.daemon
      let deadline = ProcessInfo.processInfo.systemUptime + 5
      let interval = daemon.platform.recommendedGlobalWindowListRefreshInterval
      daemon.needsDesktopSync = false
      daemon.platform.transientOwnerResolutionRetryAfter[window] = deadline
      daemon.tick()
      #expect(daemon.timerFrequencyHz == 0, "Waiting for a deadline needs one timer, not a poll")
      #expect(daemon.platform.nextWindowDiscoveryRetryAt == deadline)
      #expect(daemon.platform.recommendedGlobalWindowListRefreshInterval == interval, "No app but its own is read again")
    }
  }

  @Test @NavigationActor
  func `A desktop read under way is waited for, not polled`() async throws {
    try await withDesktop { desktop in
      _ = desktop.openWindow()
      let daemon = desktop.daemon
      for _ in 0..<100 where daemon.hasPendingFollowUp { daemon.tick(); await Task.yield() }
      daemon.latestCommandInputTimestamp = 0
      daemon.needsDesktopSync = true
      daemon.tick()
      #expect(!daemon.needsDesktopSync, "The read has started")
      #expect(daemon.timerFrequencyHz == 0)
    }
  }

  @Test @NavigationActor
  func `A held width key asks the window once`() async throws {
    try await withDesktop { desktop in
      _ = try openRefusingWindow(in: desktop)
      let writes = desktop.writes.count
      for press in 0..<20 {
        // macOS waits longer before the first repeat than between the next ones.
        if press == 1 { desktop.daemon.lastWidthCommand?.at -= 0.5 }
        _ = desktop.send("set-column-width -10%")
        desktop.answerWidthRequests()
      }
      #expect(desktop.widthRequests.count == 1 && desktop.writes.count == writes)
    }
  }

  @Test @NavigationActor
  func `Another width asked for while the app answers replaces the first`() async throws {
    try await withDesktop { desktop in
      let column = try openRefusingWindow(in: desktop)
      desktop.windows[column.window]?.enforcedMinimumWidth = nil
      let first = DeferredCommandReply(), second = DeferredCommandReply()
      _ = desktop.daemon.handle("set-column-width 40%", deferredResponse: first)
      _ = desktop.daemon.handle("set-column-width 30%", deferredResponse: second)
      desktop.answerWidthRequests()
      #expect(first.wait(timeout: .now()) == .success(ResizeRefusal.windowWidth.rawValue))
      #expect(second.wait(timeout: .now()) == .success("ok"))
      try expectNarrowed(column, in: desktop)
    }
  }

  @Test @NavigationActor
  func `A resize stopped halfway by a refused width asks once it has landed`() async throws {
    for cancelled in [false, true] {
      try await withDesktop { desktop in
        let column = try openRefusingWindow(in: desktop)
        desktop.windows[column.window]?.enforcedMinimumWidth = nil
        try desktop.run("set-column-width 80%")
        try desktop.run("set-column-width 30%")
        #expect(desktop.frame(of: column.window)?.width == 700 && desktop.widthRequests.isEmpty)
        if cancelled { try desktop.run("focus-column right") }
        #expect(desktop.daemon.runScheduledWidthRetry())
        desktop.answerWidthRequests()
        guard cancelled else { return try expectNarrowed(column, in: desktop) }
        #expect(desktop.widthRequests.isEmpty && desktop.frame(of: column.window)?.width == 700)
      }
    }
  }

  @Test @NavigationActor
  func `A width command given while windows move claims no refusal and asks once they rest`() async throws {
    try await withDesktop { desktop in
      let column = try openRefusingWindow(in: desktop)
      desktop.windows[column.window]?.enforcedMinimumWidth = nil
      desktop.daemon.activelyResizedWindowID = column.neighbour
      let reply = DeferredCommandReply()
      _ = desktop.daemon.handle("set-column-width 30%", deferredResponse: reply)
      #expect(reply.wait(timeout: .now()) == .success("ok"))
      #expect(desktop.widthRequests.isEmpty && !desktop.daemon.runScheduledWidthRetry())
      desktop.daemon.activelyResizedWindowID = nil
      #expect(desktop.daemon.runScheduledWidthRetry())
      desktop.answerWidthRequests()
      try expectNarrowed(column, in: desktop)
    }
  }

  @Test @NavigationActor
  func `Only a width command below a width the app never declared asks again`() async throws {
    try await withDesktop { desktop in
      _ = try openRefusingWindow(in: desktop)
      for command in ["focus-column right", "focus-column left", "focus-workspace down", "focus-workspace up", "center-column",
        "set-column-width 80%", "set-column-width 60%"]
      {
        try desktop.run(command)
      }
      desktop.sync()
      #expect(desktop.widthRequests.isEmpty && desktop.daemon.scheduledWidthRetry == nil)
    }
    try await withDesktop { desktop in
      _ = try openRefusingWindow(in: desktop, declaredMinimum: 700)
      #expect(try desktop.run("set-column-width 30%") == ResizeRefusal.windowWidth.rawValue)
      #expect(desktop.widthRequests.isEmpty)
    }
  }

  @Test @NavigationActor
  func `Scroll gesture taps once per column it would land on and respects haptics config`() async throws {
    for haptics in [true, false] {
      let config = "[layout]\ndefault_column_width = 0.3\n[input]\nscroll_gestures = true\nscroll_gesture_modifier = \"ctrl+alt\"\nhaptics = \(haptics)\n"
      try await withDesktop(config: config) { desktop in
        for _ in 0..<6 { desktop.openWindow() }
        try desktop.run("focus-column first")
        let before = desktop.selectedWindowID()
        let slowTaps = desktop.swipe(vertical: false, steps: 40, deltaPerStep: -40)
        if !haptics {
          #expect(slowTaps.isEmpty && desktop.selectedWindowID() != before)
          return
        }
        #expect(slowTaps.count >= 2 && slowTaps == slowTaps.sorted() && Set(slowTaps).count == slowTaps.count)
        try desktop.run("focus-column first")
        let flickTaps = desktop.swipe(vertical: false, steps: 4, deltaPerStep: -400, velocity: -4_000)
        #expect(flickTaps.count <= 4 && desktop.selectedWindowID() != before)
      }
    }
  }

  @Test @NavigationActor
  func `A command during a swipe glides on from it instead of cutting it`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n") { desktop in
      for _ in 0..<6 { desktop.openWindow() }
      for command in ["focus-column first", "focus-column right", "set-column-width 50%", "focus-workspace down"] {
        desktop.beginSwipe()
        try desktop.run(command)
        #expect(desktop.daemon.scrollPan == nil && desktop.scrollPanEndings == [.released], "\(command)")
        desktop.scrollPanEndings = []
      }
      // Its fingers may never be seen lifting: the windows show where they are.
      desktop.beginSwipe(vertical: true)
      desktop.daemon.handleEventTapReenabled(at: ProcessInfo.processInfo.systemUptime)
      #expect(desktop.scrollPanEndings == [.cut])
    }
  }

  @Test(arguments: [false, true], [false, true]) @NavigationActor
  func `A swipe given back keeps the focus a shortcut had just asked for`(vertical: Bool, cancelled: Bool) async throws {
    try await withDesktop { desktop in
      for _ in 0..<4 { desktop.openWindow() }
      try desktop.run("focus-column first")
      let now = ProcessInfo.processInfo.systemUptime
      // The app has not taken the focus yet when the fingers land.
      desktop.defersFocus = true
      #expect(desktop.daemon.handle("focus-column right", inputTimestamp: now).ok)
      let selected = desktop.selectedWindowID()
      let id = desktop.beginSwipe(vertical: vertical)
      desktop.daemon.handleScrollGesture(cancelled ? .panCancelled(id: id)
        : .panEnded(id: id, travel: 1, velocity: 0, timestamp: now + 0.01))
      desktop.sync()
      while !desktop.pendingFocusCompletions.isEmpty { desktop.resolvePendingFocus() }
      desktop.sync()
      #expect(desktop.selectedWindowID() == selected)
      #expect(desktop.focusedWindowID == selected || desktop.daemon.focus.pendingAnimatedFocus?.windowID == selected)
    }
  }

  /// Four fingers rarely land together: three first look like a strip swipe, until the fourth says otherwise.
  @Test(arguments: [false, true], [32, 40, 80, 120]) @NavigationActor
  func `A finger landing late on a strip swipe gives the strip back`(vertical: Bool, delay: Int) async throws {
    try await withDesktop { desktop in
      for _ in 0..<4 { desktop.openWindow() }
      try desktop.run("focus-column first")
      let selected = desktop.selectedWindowID(), workspace = desktop.activeWorkspaceID()
      let offset = desktop.daemon.state.monitors[0].workspaces[0].targetScrollOffset
      var fingers = FingerSwipe(fingers: 3), recognizer = ScrollGestureRecognizer()
      let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
      // A frame every 8 ms, each finger moving 0.6% of the trackpad; the fourth lands `delay` ms after the others.
      let counts = Array(repeating: 3, count: delay / 8) + [4, 4, 4, 3, 1, 0]
      for (step, count) in counts.enumerated() {
        let along = 0.6 + Double(step) * (vertical ? 0.006 : -0.006)
        let touches = (0..<count).map { (id: $0, position: vertical ? CGPoint(x: 0.5, y: along) : CGPoint(x: along, y: 0.5)) }
        let event = try #require(CGEvent(source: nil))
        event.timestamp = start + UInt64(step) * 8_000_000
        event.location = CGPoint(x: 720, y: 450)
        guard let input = ScrollGestureInput(gesture: event, touches: touches, aspect: 1, swipe: &fingers,
          natural: true, modifierBits: 0, announcedModifierBits: 0) else { continue }
        recognizer.handle(input, enabled: true).actions.forEach(desktop.daemon.handleScrollGesture)
        if count == 3, delay <= 40 { #expect(desktop.daemon.scrollPan == nil, "Nothing moves while fingers land") }
      }
      desktop.sync()
      #expect(desktop.daemon.scrollPan == nil && desktop.scrollPanEndings == (delay <= 40 ? [] : [.released]))
      #expect(desktop.activeWorkspaceID() == workspace)
      #expect(desktop.selectedWindowID() == selected && desktop.focusedWindowID == selected)
      #expect(desktop.daemon.state.monitors[0].workspaces[0].targetScrollOffset == offset)
    }
  }

  @Test @NavigationActor
  func `Close window waits for app destruction, keeps refused windows, and works in Overview`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      let a = desktop.openWindow(), keeper = desktop.openWindow(refusesClose: true), stacked = desktop.openWindow()
      try desktop.run("join-window left")
      #expect(desktop.columns(of: "a") == [[a], [keeper, stacked]])

      // Stacked window closes cleanly.
      #expect(try desktop.run("close-window") == "closing \(stacked.rawValue)")
      #expect(desktop.windows[stacked] == nil && desktop.columns(of: "a") == [[a], [keeper]])

      // Refused close leaves window managed and focused.
      try desktop.run("focus-column last")
      #expect(desktop.selectedWindowID() == keeper)
      #expect(try desktop.run("close-window") == "closing \(keeper.rawValue)")
      #expect(desktop.windows[keeper] != nil && desktop.columns(of: "a") == [[a], [keeper]])
      #expect(desktop.selectedWindowID() == keeper)

      // Floating window closes cleanly.
      let floating = desktop.openWindow()
      try desktop.run("toggle-floating")
      #expect(try desktop.run("close-window") == "closing \(floating.rawValue)")
      #expect(desktop.windows[floating] == nil)

      // In Overview, close-window closes the selected window.
      try desktop.run("focus-column first")
      #expect(desktop.selectedWindowID() == a)
      try desktop.run("toggle-overview")
      #expect(desktop.daemon.overviewState.isOpen)
      try desktop.run("close-window")
      #expect(desktop.windows[a] == nil)
      try desktop.run("toggle-overview")
      #expect(!desktop.daemon.overviewState.isOpen && !desktop.send("close-window 1").ok)
    }
  }

  @Test @NavigationActor
  func `Command-Q in Overview quits the card's whole app and spares a refusing app, Finder, and Defi`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    try await withDesktop(monitors: [left, right]) { desktop in
      let app: pid_t = 4_001
      let keeper = desktop.openWindow(refusesClose: true, on: left.id)
      let card = desktop.openWindow(appID: "app", on: left.id, processID: app)
      let finder = desktop.openWindow(appID: "com.apple.finder", on: left.id)
      let settings = desktop.openWindow(appID: "com.qeude.defi", on: left.id, processID: getpid())
      let elsewhere = desktop.openWindow(appID: "app", on: right.id, processID: app)
      try desktop.run("focus-window-id \(card.rawValue)")
      try desktop.run("move-window-to-workspace down")
      let front = desktop.openWindow(on: left.id)
      @NavigationActor func quit(_ id: WindowID) -> Bool {
        desktop.daemon.quitAppFromOverview(id, expectedAppID: desktop.windows[id]?.appID ?? "app")
      }
      #expect(!quit(card) && desktop.quitRequests.isEmpty, "Closed, the Overview quits nothing")
      try desktop.run("toggle-overview")
      #expect(!quit(finder) && !quit(settings) && desktop.quitRequests.isEmpty)
      #expect(!desktop.daemon.quitAppFromOverview(card, expectedAppID: "other"), "A reused window ID quits no other app")

      #expect(quit(card) && desktop.quitRequests == [app])
      desktop.sync()
      #expect(Set(desktop.daemon.state.windows.keys) == [keeper, finder, settings, front])
      #expect(desktop.windows[elsewhere] == nil && !quit(card), "A card already gone quits nothing more")

      #expect(quit(keeper))
      desktop.sync()
      #expect(desktop.daemon.state.windows[keeper] != nil && desktop.daemon.overviewState.isOpen)
    }
  }

  @Test @NavigationActor
  func `Column move carries focused floating window across workspaces, Overview, and monitors`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n", monitors: [left, right]) { desktop in
      try desktop.run("workspace a")
      let tiled = desktop.openWindow(on: left.id), floating = desktop.openWindow(on: left.id)
      try desktop.run("toggle-floating")
      #expect(desktop.selectedWindowID() == floating)

      try desktop.run("move-column-to-workspace b")
      #expect(desktop.members(of: "b") == [floating] && desktop.columns(of: "a") == [[tiled]])
      #expect(desktop.selectedWindowID() == floating)

      // Same move from inside Overview.
      try desktop.run("toggle-overview")
      #expect(desktop.daemon.overviewState.isOpen)
      try desktop.run("move-column-to-workspace a")
      #expect(desktop.members(of: "a").contains(floating) && desktop.columns(of: "a") == [[tiled]])
      try desktop.run("toggle-overview")
      #expect(desktop.selectedWindowID() == floating)

      // Cross-monitor move carries only the focused floating window.
      try desktop.run("move-column-to-monitor right")
      #expect(desktop.monitorID(containing: floating) == right.id && desktop.monitorID(containing: tiled) == left.id)
      #expect(desktop.selectedWindowID() == floating)
    }
  }

  struct DialogLanding: CustomTestStringConvertible, Sendable {
    let command: String
    let owner: Int
    let size: (width: Double, height: Double)
    var ownerFloats = false
    var inOverview = false
    var startsInside = false
    var testDescription: String {
      "\(command), owner \(owner)\(ownerFloats ? " floating" : ""), \(size)\(inOverview ? ", in the Overview" : "")\(startsInside ? ", from inside the display" : "")"
    }

    static let all = ["move-window-to-monitor right", "move-window-to-workspace b", "send-window-to-workspace-name b"]
      .flatMap { command in
        [
          DialogLanding(command: command, owner: 0, size: (400, 300)),
          DialogLanding(command: command, owner: 3, size: (400, 300)),
          DialogLanding(command: command, owner: 1, size: (1_200, 300)),
          DialogLanding(command: command, owner: 0, size: (1_600, 1_000)),
          DialogLanding(command: command, owner: 0, size: (400, 300), ownerFloats: true),
          DialogLanding(command: command, owner: 0, size: (400, 300), inOverview: true),
          DialogLanding(command: command, owner: 0, size: (400, 300), startsInside: true),
        ]
      }
  }

  @Test(arguments: DialogLanding.all, [false, true]) @NavigationActor
  func `A floating dialog lands over its owner, inside the display`(landing: DialogLanding, animated: Bool) async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    try await withDesktop(
      config: "[workspaces]\nnames = [\"a\", \"b\"]\n[layout]\ndefault_column_width = 0.4\n[animation]\nenabled = \(animated)\n",
      monitors: [left, right]
    ) { desktop in
      let display = landing.command.contains("monitor") ? right : left
      if display.id == left.id { try desktop.run("workspace b") } else { desktop.daemon.activeMonitorID = right.id }
      let strip = (0..<4).map { _ in desktop.openWindow(on: display.id) }
      let owner = strip[landing.owner]
      @NavigationActor func float(_ id: WindowID, at frame: Rect) throws {
        try desktop.run("focus-window-id \(id.rawValue)")
        try desktop.run("toggle-floating")
        desktop.windows[id]?.frame = frame
        desktop.sync(externallyChangedFrames: [id: frame])
      }
      if landing.ownerFloats { try float(owner, at: Rect(x: display.frame.x + 900, y: 500, width: 500, height: 350)) }
      // The owner starts scrolled out of view.
      try desktop.run("focus-window-id \(strip[landing.owner == 0 ? 3 : 0].rawValue)")

      desktop.daemon.activeMonitorID = left.id
      try desktop.run("workspace a")
      let dialog = desktop.openWindow(on: left.id)
      try float(dialog, at: Rect(x: landing.startsInside ? 900 : 1_300, y: landing.startsInside ? 500 : 700, width: landing.size.width, height: landing.size.height))
      let nested = desktop.openWindow(on: left.id)
      try float(nested, at: Rect(x: 700, y: 60, width: 300, height: 200))
      desktop.windows[dialog]?.transientOwnerID = owner
      desktop.windows[nested]?.transientOwnerID = dialog
      desktop.sync()
      try desktop.run("focus-window-id \(dialog.rawValue)")

      // The animated switch only takes windows it can write to.
      for window in desktop.windows.values {
        desktop.daemon.platform.processIDs[window.id] = window.processID
        desktop.daemon.platform.elements[window.id] = AXUIElementCreateApplication(-window.processID)
        desktop.daemon.platform.applications[window.processID] = AXUIElementCreateApplication(-window.processID)
      }
      if landing.inOverview { try desktop.run("toggle-overview") }
      try desktop.run(landing.command)
      if landing.inOverview { try desktop.run("toggle-overview") }
      if landing.command.hasPrefix("send") { try desktop.run("workspace b") }

      let area = display.frame
      let shown = try #require(desktop.frame(of: owner))
      #expect(desktop.selectedWindowID(on: display.id) == dialog)
      #expect(shown.x >= area.x && shown.maxX <= area.maxX, "owner in view: \(shown)")
      for (id, ownerID, size) in [(dialog, owner, landing.size), (nested, dialog, (width: 300, height: 200))] {
        let over = try #require(desktop.frame(of: ownerID)), frame = try #require(desktop.frame(of: id))
        #expect(frame.width == size.width && frame.height == size.height)
        #expect(abs(frame.x - max(min(over.midX - frame.width / 2, area.maxX - frame.width), area.x)) <= 1, "\(frame) over \(over)")
        #expect(abs(frame.y - max(min(over.midY - frame.height / 2, area.maxY - frame.height), area.y)) <= 1, "\(frame) over \(over)")
      }
      let settled = desktop.writes.count
      for _ in 0..<3 { desktop.sync() }
      #expect(desktop.writeCount(to: dialog, since: settled) == 0)
    }
  }

  @Test @NavigationActor
  func `A dialog joining an owner in the hidden scratchpad keeps its place`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace b")
      let owner = desktop.openWindow()
      try desktop.run("toggle-scratchpad-window")
      try desktop.run("workspace a")
      let dialog = desktop.openWindow()
      try desktop.run("toggle-floating")
      let frame = Rect(x: 1_000, y: 550, width: 400, height: 300)
      desktop.windows[dialog]?.frame = frame
      desktop.sync(externallyChangedFrames: [dialog: frame])
      desktop.windows[dialog]?.transientOwnerID = owner
      desktop.sync()
      #expect(desktop.isParked(owner))
      try desktop.run("move-window-to-workspace b")
      #expect(desktop.frame(of: dialog) == frame && desktop.members(of: "b").contains(dialog))
    }
  }

  @Test @NavigationActor
  func `Focus, move, and center commands act on the focused floating window`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.5\n") { desktop in
      let tiles = (0..<3).map { _ in desktop.openWindow() }
      let floats = (0..<2).map { _ in desktop.openWindow() }
      for (index, id) in floats.enumerated() {
        try desktop.run("focus-window-id \(id.rawValue)")
        try desktop.run("toggle-floating")
        let frame = Rect(x: 100 + Double(index) * 700, y: 200, width: 400, height: 300)
        desktop.windows[id]?.frame = frame
        desktop.sync(externallyChangedFrames: [id: frame])
      }
      let (left, right) = (floats[0], floats[1])
      try desktop.run("focus-window-id \(left.rawValue)")
      let tiledFrames = tiles.map { desktop.frame(of: $0) }

      try desktop.run("focus-column right")
      #expect(desktop.selectedWindowID() == right && desktop.focusedWindowID == right)
      let requests = desktop.focusRequests.count
      try desktop.run("focus-column right")
      #expect(desktop.selectedWindowID() == right && desktop.focusRequests.count == requests)

      try desktop.run("move-column left")
      #expect(desktop.frame(of: right) == Rect(x: 750, y: 200, width: 400, height: 300))
      try desktop.run("move-window down")
      #expect(desktop.frame(of: right) == Rect(x: 750, y: 250, width: 400, height: 300))
      let write = desktop.writes.count
      desktop.sync()
      #expect(desktop.writeCount(to: right, since: write) == 0)

      // A held key builds on the frame asked for, though the app still reports an older one.
      let stale = try #require(desktop.frame(of: right))
      for _ in 0..<3 {
        #expect(desktop.daemon.handle("move-column left").ok)
        desktop.daemon.state.updateWindowFrame(stale, for: right)
      }
      #expect(desktop.frame(of: right)?.x == 600)
      desktop.sync()

      try desktop.run("center-column")
      #expect(desktop.frame(of: right)?.x == 520)
      #expect(tiles.map { desktop.frame(of: $0) } == tiledFrames && desktop.selectedWindowID() == right)

      // The next move starts from where macOS left the window, and nothing fights it.
      desktop.windows[right]?.placement = { Rect(x: max($0.x, 500), y: $0.y, width: $0.width, height: $0.height) }
      try desktop.run("move-column left")
      let mismatch = FrameMismatch(windowID: right, actual: try #require(desktop.frame(of: right)),
        target: try #require(desktop.daemon.floatingWindowFrames[right]))
      #expect(mismatch.actual.x == 500 && mismatch.target.x == 470)
      // An app that has not answered yet may still make the move.
      let coordinator = desktop.daemon.platform.frameCoordinator
      coordinator.lock.withLock { coordinator.latestWriteSucceededByWindowID[right] = false }
      for _ in 0..<3 { desktop.sync(targetMismatches: [mismatch]) }
      #expect(desktop.daemon.floatingWindowFrames[right]?.x == 470)
      coordinator.lock.withLock { coordinator.latestWriteSucceededByWindowID[right] = true }
      let settledWrites = desktop.writes.count
      for _ in 0..<3 { desktop.sync(targetMismatches: [mismatch]) }
      #expect(desktop.writeCount(to: right, since: settledWrites) == 0)
      #expect(desktop.frame(of: right)?.x == 500 && desktop.daemon.floatingWindowFrames[right]?.x == 500)
      try desktop.run("move-column right")
      #expect(desktop.frame(of: right)?.x == 550)

      // Another window, without focus; then the Overview, which queues the move for its exit.
      let y = try #require(desktop.frame(of: left)?.y)
      try desktop.run("on-window \(left.rawValue) move-window up")
      #expect(desktop.frame(of: left)?.y == y - 50 && desktop.selectedWindowID() == right)
      try desktop.run("toggle-overview")
      try desktop.run("move-column right")
      try desktop.run("center-column")
      try desktop.run("move-column right")
      #expect(desktop.daemon.floatingWindowFrames[right]?.x == 570 && desktop.selectedWindowID() == right)
      #expect(desktop.daemon.overviewFloatingFrameWriteIDs == [right])
      // A late report about the frame asked for before the move leaves the move alone.
      let late = FrameMismatch(windowID: right, actual: mismatch.actual,
        target: try #require(desktop.frame(of: right)))
      for _ in 0..<3 { desktop.sync(targetMismatches: [late]) }
      #expect(desktop.daemon.floatingWindowFrames[right]?.x == 570)
    }
  }

  @Test @NavigationActor
  func `A floating window stops at the next display and crosses only with a display command`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    try await withDesktop(monitors: [left, right]) { desktop in
      let tile = desktop.openWindow(on: left.id), floating = desktop.openWindow(on: left.id)
      try desktop.run("toggle-floating")
      for _ in 0..<40 { try desktop.run("move-column-or-to-monitor right") }
      let frame = try #require(desktop.frame(of: floating))
      // Frames land on whole points.
      #expect((0..<1).contains(right.physicalFrame.x - frame.maxX) && desktop.monitorID(containing: floating) == left.id)
      #expect(desktop.selectedWindowID() == floating && desktop.columns(of: "__defi_dynamic_1") == [[tile]])

      try desktop.run("focus-column-or-monitor right")
      #expect(desktop.daemon.activeMonitorID == right.id)
      try desktop.run("focus-column-or-monitor left")
      #expect(desktop.daemon.activeMonitorID == left.id && desktop.selectedWindowID() == floating)
      try desktop.run("move-column-to-monitor right")
      #expect(desktop.monitorID(containing: floating) == right.id && desktop.selectedWindowID() == floating)
      for _ in 0..<40 { try desktop.run("move-column left") }
      #expect(desktop.frame(of: floating)?.x == right.physicalFrame.x)
    }
  }

  @Test @NavigationActor
  func `Toggling floating on a tiled window with a stale parked frame keeps it on screen`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      _ = desktop.openWindow()
      let finder = desktop.openWindow()
      let tiledFrame = try #require(desktop.frame(of: finder))
      let viewport = try #require(desktop.daemon.viewportsByMonitor[desktop.monitors[0].id])
      let parkedFrame = Rect(
        x: viewport.x + viewport.width - 1,
        y: tiledFrame.y,
        width: tiledFrame.width,
        height: tiledFrame.height
      )
      // Simulate a stale parked frame in runtime state (e.g. from cache retention or an in-flight unpark).
      desktop.daemon.state.updateWindowFrame(parkedFrame, for: finder)

      let response = desktop.daemon.handle("toggle-floating")
      #expect(response.ok)
      #expect(desktop.daemon.state.windows[finder]?.floating == true)
      let floatingFrame = try #require(desktop.daemon.floatingWindowFrames[finder])
      let expected = Rect(
        x: (viewport.x + (viewport.width - tiledFrame.width) / 2).rounded(),
        y: (viewport.y + (viewport.height - tiledFrame.height) / 2).rounded(),
        width: tiledFrame.width,
        height: tiledFrame.height
      )
      #expect(abs(floatingFrame.x - expected.x) <= 1 && abs(floatingFrame.y - expected.y) <= 1)
      #expect(floatingFrame.width == tiledFrame.width && floatingFrame.height == tiledFrame.height)
      #expect(abs((desktop.daemon.state.windows[finder]?.frame.x ?? 0) - expected.x) <= 1)
      #expect(desktop.frame(of: finder) == desktop.daemon.state.windows[finder]?.frame)

      // Switching away and back parks and unparks the floating window at its on-screen frame.
      desktop.sync()
      let shownFloatingFrame = try #require(desktop.frame(of: finder))
      try desktop.run("workspace b")
      try desktop.run("workspace a")
      #expect(desktop.frame(of: finder) == shownFloatingFrame)

      // Toggling back to tiled restores it on screen.
      try desktop.run("toggle-floating")
      #expect(desktop.daemon.state.windows[finder]?.floating == false)
      #expect(!desktop.isParked(finder))
    }
  }

  @Test @NavigationActor
  func `Hidden windows wait at a bottom corner with park_in_corners and return to their place`() async throws {
    try await withDesktop(config: "[layout]\npark_in_corners = true\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let window = desktop.openWindow()
      let shown = try #require(desktop.frame(of: window))
      let visible = desktop.monitors[0].frame
      try desktop.run("workspace b")
      let parked = try #require(desktop.frame(of: window))
      #expect(desktop.isParked(window))
      #expect(parked.y == visible.y + visible.height - 32)
      #expect(parked.width == shown.width && parked.height == shown.height)
      try desktop.run("workspace a")
      #expect(desktop.frame(of: window) == shown)
    }
  }

  /// The Dock hiding, new gaps or a reserved edge change every window's size; a window out of sight must not
  /// keep the old one until it is shown, where it would visibly jump to its new size.
  @Test(arguments: ["dock", "gaps", "reserved", "restart"]) @NavigationActor
  func `Windows out of sight take the new size when the usable area changes`(change: String) async throws {
    let config = "[workspaces]\nnames = [\"a\", \"b\"]\n"
    try await withDesktop(config: config) { desktop in
      let full = desktop.monitors[0]
      let withDock = MonitorSnapshot(id: full.id, frame: Rect(x: 0, y: 25, width: 1_440, height: 805),
        physicalFrame: full.physicalFrame, name: full.name)
      if change == "dock" || change == "restart" { desktop.monitors = [withDock]; desktop.sync() }
      try desktop.run("workspace b")
      let elsewhere = desktop.openWindow()
      try desktop.run("workspace a")
      let column = desktop.openWindow()
      for _ in 0..<3 { _ = desktop.openWindow() }
      let shown = try #require(desktop.selectedWindowID())
      let before = try #require(desktop.frame(of: shown))
      #expect(desktop.isParked(column) && desktop.isParked(elsewhere))

      switch change {
      case "gaps":
        try desktop.updateConfig(config + "[layout]\ngaps = 30\n")
        await desktop.reloadConfig()
      case "reserved": try desktop.run("set-reserved-area bottom 60")
      case "restart":
        desktop.monitors = [full]
        try desktop.restart()
      default:
        desktop.monitors = [full]
        desktop.sync()
      }
      desktop.sync()
      let after = try #require(desktop.frame(of: shown))
      #expect(after.height != before.height)
      for window in [column, elsewhere] {
        let parked = try #require(desktop.frame(of: window))
        #expect(desktop.isParked(window) && parked.height == after.height && parked.width == after.width)
      }
      #expect(desktop.daemon.resizedParkedWindowIDs.isEmpty)
    }
  }

  @Test @NavigationActor
  func `A parked window that keeps its own size stays put when the usable area changes`() async throws {
    try await withDesktop(config: "[layout]\ngaps = 8\n[[rules]]\napp_id = \"fixed\"\nintrinsic_size = true\n") { desktop in
      let fixed = desktop.openWindow(appID: "fixed", frame: Rect(x: 0, y: 25, width: 320, height: 640))
      for _ in 0..<4 { _ = desktop.openWindow() }
      let before = try #require(desktop.frame(of: fixed))
      #expect(desktop.isParked(fixed) && before.x < 0)
      let written = desktop.writes.count
      try desktop.run("set-reserved-area bottom 60")
      #expect(desktop.frame(of: fixed)?.width == before.width && desktop.frame(of: fixed)?.height == before.height)
      #expect(desktop.writes.dropFirst(written).allSatisfy { $0.windowID != fixed || $0.actual.x == before.x })
    }
  }

  @Test @NavigationActor
  func `A size read while parked corrects the next parking spot`() async throws {
    try await withDesktop { desktop in
      let first = desktop.openWindow()
      for _ in 0..<3 { _ = desktop.openWindow() }
      let real = try #require(desktop.frame(of: first))
      #expect(desktop.isParked(first) && real.x < 0)
      // State can still hold the size the window opened at, while snapshots wait for a pause in the commands.
      desktop.daemon.state.updateWindowFrame(
        Rect(x: real.x, y: real.y, width: real.width - 200, height: real.height), for: first)
      desktop.daemon.acceptParkedSize(CGSize(width: real.width, height: real.height), for: first)
      desktop.daemon.applyCurrentLayout()
      let parked = try #require(desktop.frame(of: first))
      #expect(parked.width == real.width && abs(parked.maxX - parkedSliverWidth) < 0.5)
    }
  }

  @Test @NavigationActor
  func `Toggling floating centers a tiled window and restores its moved floating frame`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      _ = desktop.openWindow()
      let target = desktop.openWindow()
      try desktop.run("focus-window-id \(target.rawValue)")
      let viewport = try #require(desktop.daemon.viewportsByMonitor[desktop.monitors[0].id])
      let tiledFrame = try #require(desktop.frame(of: target))

      try desktop.run("toggle-floating")
      let centered = Rect(
        x: (viewport.x + (viewport.width - tiledFrame.width) / 2).rounded(),
        y: (viewport.y + (viewport.height - tiledFrame.height) / 2).rounded(),
        width: tiledFrame.width,
        height: tiledFrame.height
      )
      #expect(abs(try #require(desktop.frame(of: target)).x - centered.x) <= 1)
      #expect(abs(try #require(desktop.frame(of: target)).y - centered.y) <= 1)

      let moved = Rect(
        x: viewport.x + 120, y: viewport.y + 90, width: 520, height: 360)
      desktop.windows[target]?.frame = moved
      desktop.sync(externallyChangedFrames: [target: moved])
      #expect(desktop.frame(of: target) == moved)

      try desktop.run("toggle-floating")
      #expect(desktop.daemon.state.windows[target]?.floating == false)
      #expect(desktop.daemon.state.lastFloatingFrames[target] == moved)
      #expect(desktop.frame(of: target) != moved)

      try desktop.run("toggle-floating")
      #expect(desktop.daemon.state.windows[target]?.floating == true)
      #expect(desktop.daemon.floatingWindowFrames[target] == moved)
      #expect(desktop.frame(of: target) == moved)
    }
  }

  @Test @NavigationActor
  func `Width commands resize a focused floating window on its own display`() async throws {
    let monitors = [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right")]
    let config = "[layout]\ndefault_column_width = 0.8\n[[rules]]\napp_id = \"float\"\nwindow = \"force-floating\"\n"
    try await withDesktop(config: config, monitors: monitors) { desktop in
      let tiled = desktop.openWindow()
      let floating = desktop.openWindow(appID: "float", frame: Rect(x: 700, y: 200, width: 400, height: 300))
      let tiledFrame = try #require(desktop.frame(of: tiled))
      let focusRequests = desktop.focusRequests.count

      try desktop.run("set-column-width 30%")
      #expect(desktop.frame(of: floating) == Rect(x: 684, y: 200, width: 432, height: 300))
      try desktop.run("cycle-width next")
      #expect(desktop.frame(of: floating) == Rect(x: 663, y: 200, width: 475, height: 300))
      // Two commands before the desktop reports back add up.
      _ = desktop.daemon.handle("set-column-width +10")
      try desktop.run("set-column-width +10")
      #expect(desktop.frame(of: floating) == Rect(x: 653, y: 200, width: 495, height: 300))
      try desktop.run("set-column-width 80%")
      #expect(desktop.frame(of: floating) == Rect(x: 288, y: 200, width: 1_152, height: 300))
      try desktop.run("maximize-column")
      try desktop.run("expand-column-to-available-width")
      desktop.sync()
      #expect(desktop.frame(of: floating) == Rect(x: 288, y: 200, width: 1_152, height: 300))

      #expect(desktop.frame(of: tiled) == tiledFrame)
      #expect(desktop.selectedWindowID() == floating && desktop.monitorID(containing: floating) == monitors[0].id)
      #expect(desktop.focusRequests.count == focusRequests)

      // Tiled again, the window is a column, before the desktop reports back too.
      _ = desktop.daemon.handle("toggle-floating")
      try desktop.run("set-column-width 50%")
      let workspace = try #require(desktop.daemon.state.monitors[0].workspaces.first)
      #expect(workspace.columns[workspace.focusedColumn].width == .fraction(0.5))
      #expect(desktop.frame(of: floating)?.height != 300)
    }
  }

  @Test @NavigationActor
  func `Width commands reach a floating window by ID, on a hidden workspace, and in the Overview`() async throws {
    let config = "[workspaces]\nnames = [\"a\", \"b\"]\n[[rules]]\napp_id = \"float\"\nwindow = \"force-floating\"\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace a")
      let tiled = desktop.openWindow()
      let floating = desktop.openWindow(appID: "float", frame: Rect(x: 100, y: 200, width: 400, height: 300))
      try desktop.run("focus-window-id \(tiled.rawValue)")
      try desktop.run("on-window \(floating.rawValue) set-column-width 50%")
      #expect(desktop.frame(of: floating) == Rect(x: 0, y: 200, width: 720, height: 300))
      #expect(desktop.selectedWindowID() == tiled)
      #expect(desktop.send("on-window \(floating.rawValue) maximize-column").code == "refused")

      try desktop.run("workspace b")
      try desktop.run("on-window \(floating.rawValue) set-column-width -20")
      #expect(desktop.isParked(floating))
      try desktop.run("workspace a")
      #expect(desktop.frame(of: floating) == Rect(x: 10, y: 200, width: 700, height: 300))

      try desktop.run("focus-window-id \(floating.rawValue)")
      try desktop.run("toggle-overview")
      try desktop.run("set-column-width 600")
      #expect(desktop.daemon.floatingWindowFrames[floating]?.width == 600)
      #expect(desktop.send("maximize-column").ok == false)
      try desktop.run("toggle-overview")
    }
  }

  @Test @NavigationActor
  func `A floating window that refuses a width says so`() async throws {
    let config = "[[rules]]\napp_id = \"float\"\nwindow = \"force-floating\"\n"
    try await withDesktop(config: config) { desktop in
      let frame = Rect(x: 100, y: 200, width: 400, height: 300)
      let fixed = desktop.openWindow(appID: "float", frame: frame, minimumWidth: 400, maximumWidth: 400)
      let writes = desktop.writes.count
      #expect(try desktop.run("set-column-width 30%") == ResizeRefusal.windowWidth.rawValue)
      #expect(try desktop.run("cycle-width next") == ResizeRefusal.windowWidth.rawValue)
      #expect(desktop.frame(of: fixed) == frame && desktop.writes.count == writes)

      // An undeclared minimum shows once the app has settled above the width asked for.
      let stubborn = desktop.openWindow(appID: "float", frame: Rect(x: 100, y: 200, width: 600, height: 300))
      desktop.windows[stubborn]?.minimumSize = CGSize(width: 500, height: 0)
      desktop.windows[stubborn]?.declaresSizeLimits = false
      #expect(try desktop.run("set-column-width 200") == "ok")
      desktop.sync(externallyChangedFrames: [stubborn: try #require(desktop.frame(of: stubborn))])
      // The window keeps its centre at the width the app chose.
      #expect(desktop.frame(of: stubborn) == Rect(x: 150, y: 200, width: 500, height: 300))
      #expect(try desktop.run("set-column-width 200") == ResizeRefusal.windowWidth.rawValue)
      #expect(try desktop.run("set-column-width 550") == "ok")
      #expect(desktop.frame(of: stubborn)?.width == 550)

      // Moved before the app settles, the window keeps the center of the new place.
      try desktop.run("set-column-width 600")
      let center = try #require(desktop.frame(of: stubborn)).x + 300
      _ = desktop.daemon.handle("set-column-width 200")
      _ = desktop.daemon.handle("move-column right")
      desktop.sync(externallyChangedFrames: [stubborn: try #require(desktop.frame(of: stubborn))])
      #expect(desktop.frame(of: stubborn) == Rect(x: center + 50 - 250, y: 200, width: 500, height: 300))
      try desktop.run("move-column left")
      try desktop.run("set-column-width 550")

      // Refused outright, the app reports no change: the lasting mismatch settles it.
      desktop.windows[stubborn]?.minimumSize = CGSize(width: 550, height: 0)
      #expect(try desktop.run("set-column-width 200") == "ok")
      let target = try #require(desktop.daemon.floatingWindowFrames[stubborn])
      let mismatch = FrameMismatch(
        windowID: stubborn, actual: try #require(desktop.frame(of: stubborn)), target: target)
      // Two early reports leave the width for the lasting mismatch to settle.
      desktop.daemon.acceptSettledTiledSizeClamps([mismatch])
      desktop.daemon.acceptSettledTiledSizeClamps([mismatch])
      desktop.daemon.learnPersistentWidthConstraints(
        [mismatch], previous: [mismatch], observedSince: [stubborn: 0], now: 10)
      #expect(desktop.daemon.floatingWindowFrames[stubborn] == Rect(x: 125, y: 200, width: 550, height: 300))
      desktop.sync()
      #expect(desktop.frame(of: stubborn)?.x == 125)
      #expect(try desktop.run("set-column-width 200") == ResizeRefusal.windowWidth.rawValue)

      // A refusal of a few points settles too, and the next step starts from the real width.
      try desktop.run("set-column-width 600")
      try desktop.run("set-column-width 550")
      #expect(try desktop.run("set-column-width 540") == "ok")
      let near = FrameMismatch(
        windowID: stubborn, actual: try #require(desktop.frame(of: stubborn)),
        target: try #require(desktop.daemon.floatingWindowFrames[stubborn]))
      desktop.daemon.learnPersistentWidthConstraints(
        [near], previous: [near], observedSince: [stubborn: 0], now: 10)
      #expect(desktop.daemon.floatingWindowFrames[stubborn]?.width == 550)
      #expect(try desktop.run("set-column-width -10") == ResizeRefusal.windowWidth.rawValue)
      #expect(try desktop.run("set-column-width +20") == "ok")
      #expect(desktop.frame(of: stubborn)?.width == 570)
    }
  }

  @Test @NavigationActor
  func `A floating window sent to another display before its width settles keeps its new place`() async throws {
    let config = "[[rules]]\napp_id = \"float\"\nwindow = \"force-floating\"\n"
    try await withDesktop(config: config, monitors: [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right")]) { desktop in
      let window = desktop.openWindow(appID: "float", frame: Rect(x: 100, y: 200, width: 600, height: 300))
      desktop.windows[window]?.minimumSize = CGSize(width: 500, height: 0)
      desktop.windows[window]?.declaresSizeLimits = false
      _ = desktop.daemon.handle("set-column-width 200")
      _ = desktop.daemon.handle("move-window-to-monitor next")
      let target = try #require(desktop.daemon.floatingWindowFrames[window])
      #expect(target.x > 1_440 && target.width == 200)
      desktop.sync(externallyChangedFrames: [window: try #require(desktop.frame(of: window))])
      #expect(desktop.frame(of: window) == Rect(x: target.x + 100 - 250, y: 200, width: 500, height: 300))
    }
  }

  @Test @NavigationActor
  func `Pinned column stays in place across scrolls, swipes, and workspace switches`() async throws {
    let config = "[workspaces]\nnames = [\"a\", \"b\"]\n[input]\nscroll_gestures = true\nscroll_gesture_modifier = \"ctrl+alt\"\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace a")
      let pinned = desktop.openWindow(), strip = (0..<3).map { _ in desktop.openWindow() }
      try desktop.run("focus-window-id \(pinned.rawValue)")
      try desktop.run("pin-column left")
      let pinnedFrame = try #require(desktop.frame(of: pinned))

      @NavigationActor func verifyPinnedInvariant(_ label: String) throws {
        #expect(desktop.frame(of: pinned) == pinnedFrame, "Pinned moved after \(label)")
        let edge = pinnedFrame.maxX
        for id in strip {
          guard let rect = desktop.frame(of: id) else { continue }
          #expect(!(rect.x < edge - 1 && rect.maxX > edge + 1),
            "Strip window straddles pinned edge after \(label): \(rect)")
        }
      }

      for _ in 0..<4 {
        try desktop.run("focus-column right")
        try verifyPinnedInvariant("focus-column right")
      }
      var visited = Set<WindowID>()
      for (steps, delta) in [(12, 40.0), (25, 40.0), (8, -60.0), (30, -40.0)] {
        desktop.swipe(vertical: false, steps: steps, deltaPerStep: delta)
        try verifyPinnedInvariant("swipe \(steps)x\(delta)")
        if let selected = desktop.selectedWindowID() { visited.insert(selected) }
      }
      #expect(visited.count > 1)

      // Vertical swipe switches workspace while keeping the pinned column fixed.
      desktop.swipe(vertical: true, steps: 20, deltaPerStep: -60)
      #expect(desktop.activeWorkspaceID() != "a" && desktop.frame(of: pinned) == pinnedFrame)

      try desktop.run("workspace b")
      #expect(desktop.frame(of: pinned) == pinnedFrame && desktop.members(of: "b") == [pinned])
      _ = desktop.send("move-column-to-workspace a")
      #expect(desktop.members(of: "b") == [pinned])

      try desktop.run("workspace a")
      #expect(desktop.frame(of: pinned) == pinnedFrame && Set(desktop.members(of: "a")) == Set([pinned] + strip))
    }
  }

  @Test(arguments: ["left", "right"]) @NavigationActor
  func `A column pinned to its workspace leaves and returns with it beside the display's`(edge: String) async throws {
    let config = "[layout]\ndefault_column_width = 0.25\n[workspaces]\nnames = [\"a\", \"b\"]\n[input]\nscroll_gestures = true\nscroll_gesture_modifier = \"ctrl+alt\"\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace a")
      let strip = (0..<3).map { _ in desktop.openWindow() }
      let local = desktop.openWindow()
      try desktop.run("pin-column-to-workspace \(edge)")
      let global = desktop.openWindow()
      try desktop.run("pin-column \(edge)")
      let globalFrame = try #require(desktop.frame(of: global)), localFrame = try #require(desktop.frame(of: local))
      #expect(edge == "left" ? globalFrame.maxX < localFrame.x : localFrame.maxX < globalFrame.x)

      @NavigationActor func verify(_ label: String, home: Bool) {
        #expect(desktop.frame(of: global) == globalFrame, "the display's pin moved after \(label)")
        #expect(desktop.isParked(local) == !home, "the workspace's pin after \(label)")
        if home { #expect(desktop.frame(of: local) == localFrame, "the workspace's pin moved after \(label)") }
      }
      for direction in ["left", "left", "left", "right", "right", "right"] {
        try desktop.run("focus-column \(direction)")
        verify("focus-column \(direction)", home: true)
      }
      desktop.swipe(vertical: false, steps: 12, deltaPerStep: 40)
      verify("a sideways swipe", home: true)
      try desktop.run("workspace b")
      verify("leaving", home: false)
      #expect(desktop.members(of: "b") == [global] && Set(desktop.members(of: "a")) == Set(strip + [local]))
      try desktop.run("workspace a")
      verify("coming back", home: true)
      // There and back before the first switch ends.
      for target in ["b", "a", "b", "a"] { try desktop.run("workspace \(target)") }
      verify("quick switches", home: true)
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `Columns pinned at both edges stay in place while the strip moves between them`(oneApp: Bool) async throws {
    let config = "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n[input]\nscroll_gestures = true\nscroll_gesture_modifier = \"ctrl+alt\"\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace a")
      let left = desktop.openWindow()
      let strip = (0..<4).map { _ in
        oneApp ? desktop.openWindow(appID: "strip", processID: 777) : desktop.openWindow()
      }
      let right = desktop.openWindow()
      try desktop.run("pin-column right")
      try desktop.run("focus-window-id \(left.rawValue)")
      try desktop.run("pin-column left")
      let leftFrame = try #require(desktop.frame(of: left)), rightFrame = try #require(desktop.frame(of: right))
      #expect(leftFrame.maxX < rightFrame.x)

      @NavigationActor func verify(_ label: String) throws {
        #expect(desktop.frame(of: left) == leftFrame && desktop.frame(of: right) == rightFrame, "a pin moved after \(label)")
        let selected = try #require(desktop.selectedWindowID())
        let shown = strip.filter { !desktop.isParked($0) }.compactMap { desktop.frame(of: $0) }
        let from = try #require(shown.map(\.x).min()), to = try #require(shown.map(\.maxX).max())
        #expect(from <= leftFrame.maxX + 17 && to >= rightFrame.x - 17, "a hole beside a pin after \(label): \(shown)")
        if strip.contains(selected) {
          let frame = try #require(desktop.frame(of: selected))
          #expect(frame.x >= leftFrame.maxX - 1 && frame.maxX <= rightFrame.x + 1, "the selected window reaches a pin after \(label)")
        }
        #expect(!desktop.isParked(selected), "the selected window is hidden after \(label)")
      }

      for direction in Array(repeating: "right", count: 5) + Array(repeating: "left", count: 5) {
        try desktop.run("focus-column \(direction)")
        try verify("focus-column \(direction)")
      }
      for (steps, delta) in [(12, 40.0), (25, 40.0), (8, -60.0), (30, -40.0)] {
        desktop.swipe(vertical: false, steps: steps, deltaPerStep: delta)
        try verify("swipe \(steps)x\(delta)")
      }
      try desktop.run("workspace b")
      #expect(Set(desktop.members(of: "b")) == [left, right])
      #expect(desktop.frame(of: left) == leftFrame && desktop.frame(of: right) == rightFrame)
      try desktop.run("workspace a")
      try verify("coming back")
    }
  }

  @Test @NavigationActor
  func `A display's rules pin an open window when it connects and give it back when it leaves`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, name: "Right")
    let config = """
      [workspaces]
      names = ["a", "others"]
      [[rules]]
      app_id = "music"
      workspace = "others"
      [[rules]]
      app_id = "music"
      monitor = "Right"
      pin = "left"
      initial_column_width = 0.25
      """
    try await withDesktop(config: config, monitors: [left]) { desktop in
      try desktop.run("workspace a")
      let editor = desktop.openWindow(), music = desktop.openWindow(appID: "music")
      try desktop.run("focus-window-id \(editor.rawValue)")
      try desktop.run("workspace a")
      #expect(desktop.members(of: "others") == [music] && desktop.isParked(music))
      for _ in 0..<2 {
        desktop.monitors = [left, right]; desktop.sync()
        let frame = try #require(desktop.frame(of: music))
        #expect(!desktop.isParked(music) && frame.x >= 1_440 && frame.maxX < 1_440 + 1_440 / 2)
        #expect(desktop.selectedWindowID() == editor)
        desktop.monitors = [left]; desktop.sync()
        #expect(desktop.members(of: "others") == [music] && desktop.isParked(music))
        #expect(desktop.selectedWindowID() == editor && !desktop.isParked(editor))
        expectNoLeak(desktop, "disconnected")
      }
    }
  }

  @Test @NavigationActor
  func `Scratchpad shows, parks cleanly, follows workspaces, and resists stale native focus`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let tiled = desktop.openWindow(), scratch = desktop.openWindow()
      try desktop.run("focus-window-id \(scratch.rawValue)")
      try desktop.run("toggle-scratchpad-window")
      #expect(desktop.isParked(scratch) && desktop.selectedWindowID() == tiled)

      try desktop.run("toggle-scratchpad")
      #expect(!desktop.isParked(scratch) && desktop.selectedWindowID() == scratch)
      let shownFrame = try #require(desktop.frame(of: scratch))

      try desktop.run("workspace b")
      #expect(desktop.frame(of: scratch) == shownFrame)

      // On an empty workspace, hiding the scratchpad parks it and keeps it parked.
      try desktop.run("toggle-scratchpad")
      #expect(desktop.isParked(scratch))
      // Lingered native focus on the parked scratchpad must not pull it back or undo workspace switches.
      desktop.focusedWindowID = scratch
      desktop.sync(nativeFocusChanged: false)
      #expect(desktop.isParked(scratch))

      try desktop.run("workspace a")
      #expect(desktop.activeWorkspaceID() == "a")
      try desktop.run("toggle-scratchpad")
      #expect(desktop.frame(of: scratch) == shownFrame)

      // Taken out, it takes its column back, as tall as its neighbour.
      try desktop.run("toggle-scratchpad-window")
      #expect(desktop.columns(of: "a") == [[tiled], [scratch]] && desktop.selectedWindowID() == scratch)
      #expect(desktop.frame(of: scratch)?.height == desktop.frame(of: tiled)?.height)
    }
  }

  @Test @NavigationActor
  func `Activate floating moves native focus both ways and does nothing with one side empty`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.5\n") { desktop in
      let first = desktop.openWindow()
      @NavigationActor func pressWithoutFocusChange() throws {
        let requests = desktop.focusRequests.count
        try desktop.run("activate-floating")
        #expect(desktop.focusRequests.count == requests)
      }
      try pressWithoutFocusChange()
      try desktop.run("toggle-floating")
      try pressWithoutFocusChange()
      #expect(desktop.selectedWindowID() == first && desktop.focusedWindowID == first)

      let tiles = (0..<4).map { _ in desktop.openWindow() }
      try desktop.run("focus-window-id \(tiles[1].rawValue)")
      let frames = tiles.map { desktop.frame(of: $0) }
      try desktop.run("activate-floating")
      #expect(desktop.selectedWindowID() == first && desktop.focusedWindowID == first)
      try desktop.run("activate-floating")
      #expect(desktop.selectedWindowID() == tiles[1] && desktop.focusedWindowID == tiles[1])
      #expect(tiles.map { desktop.frame(of: $0) } == frames)

      try desktop.run("toggle-overview")
      #expect(!desktop.send("activate-floating").ok && desktop.selectedWindowID() == tiles[1])
    }
  }

  @Test(arguments: [true, false]) @NavigationActor
  func `A column resized out of sight has its new width before its workspace shows`(inOverview: Bool) async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.4\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let window = desktop.openWindow(), daemon = desktop.daemon
      let monitorID = try #require(daemon.activeMonitorID), before = try #require(desktop.frame(of: window))
      try desktop.run("workspace b")
      if inOverview {
        try desktop.run("toggle-overview")
        #expect(daemon.editLayoutFromOverview(try parseCommand("set-column-width 80%"), intent: OverviewWindowIntent(
          windowID: window, expectedAppID: try #require(daemon.state.windows[window]).appID,
          sourceMonitorID: monitorID, sourceWorkspaceID: WorkspaceID(rawValue: "a"))).ok)
        try desktop.run("toggle-overview")
      } else {
        try desktop.run("on-window \(window.rawValue) set-column-width 80%")
      }
      desktop.sync()
      let parked = try #require(desktop.frame(of: window))
      #expect(parked.width > before.width * 1.9 && desktop.isParked(window))
      // At the left edge macOS would refuse a size that leaves less than 24 points on screen.
      let resize = try #require(desktop.writes.first { $0.windowID == window && $0.requested.width == parked.width })
      #expect(resize.hidden && resize.requested.x > before.x)
      let shown = desktop.writes.count
      try desktop.run("workspace a")
      desktop.sync()
      #expect(desktop.writes.dropFirst(shown).filter { $0.windowID == window }.allSatisfy { $0.requested.width == parked.width })
    }
  }

  @Test @NavigationActor
  func `Daemon JSON reports scratchpad membership and visibility`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      let scratch = desktop.openWindow()
      try desktop.run("toggle-scratchpad-window")
      try desktop.run("toggle-scratchpad")

      let state = try JSONDecoder().decode(
        WorkspaceStateSnapshot.self,
        from: Data(try desktop.run("list-workspaces --json").utf8)
      )
      let monitor = try #require(state.monitors.first)
      #expect(monitor.scratchpadShown)
      #expect(
        monitor.workspaces.flatMap(\.windows)
          .contains { $0.id == scratch.rawValue && $0.scratchpad }
      )

      let windows = try JSONDecoder().decode(
        WindowListSnapshot.self,
        from: Data(try desktop.run("list-windows --json").utf8)
      )
      #expect(windows.windows.first { $0.id == scratch.rawValue }?.scratchpad == true)
    }
  }

  @Test @NavigationActor
  func `Daemon JSON reports overview, process, pinned, fullscreen, and tab state`() async throws {
    try await withDesktop(
      config: "[layout]\ndefault_column_width = 0.4\n[workspaces]\nnames = [\"a\"]\n"
    ) { desktop in
      try desktop.run("workspace a")
      let pinned = desktop.openWindow()
      try desktop.run("pin-column left")
      let hidden = desktop.openWindow(), shown = desktop.openWindow()
      try desktop.run("focus-window-id \(shown.rawValue)")
      try desktop.run("join-window left")
      try desktop.run("toggle-column-tabbed-display")

      @NavigationActor func workspaceState() throws -> WorkspaceStateSnapshot {
        try JSONDecoder().decode(
          WorkspaceStateSnapshot.self,
          from: Data(try desktop.run("list-workspaces --json").utf8)
        )
      }

      #expect(try workspaceState().overviewOpen == false)
      try desktop.run("toggle-overview")
      #expect(desktop.daemon.overviewState.isOpen)
      #expect(try workspaceState().overviewOpen)
      try desktop.run("toggle-overview")
      #expect(try workspaceState().overviewOpen == false)

      let windows = try JSONDecoder().decode(
        WindowListSnapshot.self,
        from: Data(try desktop.run("list-windows --json").utf8)
      )
      let pinnedWindow = try #require(windows.windows.first { $0.id == pinned.rawValue })
      #expect(pinnedWindow.pid != nil)
      #expect(pinnedWindow.pinned)
      #expect(!pinnedWindow.nativeFullscreen)
      #expect(pinnedWindow.tab == nil)
      let hiddenWindow = try #require(windows.windows.first { $0.id == hidden.rawValue })
      let shownWindow = try #require(windows.windows.first { $0.id == shown.rawValue })
      #expect(!hiddenWindow.pinned && hiddenWindow.tab == "hidden")
      #expect(shownWindow.tab == "shown")
    }
  }

  @Test @NavigationActor
  func `JSON listings report geometry, columns, and the scroll offset`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.4\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let left = desktop.openWindow(), right = desktop.openWindow()
      try desktop.run("set-column-width 60%")

      let windows = try JSONDecoder().decode(
        WindowListSnapshot.self, from: Data(try desktop.run("list-windows --json").utf8))
      let entry = try #require(windows.windows.first { $0.id == right.rawValue })
      #expect(entry.frame == desktop.frame(of: right))
      #expect(entry.visible == true)

      let state = try JSONDecoder().decode(
        WorkspaceStateSnapshot.self, from: Data(try desktop.run("list-workspaces --json").utf8))
      let monitor = try #require(state.monitors.first)
      #expect(monitor.frame == desktop.monitors[0].frame && monitor.name == desktop.monitors[0].name)
      #expect(monitor.visibleFrame != nil)
      let workspace = try #require(monitor.workspaces.first { $0.id == "a" })
      #expect(workspace.columns.map(\.windows) == [[left.rawValue], [right.rawValue]])
      #expect(workspace.columns.map(\.widthFraction) == [0.4, 0.6])
      #expect(workspace.scrollOffset != nil)

      try desktop.run("workspace b")
      let parked = try JSONDecoder().decode(
        WindowListSnapshot.self, from: Data(try desktop.run("list-windows --json").utf8))
      #expect(parked.windows.first { $0.id == left.rawValue }?.visible == false)
    }
  }

  @Test @NavigationActor
  func `on-window edits another window and keeps the selection`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\"]\n") { desktop in
      try desktop.run("workspace a")
      let first = desktop.openWindow(), second = desktop.openWindow(), third = desktop.openWindow()
      try desktop.run("focus-window-id \(first.rawValue)")

      try desktop.run("on-window \(third.rawValue) set-column-width 50%")
      #expect(desktop.selectedWindowID() == first)
      #expect(desktop.daemon.state.monitors[0].workspaces.first { $0.id.rawValue == "a" }?.columns.last?.width == .fraction(0.5))
      #expect(desktop.frame(of: third)?.width ?? 0 > desktop.frame(of: second)?.width ?? 0)

      try desktop.run("on-window \(second.rawValue) join-window left")
      #expect(desktop.columns(of: "a") == [[first, second], [third]])
      #expect(desktop.selectedWindowID() == first)

      #expect(desktop.send("on-window \(third.rawValue) focus-column left").code == "unsupported")
      #expect(desktop.send("on-window 999999 set-column-width 50%").code == "not-found")
      #expect(desktop.send("on-window \(third.rawValue) spawn-sh echo").ok == false)
      try desktop.run("toggle-overview")
      #expect(desktop.send("on-window \(third.rawValue) set-column-width 30%").code == "overview-open")
      try desktop.run("toggle-overview")
    }
  }

  @Test @NavigationActor
  func `on-window keeps the scroll position, the shown tabs, and a floating selection's column`() async throws {
    let config = "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\"]\n"
      + "[[rules]]\napp_id = \"float\"\nwindow = \"force-floating\"\n"
    try await withDesktop(config: config) { desktop in
      @NavigationActor func workspace() throws -> Workspace {
        try #require(desktop.daemon.state.monitors[0].workspaces.first { $0.id.rawValue == "a" })
      }
      @NavigationActor func shownTab() throws -> WindowID {
        let column = try #require(try workspace().columns.last)
        return column.windows[column.focusedWindow]
      }
      try desktop.run("workspace a")
      let columns = (0..<5).map { _ in desktop.openWindow() }
      let tab = desktop.openWindow()
      try desktop.run("join-window left")
      try desktop.run("toggle-column-tabbed-display")
      try desktop.run("focus-window-id \(columns[2].rawValue)")

      try desktop.run("on-window \(columns[4].rawValue) set-column-width 40%")
      #expect(try workspace().columns.last?.width == .fraction(0.4))
      #expect(try shownTab() == tab)
      #expect(desktop.selectedWindowID() == columns[2] && desktop.activeWorkspaceID() == "a")

      // Joining a tabbed column brings the window in as a hidden tab.
      try desktop.run("on-window \(columns[3].rawValue) join-window right")
      #expect(try workspace().columns.last?.windows == [columns[4], tab, columns[3]])
      #expect(try shownTab() == tab)

      // A swap leaves the tab on screen in the column it takes the window from.
      try desktop.run("on-window \(columns[3].rawValue) swap-window left")
      #expect(try workspace().columns.last?.windows == [columns[4], tab, columns[2]])
      #expect(desktop.selectedWindowID() == columns[2])
      try desktop.run("on-window \(columns[3].rawValue) swap-window right")
      #expect(desktop.selectedWindowID() == columns[2])

      let floating = desktop.openWindow(appID: "float", frame: Rect(x: 100, y: 200, width: 400, height: 300))
      try desktop.run("focus-window-id \(floating.rawValue)")
      let focusedTile = try workspace().focusedTiledWindowID
      try desktop.run("on-window \(columns[0].rawValue) set-column-width 40%")
      #expect(desktop.selectedWindowID() == floating)
      #expect(try workspace().focusedTiledWindowID == focusedTile)


      // The column behind the floating selection stays when the edited window leaves it.
      try desktop.run("on-window \(columns[1].rawValue) join-window left")
      try desktop.run("focus-window-id \(columns[1].rawValue)")
      try desktop.run("focus-window-id \(floating.rawValue)")
      // Its selected window also holds it when a swap takes the other one away.
      try desktop.run("on-window \(columns[2].rawValue) swap-window left")
      #expect(desktop.columns(of: "a").first == [columns[2], columns[1]])
      #expect(try workspace().focusedTiledWindowID == columns[1])
      try desktop.run("on-window \(columns[2].rawValue) swap-window right")
      try desktop.run("on-window \(columns[1].rawValue) unjoin-windows")
      #expect(desktop.columns(of: "a").prefix(2) == [[columns[0]], [columns[1]]])
      #expect(try workspace().focusedTiledWindowID == columns[0])

      #expect(desktop.send("on-window \(columns[0].rawValue) set-column-width 50%", monitorIndex: 1).code == "usage")
      #expect(try workspace().columns.first?.width == .fraction(0.4))

      // With the pinned column selected, the strip stays instead of revealing the edited window.
      try desktop.run("focus-window-id \(columns[0].rawValue)")
      try desktop.run("pin-column left")
      let offset = try workspace().targetScrollOffset
      try desktop.run("on-window \(tab.rawValue) set-column-width 30%")
      #expect(try workspace().columns.last?.width == .fraction(0.3))
      #expect(try workspace().targetScrollOffset == offset)
    }
  }

  @Test @NavigationActor
  func `Sizes from list-windows restore a layout when passed back`() async throws {
    try await withDesktop(config: "[layout]\ngaps = 16\n[workspaces]\nnames = [\"a\"]\n") { desktop in
      @NavigationActor func entry(_ id: WindowID) throws -> WindowSnapshot {
        let list = try JSONDecoder().decode(
          WindowListSnapshot.self, from: Data(try desktop.run("list-windows --json").utf8))
        return try #require(list.windows.first { $0.id == id.rawValue })
      }
      try desktop.run("workspace a")
      _ = desktop.openWindow()
      let second = desktop.openWindow()
      try desktop.run("join-window left")
      try desktop.run("set-column-width 600")
      try desktop.run("set-window-height 40%")
      let saved = try entry(second)
      #expect(saved.columnWidth == "600" && saved.windowHeight == "40%")
      let state = try JSONDecoder().decode(
        WorkspaceStateSnapshot.self, from: Data(try desktop.run("list-workspaces --json").utf8))
      #expect(state.monitors[0].workspaces.first { $0.id == "a" }?.columns.map(\.widthPoints) == [600])
      let frame = desktop.frame(of: second)

      try desktop.run("set-column-width 30%")
      try desktop.run("reset-window-height")
      try desktop.run("on-window \(second.rawValue) set-column-width \(try #require(saved.columnWidth))")
      try desktop.run("on-window \(second.rawValue) set-window-height \(try #require(saved.windowHeight))")
      #expect(desktop.frame(of: second) == frame)
      #expect(try entry(second).columnWidth == "600")
    }
  }

  @Test @NavigationActor
  func `on-window on an inactive workspace leaves the pinned column and scratchpad alone`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace b")
      let other = desktop.openWindow()
      try desktop.run("workspace a")
      let pinned = desktop.openWindow()
      try desktop.run("pin-column left")
      _ = desktop.openWindow()

      try desktop.run("on-window \(other.rawValue) set-column-width 50%")
      let holders = desktop.daemon.state.monitors.flatMap(\.workspaces).filter {
        $0.columns.contains { $0.windows.contains(pinned) }
      }
      #expect(holders.map(\.id.rawValue) == ["a"])
      #expect(desktop.activeWorkspaceID() == "a")

      #expect(desktop.send("on-window \(other.rawValue) toggle-scratchpad-window").code == "unsupported")
      let parked = desktop.openWindow()
      try desktop.run("toggle-scratchpad-window")
      try desktop.run("toggle-scratchpad")
      #expect(desktop.send("on-window \(parked.rawValue) toggle-floating").code == "unsupported")
    }
  }

  @Test @NavigationActor
  func `place-window puts a window at an exact column, row, or new workspace`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.3\n[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let first = desktop.openWindow(), second = desktop.openWindow(), third = desktop.openWindow()

      try desktop.run("place-window \(first.rawValue) column a 2")
      #expect(desktop.columns(of: "a") == [[second], [first], [third]])
      try desktop.run("place-window \(second.rawValue) column a 3")
      #expect(desktop.columns(of: "a") == [[first], [third], [second]])
      try desktop.run("place-window \(third.rawValue) column a 1")
      #expect(desktop.columns(of: "a") == [[third], [first], [second]])
      #expect(desktop.selectedWindowID() == third)

      try desktop.run("place-window \(second.rawValue) stack a 1 2")
      #expect(desktop.columns(of: "a") == [[third, second], [first]])
      try desktop.run("place-window \(third.rawValue) stack a 1 2")
      #expect(desktop.columns(of: "a") == [[second, third], [first]])
      try desktop.run("place-window \(third.rawValue) stack a 1 1")
      #expect(desktop.columns(of: "a") == [[third, second], [first]])
      try desktop.run("focus-window-id \(third.rawValue)")
      try desktop.run("toggle-column-tabbed-display")
      #expect(desktop.send("place-window \(third.rawValue) stack a 1 2").code == "unsupported")
      try desktop.run("toggle-column-tabbed-display")

      try desktop.run("place-window focused column b 1")
      #expect(desktop.columns(of: "b") == [[third]])
      #expect(desktop.activeWorkspaceID() == "b")

      try desktop.run("place-window \(first.rawValue) new-workspace 1 1")
      let monitor = desktop.daemon.state.monitors[0]
      #expect(monitor.workspaces.first?.columns.flatMap(\.windows) == [first])
      #expect(monitor.activeWorkspace == monitor.workspaces.first?.id)

      #expect(desktop.send("place-window \(third.rawValue) column nowhere 1").code == "not-found")
      #expect(desktop.send("place-window \(third.rawValue) stack a 9 1").code == "refused")
      #expect(desktop.send("place-window \(third.rawValue) floating a 10 10 400 300").code == "refused")
    }
  }

  @Test @NavigationActor
  func `status --json and version report a stable shape`() async throws {
    try await withDesktop { desktop in
      _ = desktop.openWindow()
      let status = try JSONSerialization.jsonObject(with: Data(try desktop.run("status --json").utf8)) as? [String: Any]
      #expect(status?["windows"] as? Int == 1)
      #expect(status?["pending"] is [String])
      #expect((status?["metrics"] as? [String: String])?["hotkeys"] != nil)
      let version = try JSONDecoder().decode(VersionInfo.self, from: Data(try desktop.run("version").utf8))
      #expect(version.protocolVersion == ipcProtocolVersion)
    }
  }

  @Test @NavigationActor
  func `Status says why Defi leaves windows alone`() async throws {
    try await withDesktop { desktop in
      let daemon = desktop.daemon
      #expect(daemon.windowManagementBlocker(accessibility: .granted) == nil)
      #expect(daemon.windowManagementBlocker(accessibility: .denied) == .accessibility)
      #expect(daemon.windowManagementBlocker(accessibility: .limited) == .accessibility)
      daemon.setOnboardingVisible(true)
      #expect(daemon.windowManagementBlocker(accessibility: .granted) == nil, "reopened from Settings")
      daemon.setOnboardingVisible(false)

      daemon.windowManagementStarted = false
      #expect(daemon.windowManagementBlocker(accessibility: .granted) == .accessibility)
      daemon.deferringWindowManagementForOnboarding = true
      let status = try JSONSerialization.jsonObject(with: Data(try desktop.run("status --json").utf8)) as? [String: Any]
      #expect(status?["windowManagement"] as? Bool == false)
      #expect(status?["windowManagementBlockedBy"] as? String == "welcome-window")
      #expect(daemon.status().contains(" windowManagement=false windowManagementBlockedBy=welcome-window"))
    }
  }

  // MARK: Deterministic anti-glitch regressions

  @Test(arguments: [false, true], [10, 30, 100, 300]) @NavigationActor
  func `A closed window's gap closes at once although its focus event never resolves`(
    animated: Bool, windowCount: Int
  ) async throws {
    let config = "[layout]\ndefault_column_width = 0.4\ngaps = 0\n[animation]\nenabled = \(animated)\n"
    try await withDesktop(config: config) { desktop in
      let windows = (1...windowCount).map { WindowID(rawValue: UInt64($0)) }
      for id in windows {
        desktop.windows[id] = SimulatedWindow(id: id, appID: "app", processID: pid_t(900_000 + id.rawValue),
          title: "Window \(id.rawValue)", frame: Rect(x: 40, y: 65, width: 576, height: 875), refusesClose: false)
      }
      desktop.windowOrder = windows
      desktop.sync()
      try desktop.run("focus-window-id \(windows[1].rawValue)")
      desktop.syncNative(focused: windows[1], focusEvent: false)
      let gap = try #require(desktop.frame(of: windows[2]))
      let start = desktop.writes.count
      desktop.syncNative(focused: nil, removing: [windows[2]], focusPending: true, focusEvent: false)
      #expect(desktop.frame(of: windows[3]) == gap)
      let written = desktop.writes.count
      #expect(Set(desktop.writes.dropFirst(start).map(\.windowID)).count == written - start)
      for _ in 0..<5 { desktop.syncNative(focused: nil, focusPending: true, focusEvent: false) }
      desktop.syncNative(focused: nil, focusEvent: false)
      #expect(desktop.writes.count == written && desktop.selectedWindowID() == windows[1])
    }
  }

  enum LifecycleJourney: CaseIterable {
    case neighbor, workspace, display, lastWindowOfApp, staleFocusOfClosedWindow, several
    case focusAskedForAfterClose, focusAskedForByShortcut, focusAskedForByClick, sameAppFocusAfterPress
    case opening, mouseHeld, workspaceSwitch, fullscreenExit
  }

  /// macOS may answer a close with a window of the other display, even while the user types or scrolls.
  @Test(arguments: [false, true]) @NavigationActor
  func `Closing a window keeps its display while the user types`(sameApp: Bool) async throws {
    let config = "[layout]\ndefault_column_width = 0.4\n"
    try await withDesktop(config: config, monitors: [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]) { desktop in
      try desktop.run("focus-monitor right")
      let side = desktop.openWindow(processID: getpid())
      try desktop.run("focus-monitor left")
      let neighbour = desktop.openWindow(processID: sameApp ? getpid() : getppid())
      let closed = desktop.openWindow(processID: getpid())
      desktop.syncNative(focused: closed, focusEvent: false)
      desktop.daemon.suppressNativeFocusUntil = 0
      let tracker = desktop.daemon.platform.userInputTracker
      tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, closeIntent: true, press: true)
      desktop.syncNative(focused: nil, removing: [closed], focusPending: true, focusEvent: false)
      tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, typing: true, press: true)
      desktop.syncNative(focused: side)
      desktop.syncNative(focused: desktop.focusedWindowID, focusEvent: false)
      #expect(desktop.daemon.activeMonitorID == MonitorID(rawValue: 1))
      #expect(desktop.selectedWindowID() == neighbour && desktop.focusedWindowID == neighbour)
    }
  }

  /// Between macOS announcing a focus change and naming the window, no window may move twice.
  @Test(arguments: [false, true], LifecycleJourney.allCases) @NavigationActor
  func `Windows move once while native focus is pending`(animated: Bool, journey: LifecycleJourney) async throws {
    let config = """
      [layout]
      default_column_width = 0.4
      gaps = 0
      [workspaces]
      names = ["a", "b"]
      [animation]
      enabled = \(animated)
      """
    let monitors = [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]
    try await withDesktop(config: config, monitors: monitors) { desktop in
      try desktop.run("workspace b")
      let far = desktop.openWindow()
      try desktop.run("focus-monitor right")
      let side = (0..<3).map { _ in desktop.openWindow() }
      try desktop.run("focus-monitor left")
      try desktop.run("workspace a")
      let windows = (0..<6).map { _ in
        desktop.openWindow(processID: journey == .sameAppFocusAfterPress ? 4_242 : nil)
      }
      let selected = windows[1]
      try desktop.run("focus-window-id \(selected.rawValue)")
      desktop.syncNative(focused: selected, focusEvent: false)
      desktop.daemon.suppressNativeFocusUntil = 0
      let tracker = desktop.daemon.platform.userInputTracker
      let sideFrames = side.map { desktop.frame(of: $0) }
      let gap = desktop.frame(of: windows[2])
      var start = desktop.writes.count

      @NavigationActor func pend(removing removed: Set<WindowID> = [], mouseDown: Bool = false, input: Bool = false) {
        desktop.syncNative(focused: nil, removing: removed, focusPending: true, leftMouseButtonDown: mouseDown,
          inputAfterRemoval: input, focusEvent: false)
      }
      @NavigationActor func finish(focused: WindowID?, selects expected: WindowID, workspace: String = "a") {
        for _ in 0..<3 { pend() }  // A slow app answers snapshots later.
        desktop.syncNative(focused: focused, focusEvent: focused != nil)
        desktop.syncNative(focused: desktop.focusedWindowID, focusEvent: false)
        let written = desktop.writes.count
        for (windowID, writes) in Dictionary(grouping: desktop.writes.dropFirst(start), by: \.windowID) {
          #expect(writes.count == 1, "\(windowID) moved to \(writes.map(\.actual.x))")
        }
        #expect(desktop.selectedWindowID() == expected && desktop.activeWorkspaceID() == workspace)
        #expect(side.map { desktop.frame(of: $0) } == sideFrames)
        desktop.sync()
        #expect(desktop.writes.count == written, "Nothing was left to repair")
        expectNoLeak(desktop, "\(journey)")
      }

      switch journey {
      case .neighbor:
        pend(removing: [selected])
        finish(focused: windows[2], selects: windows[2])
      case .workspace:
        pend(removing: [selected])
        finish(focused: far, selects: windows[2])
      case .display:
        pend(removing: [selected])
        finish(focused: side[0], selects: windows[2])
      case .lastWindowOfApp:
        pend(removing: [windows[2]])
        #expect(desktop.frame(of: windows[3]) == gap)
        finish(focused: nil, selects: selected)
      case .staleFocusOfClosedWindow:
        pend(removing: [windows[2]])
        finish(focused: windows[2], selects: selected)
      case .several:
        pend(removing: [windows[2], windows[3]])
        #expect(desktop.frame(of: windows[4]) == gap)
        finish(focused: selected, selects: selected)
      case .focusAskedForAfterClose:
        tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, focusIntent: .keyboard, press: true)
        pend(removing: [selected], input: true)
        if !animated { finish(focused: windows[5], selects: windows[5]) }
      case .focusAskedForByShortcut:
        tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, focusIntent: .keyboard, press: true)
        pend(removing: [windows[2]])
        if !animated { finish(focused: windows[5], selects: windows[5]) }
      case .focusAskedForByClick:
        tracker.record(timestamp: ProcessInfo.processInfo.systemUptime,
          focusIntent: .mouse(windowID: windows[3]), press: true)
        pend(removing: [windows[2]])
        if !animated { #expect(desktop.writes.count == start, "The click decides where the strip goes") }
      case .sameAppFocusAfterPress:
        tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, press: true)
        pend(removing: [windows[2]])
        if !animated { finish(focused: windows[5], selects: windows[5]) }
      case .opening:
        let id = WindowID(rawValue: 900)
        desktop.windows[id] = SimulatedWindow(id: id, appID: "new", processID: 900, title: "New",
          frame: Rect(x: 60, y: 60, width: 500, height: 500), refusesClose: false)
        desktop.windowOrder.append(id)
        pend()
        #expect(desktop.writeCount(to: id, since: start) == 1)
        finish(focused: selected, selects: selected)
      case .mouseHeld:
        pend(removing: [windows[2]], mouseDown: true)
        #expect(desktop.writes.count == start, "Nothing moves under a held button")
        pend()
        finish(focused: selected, selects: selected)
      case .workspaceSwitch:
        desktop.defersFocus = true
        try desktop.run("workspace b")
        start = desktop.writes.count
        pend(removing: [windows[2]])
        desktop.syncNative(focused: selected)
        while !desktop.pendingFocusCompletions.isEmpty { desktop.resolvePendingFocus() }
        finish(focused: far, selects: far, workspace: "b")
      case .fullscreenExit:
        desktop.nativeFullscreenWindowIDs = [selected]
        desktop.syncNative(focused: selected, focusEvent: false)
        let slot = desktop.frame(of: selected)
        desktop.nativeFullscreenWindowIDs = []
        desktop.windows[selected]?.frame = monitors[0].frame
        start = desktop.writes.count
        pend()
        #expect(desktop.frame(of: selected) == slot)
        finish(focused: selected, selects: selected)
      }
    }
  }

  @Test @NavigationActor
  func `Stale delayed focus completion never rolls back newer navigation or workspace switch`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let w1 = desktop.openWindow(), w2 = desktop.openWindow()
      try desktop.run("workspace b")
      let w3 = desktop.openWindow()

      desktop.defersFocus = true
      try desktop.run("workspace a")
      try desktop.run("focus-window-id \(w1.rawValue)")
      try desktop.run("focus-window-id \(w2.rawValue)")
      try desktop.run("workspace b")
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == w3)

      // Resolve the newest focus completion (w3) first, then older completions out of order.
      if let newestIndex = desktop.pendingFocusCompletions.lastIndex(where: { $0.windowID == w3 }) {
        desktop.resolvePendingFocus(at: newestIndex, result: .completed)
      }
      while !desktop.pendingFocusCompletions.isEmpty { desktop.resolvePendingFocus(at: 0, result: .failed) }
      desktop.sync()

      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == w3)
      #expect(!desktop.isParked(w3) && desktop.isParked(w1) && desktop.isParked(w2))
    }
  }

  @NavigationActor
  private func withApps(columns: Int, width: Double = 0.8, layout: String = "", monitors: [MonitorSnapshot]? = nil,
    _ body: (SimulatedDesktop, SimulatedApps, [WindowID]) async throws -> Void) async throws {
    let apps = SimulatedApps(), platform = apps.makePlatform()
    let config = "[input]\nmouse_follows_focus = false\n[layout]\ndefault_column_width = \(width)\n\(layout)\n"
    let desktop = if let monitors {
      try await SimulatedDesktop.make(config: config, monitors: monitors, platform: platform)
    } else { try await SimulatedDesktop.make(config: config, platform: platform) }
    defer { desktop.cleanup() }
    let ids = (0..<columns).map { _ in desktop.openWindow() }
    try desktop.run("focus-column first")
    apps.attach(to: desktop)
    try await body(desktop, apps, ids)
    // From another thread, SkyLight can stop it and the main thread for half a second.
    #expect(!apps.with { $0.readQueues }.contains(NavigationActor.shared.queue.label))
  }

  /// Goes past a window and back while its app still answers, so its frame debt outlives its last write.
  @NavigationActor
  private func returnToSecondColumn(_ desktop: SimulatedDesktop, _ apps: SimulatedApps, _ ids: [WindowID]) {
    for id in ids { apps.hold(id) }
    for key in ["right", "right", "left"] { desktop.daemon.handle("focus-column \(key)") }
    #expect(desktop.selectedWindowID() == ids[1])
    #expect(desktop.daemon.platform.pendingFrameWindowIDs.contains(ids[1]))
    #expect(apps.with { $0.focused.isEmpty })
  }

  @Test(arguments: [
    ("never", ["focus-column right", "focus-column right", "focus-column left"]),
    ("never", ["focus-column right", "focus-workspace down", "focus-workspace up"]),
    ("always", ["focus-column right", "focus-column right"]),
    ("always", Array(repeating: "focus-column right", count: 5) + ["focus-column left"]),
  ]) @NavigationActor
  func `Focus follows the window's own write while the overlay still moves`(center: String, keys: [String]) async throws {
    try await withApps(columns: 8, layout: "center_focused_column = \"\(center)\"") { desktop, apps, ids in
      for id in ids { apps.hold(id) }
      for key in keys { desktop.daemon.handle(key) }
      let target = try #require(desktop.selectedWindowID())
      #expect(apps.with { $0.focused.isEmpty })
      for id in ids { apps.release(id) }
      await apps.settle(desktop)
      // Never a window an earlier key selected.
      #expect(apps.with { $0.focused } == [target])
      #expect(apps.with { $0.readQueues }.contains(DispatchQueue.main.label))
      // Only the keyboard stops waiting: the layout keeps the debt until it sees the window.
      #expect(desktop.daemon.platform.pendingFrameWindowIDs.contains(target))
    }
  }

  @Test @NavigationActor
  func `A neighbour that never answers does not hold the keyboard, the target does`() async throws {
    let monitors = [monitor(1, name: "left"), monitor(2, x: 1_440, name: "right")]
    try await withApps(columns: 4, monitors: monitors) { desktop, apps, ids in
      returnToSecondColumn(desktop, apps, ids)
      apps.release(ids[0], ids[3])
      await apps.settle(desktop)
      #expect(apps.with { $0.focused.isEmpty })
      apps.release(ids[1])
      await apps.settle(desktop)
      #expect(apps.with { $0.focused } == [ids[1]])
      apps.release(ids[2])
      await apps.settle(desktop)
      #expect(apps.with { $0.focused } == [ids[1]])
    }
  }

  @Test(arguments: ["write failed", "pulled back", "unreadable"]) @NavigationActor
  func `A window whose write failed, or that is not seen in place, does not take the keyboard`(reason: String) async throws {
    try await withApps(columns: 4) { desktop, apps, ids in
      returnToSecondColumn(desktop, apps, ids)
      apps.with {
        switch reason {
        case "write failed": $0.refusing.insert(ids[1])
        case "pulled back": $0.native[ids[1]] = CGPoint(x: 3_000, y: 25)
        default: $0.windowServerUnreadable = true
        }
      }
      for id in ids { apps.release(id) }
      await apps.settle(desktop)
      #expect(apps.with { $0.focused.isEmpty })
      guard reason != "write failed" else { return }
      apps.with { $0.native = [:]; $0.windowServerUnreadable = false }
      // The first tick can meet a read from before; the daemon keeps ticking while a focus waits.
      for _ in 0..<2 {
        desktop.daemon.tick()
        await apps.settle(desktop)
      }
      #expect(apps.with { $0.focused } == [ids[1]])
    }
  }

  @Test(arguments: ["focus-column last", "focus-workspace down"]) @NavigationActor
  func `A newer command takes the keyboard from a focus still waiting for its window`(command: String) async throws {
    try await withApps(columns: 5) { desktop, apps, ids in
      returnToSecondColumn(desktop, apps, ids)
      desktop.daemon.handle(command)
      for id in ids { apps.release(id) }
      await apps.settle(desktop)
      // The workspace below is empty: no window takes the keyboard.
      #expect(apps.with { $0.focused } == (command.hasSuffix("last") ? [ids[4]] : []))
    }
  }

  @Test @NavigationActor
  func `An accepted write stops counting once anything contradicts it`() async throws {
    try await withApps(columns: 4) { desktop, apps, ids in
      returnToSecondColumn(desktop, apps, ids)
      for id in ids { apps.release(id) }
      await apps.settle(desktop)
      let platform = desktop.daemon.platform, coordinator = platform.frameCoordinator, id = ids[1]
      let target = try #require(platform.targetFrames[id])
      #expect(platform.pendingFrameWindowIDs.contains(id) && platform.focusFrameIsReady(id))
      let away = Rect(x: target.x + 400, y: target.y, width: target.width, height: target.height)
      let write = AsyncPositionWrite(
        element: AXUIElementCreateApplication(-70_001), application: AXUIElementCreateApplication(-70_001),
        processID: -70_001, fromPoint: .zero, point: .zero, fromSize: .zero, size: .zero, positionChanged: true,
        sizeChanged: false, synchronousSizeWriteSucceeded: true, enhancedUIWasEnabled: false, timeoutSeconds: 0.05,
        isParked: true, requiresVerifiedOffscreenWrite: false, binding: nil)

      @NavigationActor func blocks(_ reason: String, _ contradict: () -> Void, undo: () -> Void) {
        contradict()
        #expect(!platform.focusFrameIsReady(id), "\(reason)")
        undo()
        #expect(platform.focusFrameIsReady(id), "\(reason), undone")
      }
      // No sample may land between a contradiction and its check.
      apps.with { $0.windowServerUnreadable = true }
      blocks("a newer target", { platform.targetFrames[id] = away }, undo: { platform.targetFrames[id] = target })
      blocks("hidden", { platform.lastHiddenWindowIDs.insert(id) }, undo: { platform.lastHiddenWindowIDs.remove(id) })
      blocks("parked", { coordinator.parkingTargets[id] = write }, undo: { coordinator.parkingTargets[id] = nil })
      blocks("a write in flight", { coordinator.inFlightWrites[id] = write }, undo: { coordinator.inFlightWrites[id] = nil })
      blocks("an unanswered write", { coordinator.unconfirmedPositions[id] = .zero },
        undo: { coordinator.unconfirmedPositions[id] = nil })
      blocks("a failed frame", { coordinator.latestWriteSucceededByWindowID[id] = false },
        undo: { coordinator.latestWriteSucceededByWindowID[id] = true })
      blocks("a known rollback", { platform.snapshotEngine.withLockedStorage { $0.pendingFrameCorrections[id] = away } },
        undo: { platform.snapshotEngine.withLockedStorage { $0.pendingFrameCorrections[id] = nil } })
      let sample = coordinator.borderGeometries[id], writtenAt = try #require(coordinator.borderGeometryWrittenAt[id])
      for (reason, contradiction) in [("not seen", nil), ("seen before the write only", (target, writtenAt)),
        ("seen elsewhere since", (away, .infinity))] {
        blocks(reason, { coordinator.borderGeometries[id] = contradiction }, undo: { coordinator.borderGeometries[id] = sample })
      }
      coordinator.invalidate(reason: "display-change")
      #expect(!platform.focusFrameIsReady(id))
    }
  }

  @Test(arguments: Desk.all) @NavigationActor
  func `Hidden windows never leak onto another display`(desk: Desk) async throws {
    try await withDesktop(desk, config: "[layout]\ndefault_column_width = 0.6\n") { desktop in
      var visited: Set<MonitorID?> = []
      for _ in desktop.monitors {
        try desktop.run("focus-monitor next")
        let monitor = try #require(desktop.monitors.first { $0.id == desktop.daemon.activeMonitorID })
        visited.insert(monitor.id)
        let strip = (0..<4).map { _ in desktop.openWindow(on: monitor.id) }
        expectNoLeak(desktop, "last column of \(monitor.name ?? "")")
        #expect(desktop.windows[strip[0]]?.isHidden == true, "The first column has scrolled out of the strip")
        try desktop.run("focus-column first")
        expectNoLeak(desktop, "first column of \(monitor.name ?? "")")
        try desktop.run("focus-workspace down")
        expectNoLeak(desktop, "next workspace of \(monitor.name ?? "")")
        for id in strip {
          let window = try #require(desktop.windows[id])
          // Between two displays only the bottom edge is free, and macOS keeps the title bar above it.
          #expect(window.isHidden && (desktop.isParked(id, on: monitor.id) || window.frame.y >= monitor.frame.maxY - 32))
        }
      }
      #expect(visited.count == desktop.monitors.count)
    }
  }

  @Test(arguments: Desk.all) @NavigationActor
  func `Monitor directions follow the desk the user arranged`(desk: Desk) async throws {
    let back = ["right": "left", "left": "right", "up": "down", "down": "up"][desk.direction]!
    try await withDesktop(desk) { desktop in
      let main = desktop.monitors[0].id, other = desktop.monitors[1].id
      let window = desktop.openWindow(on: main)
      try desktop.run("move-window-to-monitor \(desk.direction)")
      #expect(desktop.monitorID(containing: window) == other && desktop.daemon.activeMonitorID == other)
      try desktop.run("move-column-to-monitor \(back)")
      #expect(desktop.monitorID(containing: window) == main)
      try desktop.run("focus-monitor \(desk.direction)")
      #expect(desktop.daemon.activeMonitorID == other)
      try desktop.run("focus-monitor \(back)")
      #expect(desktop.daemon.activeMonitorID == main)
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `Daemon restart keeps the active display`(emptyWorkspace: Bool) async throws {
    let displays = [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]
    try await withDesktop(monitors: displays) { desktop in
      _ = desktop.openWindow()
      try desktop.run("focus-monitor right")
      let selected = emptyWorkspace ? nil : desktop.openWindow()
      try desktop.restart()
      #expect(desktop.daemon.activeMonitorID == displays[1].id && desktop.selectedWindowID() == selected)

      // The active display left while Defi was stopped.
      desktop.monitors = [displays[0]]
      try desktop.restart()
      #expect(desktop.daemon.activeMonitorID == displays[0].id)
    }
  }

  @Test @NavigationActor
  func `Daemon restart preserves workspaces, stacks, pinned column, scratchpad, and focus`() async throws {
    let config = "[layout]\ndefault_column_width = 0.4\ngaps = 8\n[workspaces]\nnames = [\"code\", \"chat\"]\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace code")
      let pinned = desktop.openWindow(), a = desktop.openWindow(), b = desktop.openWindow()
      try desktop.run("join-window left")
      try desktop.run("focus-window-id \(pinned.rawValue)")
      try desktop.run("pin-column left")

      try desktop.run("workspace chat")
      let chat = desktop.openWindow(), scratch = desktop.openWindow()
      try desktop.run("focus-window-id \(scratch.rawValue)")
      try desktop.run("toggle-scratchpad-window")

      try desktop.run("workspace code")
      try desktop.run("focus-window-id \(b.rawValue)")
      #expect(desktop.columns(of: "code") == [[pinned], [a, b]] && desktop.selectedWindowID() == b)

      // Full daemon restart against persisted topology store.
      try desktop.restart()

      #expect(desktop.activeWorkspaceID() == "code" && desktop.columns(of: "code") == [[pinned], [a, b]])
      #expect(desktop.selectedWindowID() == b)
      #expect(desktop.isParked(scratch) && desktop.isParked(chat) && !desktop.isParked(pinned))

      try desktop.run("workspace chat")
      #expect(desktop.columns(of: "chat") == [[pinned], [chat]])
    }
  }

  @Test @NavigationActor
  func `Next and previous monitor targets cycle through the displays`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, width: 1_920, height: 1_080, name: "Right")
    try await withDesktop(monitors: [left, right]) { desktop in
      let window = desktop.openWindow(on: left.id)
      try desktop.run("move-window-to-monitor next")
      #expect(desktop.monitorID(containing: window) == right.id)
      try desktop.run("move-column-to-monitor next")
      #expect(desktop.monitorID(containing: window) == left.id)
      try desktop.run("focus-monitor previous")
      #expect(desktop.daemon.activeMonitorID == right.id)

      try desktop.run("toggle-overview")
      try desktop.run("focus-monitor next")
      try desktop.run("move-window-to-monitor previous")
      try desktop.run("toggle-overview")
      #expect(desktop.monitorID(containing: window) == right.id)
    }
  }

  @Test @NavigationActor
  func `Keyboard monitor focus brings the pointer along when the mouse follows focus`() async throws {
    let displays = [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right"), monitor(3, x: 2_880, name: "Empty")]
    try await withDesktop(config: "[input]\nmouse_follows_focus = true\n", monitors: displays) { desktop in
      let left = desktop.openWindow(on: displays[0].id), right = desktop.openWindow(on: displays[1].id)
      desktop.daemon.activeMonitorID = displays[0].id
      @NavigationActor func press(_ command: String) -> [Rect] {
        desktop.cursorWarps = []
        #expect(desktop.daemon.handle(command, inputTimestamp: ProcessInfo.processInfo.systemUptime).ok)
        return desktop.cursorWarps
      }
      let leftFrame = try #require(desktop.frame(of: left)), rightFrame = try #require(desktop.frame(of: right))
      let empty = try #require(desktop.daemon.viewportsByMonitor[displays[2].id])

      #expect(press("focus-monitor right") == [rightFrame])
      #expect(press("focus-monitor right") == [empty])
      #expect(press("focus-monitor left") == [rightFrame])
      #expect(press("focus-column-or-monitor left") == [leftFrame])
      #expect(press("recent-windows next").isEmpty)
      #expect(press("recent-windows confirm") == [rightFrame])
      _ = press("recent-windows next")
      desktop.cursorWarps = []
      try desktop.run("recent-windows confirm")
      #expect(desktop.daemon.activeMonitorID == displays[0].id && desktop.cursorWarps.isEmpty)
      desktop.cursorWarps = []
      try desktop.run("focus-monitor right")
      #expect(desktop.cursorWarps.isEmpty)

      // Replayed after a wait for window frames, a `defi` command is still not a key press.
      desktop.daemon.commandFrameReadTask = Task {}
      try desktop.run("focus-monitor left")
      desktop.daemon.commandFrameReadTask = nil
      let replays = desktop.daemon.commandsAfterFrameRead
      desktop.daemon.commandsAfterFrameRead.removeAll()
      for replay in replays { replay() }
      #expect(desktop.daemon.activeMonitorID == displays[0].id && desktop.cursorWarps.isEmpty)
      try desktop.run("focus-monitor right")

      // The app answers after the next key press: its window no longer has the focus.
      desktop.defersFocus = true
      #expect(press("focus-monitor left").isEmpty)
      #expect(press("focus-monitor previous") == [empty])
      desktop.resolvePendingFocus()
      #expect(desktop.cursorWarps == [empty])
    }
  }

  @Test @NavigationActor
  func `A shortcut to an empty workspace of another display brings the pointer to that display`() async throws {
    let displays = [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right")]
    let config = "[input]\nmouse_follows_focus = true\n[workspaces]\nnames = [\"mail\"]\n[workspaces.monitors]\nmail = 2\n"
    try await withDesktop(config: config, monitors: displays) { desktop in
      _ = desktop.openWindow(on: displays[0].id)
      let empty = try #require(desktop.daemon.viewportsByMonitor[displays[1].id])
      for (command, warps) in [("workspace mail", [empty]), ("focus-workspace down", [])] {
        desktop.cursorWarps = []
        #expect(desktop.daemon.handle(command, inputTimestamp: ProcessInfo.processInfo.systemUptime).ok)
        #expect(desktop.daemon.activeMonitorID == displays[1].id && desktop.cursorWarps == warps)
      }
      desktop.daemon.activeMonitorID = displays[0].id
      desktop.cursorWarps = []
      try desktop.run("workspace mail")
      #expect(desktop.cursorWarps.isEmpty)
    }
  }

  @Test @NavigationActor
  func `Swipes and wheel steps leave the pointer alone when the mouse follows focus`() async throws {
    let config = "[input]\nmouse_follows_focus = true\n[workspaces]\nnames = [\"a\", \"b\"]\n"
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace b")
      _ = desktop.openWindow()
      try desktop.run("workspace a")
      _ = desktop.openWindow()
      desktop.cursorWarps = []
      desktop.swipe(vertical: true, steps: 20, deltaPerStep: -40, velocity: -1_500)
      #expect(desktop.activeWorkspaceID() == "b")
      desktop.daemon.handleScrollGesture(.focusWorkspace(.up, timestamp: ProcessInfo.processInfo.systemUptime))
      #expect(desktop.activeWorkspaceID() == "a")
      #expect(desktop.cursorWarps.isEmpty)
    }
  }

  @Test(arguments: [false, true]) @NavigationActor
  func `Focusing another display mid-swipe glides the strip back and outlives the lift`(vertical: Bool) async throws {
    let displays = [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right")]
    try await withDesktop(monitors: displays) { desktop in
      for display in [displays[0], displays[0], displays[1]] { _ = desktop.openWindow(on: display.id) }
      desktop.daemon.activeMonitorID = displays[0].id
      let now = ProcessInfo.processInfo.systemUptime
      desktop.daemon.handleScrollGesture(
        .panBegan(id: 77, vertical: vertical, location: CGPoint(x: 700, y: 400), timestamp: now))
      #expect(desktop.daemon.scrollPan != nil)
      #expect(!desktop.daemon.frameNotificationsSuspended)
      #expect(desktop.daemon.handle("focus-monitor right", inputTimestamp: now + 0.1).ok)
      #expect(desktop.daemon.scrollPan == nil && desktop.daemon.frameNotificationsSuspended)
      // The strip glides without the focus border, which left with the focus.
      #expect(desktop.daemon.platform.desiredSelectedWindowID == desktop.daemon.state.selectedWindowID(on: displays[1].id))
      desktop.daemon.handleScrollGesture(.panEnded(id: 77, travel: 5, velocity: 0, timestamp: now + 0.2))
      #expect(desktop.daemon.activeMonitorID == displays[1].id)
    }
  }

  @Test(arguments: [true, false]) @NavigationActor
  func `Sweeping back after a keyboard monitor focus focuses the window only if the shortcut moved the pointer`(
    mouseFollowsFocus: Bool
  ) async throws {
    let displays = [monitor(1, name: "Left"), monitor(2, x: 1_440, name: "Right")]
    let config = "[input]\nfocus_follows_mouse = true\nmouse_follows_focus = \(mouseFollowsFocus)\n"
    try await withDesktop(config: config, monitors: displays) { desktop in
      let left = desktop.openWindow(on: displays[0].id), right = desktop.openWindow(on: displays[1].id)
      desktop.daemon.activeMonitorID = displays[0].id
      @NavigationActor func hoverLeft() {
        desktop.daemon.applyPointerMotion(
          PointerMotionInvocation(windowID: left, timestamp: ProcessInfo.processInfo.systemUptime), pointerWindowID: left)
      }
      hoverLeft()
      #expect(desktop.focusedWindowID == left)
      #expect(desktop.daemon.handle("focus-monitor right", inputTimestamp: ProcessInfo.processInfo.systemUptime).ok)
      #expect(desktop.focusedWindowID == right)
      hoverLeft()
      #expect(desktop.focusedWindowID == (mouseFollowsFocus ? left : right))
    }
  }

  @Test(arguments: [1, 2], [false, true]) @NavigationActor
  func `Losing the active display moves the keyboard to a visible window`(lost: UInt32, focusEvent: Bool) async throws {
    let displays = [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]
    try await withDesktop(monitors: displays) { desktop in
      let windows = displays.map { desktop.openWindow(on: $0.id) }
      let left = lost == 1 ? windows[0] : windows[1], kept = lost == 1 ? windows[1] : windows[0]
      try desktop.run("focus-window-id \(left.rawValue)")
      #expect(desktop.focusedWindowID == left)

      desktop.monitors.removeAll { $0.id.rawValue == lost }
      if focusEvent {
        // The focus macOS still announces may be the user's click.
        desktop.syncNative(focused: left, focusPending: true, focusEvent: false)
        #expect(desktop.focusedWindowID == left)
      }
      desktop.syncNative(focused: left, focusEvent: focusEvent)
      #expect(desktop.isParked(left))
      #expect(desktop.selectedWindowID() == kept && desktop.focusedWindowID == kept)
    }
  }

  @Test @NavigationActor
  func `A pending focus keeps corrections except behind a fullscreen Space`() async throws {
    let displays = [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]
    try await withDesktop(monitors: displays) { desktop in
      let fullscreen = desktop.openWindow(on: displays[0].id), frozen = desktop.openWindow(on: displays[0].id)
      let visible = desktop.openWindow(on: displays[1].id)
      desktop.nativeFullscreenWindowIDs = [fullscreen]
      desktop.activeNativeFullscreenWindowIDs = [fullscreen]
      desktop.syncNative(focused: visible, focusEvent: false)
      let platform = desktop.daemon.platform, narrow = Rect(x: 0, y: 0, width: 300, height: 300)
      platform.pendingFrameCorrections = [frozen: narrow, visible: narrow]
      desktop.syncNative(focused: visible, focusPending: true, focusEvent: false)
      #expect(platform.pendingFrameDebtWindowIDs == [visible])
    }
  }

  @Test @NavigationActor
  func `Losing the active display activates a fullscreen window whose Space is showing`() async throws {
    let displays = [monitor(1, name: "main"), monitor(2, x: 1_440, name: "side")]
    try await withDesktop(monitors: displays) { desktop in
      let fullscreen = desktop.openWindow(on: displays[0].id), left = desktop.openWindow(on: displays[1].id)
      desktop.nativeFullscreenWindowIDs = [fullscreen]
      desktop.activeNativeFullscreenWindowIDs = [fullscreen]
      desktop.syncNative(focused: left, focusEvent: false)
      try desktop.run("focus-window-id \(left.rawValue)")

      desktop.monitors.removeLast()
      desktop.syncNative(focused: left, focusEvent: false)
      #expect(desktop.focusedWindowID == fullscreen)
      // Without it the focus goes to the placeholder, which leaves a showing Space alone.
      #expect(desktop.daemon.platform.nativeFullscreenActivationWindowID == fullscreen)
    }
  }

  @Test(arguments: Desk.all) @NavigationActor
  func `Display disconnect migrates workspaces and reconnect returns them cleanly`(desk: Desk) async throws {
    try await withDesktop(desk) { desktop in
      let monitors = desktop.monitors
      let windows = monitors.map { desktop.openWindow(on: $0.id) }
      let homes = monitors.map(\.id)
      #expect(windows.map { desktop.monitorID(containing: $0) } == homes)

      // The workspaces of the lost displays migrate to the main one without dropping a window.
      desktop.monitors = [monitors[0]]; desktop.sync()
      #expect(windows.allSatisfy { desktop.monitorID(containing: $0) == homes[0] })

      // Reconnected with the same identity, each display gets its workspace back.
      desktop.monitors = monitors; desktop.sync()
      #expect(windows.map { desktop.monitorID(containing: $0) } == homes)
      for (window, monitor) in zip(windows, monitors) {
        let frame = try #require(desktop.frame(of: window))
        #expect(frame.x >= monitor.frame.x && frame.maxX <= monitor.frame.maxX
          && frame.y >= monitor.frame.y && frame.maxY <= monitor.frame.maxY, "\(frame) must fit \(monitor.name ?? "")")
      }
      expectNoLeak(desktop, "reconnected")
    }
  }

  @Test @NavigationActor
  func `Live config reload updates gaps and named workspaces without losing layout`() async throws {
    let initial = "[layout]\ndefault_column_width = 0.5\ngaps = 0\n[workspaces]\nnames = [\"code\"]\n"
    try await withDesktop(config: initial) { desktop in
      try desktop.run("workspace code")
      let a = desktop.openWindow(), b = desktop.openWindow()
      let widthBefore = try #require(desktop.frame(of: a)?.width)

      try desktop.updateConfig("[layout]\ndefault_column_width = 0.5\ngaps = 20\n[workspaces]\nnames = [\"code\", \"notes\"]\n")
      await desktop.reloadConfig()

      #expect(try #require(desktop.frame(of: a)?.width) < widthBefore, "Larger gaps must reflow tiled columns narrower")
      #expect(desktop.columns(of: "code") == [[a], [b]])
      try desktop.run("workspace notes")
      #expect(desktop.activeWorkspaceID() == "notes")
    }
  }

  /// Settings on a simulated desktop, with the throttle's timers fired by hand.
  @MainActor
  private final class SettingsHand {
    let model: DefiSettingsModel
    private let timers: Timers
    private final class Timers { var due: [@MainActor () -> Void] = [] }

    init(_ daemon: Daemon, configURL: URL, buttonIsDown: Bool = false) {
      let timers = Timers()
      let saves = settingsSaveThrottle(
        for: daemon, buttonIsDown: { buttonIsDown }, schedule: { _, fire in timers.due.append(fire) })
      self.timers = timers
      model = DefiSettingsModel(configURL: configURL, onSave: { saves.submit($0) })
    }

    func fireTimer() { timers.due.removeFirst()() }
  }

  @Test @NavigationActor
  func `Settings saves reach the windows without the file watcher, first and last of a burst`() async throws {
    let displays = [monitor(1, name: "left"), monitor(2, x: 1_440, name: "right")]
    try await withDesktop(config: "[layout]\ngaps = 0\n", monitors: displays) { desktop in
      for index in 0..<6 { desktop.openWindow(on: displays[index % 2].id) }
      let daemon = desktop.daemon
      let settings = await SettingsHand(daemon, configURL: desktop.configURL)
      let layouts = { desktop.applyLog.count { $0.source == "config-reload" } }
      for gap in 1...20 { await settings.model.setWindowGap(Double(gap)) }
      await daemon.configReloadTask?.value
      try #require(layouts() == 1)
      await settings.fireTimer()
      await daemon.configReloadTask?.value
      #expect(layouts() == 2 && daemon.config.layout.gaps == 20)

      // The watcher's own reload of the same file changes nothing.
      let writes = desktop.writes.count, generation = daemon.configGeneration
      daemon.reloadConfiguration()
      await daemon.configReloadTask?.value
      #expect(layouts() == 2 && desktop.writes.count == writes && daemon.configGeneration == generation)

      // An edit made elsewhere before a pending save is applied is read, not overwritten.
      await settings.model.setWindowGap(24)
      try desktop.updateConfig("[layout]\ngaps = \"wide\"\n")
      await settings.fireTimer()
      await daemon.configReloadTask?.value
      #expect(daemon.config.layout.gaps == 20 && daemon.configError != nil)
      try desktop.updateConfig("[layout]\ngaps = 30\n")
      await desktop.reloadConfig()
      #expect(daemon.config.layout.gaps == 30 && daemon.configError == nil)
    }
  }

  @Test @NavigationActor
  func `A config from an older version works at launch and when it comes back later`() async throws {
    try await withDesktop(config: "default_key_modifier = \"cmd-shift\"\n") { desktop in
      let daemon = desktop.daemon
      #expect(daemon.config.mod == "shift+cmd")
      try desktop.updateConfig("default_key_modifier = \"ctrl-shift\"\n")
      await desktop.reloadConfig()
      #expect(daemon.config.mod == "ctrl+shift" && daemon.configError == nil)
    }
  }

  @Test @NavigationActor
  func `With the button held, Settings changes colors at once but leaves a reflow to the watcher`() async throws {
    try await withDesktop(config: "[layout]\ngaps = 8\n") { desktop in
      desktop.openWindow()
      let daemon = desktop.daemon
      let settings = await SettingsHand(daemon, configURL: desktop.configURL, buttonIsDown: true)
      await settings.model.set(table: "decorations.borders", key: "inactive_dim", value: "0.4")
      await daemon.configReloadTask?.value
      #expect(daemon.config.decorations.borders.inactiveDim == 0.4)
      await settings.fireTimer()

      await settings.model.setWindowGap(20)
      await daemon.configReloadTask?.value
      #expect(daemon.config.layout.gaps == 8)
      await desktop.reloadConfig()
      #expect(daemon.config.layout.gaps == 20)
    }
  }

  @Test @NavigationActor
  func `Per-monitor outer gaps isolate displays and live reload reflows only the overridden display`() async throws {
    let left = monitor(1, name: "Left"), right = monitor(2, x: 1_440, width: 1_920, name: "Right")
    let base = """
      [layout]
      default_column_width = 0.8
      gaps = 8
      outer_bottom_gap = 16
      [layout.monitors.Right]
      outer_left_gap = 64
      outer_right_gap = 64
      outer_top_gap = 12
      [workspaces]
      names = ["a"]
      [decorations.borders]
      enabled = false
      """
    try await withDesktop(config: base, monitors: [left, right]) { desktop in
      let leftWindow = desktop.openWindow(on: left.id)
      let rightWindow = desktop.openWindow(on: right.id)
      let leftFrame = try #require(desktop.frame(of: leftWindow))
      let rightFrame = try #require(desktop.frame(of: rightWindow))
      #expect(abs(leftFrame.x - 8) < 0.5 && abs(leftFrame.width - 1_137.6) < 0.5)
      #expect(abs(leftFrame.y - 33) < 0.5 && abs(leftFrame.height - 851) < 0.5)
      #expect(abs(rightFrame.x - 1_504) < 0.5 && abs(rightFrame.width - 1_432) < 0.5)
      #expect(abs(rightFrame.y - 37) < 0.5 && abs(rightFrame.height - 847) < 0.5)

      let changed = """
        [layout]
        default_column_width = 0.8
        gaps = 8
        outer_bottom_gap = 16
        [layout.monitors.Right]
        outer_left_gap = 20
        outer_right_gap = 20
        outer_top_gap = 12
        [workspaces]
        names = ["a"]
        [decorations.borders]
        enabled = false
        """
      try desktop.updateConfig(changed)
      await desktop.reloadConfig()
      #expect(desktop.frame(of: leftWindow) == leftFrame)
      let narrowed = try #require(desktop.frame(of: rightWindow))
      #expect(abs(narrowed.x - 1_460) < 0.5 && abs(narrowed.width - 1_502.4) < 0.5)
      #expect(abs(narrowed.y - 37) < 0.5 && abs(narrowed.height - 847) < 0.5)

      let inherited = """
        [layout]
        default_column_width = 0.8
        gaps = 8
        outer_bottom_gap = 16
        [workspaces]
        names = ["a"]
        [decorations.borders]
        enabled = false
        """
      try desktop.updateConfig(inherited)
      await desktop.reloadConfig()
      #expect(desktop.frame(of: leftWindow) == leftFrame)
      let reset = try #require(desktop.frame(of: rightWindow))
      #expect(abs(reset.x - 1_448) < 0.5 && abs(reset.width - 1_521.6) < 0.5)
      #expect(abs(reset.y - 33) < 0.5 && abs(reset.height - 851) < 0.5)
    }
  }

  @Test @NavigationActor
  func `Empty trailing workspace resists stale native focus and prunes vacated ordinary workspaces`() async throws {
    try await withDesktop { desktop in
      let w1 = desktop.openWindow()
      let firstWorkspace = try #require(desktop.activeWorkspaceID())

      // Move down to the empty trailing workspace.
      try desktop.run("focus-workspace down")
      let trailingWorkspace = try #require(desktop.activeWorkspaceID())
      #expect(trailingWorkspace != firstWorkspace && desktop.selectedWindowID() == nil && desktop.isParked(w1))

      // Stale native focus lingering on w1 (no newer human intent) must not snap back.
      desktop.focusedWindowID = w1; desktop.sync(nativeFocusChanged: false)
      #expect(desktop.activeWorkspaceID() == trailingWorkspace && desktop.selectedWindowID() == nil && desktop.isParked(w1))

      // Opening a window promotes trailing to ordinary and creates a fresh trailing workspace.
      let w2 = desktop.openWindow()
      #expect(desktop.daemon.state.monitors[0].workspaces.count == 3)
      desktop.closeWindow(w2)
      try desktop.run("workspace \(firstWorkspace)")
      // Empty ordinary workspace is pruned once inactive, leaving exactly one empty trailing workspace.
      #expect(desktop.daemon.state.monitors[0].workspaces.count == 2)
    }
  }

  @Test @NavigationActor
  func `Redundant native focus on already-selected window triggers no reflow or animation`() async throws {
    try await withDesktop(config: "[layout]\ndefault_column_width = 0.5\ngaps = 8\n") { desktop in
      let a = desktop.openWindow(), b = desktop.openWindow()
      try desktop.run("focus-window-id \(a.rawValue)")
      let frameA = desktop.frame(of: a), frameB = desktop.frame(of: b)
      let scrollBefore = desktop.daemon.state.monitors[0].workspaces[0].scrollOffset
      let writesBefore = desktop.writes.count, appliesBefore = desktop.applyLog.count

      desktop.focusedWindowID = a; desktop.sync(nativeFocusChanged: true)

      let newApplies = desktop.applyLog.dropFirst(appliesBefore)
      #expect(newApplies.allSatisfy { !$0.animated && $0.changedCount == 0 },
        "Plain click on already-selected window must not animate or change any frame")
      #expect(desktop.writes.count == writesBefore)
      #expect(desktop.daemon.state.monitors[0].workspaces[0].scrollOffset == scrollBefore)
      #expect(desktop.frame(of: a) == frameA && desktop.frame(of: b) == frameB)
    }
  }

  @Test @NavigationActor
  func `Discovery rules route windows, enforce force-floating, and honor open_focused false`() async throws {
    let config = """
      [workspaces]
      names = ["main", "bg"]
      [[rules]]
      app_id = "com.example.bg"
      workspace = "bg"
      open_focused = false
      [[rules]]
      app_id = "com.example.float"
      window = "force-floating"
      """
    try await withDesktop(config: config) { desktop in
      try desktop.run("workspace main")
      let primary = desktop.openWindow(appID: "com.example.editor")
      #expect(desktop.selectedWindowID() == primary)

      // Background-routed window with open_focused = false parks on bg without stealing focus.
      let bg = desktop.openWindow(appID: "com.example.bg", focus: false)
      #expect(desktop.activeWorkspaceID() == "main" && desktop.selectedWindowID() == primary)
      #expect(desktop.members(of: "bg") == [bg] && desktop.isParked(bg))

      // Force-floating rule keeps the window off the tiled strip.
      let floater = desktop.openWindow(appID: "com.example.float")
      #expect(desktop.columns(of: "main") == [[primary]])
      #expect(desktop.daemon.state.windows[floater]?.floating == true)
    }
  }

  enum FocusRequest: CaseIterable { case none, switchBeforeCommand, switchBeforeHotkey, switchAfterCommand, click }

  @Test(arguments: FocusRequest.allCases) @NavigationActor
  func `A window opened with open_focused false takes the focus only when asked for since the last command`(
    request: FocusRequest
  ) async throws {
    let config = "[[rules]]\napp_id = \"com.example.bg\"\nopen_focused = false\n"
    try await withDesktop(config: config) { desktop in
      desktop.openWindow()
      let selected = desktop.openWindow()
      let input = desktop.daemon.platform.userInputTracker
      func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
      // A Command-Tab back to the same app moves no focus, so nothing consumes it.
      if request == .switchBeforeCommand || request == .switchBeforeHotkey {
        input.record(timestamp: now(), focusIntent: .keyboard, press: true)
      }
      if request == .switchBeforeHotkey {
        input.recordCapturedCommand(at: now())
      } else {
        try desktop.run("focus-window-id \(selected.rawValue)")
      }

      let background = desktop.openWindow(appID: "com.example.bg", focus: false)
      #expect(desktop.selectedWindowID() == selected && desktop.focusedWindowID == selected)
      switch request {
      case .switchAfterCommand: input.record(timestamp: now(), focusIntent: .keyboard, press: true)
      case .click: input.record(timestamp: now(), focusIntent: .mouse(windowID: background), press: true)
      case .none, .switchBeforeCommand, .switchBeforeHotkey: break
      }
      input.recordApplicationActivation(processID: try #require(desktop.windows[background]?.processID))
      if request == .click { desktop.syncNative(focused: background, leftMouseButtonDown: true) }
      desktop.syncNative(focused: background)

      let expected = request == .switchAfterCommand || request == .click ? background : selected
      #expect(desktop.selectedWindowID() == expected, "selection")
      #expect(desktop.focusedWindowID == expected, "keyboard")
    }
  }

  @Test @NavigationActor
  func `Minimized window returns to its workspace, column, and width, and the view follows it`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let first = desktop.openWindow(), minimized = desktop.openWindow(), last = desktop.openWindow()
      try desktop.run("focus-window-id \(minimized.rawValue)")
      try desktop.run("set-column-width 70%")
      let frame = try #require(desktop.frame(of: minimized))

      desktop.hide(minimized)
      #expect(desktop.columns(of: "a") == [[first], [last]])
      try desktop.run("workspace b")
      let writes = desktop.writes.count
      desktop.unhide(minimized, focus: minimized)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == minimized)
      #expect(desktop.columns(of: "a") == [[first], [minimized], [last]] && desktop.columns(of: "b") == [])
      #expect(desktop.frame(of: minimized)?.width == frame.width && !desktop.isParked(minimized))
      #expect(desktop.writeCount(to: minimized, since: writes) <= 1)

      // The focus event came before discovery saw the window: the press that restored it counts.
      desktop.hide(minimized)
      try desktop.run("workspace b")
      desktop.hiddenWindowIDs = []
      desktop.focusedWindowID = minimized
      desktop.daemon.platform.userInputTracker.record(
        timestamp: ProcessInfo.processInfo.systemUptime + 60, press: true)
      desktop.sync()
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == minimized)

      // Without a press since the last command, stale focus keeps the workspace in view.
      desktop.hide(minimized)
      desktop.daemon.latestCommandInputTimestamp = ProcessInfo.processInfo.systemUptime + 120
      try desktop.run("workspace b")
      desktop.hiddenWindowIDs = []
      desktop.focusedWindowID = minimized
      desktop.sync()
      #expect(desktop.activeWorkspaceID() == "b" && desktop.columns(of: "a") == [[first], [minimized], [last]])
    }
  }

  @Test @NavigationActor
  func `A Dock click shows a minimized window's workspace before macOS shows the window`() async throws {
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\"]\n") { desktop in
      try desktop.run("workspace a")
      let neighbour = desktop.openWindow(processID: 8), minimized = desktop.openWindow(processID: 7)
      desktop.hide(minimized)
      try desktop.run("workspace b")
      let other = desktop.openWindow(processID: 8)
      let daemon = desktop.daemon, focusRequests = desktop.focusRequests.count
      @NavigationActor func clickInDock(at timestamp: TimeInterval) {
        daemon.platform.userInputTracker.recordApplicationActivation(processID: 7, at: timestamp)
        daemon.showReturningWorkspace(of: 7, activatedAt: timestamp)
      }

      let click = ProcessInfo.processInfo.systemUptime
      clickInDock(at: click)
      #expect(desktop.activeWorkspaceID() == "a" && !desktop.isParked(neighbour) && desktop.isParked(other))
      // The keyboard went to the clicked app: Defi neither takes it back nor rings a neighbour.
      #expect(desktop.focusRequests.count == focusRequests && daemon.awaitsReturningWindow())
      // A snapshot read before the click still reports the window left behind.
      daemon.platform.userInputTracker.record(timestamp: click, press: true)
      daemon.suppressNativeFocusUntil = 0
      desktop.syncNative(focused: other)
      #expect(desktop.activeWorkspaceID() == "a" && daemon.awaitsReturningWindow())
      desktop.unhide(minimized, focus: minimized)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == minimized)
      #expect(!daemon.awaitsReturningWindow())

      // A command newer than the click wins.
      desktop.hide(minimized)
      try desktop.run("workspace b")
      daemon.latestCommandInputTimestamp = click + 2
      clickInDock(at: click + 1)
      #expect(desktop.activeWorkspaceID() == "b")
    }
  }

  @Test @NavigationActor
  func `Hidden app's windows go home at once, across a restart, and the view follows the focused one`() async throws {
    let rule = "[[rules]]\napp_id = \"com.example.app\"\nopen_focused = true\n"
    try await withDesktop(config: "[workspaces]\nnames = [\"a\", \"b\", \"c\"]\n" + rule) { desktop in
      let app = "com.example.app"
      try desktop.run("workspace a")
      let editor = desktop.openWindow()
      let onA = desktop.openWindow(appID: app, processID: 7), palette = desktop.openWindow(appID: app, processID: 7)
      try desktop.run("toggle-floating")
      let moved = Rect(x: 300, y: 200, width: 420, height: 310)
      desktop.windows[palette]?.frame = moved
      desktop.sync(externallyChangedFrames: [palette: moved])
      try desktop.run("workspace b")
      let onB = desktop.openWindow(appID: app, processID: 7), other = desktop.openWindow()
      #expect(desktop.isParked(palette))

      desktop.hide(onA, palette, onB)
      #expect(desktop.columns(of: "a") == [[editor]] && desktop.columns(of: "b") == [[other]])
      // Strip navigation never reaches a hidden window (issue #470).
      let focusRequests = desktop.focusRequests.count
      try desktop.run("focus-column left")
      #expect(!desktop.focusRequests.dropFirst(focusRequests).contains { [onA, palette, onB].contains($0.windowID) })

      try desktop.run("workspace c")
      try desktop.restart()
      #expect(desktop.activeWorkspaceID() == "c")
      desktop.unhide(onA, palette, onB, focus: onB)
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == onB)
      #expect(desktop.columns(of: "a") == [[editor], [onA]] && desktop.columns(of: "b") == [[onB], [other]])
      #expect(desktop.members(of: "a").contains(palette) && desktop.isParked(palette) && desktop.isParked(onA))
      try desktop.run("workspace a")
      #expect(desktop.frame(of: palette) == moved)
    }
  }

  @NavigationActor
  private func quit(_ desktop: SimulatedDesktop) async {
    let daemon = desktop.daemon
    let physical = desktop.monitors.reduce(into: [MonitorID: Rect]()) { $0[$1.id] = $1.physicalFrame }
    daemon.shouldShutdown = true
    await MainActor.run {
      daemon.displayArrangement = DisplayArrangementController(
        readFrames: { physical }, applyFrames: { _, _ in .success }, primaryDisplay: { MonitorID(rawValue: 1) })
    }
    await daemon.restoreAllWindows(restoringDisplays: true)
  }

  @Test @NavigationActor
  func `A window whose app does not move it on quit keeps its original frame for the next start`() async throws {
    try await withApps(columns: 3) { desktop, apps, ids in
      #expect(Set(ids).isSubset(of: desktop.daemon.state.originalFrames.keys))
      desktop.daemon.platform.snapshotEngine.withLockedStorage { $0.lastSnapshotWindows = Array(desktop.daemon.state.windows.values) }
      apps.with { $0.refusing = [ids[1]] }
      await quit(desktop)
      #expect(Set(desktop.daemon.state.originalFrames.keys) == [ids[1]])
    }
  }

  /// Quitting undoes the tiling: each window goes back to the frame it had when Defi first saw it.
  @Test @NavigationActor
  func `Quitting returns tiled windows to the frames they opened with, across a restart`() async throws {
    try await withDesktop { desktop in
      let small = Rect(x: 200, y: 120, width: 500, height: 400), large = Rect(x: 60, y: 60, width: 1_000, height: 700)
      let first = desktop.openWindow(frame: small), second = desktop.openWindow(frame: large)
      let floating = desktop.openWindow(frame: small)
      try desktop.run("toggle-floating")
      let moved = Rect(x: 700, y: 300, width: 450, height: 350)
      desktop.windows[floating]?.frame = moved
      desktop.sync(externallyChangedFrames: [floating: moved])
      #expect(desktop.frame(of: first)?.height != small.height && desktop.frame(of: second)?.width != large.width)

      // A restart leaves the windows tiled; the next daemon must not take those frames for the first ones.
      try desktop.restart()
      await quit(desktop)
      #expect(desktop.frame(of: first) == small && desktop.frame(of: second) == large)
      #expect(desktop.frame(of: floating) == moved, "a floating window stays where the user put it")

      // Resized while Defi was not running: that is the frame the next quit returns to.
      let resized = Rect(x: 300, y: 200, width: 640, height: 480)
      desktop.windows[first]?.frame = resized
      try desktop.restart()
      #expect(desktop.frame(of: first) != resized)
      await quit(desktop)
      #expect(desktop.frame(of: first) == resized && desktop.frame(of: second) == large)
    }
  }
}
