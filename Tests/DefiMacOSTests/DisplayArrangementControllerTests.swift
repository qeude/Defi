import CoreGraphics
import DefiCore
import DefiModel
import Foundation
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct DisplayArrangementControllerTests {
  let first = MonitorID(rawValue: 1)
  let second = MonitorID(rawValue: 2)
  private var sideBySide: [MonitorID: Rect] {
    [first: Rect(x: 0, y: 0, width: 1_000, height: 700), second: Rect(x: 1_000, y: 0, width: 1_000, height: 700)]
  }
  private var laptopExternal: [MonitorID: Rect] {
    [first: Rect(x: 0, y: 0, width: 1_512, height: 982), second: Rect(x: 1_512, y: 0, width: 1_920, height: 1_080)]
  }

  private func withStateURL(_ body: @MainActor (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "defi-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { DisplayArrangementController.flushPersistence(); try? FileManager.default.removeItem(at: directory) }
    try body(directory.appending(path: "arrangement.json"))
  }

  private func crossingEvent(at point: CGPoint, deltaX: Double = 5) throws -> CGEvent {
    let event = try #require(CGEvent(
      mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    event.setDoubleValueField(.mouseEventDeltaX, value: deltaX)
    return event
  }

  @Test
  func shutdownRestorationSurvivesExitAndReopeningReappliesIsolation() {
    let desk = sideBySide
    var current = desk, session = desk, scopes: [CGConfigureOption] = []
    @MainActor func controller() -> DisplayArrangementController {
      DisplayArrangementController(readFrames: { current }, applyFrames: { frames, scope in
        scopes.append(scope); current = frames
        if scope == .forSession { session = frames }
        return .success
      }, primaryDisplay: { first })
    }
    let initial = controller()
    #expect(initial.reconcile())
    let technical = current
    #expect(scopes == [.forAppOnly])
    #expect(initial.restore() == desk)
    current = session // WindowServer reverts app-scoped transactions on exit.
    #expect(current == desk)
    let reopened = controller()
    #expect(reopened.reconcile())
    #expect(current == technical)
    #expect(scopes == [.forAppOnly, .forSession, .forAppOnly])
    // Do not overwrite a newer user arrangement that has not been reconciled.
    current[second]?.x = 0
    current[second]?.y = -700
    let userArrangement = current
    #expect(reopened.restore() == userArrangement)
    #expect(scopes.count == 3)
  }

  @Test
  func `A push against a hidden Dock's edge waits for the Dock before crossing`() throws {
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_512, height: 982), second: Rect(x: -2_048, y: -340, width: 2_048, height: 1_152),
    ]
    let technical = isolatedDisplayArrangement(desk, primary: first)
    func router(_ edge: Direction?) -> DisplayPointerRouter {
      let router = DisplayPointerRouter(hiddenDockEdge: { edge }, warpPointer: { _ in .success })
      router.update(technical: technical, desk: desk)
      return router
    }
    let edge = CGPoint(x: 0, y: 491), hidden = router(.left)
    func push(_ deltaX: Double, at point: CGPoint = CGPoint(x: 0, y: 491)) throws -> Bool {
      try hidden.route(crossingEvent(at: point, deltaX: deltaX))
    }
    #expect(try !push(-60))
    // Leaving the edge starts the next push over.
    #expect(try !push(20, at: CGPoint(x: 20, y: 491)))
    #expect(try !push(-60))
    // Moving along the edge, over the Dock, does not.
    #expect(try !push(0))
    #expect(hidden.warpCount == 0)
    #expect(try push(-60))
    // The way back leaves through an edge without a Dock.
    let external = try #require(technical[second])
    let back = CGPoint(x: external.x + external.width - 1, y: external.y + 600)
    #expect(try push(5, at: back))
    // Only the part of a fast move that passes the edge counts.
    #expect(try !push(-100, at: CGPoint(x: -1, y: 491)))
    #expect(try !push(-90))
    #expect(try push(-10))
    // A push ends when the pointer is moved away, or routing stops, without a move back.
    #expect(try !push(-90))
    #expect(try !push(0, at: CGPoint(x: 700, y: 491)))
    #expect(try !push(-90))
    hidden.setActive(false)
    hidden.setActive(true)
    #expect(try !push(-90))
    hidden.invalidate()
    hidden.update(technical: technical, desk: desk)
    #expect(try !push(-90))
    // Nor does it survive leaving through the top corner, past every display.
    let corner = try crossingEvent(at: CGPoint(x: 20, y: -5), deltaX: 20)
    corner.setDoubleValueField(.mouseEventDeltaY, value: -10)
    #expect(!hidden.route(corner))
    #expect(try !push(-30, at: CGPoint(x: -10, y: 491)))
    // Without a hidden Dock on that edge, the first push crosses.
    for other in [nil, Direction.down] {
      #expect(try router(other).route(crossingEvent(at: edge, deltaX: -5)))
    }
  }

  @Test(arguments: [
    (Direction.right, Rect(x: 1_512, y: 0, width: 1_000, height: 982), CGPoint(x: 1_511, y: 491), CGPoint(x: 1_512, y: 491)),
    (.down, Rect(x: 0, y: 982, width: 1_512, height: 900), CGPoint(x: 700, y: 981), CGPoint(x: 700, y: 982)),
  ])
  func `A hidden Dock on another side holds its edge too`(
    side: Direction, neighbor: Rect, edge: CGPoint, past: CGPoint
  ) throws {
    let laptop = Rect(x: 0, y: 0, width: 1_512, height: 982)
    var apart = neighbor
    apart.x = 5_000
    apart.y = 5_000
    let warp = Mutex((result: CGError.success, attempts: 0))
    let router = DisplayPointerRouter(hiddenDockEdge: { side }, warpPointer: { _ in
      warp.withLock { $0.attempts += 1; return $0.result }
    })
    router.update(technical: [first: laptop, second: apart], desk: [first: laptop, second: neighbor])
    func push(_ delta: Double, at point: CGPoint) throws -> Bool {
      let event = try crossingEvent(at: point, deltaX: side == .right ? delta : 0)
      event.setDoubleValueField(.mouseEventDeltaY, value: side == .down ? delta : 0)
      return router.route(event)
    }
    #expect(try !push(100, at: past))
    #expect(try !push(98, at: edge))
    // A refused warp keeps the push for the next event.
    warp.withLock { $0.result = .failure }
    #expect(try !push(1, at: edge))
    #expect(warp.withLock { $0.attempts } == 1)
    warp.withLock { $0.result = .success }
    #expect(try push(1, at: edge))
    #expect(try !push(90, at: edge))
    #expect(try !push(0, at: CGPoint(x: 700, y: 491)))
    #expect(try !push(90, at: edge))
  }

  @Test
  func `The hidden Dock's edge follows the Dock's settings`() async throws {
    // A path keeps the scratch settings out of ~/Library/Preferences, where cfprefsd leaves an empty file.
    let directory = FileManager.default.temporaryDirectory.appending(path: "defi-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let domain = directory.appending(path: "dock").path
    // Another process writes, as the Dock and System Settings do.
    func defaults(_ arguments: String...) throws {
      let process = try Process.run(URL(filePath: "/usr/bin/defaults"), arguments: arguments)
      process.waitUntilExit()
      #expect(process.terminationStatus == 0)
    }
    let dock = DockSettings(domain: domain)
    func follows(_ edge: Direction?) async throws -> Bool {
      let deadline = ContinuousClock.now + .seconds(5)
      // real-time: cfprefsd reports another process's write when it likes.
      while dock.hiddenEdge != edge, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
      return dock.hiddenEdge == edge
    }
    #expect(dock.hiddenEdge == nil)
    try defaults("write", domain, "autohide", "-bool", "true")
    #expect(try await follows(.down))
    for (orientation, edge) in [("left", Direction.left), ("right", .right), ("bottom", .down)] {
      try defaults("write", domain, "orientation", orientation)
      #expect(try await follows(edge))
    }
    try defaults("write", domain, "autohide", "-bool", "false")
    #expect(try await follows(nil))
  }

  @Test
  func incompleteDisplayListDoesNotOverwriteSavedArrangement() throws {
    try withStateURL { stateURL in
      let desk = sideBySide
      var current = desk
      @MainActor func controller() -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
          primaryDisplay: { first }, stateURL: stateURL, sessionID: "session-a")
      }
      #expect(controller().reconcile())
      DisplayArrangementController.flushPersistence()
      let saved = try Data(contentsOf: stateURL)
      current = [second: desk[second]!]
      let pending = controller()
      #expect(!pending.reconcile() && pending.needsReconciliation)
      DisplayArrangementController.flushPersistence()
      try #expect(Data(contentsOf: stateURL) == saved)
    }
  }

  @Test
  func restartRetainsPointerCrossingsWhenMacOSKeepsTheTechnicalArrangement() throws {
    try withStateURL { stateURL in
      let desk = [first: Rect(x: -1_512, y: 50, width: 1_512, height: 982), second: Rect(x: 0, y: 0, width: 1_920, height: 1_080)]
      var current = desk
      @MainActor func controller(_ router: DisplayPointerRouter, sessionID: String = "session-a") -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
          primaryDisplay: { second }, pointerRouter: router, stateURL: stateURL, sessionID: sessionID)
      }
      let initial = controller(DisplayPointerRouter(warpPointer: { _ in .success }))
      #expect(initial.reconcile())
      current[second]?.width = 2_560
      current[second]?.height = 1_440
      initial.invalidate()
      _ = initial.reconcile()
      let retainedByMacOS = current
      initial.restore()
      // A system display-mode change can retain the technical origins at exit.
      current = retainedByMacOS
      let router = DisplayPointerRouter(warpPointer: { _ in .success })
      let restarted = controller(router)
      _ = restarted.reconcile()
      let laptop = try #require(current[first])
      let crossing = try crossingEvent(at: CGPoint(x: laptop.x + laptop.width - 1, y: laptop.y + 200))
      #expect(router.route(crossing))
      #expect(restarted.deskFrames == desk && crossing.location.x == 2)
      crossing.location.x = 0
      crossing.setDoubleValueField(.mouseEventDeltaX, value: -5)
      #expect(router.route(crossing) && abs(crossing.location.y - laptop.y - 200) < 0.001)
      // Another login must not reuse the saved map, even with identical geometry.
      let otherSession = controller(DisplayPointerRouter(warpPointer: { _ in .success }), sessionID: "session-b")
      _ = otherSession.reconcile()
      #expect(otherSession.deskFrames == retainedByMacOS)
      // A newer native arrangement also takes precedence within the same login.
      current[first]?.x = 0
      current[first]?.y = -982
      let rearranged = current
      let native = controller(DisplayPointerRouter(warpPointer: { _ in .success }), sessionID: "session-b")
      _ = native.reconcile()
      #expect(native.deskFrames == rearranged)
    }
  }

  @Test
  func invalidationSuspendsRoutingUntilGeometryIsReconciled() throws {
    var current = sideBySide
    let router = DisplayPointerRouter(warpPointer: { _ in .success })
    let controller = DisplayArrangementController(readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success }, primaryDisplay: { first }, pointerRouter: router)
    // The input monitor enables its pointer tap only while the router can route.
    let routing = Mutex<[Bool]>([])
    router.onRoutingChange { routes in routing.withLock { $0.append(routes) } }
    @MainActor func crossing() throws -> CGEvent { try crossingEvent(at: CGPoint(x: 999, y: 350)) }
    #expect(controller.reconcile())
    #expect(router.route(try crossing()))
    #expect(routing.withLock { $0 } == [false, true])
    router.invalidate()
    #expect(!router.route(try crossing())) // Navigation invalidates before main handles reconciliation.
    #expect(routing.withLock { $0 } == [false, true, false])
    controller.invalidate()
    #expect(!router.route(try crossing()))
    #expect(!controller.reconcile()) // Unchanged geometry must republish the map.
    #expect(router.route(try crossing()))
    router.setActive(false)
    #expect(routing.withLock { $0 } == [false, true, false, true, false])
    controller.invalidate()
    router.setActive(true)
    #expect(!router.route(try crossing()))
    let technical = current
    current = [:]
    try #expect(!controller.reconcile() && controller.needsReconciliation && !router.route(crossing()))
    current = technical
    try #expect(!controller.reconcile() && router.route(crossing()))
    router.setActive(false)
    controller.invalidate()
    _ = controller.reconcile()
    #expect(!router.route(try crossing()))
    current = [first: Rect(x: 0, y: 0, width: 1_000, height: 700), second: Rect(x: 0, y: -700, width: 1_000, height: 700)]
    controller.invalidate()
    router.setActive(true)
    try #expect(!router.route(crossing()) && !controller.reconcile() && !router.route(crossing())) // Vertical layout needs no warps.
  }

  @Test
  func successfulTransactionWithUnexpectedGeometryReportsMismatch() {
    let current = sideBySide
    let controller = DisplayArrangementController(readFrames: { current }, applyFrames: { _, _ in .success }, primaryDisplay: { first })
    #expect(!controller.reconcile() && controller.status == "observation-mismatch" && controller.restore() == current)
  }

  @Test
  func `A live vertical rearrangement keeps native geometry and pointer routing`() {
    var current = sideBySide, writes = 0
    let controller = DisplayArrangementController(readFrames: { current },
      applyFrames: { frames, _ in current = frames; writes += 1; return .success }, primaryDisplay: { first })
    #expect(controller.reconcile())
    let vertical = [first: Rect(x: 0, y: 0, width: 1_000, height: 700), second: Rect(x: 0, y: -700, width: 1_000, height: 700)]
    current = vertical
    controller.invalidate()
    #expect(!controller.reconcile() && current == vertical && controller.deskFrames == vertical && writes == 1)
    #expect(displayPointerDestination(x: 500, y: 0, deltaX: 0, deltaY: -10, technical: current, desk: controller.deskFrames) == nil)
    controller.restore()
    #expect(current == vertical && writes == 1)
  }

  @Test
  func `Changing primary display and resolution preserves desk directions`() throws {
    var current = sideBySide, primary = first
    let controller = DisplayArrangementController(readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success }, primaryDisplay: { primary })
    _ = controller.reconcile()
    let newAnchor = try #require(current[second])
    current = current.mapValues { Rect(x: $0.x - newAnchor.x, y: $0.y - newAnchor.y, width: $0.width, height: $0.height) }
    primary = second
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.deskFrames[first]?.x == -1_000 && controller.deskFrames[second]?.x == 0)
    current[second]?.width = 1_600
    controller.invalidate()
    _ = controller.reconcile()
    #expect(spatialMonitor(from: first, toward: .right, frames: controller.deskFrames) == second)
    #expect(current[second]?.width == 1_600 && current[second]?.x == 0 && current[second]?.y == 0)
  }

  @Test
  func `Reconciliation is diffed and reconnect retains the desk map before restoration`() {
    let original = sideBySide
    var current = original, writes = 0
    let controller = DisplayArrangementController(readFrames: { current },
      applyFrames: { frames, _ in current = frames; writes += 1; return .success }, primaryDisplay: { first })
    #expect(controller.reconcile() && current != original)
    controller.invalidate()
    #expect(!controller.reconcile() && writes == 1)
    current = [first: original[first]!]
    controller.invalidate()
    #expect(!controller.reconcile())
    current = isolatedDisplayArrangement(original, primary: first)
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.deskFrames == original)
    controller.restore()
    #expect(current == original)
  }

  @Test
  func partialDisplayFailureDoesNotReapplyAfterInvalidation() {
    let original = sideBySide
    var current = original, writes = 0
    let controller = DisplayArrangementController(readFrames: { current }, applyFrames: { requested, _ in
      writes += 1
      current = writes == 1 ? [first: original[first]!, second: Rect(x: 900, y: 0, width: 1_000, height: 700)] : requested
      return .failure
    }, primaryDisplay: { first })
    #expect(controller.reconcile() && writes == 2)
    for _ in 0..<5 { controller.invalidate(); #expect(!controller.reconcile()) }
    #expect(writes == 2 && current == original)
  }

  @Test
  func `Refused display transaction leaves native routing and does not retry every tick`() throws {
    let original = sideBySide, router = DisplayPointerRouter(warpPointer: { _ in .success })
    router.update(technical: isolatedDisplayArrangement(original, primary: first), desk: original)
    let point = CGPoint(x: 999, y: 350), crossing = try crossingEvent(at: point)
    #expect(router.route(crossing)) // Prove the old map would warp this crossing.
    crossing.location = point
    var writes = 0
    let controller = DisplayArrangementController(readFrames: { original },
      applyFrames: { _, _ in writes += 1; return .failure }, primaryDisplay: { first }, pointerRouter: router)
    #expect(!controller.reconcile() && controller.deskFrames == original && controller.status.hasPrefix("failed:"))
    #expect(!router.route(crossing) && crossing.location == point && router.warpCount == 1)
    #expect(!controller.reconcile() && writes == 1)
  }

  @Test
  func `A committed staircase never replaces the desk after a failed apply`() throws {
    try withStateURL { stateURL in
      let desk = [first: Rect(x: 0, y: 0, width: 2_560, height: 1_440), second: Rect(x: 2_560, y: 0, width: 1_512, height: 982)]
      let staircase = [first: Rect(x: 0, y: 0, width: 2_560, height: 1_440), second: Rect(x: 2_560, y: -982, width: 1_512, height: 982)]
      var current = desk, applies = false
      @MainActor func controller() -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in
          guard applies else { return .failure }; current = frames; return .success
        }, primaryDisplay: { first }, stateURL: stateURL, sessionID: "s")
      }
      let initial = controller()
      _ = initial.reconcile()
      #expect(initial.status.hasPrefix("failed:"))
      current = staircase // macOS commits the staircase to the session.
      initial.invalidate()
      _ = initial.reconcile()
      #expect(initial.deskFrames == desk)
      applies = true
      let restarted = controller()
      _ = restarted.reconcile()
      #expect(restarted.deskFrames == desk && restarted.status == "isolated" && restarted.restore() == desk)
    }
  }

  @Test
  func `A staircase without a desk record stays ambiguous until the user rearranges`() throws {
    try withStateURL { stateURL in
      var current = [first: Rect(x: 0, y: 0, width: 2_560, height: 1_440), second: Rect(x: 2_560, y: -982, width: 1_512, height: 982)]
      var writes = 0
      @MainActor func controller(_ router: DisplayPointerRouter) -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; writes += 1; return .success },
          primaryDisplay: { first }, pointerRouter: router, stateURL: stateURL, sessionID: "s")
      }
      @MainActor func crossing() throws -> CGEvent { try crossingEvent(at: CGPoint(x: 2_559, y: 400)) }
      let router = DisplayPointerRouter(warpPointer: { _ in .success })
      let fresh = controller(router)
      #expect(!fresh.reconcile() && fresh.status == "ambiguous" && fresh.deskFrames.isEmpty)
      try #expect(!router.route(crossing()) && fresh.restore() == current && writes == 0)
      let restarted = controller(DisplayPointerRouter(warpPointer: { _ in .success }))
      _ = restarted.reconcile()
      #expect(restarted.status == "ambiguous" && restarted.deskFrames.isEmpty) // The staircase was not saved as the desk.
      let rearranged = [first: Rect(x: 0, y: 0, width: 2_560, height: 1_440), second: Rect(x: 2_560, y: 200, width: 1_512, height: 982)]
      current = rearranged
      restarted.invalidate()
      #expect(restarted.reconcile() && restarted.status == "isolated" && restarted.deskFrames == rearranged && writes == 1)
      try #expect(restarted.pointerRouter.route(crossing()))
    }
  }

  @Test
  func `A corrupted desk record is never adopted for the staircase`() throws {
    try withStateURL { stateURL in
      var current = [first: Rect(x: 0, y: 0, width: 2_560, height: 1_440), second: Rect(x: 2_560, y: 0, width: 1_512, height: 982)]
      @MainActor func controller() -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
          primaryDisplay: { first }, stateURL: stateURL, sessionID: "s")
      }
      _ = controller().reconcile()
      DisplayArrangementController.flushPersistence()
      let saved = try String(contentsOf: stateURL, encoding: .utf8)
      try saved.replacingOccurrences(of: "1512", with: "0").write(to: stateURL, atomically: true, encoding: .utf8)
      let restarted = controller()
      _ = restarted.reconcile()
      #expect(restarted.status == "ambiguous" && restarted.deskFrames.isEmpty)
    }
  }

  @Test
  func `Only the Displays pane lifts the staircase, in any language`() {
    let names = displaysPaneNames()
    #expect(names.isSuperset(of: ["Displays", "Moniteurs", "ディスプレイ"]))
    #expect(displaysPaneIsShown(windowTitles: ["Moniteurs"], paneNames: names))
    #expect(!displaysPaneIsShown(windowTitles: ["General"], paneNames: names))
    #expect(!displaysPaneIsShown(windowTitles: [""], paneNames: names)) // No pane yet, while it launches.
    // Without names, every pane keeps showing the desk.
    #expect(displaysPaneNames(at: URL(fileURLWithPath: "/nonexistent")).isEmpty)
    #expect(displaysPaneIsShown(windowTitles: ["General"], paneNames: []))
  }

  @Test
  func `System Settings shows the desk, accepts a rearrangement, and the staircase returns after`() {
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_500, height: 900),
    ]
    var current = desk
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    #expect(controller.status == "isolated")
    #expect(controller.setSuspended(true))
    #expect(!controller.setSuspended(true))
    #expect(controller.reconcile())
    #expect(current == desk)
    #expect(controller.status == "suspended")
    #expect(!controller.reconcile()) // Pending was consumed: no write without a change.
    // The user moves the external display to the left while System Settings is open.
    let rearranged = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: -1_500, y: 0, width: 1_500, height: 900),
    ]
    current = rearranged
    controller.invalidate()
    #expect(!controller.reconcile())
    #expect(current == rearranged)
    #expect(controller.deskFrames == rearranged)
    #expect(controller.setSuspended(false))
    #expect(controller.reconcile())
    #expect(controller.status == "isolated")
    #expect(isDisplayStaircase(current, primary: first))
    #expect(controller.deskFrames == rearranged)
  }

  @Test
  func `System Settings shows the desk after a resolution change`() {
    var current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_500, height: 900),
    ]
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in
        for (id, frame) in frames { current[id]!.x = frame.x; current[id]!.y = frame.y }
        return .success
      },
      primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    current[second]!.width = 1_200 // The desk keeps the old width.
    current[second]!.height = 800
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.setSuspended(true))
    #expect(controller.reconcile())
    #expect(controller.status == "suspended")
    #expect(current[second] == Rect(x: 1_000, y: 0, width: 1_200, height: 800))

    // A wider main display chosen in the pane: macOS moves its neighbor along, and Defi leaves it there.
    let chosen = [
      first: Rect(x: 0, y: 0, width: 1_300, height: 900),
      second: Rect(x: 1_300, y: 0, width: 1_200, height: 800),
    ]
    current = chosen
    controller.invalidate()
    #expect(!controller.reconcile())
    #expect(current == chosen && controller.deskFrames == chosen)
    #expect(controller.setSuspended(false))
    #expect(controller.reconcile())
    #expect(isDisplayStaircase(current, primary: first) && controller.deskFrames == chosen)
  }

  @Test
  func `Each set of displays gets the arrangement macOS restores for it`() {
    let laptop = Rect(x: 0, y: 0, width: 1_512, height: 982)
    let homeRight = [first: laptop, second: Rect(x: 1_512, y: 0, width: 2_560, height: 1_440)]
    let officeLeft = [first: laptop, second: Rect(x: -1_920, y: 0, width: 1_920, height: 1_080)]
    var current = homeRight
    var panel = "home"
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first },
      displayIdentity: { $0 == self.first ? "laptop" : panel }
    )
    #expect(controller.reconcile())
    #expect(controller.deskFrames == homeRight)
    // Asleep while traveling: the office monitor wakes up with the home monitor's ID.
    panel = "office"
    current = officeLeft
    controller.invalidate()
    #expect(controller.reconcile())
    #expect(controller.deskFrames == officeLeft)
    #expect(controller.status == "isolated")
    // Unplugged, then back home: macOS restores its arrangement for that monitor.
    current = [first: laptop]
    controller.invalidate()
    _ = controller.reconcile()
    panel = "home"
    current = homeRight
    controller.invalidate()
    #expect(controller.reconcile())
    #expect(controller.deskFrames == homeRight)
    #expect(controller.restore() == homeRight)
  }

  @Test
  func `Identical panels sharing a hardware identity stay distinct`() {
    let third = MonitorID(rawValue: 3)
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_512, height: 982),
      second: Rect(x: 1_512, y: 0, width: 1_920, height: 1_080),
      third: Rect(x: 3_432, y: 0, width: 1_920, height: 1_080),
    ]
    var current = desk
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first },
      displayIdentity: { $0 == self.first ? "laptop" : "same-panel" }
    )
    #expect(controller.reconcile())
    #expect(controller.deskFrames == desk)
    #expect(controller.restore() == desk)
  }

  @Test
  func `A hardware identity missing during wake keeps the known desk`() {
    let desk = laptopExternal
    var current = desk, identity: String? = "office"
    func make() -> DisplayArrangementController {
      DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
        primaryDisplay: { first }, displayIdentity: { $0 == self.first ? "laptop" : identity })
    }
    let controller = make()
    #expect(controller.reconcile())
    identity = nil
    controller.invalidate()
    #expect(!controller.reconcile() && controller.status == "isolated" && controller.restore() == desk)
    // Started without the UUID, then it appears.
    current = desk; identity = nil
    let startedEarly = make()
    #expect(startedEarly.reconcile())
    identity = "office"
    startedEarly.invalidate()
    #expect(!startedEarly.reconcile() && startedEarly.status == "isolated" && startedEarly.restore() == desk)
  }

  @Test
  func `A restart without the hardware identity recovers the saved desk`() throws {
    try withStateURL { stateURL in
      let desk = laptopExternal
      var current = desk, identity: String? = "office"
      @MainActor func controller() -> DisplayArrangementController {
        DisplayArrangementController(readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
          primaryDisplay: { first }, displayIdentity: { $0 == self.first ? "laptop" : identity },
          stateURL: stateURL, sessionID: "s")
      }
      #expect(controller().reconcile())
      identity = nil // macOS kept the staircase; the UUID is not available yet.
      let restarted = controller()
      #expect(!restarted.reconcile() && restarted.status == "isolated" && restarted.deskFrames == desk)
    }
  }

  @Test
  func `A display lost during a failed apply is reconciled again when it returns`() {
    let desk = laptopExternal
    var current = desk
    let controller = DisplayArrangementController(readFrames: { current },
      applyFrames: { _, _ in current = [first: desk[first]!]; return .failure }, primaryDisplay: { first })
    _ = controller.reconcile()
    #expect(controller.status.hasPrefix("failed:"))
    current = isolatedDisplayArrangement(desk, primary: first)
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.deskFrames == desk)
  }

  @Test
  func `A reconnected set follows an arrangement changed while it was away`() {
    let laptop = Rect(x: 0, y: 0, width: 1_512, height: 982)
    let right = [first: laptop, second: Rect(x: 1_512, y: 0, width: 2_560, height: 1_440)]
    let left = [first: laptop, second: Rect(x: -2_560, y: 0, width: 2_560, height: 1_440)]
    var current = right
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    current = [first: laptop]
    controller.invalidate()
    _ = controller.reconcile()
    current = left // Arranged elsewhere, for example without Defi running.
    controller.invalidate()
    #expect(controller.reconcile())
    #expect(controller.deskFrames == left)
    // macOS may also restore Defi's own staircase: the remembered desk applies then.
    current = [first: laptop]
    controller.invalidate()
    _ = controller.reconcile()
    current = isolatedDisplayArrangement(left, primary: first)
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.deskFrames == left)
  }
}
