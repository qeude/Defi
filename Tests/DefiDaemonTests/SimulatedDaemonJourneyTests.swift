import CoreGraphics
import DefiConfig
import DefiCore
import DefiModel
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiMacOS
@testable import DefiRuntime

/// Headless end-to-end journeys exercising the real `Daemon`, `RuntimeState`, layout engine,
/// parking, focus, drag preview, scroll gestures, and overview against `SimulatedDesktop`.
/// Replaces the slow VM-only `DesktopDaemonE2ETests` with deterministic millisecond tests.
/// Overview steps in simulated mode drive `Daemon.editLayoutFromOverview` directly without
/// ordering `OverviewPanel` on screen.
struct SimulatedDaemonJourneyTests {

  @Test @NavigationActor
  func `Window drag previews drop targets while held and commits once on release`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.3
      gaps = 8
      [workspaces]
      names = ["a", "b"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let a = desktop.openWindow()
    let b = desktop.openWindow()
    let c = desktop.openWindow()
    try desktop.run("focus-column first")
    try desktop.run("focus-column right")
    try desktop.run("join-window left")
    #expect(desktop.columns(of: "a") == [[a, b], [c]])

    func frame(_ id: WindowID) throws -> Rect { try #require(desktop.frame(of: id)) }
    func closedUp(_ x: Double, carrying id: WindowID) throws -> Double {
      let carried = try frame(id)
      let cols = desktop.columns(of: "a")
      guard cols.contains([id]), x > carried.maxX else { return x }
      let next = try cols.joined().map(frame).map(\.x).filter { $0 > carried.maxX }.min()
      return next.map { x - carried.width - ($0 - carried.maxX) } ?? x
    }

    let titleY = try frame(a).y + 12

    // Release over its own column leaves membership unchanged.
    let selfDrop = desktop.drag(
      c,
      to: CGPoint(x: try closedUp(frame(c).midX + 40, carrying: c), y: titleY),
      workspaceID: "a"
    )
    #expect(selfDrop.heldColumns == [[a, b], [c]])
    #expect(selfDrop.previewTarget == MouseDropTarget.column(index: 1))
    #expect(desktop.columns(of: "a") == [[a, b], [c]])

    // Extract b from a stack into a new trailing column.
    let extract = desktop.drag(
      b,
      to: CGPoint(x: try closedUp(frame(c).midX + 0.35 * frame(c).width, carrying: b), y: titleY),
      workspaceID: "a"
    )
    #expect(extract.heldColumns == [[a, b], [c]])
    #expect(extract.previewTarget == MouseDropTarget.column(index: 2))
    #expect(desktop.columns(of: "a") == [[a], [c], [b]])

    // Move column b across two columns to index 0.
    let moveLeft = desktop.drag(
      b,
      to: CGPoint(x: try closedUp(frame(a).midX - 0.35 * frame(a).width, carrying: b), y: titleY),
      workspaceID: "a"
    )
    #expect(moveLeft.heldColumns == [[a], [c], [b]])
    #expect(moveLeft.previewTarget == MouseDropTarget.column(index: 0))
    #expect(desktop.columns(of: "a") == [[b], [a], [c]])

    // Stack a into column c under the pointer.
    let stack = desktop.drag(
      a,
      to: CGPoint(x: try closedUp(frame(c).midX, carrying: a), y: try frame(c).maxY - 40),
      workspaceID: "a"
    )
    #expect(stack.heldColumns == [[b], [a], [c]])
    if case .stack(let stackTarget) = stack.previewTarget {
      #expect(stackTarget.row == 1)
    } else {
      Issue.record("Expected stack preview, got \(String(describing: stack.previewTarget))")
    }
    #expect(desktop.columns(of: "a") == [[b], [c, a]])

    // Two windows that each need over half the height reject stacking.
    try desktop.run("workspace b")
    let tall = 0.6 * desktop.monitors[0].frame.height
    let f = desktop.openWindow(minimumHeight: tall)
    let g = desktop.openWindow(minimumHeight: tall)
    #expect(desktop.columns(of: "b") == [[f], [g]])
    let rejected = desktop.drag(
      g,
      to: CGPoint(x: try frame(f).midX, y: try frame(f).maxY - 40),
      workspaceID: "b"
    )
    #expect(rejected.rejectedFrame != nil)
    #expect(desktop.columns(of: "b") == [[f], [g]])
  }

  @Test @NavigationActor
  func `Stack constraints reject impossible joins and oversized windows stop resizing`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.4
      gaps = 0
      [workspaces]
      names = ["a"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let plain = desktop.openWindow()
    let lone = try #require(desktop.frame(of: plain)?.height)

    let tall1 = desktop.openWindow(minimumHeight: 0.6 * lone)
    let tall2 = desktop.openWindow(minimumHeight: 0.6 * lone)
    let join = desktop.send("join-window left")
    #expect(!join.ok)
    #expect(join.message.hasPrefix("cannot join: stack needs"))
    #expect(desktop.columns(of: "a") == [[plain], [tall1], [tall2]])

    // An oversized window sits at its minimum height and does not trigger repeated resize loops.
    try desktop.run("set-reserved-area bottom \(Int((lone / 2).rounded()))")
    let huge = desktop.openWindow(minimumHeight: 0.9 * lone)
    let hugeFrame = try #require(desktop.frame(of: huge))
    #expect(abs(hugeFrame.height - 0.9 * lone) <= 2)
    let writesBefore = desktop.writes.count
    for _ in 0..<5 { desktop.sync() }
    #expect(desktop.writeCount(to: huge, since: writesBefore) == 0)
  }

  @Test @NavigationActor
  func `Scroll gesture taps once per column it would land on and respects haptics config`() async throws {
    for haptics in [true, false] {
      let desktop = try await SimulatedDesktop.make(config: """
        [layout]
        default_column_width = 0.3
        [input]
        scroll_gestures = true
        scroll_gesture_modifier = "ctrl+alt"
        haptics = \(haptics)
        """)
      defer { desktop.cleanup() }

      for _ in 0..<6 { desktop.openWindow() }
      try desktop.run("focus-column first")
      let before = desktop.selectedWindowID()

      let slowTaps = desktop.swipe(vertical: false, steps: 40, deltaPerStep: -40)
      if !haptics {
        #expect(slowTaps.isEmpty)
        #expect(desktop.selectedWindowID() != before)
        continue
      }
      #expect(slowTaps.count >= 2)
      #expect(slowTaps == slowTaps.sorted())
      #expect(Set(slowTaps).count == slowTaps.count)

      try desktop.run("focus-column first")
      let flickTaps = desktop.swipe(vertical: false, steps: 4, deltaPerStep: -400, velocity: -4_000)
      #expect(flickTaps.count <= 4)
      #expect(desktop.selectedWindowID() != before)
    }
  }

  @Test @NavigationActor
  func `Close window waits for app destruction, keeps refused windows, and works in Overview`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.3
      [workspaces]
      names = ["a"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let a = desktop.openWindow()
    let keeper = desktop.openWindow(refusesClose: true)
    let stacked = desktop.openWindow()
    try desktop.run("join-window left")
    #expect(desktop.columns(of: "a") == [[a], [keeper, stacked]])

    // Stacked window closes cleanly.
    let closeStacked = try desktop.run("close-window")
    #expect(closeStacked == "closing \(stacked.rawValue)")
    #expect(desktop.windows[stacked] == nil)
    #expect(desktop.columns(of: "a") == [[a], [keeper]])

    // Refused close leaves window managed and focused.
    try desktop.run("focus-column last")
    #expect(desktop.selectedWindowID() == keeper)
    let closeKeeper = try desktop.run("close-window")
    #expect(closeKeeper == "closing \(keeper.rawValue)")
    #expect(desktop.windows[keeper] != nil)
    #expect(desktop.columns(of: "a") == [[a], [keeper]])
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
    #expect(!desktop.daemon.overviewState.isOpen)

    // Unknown ID is refused.
    #expect(!desktop.send("close-window 1").ok)
  }

  @Test @NavigationActor
  func `Column move carries focused floating window across workspaces, Overview, and monitors`() async throws {
    let left = MonitorSnapshot(
      id: MonitorID(rawValue: 1),
      frame: Rect(x: 0, y: 25, width: 1_440, height: 875),
      physicalFrame: Rect(x: 0, y: 0, width: 1_440, height: 900),
      name: "Left"
    )
    let right = MonitorSnapshot(
      id: MonitorID(rawValue: 2),
      frame: Rect(x: 1_440, y: 25, width: 1_440, height: 875),
      physicalFrame: Rect(x: 1_440, y: 0, width: 1_440, height: 900),
      name: "Right"
    )
    let desktop = try await SimulatedDesktop.make(
      config: "[workspaces]\nnames = [\"a\", \"b\"]\n",
      monitors: [left, right]
    )
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let tiled = desktop.openWindow(on: left.id)
    let floating = desktop.openWindow(on: left.id)
    try desktop.run("toggle-floating")
    #expect(desktop.selectedWindowID() == floating)

    try desktop.run("move-column-to-workspace b")
    #expect(desktop.members(of: "b") == [floating])
    #expect(desktop.columns(of: "a") == [[tiled]])
    #expect(desktop.selectedWindowID() == floating)

    // Same move from inside Overview.
    try desktop.run("toggle-overview")
    #expect(desktop.daemon.overviewState.isOpen)
    try desktop.run("move-column-to-workspace a")
    #expect(desktop.members(of: "a").contains(floating))
    #expect(desktop.columns(of: "a") == [[tiled]])
    try desktop.run("toggle-overview")
    #expect(desktop.selectedWindowID() == floating)

    // Cross-monitor move carries only the focused floating window.
    try desktop.run("move-column-to-monitor right")
    #expect(desktop.monitorID(containing: floating) == right.id)
    #expect(desktop.monitorID(containing: tiled) == left.id)
    #expect(desktop.selectedWindowID() == floating)
  }

  @Test @NavigationActor
  func `Pinned column stays in place across scrolls, swipes, and workspace switches`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [workspaces]
      names = ["a", "b"]
      [input]
      scroll_gestures = true
      scroll_gesture_modifier = "ctrl+alt"
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let pinned = desktop.openWindow()
    let strip = (0..<3).map { _ in desktop.openWindow() }
    try desktop.run("focus-window-id \(pinned.rawValue)")
    try desktop.run("pin-column left")
    let pinnedFrame = try #require(desktop.frame(of: pinned))

    func verifyPinnedInvariant(_ label: String) throws {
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
    #expect(desktop.activeWorkspaceID() != "a")
    #expect(desktop.frame(of: pinned) == pinnedFrame)

    try desktop.run("workspace b")
    #expect(desktop.frame(of: pinned) == pinnedFrame)
    #expect(desktop.members(of: "b") == [pinned])

    _ = desktop.send("move-column-to-workspace a")
    #expect(desktop.members(of: "b") == [pinned])

    try desktop.run("workspace a")
    #expect(desktop.frame(of: pinned) == pinnedFrame)
    #expect(Set(desktop.members(of: "a")) == Set([pinned] + strip))
  }

  @Test @NavigationActor
  func `Scratchpad shows, parks cleanly, follows workspaces, and resists stale native focus`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [workspaces]
      names = ["a", "b"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let tiled = desktop.openWindow()
    let scratch = desktop.openWindow()

    try desktop.run("focus-window-id \(scratch.rawValue)")
    try desktop.run("toggle-scratchpad-window")
    #expect(desktop.isParked(scratch))
    #expect(desktop.selectedWindowID() == tiled)

    try desktop.run("toggle-scratchpad")
    #expect(!desktop.isParked(scratch))
    #expect(desktop.selectedWindowID() == scratch)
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
  }

  // MARK: Deterministic anti-glitch regressions

  @Test @NavigationActor
  func `Stale delayed focus completion never rolls back newer navigation or workspace switch`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [workspaces]
      names = ["a", "b"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let w1 = desktop.openWindow()
    let w2 = desktop.openWindow()
    try desktop.run("workspace b")
    let w3 = desktop.openWindow()

    desktop.defersFocus = true
    try desktop.run("workspace a")
    try desktop.run("focus-window-id \(w1.rawValue)")
    try desktop.run("focus-window-id \(w2.rawValue)")
    try desktop.run("workspace b")
    #expect(desktop.activeWorkspaceID() == "b")
    #expect(desktop.selectedWindowID() == w3)

    // Resolve the newest focus completion (w3) first, then older completions out of order.
    if let newestIndex = desktop.pendingFocusCompletions.lastIndex(where: { $0.windowID == w3 }) {
      desktop.resolvePendingFocus(at: newestIndex, result: .completed)
    }
    while !desktop.pendingFocusCompletions.isEmpty {
      desktop.resolvePendingFocus(at: 0, result: .failed)
    }
    desktop.sync()

    #expect(desktop.activeWorkspaceID() == "b")
    #expect(desktop.selectedWindowID() == w3)
    #expect(!desktop.isParked(w3))
    #expect(desktop.isParked(w1))
    #expect(desktop.isParked(w2))
  }

  @Test @NavigationActor
  func `Two-display parking never leaks a parked window into the neighbor display`() async throws {
    let left = MonitorSnapshot(
      id: MonitorID(rawValue: 1),
      frame: Rect(x: 0, y: 25, width: 1_440, height: 875),
      physicalFrame: Rect(x: 0, y: 0, width: 1_440, height: 900),
      name: "Left"
    )
    let right = MonitorSnapshot(
      id: MonitorID(rawValue: 2),
      frame: Rect(x: 1_440, y: 25, width: 1_440, height: 875),
      physicalFrame: Rect(x: 1_440, y: 0, width: 1_440, height: 900),
      name: "Right"
    )
    let desktop = try await SimulatedDesktop.make(
      config: "[workspaces]\nnames = [\"a\", \"b\"]\n",
      monitors: [left, right]
    )
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let wLeft = desktop.openWindow(on: left.id)
    try desktop.run("workspace b")

    let parked = try #require(desktop.frame(of: wLeft))
    #expect(desktop.isParked(wLeft, on: left.id))
    let overlapWithRightX = max(0, min(parked.maxX, right.physicalFrame.maxX) - max(parked.x, right.physicalFrame.x))
    let overlapWithRightY = max(0, min(parked.maxY, right.physicalFrame.maxY) - max(parked.y, right.physicalFrame.y))
    #expect(overlapWithRightX * overlapWithRightY == 0,
      "Parked window \(parked) leaked onto neighbor display \(right.physicalFrame)")
  }

  @Test @NavigationActor
  func `Daemon restart preserves workspaces, stacks, pinned column, scratchpad, and focus`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.4
      gaps = 8
      [workspaces]
      names = ["code", "chat"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace code")
    let pinned = desktop.openWindow()
    let a = desktop.openWindow()
    let b = desktop.openWindow()
    try desktop.run("join-window left")
    try desktop.run("focus-window-id \(pinned.rawValue)")
    try desktop.run("pin-column left")

    try desktop.run("workspace chat")
    let chat = desktop.openWindow()
    let scratch = desktop.openWindow()
    try desktop.run("focus-window-id \(scratch.rawValue)")
    try desktop.run("toggle-scratchpad-window")

    try desktop.run("workspace code")
    try desktop.run("focus-window-id \(b.rawValue)")
    #expect(desktop.columns(of: "code") == [[pinned], [a, b]])
    #expect(desktop.selectedWindowID() == b)

    // Full daemon restart against persisted topology store.
    try desktop.restart()

    #expect(desktop.activeWorkspaceID() == "code")
    #expect(desktop.columns(of: "code") == [[pinned], [a, b]])
    #expect(desktop.selectedWindowID() == b)
    #expect(desktop.isParked(scratch))
    #expect(desktop.isParked(chat))
    #expect(!desktop.isParked(pinned))

    try desktop.run("workspace chat")
    #expect(desktop.columns(of: "chat") == [[pinned], [chat]])
  }

  @Test @NavigationActor
  func `Display disconnect migrates workspaces and reconnect returns them cleanly`() async throws {
    let left = MonitorSnapshot(
      id: MonitorID(rawValue: 1),
      frame: Rect(x: 0, y: 25, width: 1_440, height: 875),
      physicalFrame: Rect(x: 0, y: 0, width: 1_440, height: 900),
      name: "Left"
    )
    let right = MonitorSnapshot(
      id: MonitorID(rawValue: 2),
      frame: Rect(x: 1_440, y: 25, width: 1_920, height: 1_055),
      physicalFrame: Rect(x: 1_440, y: 0, width: 1_920, height: 1_080),
      name: "Right"
    )
    let desktop = try await SimulatedDesktop.make(
      config: "[workspaces]\nnames = [\"a\", \"b\"]\n",
      monitors: [left, right]
    )
    defer { desktop.cleanup() }

    try desktop.run("workspace a")
    let wLeft = desktop.openWindow(on: left.id)
    try desktop.run("focus-monitor right")
    let wRight = desktop.openWindow(on: right.id)
    #expect(desktop.monitorID(containing: wLeft) == left.id)
    #expect(desktop.monitorID(containing: wRight) == right.id)

    // Disconnect Right: its workspace migrates to Left without dropping the window.
    desktop.monitors = [left]
    desktop.sync()
    #expect(desktop.monitorID(containing: wRight) == left.id)
    #expect(desktop.monitorID(containing: wLeft) == left.id)

    // Reconnect Right with same identity: workspace returns to Right.
    desktop.monitors = [left, right]
    desktop.sync()
    #expect(desktop.monitorID(containing: wRight) == right.id)
    #expect(desktop.monitorID(containing: wLeft) == left.id)
  }

  @Test @NavigationActor
  func `Live config reload updates gaps and named workspaces without losing layout`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.5
      gaps = 0
      [workspaces]
      names = ["code"]
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace code")
    let a = desktop.openWindow()
    let b = desktop.openWindow()
    let widthBefore = try #require(desktop.frame(of: a)?.width)

    try desktop.updateConfig("""
      [layout]
      default_column_width = 0.5
      gaps = 20
      [workspaces]
      names = ["code", "notes"]
      """)
    await desktop.reloadConfig()

    let widthAfter = try #require(desktop.frame(of: a)?.width)
    #expect(widthAfter < widthBefore, "Larger gaps must reflow tiled columns narrower")
    #expect(desktop.columns(of: "code") == [[a], [b]])
    try desktop.run("workspace notes")
    #expect(desktop.activeWorkspaceID() == "notes")
  }

  @Test @NavigationActor
  func `Empty trailing workspace resists stale native focus and prunes vacated ordinary workspaces`() async throws {
    let desktop = try await SimulatedDesktop.make()
    defer { desktop.cleanup() }

    let w1 = desktop.openWindow()
    let firstWorkspace = try #require(desktop.activeWorkspaceID())

    // Move down to the empty trailing workspace.
    try desktop.run("focus-workspace down")
    let trailingWorkspace = try #require(desktop.activeWorkspaceID())
    #expect(trailingWorkspace != firstWorkspace)
    #expect(desktop.selectedWindowID() == nil)
    #expect(desktop.isParked(w1))

    // Stale native focus lingering on w1 (no newer human intent) must not snap back.
    desktop.focusedWindowID = w1
    desktop.sync(nativeFocusChanged: false)
    #expect(desktop.activeWorkspaceID() == trailingWorkspace)
    #expect(desktop.selectedWindowID() == nil)
    #expect(desktop.isParked(w1))

    // Opening a window promotes trailing to ordinary and creates a fresh trailing workspace.
    let w2 = desktop.openWindow()
    #expect(desktop.daemon.state.monitors[0].workspaces.count == 3)
    desktop.closeWindow(w2)
    try desktop.run("workspace \(firstWorkspace)")
    // Empty ordinary workspace is pruned once inactive, leaving exactly one empty trailing workspace.
    #expect(desktop.daemon.state.monitors[0].workspaces.count == 2)
  }

  @Test @NavigationActor
  func `Redundant native focus on already-selected window triggers no reflow or animation`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [layout]
      default_column_width = 0.5
      gaps = 8
      """)
    defer { desktop.cleanup() }

    let a = desktop.openWindow()
    let b = desktop.openWindow()
    try desktop.run("focus-window-id \(a.rawValue)")
    let frameA = desktop.frame(of: a)
    let frameB = desktop.frame(of: b)
    let scrollBefore = desktop.daemon.state.monitors[0].workspaces[0].scrollOffset
    let writesBefore = desktop.writes.count
    let appliesBefore = desktop.applyLog.count

    desktop.focusedWindowID = a
    desktop.sync(nativeFocusChanged: true)

    let newApplies = desktop.applyLog.dropFirst(appliesBefore)
    #expect(newApplies.allSatisfy { !$0.animated && $0.changedCount == 0 },
      "Plain click on already-selected window must not animate or change any frame")
    #expect(desktop.writes.count == writesBefore)
    #expect(desktop.daemon.state.monitors[0].workspaces[0].scrollOffset == scrollBefore)
    #expect(desktop.frame(of: a) == frameA)
    #expect(desktop.frame(of: b) == frameB)
  }

  @Test @NavigationActor
  func `Discovery rules route windows, enforce force-floating, and honor open_focused false`() async throws {
    let desktop = try await SimulatedDesktop.make(config: """
      [workspaces]
      names = ["main", "bg"]

      [[rules]]
      app_id = "com.example.bg"
      workspace = "bg"
      open_focused = false

      [[rules]]
      app_id = "com.example.float"
      window = "force-floating"
      """)
    defer { desktop.cleanup() }

    try desktop.run("workspace main")
    let primary = desktop.openWindow(appID: "com.example.editor")
    #expect(desktop.selectedWindowID() == primary)

    // Background-routed window with open_focused = false parks on bg without stealing focus.
    let bg = desktop.openWindow(appID: "com.example.bg", focus: false)
    #expect(desktop.activeWorkspaceID() == "main")
    #expect(desktop.selectedWindowID() == primary)
    #expect(desktop.members(of: "bg") == [bg])
    #expect(desktop.isParked(bg))

    // Force-floating rule keeps the window off the tiled strip.
    let floater = desktop.openWindow(appID: "com.example.float")
    #expect(desktop.columns(of: "main") == [[primary]])
    #expect(desktop.daemon.state.windows[floater]?.floating == true)
  }
}
