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

  @Test
  func shutdownRestorationSurvivesExitAndReopeningReappliesIsolation() {
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var current = desk
    var session = desk
    var scopes: [CGConfigureOption] = []
    func controller() -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current },
        applyFrames: { frames, scope in
          scopes.append(scope)
          current = frames
          if scope == .forSession { session = frames }
          return .success
        }, primaryDisplay: { first }
      )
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
  func incompleteDisplayListDoesNotOverwriteSavedArrangement() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var current = desk
    func controller() -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
        primaryDisplay: { first }, stateURL: stateURL, sessionID: "session-a"
      )
    }
    let initial = controller()
    #expect(initial.reconcile())
    DisplayArrangementController.flushPersistence()
    let saved = try Data(contentsOf: stateURL)
    current = [second: desk[second]!]
    let pending = controller()
    #expect(!pending.reconcile())
    #expect(pending.needsReconciliation)
    DisplayArrangementController.flushPersistence()
    #expect(try Data(contentsOf: stateURL) == saved)
  }

  @Test
  func restartRetainsPointerCrossingsWhenMacOSKeepsTheTechnicalArrangement() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    let desk = [
      first: Rect(x: -1_512, y: 50, width: 1_512, height: 982),
      second: Rect(x: 0, y: 0, width: 1_920, height: 1_080),
    ]
    var current = desk
    func controller(_ router: DisplayPointerRouter, sessionID: String = "session-a") -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
        primaryDisplay: { second }, pointerRouter: router,
        stateURL: stateURL, sessionID: sessionID
      )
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
    let crossing = try #require(CGEvent(
      mouseEventSource: nil, mouseType: .mouseMoved,
      mouseCursorPosition: CGPoint(x: laptop.x + laptop.width - 1, y: laptop.y + 200),
      mouseButton: .left
    ))
    crossing.setDoubleValueField(.mouseEventDeltaX, value: 5)
    #expect(router.route(crossing))
    #expect(restarted.deskFrames == desk)
    #expect(crossing.location.x == 2)
    crossing.location.x = 0
    crossing.setDoubleValueField(.mouseEventDeltaX, value: -5)
    #expect(router.route(crossing))
    #expect(abs(crossing.location.y - laptop.y - 200) < 0.001)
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

  @Test
  func invalidationSuspendsRoutingUntilGeometryIsReconciled() throws {
    var current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    let router = DisplayPointerRouter(warpPointer: { _ in .success })
    let controller = DisplayArrangementController(
      readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first }, pointerRouter: router
    )
    // The input monitor enables its pointer tap only while the router can route.
    let routing = Mutex<[Bool]>([])
    router.onRoutingChange { routes in routing.withLock { $0.append(routes) } }
    func crossing() throws -> CGEvent {
      let event = try #require(CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved,
        mouseCursorPosition: CGPoint(x: 999, y: 350), mouseButton: .left
      ))
      event.setDoubleValueField(.mouseEventDeltaX, value: 5)
      return event
    }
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
    #expect(!controller.reconcile())
    #expect(controller.needsReconciliation)
    #expect(!router.route(try crossing()))
    current = technical
    #expect(!controller.reconcile())
    #expect(router.route(try crossing()))
    router.setActive(false)
    controller.invalidate()
    _ = controller.reconcile()
    #expect(!router.route(try crossing()))
    current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 0, y: -700, width: 1_000, height: 700),
    ]
    controller.invalidate()
    router.setActive(true)
    #expect(!router.route(try crossing()))
    #expect(!controller.reconcile())
    #expect(!router.route(try crossing())) // Vertical layout needs no warps.
  }

  @Test
  func successfulTransactionWithUnexpectedGeometryReportsMismatch() {
    let current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    let controller = DisplayArrangementController(
      readFrames: { current }, applyFrames: { _, _ in .success },
      primaryDisplay: { first }
    )
    #expect(!controller.reconcile())
    #expect(controller.status == "observation-mismatch")
    #expect(controller.restore() == current)
  }

  @Test
  func `A live vertical rearrangement keeps native geometry and pointer routing`() {
    var current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var writes = 0
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; writes += 1; return .success },
      primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    let vertical = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 0, y: -700, width: 1_000, height: 700),
    ]
    current = vertical
    controller.invalidate()
    #expect(!controller.reconcile())
    #expect(current == vertical)
    #expect(controller.deskFrames == vertical)
    #expect(writes == 1)
    #expect(displayPointerDestination(
      x: 500, y: 0, deltaX: 0, deltaY: -10,
      technical: current, desk: controller.deskFrames
    ) == nil)
    controller.restore()
    #expect(current == vertical)
    #expect(writes == 1)
  }

  @Test
  func `Changing primary display and resolution preserves desk directions`() throws {
    var current = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var primary = first
    let controller = DisplayArrangementController(
      readFrames: { current }, applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { primary }
    )
    _ = controller.reconcile()
    let newAnchor = try #require(current[second])
    current = current.mapValues {
      Rect(x: $0.x - newAnchor.x, y: $0.y - newAnchor.y, width: $0.width, height: $0.height)
    }
    primary = second
    controller.invalidate()
    _ = controller.reconcile()
    #expect(controller.deskFrames[first]?.x == -1_000)
    #expect(controller.deskFrames[second]?.x == 0)
    current[second]?.width = 1_600
    controller.invalidate()
    _ = controller.reconcile()
    #expect(spatialMonitor(from: first, toward: .right, frames: controller.deskFrames) == second)
    #expect(current[second]?.width == 1_600)
    #expect(current[second]?.x == 0)
    #expect(current[second]?.y == 0)
  }

  @Test
  func `Reconciliation is diffed and reconnect retains the desk map before restoration`() {
    let original = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var current = original
    var writes = 0
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; writes += 1; return .success },
      primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    #expect(current != original)
    controller.invalidate()
    #expect(!controller.reconcile())
    #expect(writes == 1)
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
    let original = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    var current = original
    var writes = 0
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { requested, _ in
        writes += 1
        current = writes == 1
          ? [first: original[first]!, second: Rect(x: 900, y: 0, width: 1_000, height: 700)]
          : requested
        return .failure
      }, primaryDisplay: { first }
    )
    #expect(controller.reconcile())
    #expect(writes == 2)
    for _ in 0..<5 {
      controller.invalidate()
      #expect(!controller.reconcile())
    }
    #expect(writes == 2)
    #expect(current == original)
  }

  @Test
  func `Refused display transaction leaves native routing and does not retry every tick`() throws {
    let original = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    let router = DisplayPointerRouter(warpPointer: { _ in .success })
    router.update(technical: isolatedDisplayArrangement(original, primary: first), desk: original)
    let point = CGPoint(x: 999, y: 350)
    let crossing = try #require(CGEvent(
      mouseEventSource: nil, mouseType: .mouseMoved,
      mouseCursorPosition: point, mouseButton: .left
    ))
    crossing.setDoubleValueField(.mouseEventDeltaX, value: 5)
    #expect(router.route(crossing)) // Prove the old map would warp this crossing.
    crossing.location = point
    var writes = 0
    let controller = DisplayArrangementController(
      readFrames: { original }, applyFrames: { _, _ in writes += 1; return .failure },
      primaryDisplay: { first }, pointerRouter: router
    )
    #expect(!controller.reconcile())
    #expect(controller.deskFrames == original)
    #expect(controller.status.hasPrefix("failed:"))
    #expect(!router.route(crossing))
    #expect(crossing.location == point)
    #expect(router.warpCount == 1)
    #expect(!controller.reconcile())
    #expect(writes == 1)
  }

  @Test
  func `A committed staircase never replaces the desk after a failed apply`() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    let desk = [
      first: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      second: Rect(x: 2_560, y: 0, width: 1_512, height: 982),
    ]
    let staircase = [
      first: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      second: Rect(x: 2_560, y: -982, width: 1_512, height: 982),
    ]
    var current = desk
    var applies = false
    func controller() -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current },
        applyFrames: { frames, _ in
          guard applies else { return .failure }
          current = frames
          return .success
        }, primaryDisplay: { first }, stateURL: stateURL, sessionID: "s"
      )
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
    #expect(restarted.deskFrames == desk)
    #expect(restarted.status == "isolated")
    #expect(restarted.restore() == desk)
  }

  @Test
  func `A staircase without a desk record stays ambiguous until the user rearranges`() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    var current = [
      first: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      second: Rect(x: 2_560, y: -982, width: 1_512, height: 982),
    ]
    var writes = 0
    func controller(_ router: DisplayPointerRouter) -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current },
        applyFrames: { frames, _ in current = frames; writes += 1; return .success },
        primaryDisplay: { first }, pointerRouter: router, stateURL: stateURL, sessionID: "s"
      )
    }
    func crossing() throws -> CGEvent {
      let event = try #require(CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved,
        mouseCursorPosition: CGPoint(x: 2_559, y: 400), mouseButton: .left
      ))
      event.setDoubleValueField(.mouseEventDeltaX, value: 5)
      return event
    }
    let router = DisplayPointerRouter(warpPointer: { _ in .success })
    let fresh = controller(router)
    #expect(!fresh.reconcile())
    #expect(fresh.status == "ambiguous")
    #expect(fresh.deskFrames.isEmpty)
    #expect(!router.route(try crossing()))
    #expect(fresh.restore() == current)
    #expect(writes == 0)
    let restarted = controller(DisplayPointerRouter(warpPointer: { _ in .success }))
    _ = restarted.reconcile()
    #expect(restarted.status == "ambiguous") // The staircase was not saved as the desk.
    #expect(restarted.deskFrames.isEmpty)
    let rearranged = [
      first: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      second: Rect(x: 2_560, y: 200, width: 1_512, height: 982),
    ]
    current = rearranged
    restarted.invalidate()
    #expect(restarted.reconcile())
    #expect(restarted.status == "isolated")
    #expect(restarted.deskFrames == rearranged)
    #expect(writes == 1)
    #expect(restarted.pointerRouter.route(try crossing()))
  }

  @Test
  func `A corrupted desk record is never adopted for the staircase`() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    var current = [
      first: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      second: Rect(x: 2_560, y: 0, width: 1_512, height: 982),
    ]
    func controller() -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current },
        applyFrames: { frames, _ in current = frames; return .success },
        primaryDisplay: { first }, stateURL: stateURL, sessionID: "s"
      )
    }
    _ = controller().reconcile()
    DisplayArrangementController.flushPersistence()
    let saved = try String(contentsOf: stateURL, encoding: .utf8)
    try saved.replacingOccurrences(of: "1512", with: "0").write(to: stateURL, atomically: true, encoding: .utf8)
    let restarted = controller()
    _ = restarted.reconcile()
    #expect(restarted.status == "ambiguous")
    #expect(restarted.deskFrames.isEmpty)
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
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_512, height: 982),
      second: Rect(x: 1_512, y: 0, width: 1_920, height: 1_080),
    ]
    var current = desk
    var identity: String? = "office"
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first },
      displayIdentity: { $0 == self.first ? "laptop" : identity }
    )
    #expect(controller.reconcile())
    identity = nil
    controller.invalidate()
    #expect(!controller.reconcile())
    #expect(controller.status == "isolated")
    #expect(controller.restore() == desk)
    // Started without the UUID, then it appears.
    current = desk
    identity = nil
    let startedEarly = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { frames, _ in current = frames; return .success },
      primaryDisplay: { first },
      displayIdentity: { $0 == self.first ? "laptop" : identity }
    )
    #expect(startedEarly.reconcile())
    identity = "office"
    startedEarly.invalidate()
    #expect(!startedEarly.reconcile())
    #expect(startedEarly.status == "isolated")
    #expect(startedEarly.restore() == desk)
  }

  @Test
  func `A restart without the hardware identity recovers the saved desk`() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      DisplayArrangementController.flushPersistence()
      try? FileManager.default.removeItem(at: directory)
    }
    let stateURL = directory.appending(path: "arrangement.json")
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_512, height: 982),
      second: Rect(x: 1_512, y: 0, width: 1_920, height: 1_080),
    ]
    var current = desk
    var identity: String? = "office"
    func controller() -> DisplayArrangementController {
      DisplayArrangementController(
        readFrames: { current },
        applyFrames: { frames, _ in current = frames; return .success },
        primaryDisplay: { first },
        displayIdentity: { $0 == self.first ? "laptop" : identity },
        stateURL: stateURL, sessionID: "s"
      )
    }
    #expect(controller().reconcile())
    identity = nil // macOS kept the staircase; the UUID is not available yet.
    let restarted = controller()
    #expect(!restarted.reconcile())
    #expect(restarted.status == "isolated")
    #expect(restarted.deskFrames == desk)
  }

  @Test
  func `A display lost during a failed apply is reconciled again when it returns`() {
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_512, height: 982),
      second: Rect(x: 1_512, y: 0, width: 1_920, height: 1_080),
    ]
    var current = desk
    let controller = DisplayArrangementController(
      readFrames: { current },
      applyFrames: { _, _ in current = [first: desk[first]!]; return .failure },
      primaryDisplay: { first }
    )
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
