import CoreGraphics
import DefiConfig
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct ScrollPanTests {
  @Test(arguments: [false, true]) @NavigationActor
  func swipePastLastColumn(snaps: Bool) async throws {
    let config = """
      [layout]
      default_column_width = 0.75
      gaps = 0
      scroll_past_last_column = true
      [input]
      scroll_gesture_snap = \(snaps)
      [animation]
      enabled = false
      """
    try await withTestDaemon(prefix: "defi-past-end", config: config) { daemon in
      let id = MonitorID(rawValue: 1)
      let frame = Rect(x: 0, y: 0, width: 1_000, height: 700)
      daemon.latestMonitors = [MonitorSnapshot(id: id, frame: frame)]
      daemon.activeMonitorID = id
      daemon.state.attachMonitor(id)
      let window = WindowID(rawValue: 1)
      try discoverWindow(
        Window(id: window, appID: "test", title: "Test", frame: frame, monitorID: id),
        decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [id: frame])
      let point = CGPoint(x: 500, y: 350)
      daemon.handleScrollGesture(.panBegan(id: 1, vertical: false, location: point, timestamp: 0))
      daemon.handleScrollGesture(.panEnded(id: 1, travel: -1_500, velocity: 0, timestamp: 0.3))
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == 0.75)
      #expect(daemon.state.selectedWindowID(on: id) == nil)
      #expect(daemon.focus.pendingAnimatedFocus == nil)
      daemon.handleScrollGesture(.panBegan(id: 2, vertical: false, location: point, timestamp: 1))
      daemon.handleScrollGesture(.panEnded(id: 2, travel: 1_500, velocity: 0, timestamp: 1.3))
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == 0)
      #expect(daemon.state.selectedWindowID(on: id) == window)
    }
  }

  // A laptop below-left of a taller external display, as in a staircase arrangement.
  private let displays: [(MonitorID, Rect)] = [
    (MonitorID(rawValue: 1), Rect(x: 0, y: 0, width: 2560, height: 1440)),
    (MonitorID(rawValue: 2), Rect(x: -1512, y: 1440, width: 1512, height: 982)),
  ]

  @Test
  func `A gesture moves the display under the pointer, and only that one`() {
    #expect(scrollPanMonitorID(at: CGPoint(x: 1280, y: 700), displays: displays) == MonitorID(rawValue: 1))
    #expect(scrollPanMonitorID(at: CGPoint(x: -700, y: 2000), displays: displays) == MonitorID(rawValue: 2))
    #expect(scrollPanMonitorID(at: CGPoint(x: -700, y: 700), displays: displays) == nil)
  }

  @Test
  func `The strip shift rubber-bands past the ends and the workspace stack holds one step`() {
    let pan = ScrollPan(id: 1, vertical: true, fullscreenStep: false, monitorID: MonitorID(rawValue: 1),
      workspaceID: WorkspaceID(rawValue: "a"), viewport: Rect(x: 0, y: 0, width: 2560, height: 1440),
      start: 0, scale: 1440 / scrollPanWorkspaceTravel, bounds: -1440...0, dimension: 72, stiffness: 0.5,
      rest: 0, stripWidth: 2560, stepSize: 1440, steps: 0...1)
    #expect(pan.shift(travel: -100) == -100 * 1440 / scrollPanWorkspaceTravel)
    // Pulling up from the top workspace stays within Niri's 5% band.
    #expect(pan.shift(travel: 10_000) < 72)
    #expect(pan.shift(travel: -10_000) > -1440 - 72)
    #expect(abs(scrollPanProjection - 0.333) < 0.001)
  }

  @Test
  func `A release past an end keeps the rubber band's speed`() {
    let pan = ScrollPan(id: 1, vertical: false, fullscreenStep: false, monitorID: MonitorID(rawValue: 1),
      workspaceID: WorkspaceID(rawValue: "a"), viewport: Rect(x: 0, y: 0, width: 1000, height: 800),
      start: 0, scale: 1, bounds: -500...0, dimension: 1000, stiffness: 0.5,
      rest: 0, stripWidth: 1000, stepSize: 800, steps: 0...0)
    #expect(pan.releaseSpeed(travel: -100, velocity: -800) == -800)
    // 200 points past the end: the drawn content moves at the band's slope, 0.5 / 1.1².
    let outward = pan.releaseSpeed(travel: 200, velocity: 800)
    #expect(abs(outward - 800 * 0.5 / 1.21) < 0.001)
    // Pulling back in keeps its speed through the band instead of stopping dead.
    #expect(pan.releaseSpeed(travel: 200, velocity: -800) == -outward)
    // The drawn shift's own slope, so the release continues it without a jump in speed.
    let slope = (pan.shift(travel: 200.001) - pan.shift(travel: 200)) / 0.001
    #expect(abs(outward / 800 - slope) < 0.001)
  }

  /// A swipe reaches the native fullscreen placeholder at the strip's end, as key presses do,
  /// and only selects it: the fullscreen Space stays where it is.
  @Test @NavigationActor
  func `A swipe selects the fullscreen placeholder without focusing its window`() async throws {
    let config = "[layout]\ndefault_column_width = 0.5\ngaps = 0\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-swipe", config: config) { daemon in
      let monitorID = MonitorID(rawValue: 1)
      let monitor = MonitorSnapshot(id: monitorID, frame: Rect(x: 0, y: 0, width: 1_000, height: 700))
      daemon.latestMonitors = [monitor]
      daemon.activeMonitorID = monitorID
      daemon.state.attachMonitor(monitorID)
      for id in 1...4 {
        try discoverWindow(
          Window(id: WindowID(rawValue: UInt64(id)), appID: "app-\(id)", title: "Window \(id)",
            frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: monitorID),
          decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      // Window 4 went native fullscreen: its column is the placeholder at the end.
      daemon.state.nativeFullscreenWindowIDs = [WindowID(rawValue: 4)]
      focusWindow(WindowID(rawValue: 3), state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [monitorID: monitor.frame])
      daemon.state.monitors[0].workspaces[0].scrollOffset = 0.5
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == 0.5)

      // Half a screen to the left, released at rest.
      daemon.handleScrollGesture(.panBegan(id: 1, vertical: false, location: CGPoint(x: 500, y: 350), timestamp: 0))
      daemon.handleScrollGesture(.panEnded(id: 1, travel: -750, velocity: 0, timestamp: 0.3))

      #expect(daemon.state.monitors[0].workspaces[0].focusedColumn == 3)
      #expect(daemon.state.monitors[0].workspaces[0].targetScrollOffset == 1)
      #expect(daemon.focus.pendingAnimatedFocus == nil)
      #expect(daemon.focus.submittedCommandFocus == nil)
    }
  }

  /// From inside a native fullscreen Space, a sideways swipe moves at most one column,
  /// even across a long or fast swipe, and cancels when released back below the threshold.
  @Test @NavigationActor
  func `A sideways swipe from native fullscreen moves at most one column and honors the threshold`() async throws {
    let config = "[layout]\ndefault_column_width = 0.5\ngaps = 0\n[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-fs-swipe-h", config: config) { daemon in
      let monitorID = MonitorID(rawValue: 1)
      let monitor = MonitorSnapshot(id: monitorID, frame: Rect(x: 0, y: 0, width: 1_000, height: 700))
      daemon.latestMonitors = [monitor]
      daemon.activeMonitorID = monitorID
      daemon.state.attachMonitor(monitorID)
      for id in 1...4 {
        try discoverWindow(
          Window(id: WindowID(rawValue: UInt64(id)), appID: "app-\(id)", title: "Window \(id)",
            frame: Rect(x: 0, y: 0, width: 500, height: 700), monitorID: monitorID),
          decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      }
      let fsWindow = WindowID(rawValue: 4)
      daemon.state.nativeFullscreenWindowIDs = [fsWindow]
      daemon.platform.updateNativeFullscreenWindowIDs([fsWindow], activeWindowIDs: [fsWindow])
      focusWindow(fsWindow, state: &daemon.state)
      synchronizeScrollOffsets(state: &daemon.state, viewports: [monitorID: monitor.frame])

      // Released below threshold while slowing or pulling back: stays on the fullscreen column.
      daemon.handleScrollGesture(.panBegan(id: 1, vertical: false, location: CGPoint(x: 500, y: 350), timestamp: 0))
      daemon.handleScrollGesture(.panEnded(id: 1, travel: 90, velocity: -1_500, timestamp: 0.1))
      #expect(daemon.state.monitors[0].workspaces[0].focusedColumn == 3)

      // Long, fast swipe right (toward previous columns): moves exactly one column (3 -> 2), not past it.
      daemon.handleScrollGesture(.panBegan(id: 2, vertical: false, location: CGPoint(x: 500, y: 350), timestamp: 0.2))
      daemon.handleScrollGesture(.panEnded(id: 2, travel: 2_500, velocity: 4_000, timestamp: 0.4))
      #expect(daemon.state.monitors[0].workspaces[0].focusedColumn == 2)
      #expect(daemon.focus.pendingAnimatedFocus?.windowID == WindowID(rawValue: 3))
    }
  }

  /// From inside a native fullscreen Space, a vertical swipe switches workspaces only when
  /// released past the threshold, so momentum never overrides a pull-back.
  @Test @NavigationActor
  func `A vertical swipe from native fullscreen honors the threshold without momentum surprise`() async throws {
    let config = "[animation]\nenabled = false\n"
    try await withTestDaemon(prefix: "defi-fs-swipe-v", config: config) { daemon in
      let monitorID = MonitorID(rawValue: 1)
      let monitor = MonitorSnapshot(id: monitorID, frame: Rect(x: 0, y: 0, width: 1_000, height: 700))
      daemon.latestMonitors = [monitor]
      daemon.activeMonitorID = monitorID
      daemon.state.attachMonitor(monitorID)
      let fsWindow = WindowID(rawValue: 1)
      try discoverWindow(
        Window(id: fsWindow, appID: "app-1", title: "Fullscreen",
          frame: Rect(x: 0, y: 0, width: 1_000, height: 700), monitorID: monitorID),
        decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &daemon.state)
      daemon.state.nativeFullscreenWindowIDs = [fsWindow]
      daemon.platform.updateNativeFullscreenWindowIDs([fsWindow], activeWindowIDs: [fsWindow])
      let firstWorkspace = daemon.state.monitors[0].activeWorkspace

      // Released below threshold without a forward flick (stopped or pulling back): stays put.
      daemon.handleScrollGesture(.panBegan(id: 1, vertical: true, location: CGPoint(x: 500, y: 350), timestamp: 0))
      daemon.handleScrollGesture(.panEnded(id: 1, travel: -90, velocity: 800, timestamp: 0.1))
      #expect(daemon.state.monitors[0].activeWorkspace == firstWorkspace)

      // Deliberate quick flick below distance threshold: switches one workspace down.
      daemon.handleScrollGesture(.panBegan(id: 2, vertical: true, location: CGPoint(x: 500, y: 350), timestamp: 0.2))
      daemon.handleScrollGesture(.panEnded(id: 2, travel: -70, velocity: -900, timestamp: 0.3))
      #expect(daemon.state.monitors[0].activeWorkspace == daemon.state.monitors[0].workspaces[1].id)
    }
  }
}

struct ScrollPanLandingTests {
  @Test
  func `A sideways swipe lands on each column it passes, as a release there would`() {
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
    let settings = LayoutSettings(innerHorizontalGap: 0, outerRightGap: 0, outerLeftGap: 0)
    let workspace = Workspace(id: WorkspaceID(rawValue: "a"),
      columns: (1...4).map { Column(window: WindowID(rawValue: UInt64($0)), width: .fraction(0.5)) })
    let pan = ScrollPan(id: 1, vertical: false, fullscreenStep: false, monitorID: MonitorID(rawValue: 1),
      workspaceID: workspace.id, viewport: viewport, start: 0, scale: viewport.width / scrollPanWidthTravel,
      bounds: -1_000...0, dimension: viewport.width, stiffness: 0.55, rest: 0, stripWidth: 1_000,
      stepSize: 700, steps: 0...0)
    // Half-width columns rest at 0 (the first two), 0.5 and 1: the second, in view from the
    // start, takes focus as soon as the strip moves towards it.
    var landings: [Int] = []
    for travel in stride(from: 0.0, through: -2_000, by: -25) {
      guard let column = pan.landing(travel: travel, workspace: workspace, windows: [], settings: settings,
        snaps: true)?.column else { continue }
      if landings.last != column { landings.append(column) }
    }
    #expect(landings == [0, 1, 2, 3])
  }

  @Test
  func `A vertical swipe lands on the nearest workspace in reach`() {
    let pan = ScrollPan(id: 1, vertical: true, fullscreenStep: false, monitorID: MonitorID(rawValue: 1),
      workspaceID: WorkspaceID(rawValue: "a"), viewport: Rect(x: 0, y: 0, width: 1_000, height: 700),
      start: 0, scale: 700 / scrollPanWorkspaceTravel, bounds: -700...700, dimension: 35, stiffness: 0.5,
      rest: 0, stripWidth: 1_000, stepSize: 700, steps: -1...1)
    #expect([0, -150, -250, -2_000, 250].map { pan.step(travel: $0) } == [0, 0, 1, 1, -1])
  }

  @Test
  func `A fullscreen single-step swipe flips once at the threshold and clamps to reachable neighbors`() {
    let pan = ScrollPan(id: 1, vertical: false, fullscreenStep: true, monitorID: MonitorID(rawValue: 1),
      workspaceID: WorkspaceID(rawValue: "a"), viewport: Rect(x: 0, y: 0, width: 1_000, height: 700),
      start: 0, scale: 1, bounds: 0...0, dimension: 1_000, stiffness: 0.55,
      rest: 0, stripWidth: 1_000, stepSize: fullscreenStepTravel, steps: -1...0)
    // Swiping left (past the last column) never crosses a detent; swiping right crosses once at
    // half a fullscreen step (120 pts) and returns to 0 if pulled back.
    #expect([0, -500, 90, 130, 2_000, 80].map { pan.step(travel: $0) } == [0, 0, 0, -1, -1, 0])
    // A forward flick commits 1 step; a pull-back or tiny brush cancels.
    #expect(pan.fullscreenReleaseStep(travel: 60, velocity: 700) == -1)
    #expect(pan.fullscreenReleaseStep(travel: 60, velocity: -700) == 0)
    #expect(pan.fullscreenReleaseStep(travel: 20, velocity: 700) == 0)
    #expect(pan.fullscreenReleaseStep(travel: -60, velocity: -700) == 0)
  }

  @Test
  func `The fullscreen swipe HUD previews only reachable neighbors and arms at the commit threshold`() {
    let left = FullscreenSwipeTarget(direction: .left, label: "Ghostty")
    // Tiny jitter stays hidden.
    #expect(fullscreenSwipeHUDState(travel: 10, scale: 1, stepSize: scrollPanWorkspaceTravel,
      negative: left, positive: nil) == nil)
    // Swiping past an unreachable end stays hidden.
    #expect(fullscreenSwipeHUDState(travel: -250, scale: 1, stepSize: scrollPanWorkspaceTravel,
      negative: left, positive: nil) == nil)
    // The pill comes in and retracts with the fingers: next to nothing at the threshold, then no step a frame could show.
    let opacities = stride(from: 0.04, through: 0.5, by: 0.01).compactMap { step in
      fullscreenSwipeHUDState(travel: step * scrollPanWorkspaceTravel + 1e-9, scale: 1, stepSize: scrollPanWorkspaceTravel,
        negative: left, positive: nil).map { fullscreenSwipePillOpacity(progress: $0.progress) }
    }
    #expect(opacities.count == 47 && opacities[0] < 0.01 && opacities[46] > 0.85)
    #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $1 > $0 && $1 - $0 < 0.06 })
    // Midway toward left: visible, unarmed, proportional progress, no overpull.
    let halfway = fullscreenSwipeHUDState(travel: 93.75, scale: 1, stepSize: scrollPanWorkspaceTravel,
      negative: left, positive: nil)
    #expect(halfway?.target == left)
    #expect(halfway?.armed == false)
    #expect(abs((halfway?.progress ?? 0) - 0.5) < 0.001)
    #expect(halfway?.overpull == 0)
    // Past threshold: armed with full progress and positive elastic overpull.
    let armed = fullscreenSwipeHUDState(travel: 200, scale: 1, stepSize: scrollPanWorkspaceTravel,
      negative: left, positive: nil)
    #expect(armed?.target == left)
    #expect(armed?.armed == true)
    #expect(armed?.progress == 1)
    #expect((armed?.overpull ?? 0) > 0 && (armed?.overpull ?? 1) < 1)
  }

  @Test
  func `Fullscreen horizontal destination matches pinned-column navigation`() {
    let viewport = Rect(x: 0, y: 0, width: 1_000, height: 700)
    let settings = LayoutSettings(innerHorizontalGap: 0, outerRightGap: 0, outerLeftGap: 0)
    var columns = (1...4).map { Column(window: WindowID(rawValue: UInt64($0)), width: .fraction(0.5)) }
    columns[0].pin = .left
    // Strip scrolled past column 1 so column 2 is the first visible unpinned column.
    var workspace = Workspace(id: WorkspaceID(rawValue: "a"), columns: columns, focusedColumn: 0)
    workspace.scrollOffset = 1.0
    workspace.targetScrollOffset = 1.0
    #expect(fullscreenColumnDestination(.left, in: workspace, viewport: viewport, windows: [], settings: settings) == nil)
    #expect(fullscreenColumnDestination(.right, in: workspace, viewport: viewport, windows: [], settings: settings) == 2)
  }
}
