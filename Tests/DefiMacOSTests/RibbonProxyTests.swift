import CoreGraphics
import DefiConfig
import DefiCore
import QuartzCore
import Synchronization
import DefiModel
import Metal
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct RibbonProxyTests {
  @Test
  func `A floating window whose target is in view arrives with the vertical switch`() {
    let viewport = Rect(x: 0, y: 0, width: 1000, height: 800)
    let target = Rect(x: 700, y: 40, width: 200, height: 300)
    let parked = Rect(x: 999, y: 40, width: 200, height: 300)
    let arriving = windowProxyMotion(ribbonTargets: [:], otherTargets: [WindowID(rawValue: 1): target],
      previousLogical: [:], observed: [WindowID(rawValue: 1): target], verticalShift: 800, viewport: viewport)
    #expect(arriving.first?.to == target)
    #expect(arriving.first?.from == Rect(x: 700, y: -760, width: 200, height: 300))
    let leaving = windowProxyMotion(ribbonTargets: [:], otherTargets: [WindowID(rawValue: 1): parked],
      previousLogical: [:], observed: [WindowID(rawValue: 1): target], verticalShift: -800, viewport: viewport)
    #expect(leaving.first?.from == target)
    #expect(leaving.first?.to == Rect(x: 700, y: -760, width: 200, height: 300))
  }

  @Test func `A window sent to another workspace leaves toward it, not to its parking slot`() {
    let sent = WindowID(rawValue: 1), next = WindowID(rawValue: 2)
    func column(_ x: Double) -> Rect { Rect(x: x, y: 40, width: 500, height: 700) }
    let parked = Rect(x: 999, y: 40, width: 500, height: 700)
    let plan = windowProxyMotion(ribbonTargets: [next: column(0)], otherTargets: [sent: parked],
      previousLogical: [sent: column(0), next: column(500)], observed: [sent: column(0), next: column(500)],
      sent: [sent: 800])
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[sent]?.from == column(0) && byID[sent]?.to == Rect(x: 0, y: 840, width: 500, height: 700))
    #expect(byID[next]?.from == column(500) && byID[next]?.to == column(0))
  }

  @Test func `A released swipe moves a parked window with the stack, not to its parking slot`() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let parked = CGRect(x: 999, y: 100, width: 400, height: 600)
    #expect(ribbonProxySettlesWithStack(parked, parked, in: bounds))
    // In view at rest, or moving: the layout's own motion.
    let shown = CGRect(x: 100, y: 100, width: 400, height: 600)
    #expect(!ribbonProxySettlesWithStack(shown, shown, in: bounds))
    #expect(!ribbonProxySettlesWithStack(shown, parked, in: bounds))
  }

  @Test func `A swipe draws a column its app has not moved yet at its own place, not over the next one`() {
    let viewport = Rect(x: 0, y: 40, width: 1000, height: 800)
    func column(_ x: Double) -> Rect { Rect(x: x, y: 40, width: 950, height: 800) }
    func atNative(_ native: Rect, _ logical: Rect?, swiping: Bool = true) -> Bool {
      windowProxyStartsAtNative(native, logical: logical, viewport: viewport, swiping: swiping)
    }
    // The last swipe sent it right, but it still sits in the middle of the display.
    #expect(!atNative(column(25), column(985)))
    // In place, or a few points off as its app rounds.
    #expect(atNative(column(25), column(25)))
    #expect(atNative(column(29), column(25)))
    // Floating: it has no ribbon place.
    #expect(atNative(column(300), nil))
    // A dragged window stays under the pointer.
    #expect(atNative(column(300), column(25), swiping: false))
  }

  @Test func overviewZoomHoldsCapturesApartFromRibbonMotion() {
    let store = RibbonProxyStore(), display: CGDirectDisplayID = 3
    store.setOverviewZooming(true, MonitorID(rawValue: 3))
    store.setMoving(true, display)
    store.setMoving(false, display)
    #expect(store.isMoving, "A ribbon landing must not release the Overview's zoom")
    store.setOverviewZooming(false, MonitorID(rawValue: 3))
    #expect(!store.isMoving)
  }

  @Test func theOverviewOpensOnceWindowReadsEndAndLetsNoneStart() {
    let store = RibbonProxyStore(), monitor = MonitorID(rawValue: 3)
    let ended = Mutex(false), reading = DispatchSemaphore(value: 0), opening = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = store.readUnlessOverviewOpens { () -> Bool? in
        reading.signal()
        opening.wait()
        ended.withLock { $0 = true }
        return true
      }
    }
    reading.wait()
    opening.signal()
    store.setOverviewZooming(true, monitor)
    #expect(ended.withLock { $0 }, "The Overview was shown over a read under way")
    #expect(store.readUnlessOverviewOpens { true } == nil)
    store.setOverviewZooming(false, monitor)
    #expect(store.readUnlessOverviewOpens { true } == true)
    // One that opens between two pictures of a read lets no more start, and the read gives nothing.
    for opens in [false, true] {
      let asked = Mutex<[CGWindowID]>([])
      let made = picturesUnlessOverviewOpens({ _, _, window, _ in asked.withLock { $0.append(window) }; return nil }, store: store) { capture in
        for window: CGWindowID in 1...3 {
          _ = capture(.null, [], window, [])
          if opens { store.setOverviewZooming(true, monitor) }
        }
        return true
      }
      #expect(made == (opens ? nil : true))
      #expect(asked.withLock { $0 } == (opens ? [1] : [1, 2, 3]))
    }
    store.setOverviewZooming(false, monitor)
  }

  @Test func untilStillWakesOnTheLandingNotBefore() async {
    let store = RibbonProxyStore(), display: CGDirectDisplayID = 3
    await store.untilStill()
    store.setMoving(true, display)
    store.setOverviewZooming(true, MonitorID(rawValue: 3))
    let woke = Mutex(false)
    let waiter = Task { await store.untilStill(); woke.withLock { $0 = true } }
    store.setMoving(false, display)
    await Task.yield()
    #expect(!woke.withLock { $0 }, "The Overview zoom still moves")
    store.setOverviewZooming(false, MonitorID(rawValue: 3))
    await waiter.value
    #expect(woke.withLock { $0 })
  }

  @Test func aWindowThatLeftTheScreenLongAgoStaysOutOfMotionsUntilItReturns() {
    let store = RibbonProxyStore(), late = WindowID(rawValue: 1), closing = WindowID(rawValue: 2)
    store.noteLeft(late, at: 10, managed: [late, closing])
    // A second event for the same window does not restart its clock.
    store.noteLeft(late, at: 10.1, managed: [late, closing])
    store.noteLeft(closing, at: 10.1, managed: [late, closing])
    #expect(store.leftWindowIDs(now: 10.12) == [late])
    #expect(store.leftWindowIDs(after: 0, now: 10.12) == [late, closing])
    store.noteReturned(late)
    #expect(store.leftWindowIDs(now: 11) == [closing])
    store.noteLeft(late, at: 12, managed: [late])
    #expect(store.leftWindowIDs(now: 13) == [late])
  }

  enum OverlayStart: CaseIterable { case layout, hold, gesture }

  @Test(arguments: OverlayStart.allCases) @NavigationActor
  func noOverlayDrawsAWindowThatLeftTheScreen(_ start: OverlayStart) throws {
    let stage = try OverlayStage(display: 7670 + UInt32(OverlayStart.allCases.firstIndex(of: start)!))
    defer { stage.presenter.cancel() }
    stage.store.noteLeft(stage.leaving.id, at: ProcessInfo.processInfo.systemUptime - 1, managed: [stage.leaving.id])
    #expect(stage.begin(holds: start == .hold, held: start == .gesture))
    #expect(stage.drawn == [stage.staying.to.x])
  }

  @Test @NavigationActor func aGestureOrAHoldLeavesOutAWindowThatJustLeft() throws {
    let stage = try OverlayStage(display: 7680)
    defer { stage.presenter.cancel() }
    stage.store.noteLeft(stage.leaving.id, at: ProcessInfo.processInfo.systemUptime, managed: [stage.leaving.id])
    #expect(stage.begin(held: true))
    #expect(stage.drawn == [stage.staying.to.x])
    stage.presenter.cancel()
    // An app that quits at once: its window still leaves with the motion. Ahead of the clock, so a slow
    // machine cannot use up the grace.
    stage.store.noteReturned(stage.leaving.id)
    stage.store.noteLeft(stage.leaving.id, at: ProcessInfo.processInfo.systemUptime + 60, managed: [stage.leaving.id])
    #expect(stage.begin())
    #expect(stage.drawn.count == 2)
  }

  @Test @NavigationActor func aWindowThatLeavesDuringAMotionFadesOutOfTheNextOne() throws {
    let stage = try OverlayStage(display: 7681)
    defer { stage.presenter.cancel() }
    #expect(stage.begin())
    let layer = try #require(stage.cards.first { $0.frame.minX == stage.leaving.to.x - stage.area.x })
    stage.store.noteLeft(stage.leaving.id, at: ProcessInfo.processInfo.systemUptime - 1, managed: [stage.leaving.id])
    #expect(stage.begin())
    #expect(layer.opacity == 0)
    // It shows again: a card of its own, not the one fading out.
    stage.store.noteReturned(stage.leaving.id)
    #expect(stage.begin())
    #expect(stage.cards.filter { $0.opacity == 1 }.count == 2)
  }

  /// A swipe given up, or a second layout during a switch: the plan has no height left to travel, the card does.
  @Test @NavigationActor func aPinSettlingBackWithItsWorkspaceIsNotCoveredWhileItSlides() throws {
    let stage = try OverlayStage(display: 7682)
    defer { stage.presenter.cancel() }
    func pinned(from y: Double) -> RibbonProxyWindow {
      let to = stage.staying.to, from = Rect(x: to.x, y: y, width: to.width, height: to.height)
      return RibbonProxyWindow(id: stage.staying.id, appID: "", processID: 0, from: from, to: to, pinned: true)
    }
    var covers: Int { (stage.root.sublayers ?? []).filter { $0.zPosition == 110_000 }.count }
    #expect(stage.begin([pinned(from: stage.staying.to.y)]))
    #expect(covers == 1)
    stage.presenter.cancel()
    #expect(stage.begin([pinned(from: stage.staying.to.y - 200)]))
    #expect(covers == 0)
    // Plain layers draw no frame in between: where the slide has got to is set by hand.
    try #require(stage.cards.first).position.y -= 150
    #expect(stage.begin([pinned(from: stage.staying.to.y)]))
    #expect(covers == 0)
  }

  /// A presenter over plain layers, on a display of its own far from the real ones.
  @NavigationActor private struct OverlayStage {
    let store = RibbonProxyStore(), presenter: RibbonProxyPresenter, root = CALayer(), area: Rect
    let staying: RibbonProxyWindow, leaving: RibbonProxyWindow

    init(display: CGDirectDisplayID) throws {
      let area = Rect(x: Double(display) * 1_000, y: 90_000, width: 400, height: 200)
      func window(_ id: UInt64, _ x: Double) -> RibbonProxyWindow {
        let frame = Rect(x: area.x + x, y: area.y + 10, width: 150, height: 150)
        return RibbonProxyWindow(id: WindowID(rawValue: UInt64(display) * 10 + id), appID: "", processID: 0, from: frame, to: frame)
      }
      self.area = area
      staying = window(1, 10); leaving = window(2, 200)
      let screen = RibbonProxyScreen(displayID: display, frame: area, visibleFrame: area, scale: 1, refreshRate: 60)
      // Any other test that sets its screens drops the backgrounds of the shared store.
      store.pictures = WindowCaptureStore()
      store.update(screens: [screen], authorized: true)
      let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      store.pictures.setBackground(try #require(context.makeImage()), for: display)
      // Not empty, or the presenter reads the real screen.
      store.onScreen = [RibbonProxyOnScreenWindow(id: staying.id, processID: 0, layer: 0, frame: staying.to)]
      presenter = RibbonProxyPresenter(display: display, store: store)
      root.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
      presenter.adopt(RibbonProxyLayers(root: root, backdrop: CALayer(), backing: CALayer(), warmth: CALayer(),
        area: screen.overlayArea))
    }

    func begin(_ windows: [RibbonProxyWindow]? = nil, holds: Bool = false, held: Bool = false) -> Bool {
      defer { if held { CATransaction.commit() } }
      return presenter.begin(windows: windows ?? [staying, leaving], viewport: area, generation: 1, nativeTargets: [:],
        duration: 0.3, selectedWindowID: staying.id, holds: holds, managedWindowIDs: [staying.id, leaving.id], held: held)
    }
    var cards: [CALayer] { (root.sublayers ?? []).filter { $0.sublayers?.contains { $0.name == "content" } == true } }
    var drawn: [Double] { cards.map { Double($0.frame.minX) + area.x }.sorted() }
  }

  @Test func theEndOfTheLastMotionIsReportedOnce() {
    let store = RibbonProxyStore(), display: CGDirectDisplayID = 3, monitor = MonitorID(rawValue: 3)
    let ends = Mutex(0)
    store.onStill = { ends.withLock { $0 += 1 } }
    store.setMoving(false, display)
    #expect(ends.withLock { $0 } == 0, "Nothing moved")
    store.setMoving(true, display)
    store.setOverviewMoving(true, monitor)
    store.setMoving(false, display)
    #expect(ends.withLock { $0 } == 0, "The Overview still moves")
    store.setOverviewMoving(false, monitor)
    #expect(ends.withLock { $0 } == 1)
    store.setOverviewZooming(true, monitor)
    store.setOverviewZooming(false, monitor)
    #expect(ends.withLock { $0 } == 2)
    store.setMoving(true, display)
    store.update(screens: [], authorized: true)
    #expect(ends.withLock { $0 } == 3, "A display that leaves ends its motion")
  }

  @Test func aCenteredFloatingWindowLeavesATilePierced() {
    let tile = CGRect(x: 0, y: 0, width: 800, height: 800), floating = CGRect(x: 60, y: 60, width: 680, height: 680)
    let holes = ribbonProxyHoles(in: tile)
    #expect(holes.contains { !floating.contains($0) })
    #expect(holes.allSatisfy { tile.contains($0) })
    // A sliver too.
    let sliver = CGRect(x: 10, y: 0, width: 8, height: 800)
    #expect(ribbonProxyHoles(in: sliver).allSatisfy { sliver.contains($0) })
  }

  @Test func landingWaitsForEveryVisibleTarget() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2)
    let targets = [a: Rect(x: 10, y: 40, width: 800, height: 900),
      b: Rect(x: 830, y: 40, width: 600, height: 900)]
    var native = [a: Rect(x: 11, y: 41, width: 800, height: 900),
      b: Rect(x: 900, y: 40, width: 600, height: 900)]
    #expect(!ribbonProxyLanded(native: native, targets: targets))
    native[b] = Rect(x: 832, y: 40, width: 600, height: 900)
    #expect(ribbonProxyLanded(native: native, targets: targets))
    #expect(ribbonProxyLanded(native: [:], targets: [:]))
    // A window closed mid-motion is gone from the WindowServer: nothing holds the landing.
    #expect(ribbonProxyLanded(native: [a: native[a]!], targets: targets))
    // A terminal snapped 4 px lower on its cell grid has still landed.
    #expect(ribbonProxyLanded(native: [a: Rect(x: 10, y: 44, width: 800, height: 896)],
      targets: [a: targets[a]!]))
    #expect(!ribbonProxyLanded(native: [a: Rect(x: 14, y: 40, width: 800, height: 900)],
      targets: [a: targets[a]!]))
    // An app clamping to its minimum width (e.g. Safari at 504 pt when asked for 492 pt)
    // is positioned once its width actually moved from its start size; a slow app still at
    // its pre-resize size keeps waiting so it does not land early and pop.
    #expect(!ribbonProxyLanded(native: [a: Rect(x: 10, y: 40, width: 812, height: 900)],
      targets: [a: targets[a]!]))
    #expect(ribbonProxyPositioned(native: [a: Rect(x: 10, y: 40, width: 812, height: 900)],
      targets: [a: targets[a]!], starts: [a: Rect(x: 10, y: 40, width: 1000, height: 900)]))
    #expect(!ribbonProxyPositioned(native: [a: Rect(x: 10, y: 40, width: 600, height: 900)],
      targets: [a: targets[a]!], starts: [a: Rect(x: 10, y: 40, width: 600, height: 900)]))
    #expect(!ribbonProxyPositioned(native: [a: Rect(x: 24, y: 40, width: 812, height: 900)],
      targets: [a: targets[a]!]))
  }

  @Test func landingDoesNotWaitForAWindowAnchoredInASliver() {
    let finder = WindowID(rawValue: 1), xcode = WindowID(rawValue: 2)
    let display = Rect(x: 0, y: 0, width: 2560, height: 1440)
    // An offscreen column's anchor shows one point; macOS keeps Xcode 20 pt higher.
    let targets = [finder: Rect(x: 1702, y: 34, width: 740, height: 1359),
      xcode: Rect(x: -1269, y: 1365, width: 1270, height: 1359)]
    let awaited = ribbonProxyLandingTargets(targets, area: display)
    #expect(awaited == [finder: Rect(x: 1702, y: 34, width: 740, height: 1359)])
    #expect(ribbonProxyLanded(native: [finder: Rect(x: 1702, y: 34, width: 740, height: 1359),
      xcode: Rect(x: -1269, y: 1345, width: 1270, height: 1359)], targets: awaited))
  }

  @Test func aWindowMovingToASliverAnchorMustLeaveBeforeTheOverlayLifts() {
    let display = Rect(x: 0, y: 0, width: 2560, height: 1440)
    let visible = Rect(x: 400, y: 34, width: 1270, height: 1359)
    #expect(ribbonProxyLeaves(from: visible, to: Rect(x: -1269, y: 1365, width: 1270, height: 1359), area: display))
    #expect(!ribbonProxyLeaves(from: visible, to: Rect(x: 1000, y: 34, width: 1270, height: 1359), area: display))
  }

  @Test func landingStartsWhenTheRibbonVisiblyStops() {
    // A column step stops visibly about 0.21 s in, a tiny nudge sooner, never past settling;
    // a longer travel waits for its overshoot of two points or more to come back.
    #expect(abs(ribbonProxyVisualStop(travel: 1_300) - 0.21) < 0.02)
    #expect(abs(ribbonProxyVisualStop(travel: 1_440) - 0.275) < 0.02)
    #expect(ribbonProxyVisualStop(travel: 2) == 0.12)
    #expect(ribbonProxyVisualStop(travel: 1_000_000) == ribbonProxySpringDuration)
    // A retarget launched against its travel lands only once its overshoot comes back.
    let reversed = AnimationConfig(stiffness: 800, dampingRatio: 0.9)
    let stop = ribbonProxyVisualStop(travel: 100, velocity: -100)
    #expect(stride(from: stop, to: ribbonProxySpringDuration, by: 0.001)
      .allSatisfy { abs(reversed.remaining(after: $0, velocity: -100)) * 100 < 2.1 })
    #expect(stop > ribbonProxyVisualStop(travel: 100))
  }

  @Test func resizedWindowInvalidatesItsPicture() {
    let frame = Rect(x: 0, y: 0, width: 800, height: 600)
    #expect(ribbonProxyPictureMatches(captured: CGSize(width: 801, height: 599), native: frame))
    #expect(!ribbonProxyPictureMatches(captured: CGSize(width: 700, height: 600), native: frame))
  }

  @Test func aHeldScreenShowsOnlySharpPicturesAtTheWindowsSize() {
    let frame = Rect(x: 0, y: 0, width: 800, height: 600), size = CGSize(width: 800, height: 600)
    #expect(ribbonProxyPictureShowsWindow(captured: size, reduced: false, native: frame))
    // A browser left a minute at rest: its blurred stand-in would flash.
    #expect(!ribbonProxyPictureShowsWindow(captured: size, reduced: true, native: frame))
    #expect(!ribbonProxyPictureShowsWindow(captured: CGSize(width: 700, height: 600), reduced: false,
      native: frame))
  }

  @Test func capturesOrderByRibbonDistanceFromTheViewport() {
    let viewport = Rect(x: 0, y: 0, width: 1000, height: 800)
    #expect(ribbonProxyDistance(Rect(x: 900, y: 0, width: 400, height: 800), viewport) == 0)
    #expect(ribbonProxyDistance(Rect(x: 1200, y: 0, width: 400, height: 800), viewport) == 200)
    #expect(ribbonProxyDistance(Rect(x: -700, y: 0, width: 400, height: 800), viewport) == 300)
    // A parked sliver and a window of the workspace below are not in view.
    #expect(ribbonProxyDistance(Rect(x: 999, y: 0, width: 400, height: 800), viewport) == 100_000)
    #expect(ribbonProxyDistance(Rect(x: 0, y: 900, width: 400, height: 800), viewport) == 100_000)
    // The next column touching the edge stays a neighbour.
    #expect(ribbonProxyDistance(Rect(x: 1000, y: 0, width: 400, height: 800), viewport) == 1)
  }

  @Test func onlyTheDisplayALayoutMovesPresentsWithSeveralDisplays() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2), c = WindowID(rawValue: 3)
    let left = WindowProxyMonitor(viewport: Rect(x: 0, y: 0, width: 1000, height: 800), windowIDs: [a, b])
    let frame = Rect(x: 0, y: 0, width: 500, height: 800)
    let moved = Rect(x: -400, y: 0, width: 500, height: 800)
    func moves(_ monitor: WindowProxyMonitor, displays: Int = 2, targets: [WindowID: Rect],
      previous: [WindowID: Rect], opened: Set<WindowID> = [], dropped: WindowID? = nil, isLifecycle: Bool = false) -> Bool {
      windowProxyDisplayMoves(monitor, displayCount: displays, ribbonTargets: targets,
        previousRibbonFrames: previous, opened: opened, dropped: dropped, isLifecycle: isLifecycle)
    }
    #expect(!moves(left, targets: [a: frame], previous: [a: frame, c: frame]))
    #expect(moves(left, displays: 1, targets: [a: frame], previous: [a: frame]))
    // A floating window opening over a still ribbon needs no overlay, on any display count.
    #expect(!moves(left, displays: 1, targets: [a: frame], previous: [a: frame], opened: [b]))
    #expect(moves(left, displays: 1, targets: [a: moved], previous: [a: frame], opened: [b]))
    // Nor does one closing over it, unlike a column closing.
    #expect(!moves(left, displays: 1, targets: [a: frame], previous: [a: frame], isLifecycle: true))
    #expect(moves(left, displays: 1, targets: [a: frame], previous: [a: frame, c: frame], isLifecycle: true))
    // Tiled: it enters the ribbon, so the layout does move.
    #expect(moves(left, displays: 1, targets: [a: frame, b: frame], previous: [a: frame], opened: [b]))
    #expect(moves(left, targets: [a: moved], previous: [a: frame]))
    #expect(moves(left, targets: [a: frame, b: frame], previous: [a: frame]))
    // A window leaving the ribbon (closed, sent away) reflows the display.
    #expect(moves(left, targets: [a: frame], previous: [a: frame, b: frame]))
    #expect(!moves(left, targets: [a: frame], previous: [a: frame], opened: [b]))
    #expect(!moves(left, targets: [a: frame], previous: [a: frame], opened: [c], dropped: c))
    #expect(moves(left, targets: [a: frame], previous: [a: frame], dropped: a))
    // A window this layout skips (a focus change pending elsewhere) stays where it is.
    #expect(!windowProxyDisplayMoves(left, displayCount: 2, ribbonTargets: [:],
      previousRibbonFrames: [a: frame], opened: [], dropped: nil, skipped: [a]))
    var switched = left
    switched.workspaceShift = -800
    #expect(moves(switched, targets: [:], previous: [:]))
  }

  @Test func `An app rule that floats a new window keeps the screen from waiting for its column`() {
    let rules = [Rule(appID: "com.chat", window: .forceFloating),
      Rule(appID: "com.chat", titleRegex: "^Chat$", window: .forceTiled),
      Rule(appID: "com.browser", title: "Picture", window: .forceFloating)]
    func floats(_ appID: String, _ title: String) -> Bool {
      newWindowFloatsByRule(title: title, appID: appID, rules: rules, displays: [])
    }
    #expect(floats("com.chat", "Image") && floats("com.chat", "") && floats("com.browser", "Picture"))
    #expect(!floats("com.chat", "Chat") && !floats("com.browser", "") && !floats("com.other", "Image"))
  }

  @Test func aSkippedRibbonMoveIsDeferredToTheLayoutThatWritesIt() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2), c = WindowID(rawValue: 3)
    let slot = Rect(x: 0, y: 40, width: 500, height: 800)
    let next = Rect(x: 400, y: 40, width: 500, height: 800)
    let frames = [a: next, b: next, c: slot].map { FrameAssignment(windowID: $0.key, frame: $0.value) }
    // Only a skipped window whose place changed waits: written or unmoved ones do not.
    #expect(windowProxyDeferredMoves(frames, previous: [a: slot, b: slot, c: slot], skipped: [a, c]) == [a])
    #expect(windowProxyDeferredMoves(frames, previous: [:], skipped: [a]).isEmpty)
  }

  @Test func `A tab sent behind the shown one stays under it, and a parked tab stays parked`() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2), c = WindowID(rawValue: 3)
    let shown = Rect(x: 16, y: 40, width: 484, height: 800)
    let indicators = tabIndicators([
      Column(windows: [a, b, c], focusedWindow: 1, width: .fraction(0.5), display: .tabbed),
    ])
    // a was on screen before this layout, c already parked.
    #expect(windowProxyTuckedTabs(indicators, ribbonTargets: [b: shown],
      previousRibbonFrames: [a: Rect(x: 0, y: 40, width: 500, height: 400)]) == [a: shown])
    // The shown tab out of this layout: nothing to stay under.
    #expect(windowProxyTuckedTabs(indicators, ribbonTargets: [:], previousRibbonFrames: [a: shown]).isEmpty)
  }

  @Test func aLayoutLimitedToOneDisplayLeavesTheOtherStillOnTheNextFullLayout() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2)
    let slot = Rect(x: 0, y: 40, width: 500, height: 800)
    let next = Rect(x: -400, y: 40, width: 500, height: 800)
    let side = Rect(x: 2564, y: -932, width: 488, height: 915)
    let external = WindowProxyMonitor(viewport: Rect(x: 0, y: 0, width: 2560, height: 1440), windowIDs: [a])
    let builtIn = WindowProxyMonitor(viewport: Rect(x: 2560, y: -949, width: 1512, height: 949),
      windowIDs: [b], laidOut: false)
    let history = windowProxyRibbonHistory([FrameAssignment(windowID: a, frame: next)],
      previous: [a: slot, b: side], monitors: [external, builtIn])
    #expect(history == [a: next, b: side])
    let laidOut = WindowProxyMonitor(viewport: builtIn.viewport, windowIDs: [b])
    #expect(!windowProxyDisplayMoves(laidOut, displayCount: 2, ribbonTargets: [a: next, b: side],
      previousRibbonFrames: history, opened: [], dropped: nil))
    // Laid out without ribbon frames (an emptied workspace), its windows have left.
    #expect(windowProxyRibbonHistory([FrameAssignment(windowID: a, frame: next)],
      previous: [a: slot, b: side], monitors: [external, laidOut]) == [a: next])
  }

  @Test func `A floating window a command resizes travels from where it is`() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2), parked = WindowID(rawValue: 3)
    let viewport = Rect(x: 0, y: 25, width: 1_440, height: 875)
    let from = Rect(x: 440, y: 42, width: 560, height: 700), to = Rect(x: 360, y: 42, width: 720, height: 700)
    let column = Rect(x: 0, y: 40, width: 700, height: 800), sliver = Rect(x: 1_439, y: 42, width: 560, height: 700)
    let observed = [a: from, b: column, parked: sliver]
    let targets = [a: to, b: column, parked: to]
    let moved = windowProxyMovedFloats(targets, floating: [a, parked], observed: observed,
      previousRibbon: [b: column], viewport: viewport)
    // One coming back from parking is no resize.
    #expect(moved == [a])
    let plan = windowProxyMotion(ribbonTargets: [b: column], otherTargets: [a: to], previousLogical: [b: column],
      observed: observed, movedFloats: moved, viewport: viewport).first { $0.id == a }
    #expect(plan?.from == from && plan?.to == to)
    // Its display moves even when its strip holds still or is empty.
    let monitor = WindowProxyMonitor(viewport: viewport, windowIDs: [a, b])
    #expect(windowProxyDisplayMoves(monitor, displayCount: 2, ribbonTargets: [:], previousRibbonFrames: [:],
      opened: [], dropped: nil, movedFloats: moved))
  }

  @Test func `Pinning a column already at its edge still shows, leaning towards the edge`() {
    let a = WindowID(rawValue: 1)
    let viewport = Rect(x: 0, y: 25, width: 1_440, height: 875)
    let left = Rect(x: 0, y: 40, width: 400, height: 800), right = Rect(x: 1_040, y: 40, width: 400, height: 800)
    let monitor = WindowProxyMonitor(viewport: viewport, windowIDs: [a])
    #expect(windowProxyDisplayMoves(monitor, displayCount: 2, ribbonTargets: [a: left], previousRibbonFrames: [a: left],
      opened: [], dropped: nil, docked: [a]))
    #expect(windowProxyDockingLean(pinned: true, from: left, to: left, viewport: viewport) == -10)
    #expect(windowProxyDockingLean(pinned: true, right: true, from: right, to: right, viewport: viewport) == 10)
    #expect(windowProxyDockingLean(pinned: false, from: left, to: left, viewport: viewport) == 10)
    #expect(windowProxyDockingLean(pinned: true, from: right, to: left, viewport: viewport) == 0)
  }

  @Test func `The strip stays out of the gaps around a still pinned column`() {
    let area = Rect(x: 100, y: 25, width: 1_440, height: 875)
    func window(_ id: UInt64, x: Double, from: Double? = nil, pinned: Bool = true, right: Bool = false) -> RibbonProxyWindow {
      RibbonProxyWindow(id: WindowID(rawValue: id), appID: "", processID: 1,
        from: Rect(x: from ?? x, y: 33, width: 400, height: 800), to: Rect(x: x, y: 33, width: 400, height: 800),
        pinned: pinned, pinnedRight: right)
    }
    let radii = [WindowID(rawValue: 1): 10.0, WindowID(rawValue: 2): 10]
    let left = window(1, x: 108), right = window(2, x: 1_132, right: true), strip = window(3, x: 516, pinned: false)
    #expect(ribbonProxyPinCovers([left, strip, right], area: area, cornerRadii: radii) == [0...398, 1_042...1_440])
    #expect(ribbonProxyPinCovers([strip], area: area, cornerRadii: radii).isEmpty)
    let narrowed = RibbonProxyWindow(id: right.id, appID: "", processID: 1, from: right.to,
      to: Rect(x: 1_232, y: 33, width: 300, height: 800), pinned: true, pinnedRight: true)
    #expect(ribbonProxyPinCovers([narrowed], area: area, cornerRadii: radii) == [1_142...1_440])
    // A workspace's column pinned beside the display's: the strip stops at the inner one.
    #expect(ribbonProxyPinCovers([left, window(4, x: 516)], area: area, cornerRadii: radii.merging([WindowID(rawValue: 4): 10]) { $1 })
      == [0...806])
    // Beside a wide display's one it stands past the middle, still on the left.
    #expect(ribbonProxyPinCovers([left, window(4, x: 916)], area: area, cornerRadii: radii.merging([WindowID(rawValue: 4): 10]) { $1 })
      == [0...1_206])
    // On its way to its edge, it covers nothing it has not reached.
    #expect(ribbonProxyPinCovers([window(1, x: 108, from: 516)], area: area, cornerRadii: radii).isEmpty)
  }

  @Test func `Strip windows sliding under their workspace's pinned column stop at its inner edge`() {
    func window(_ id: UInt64, x: Double, y: Double = 33, width: Double = 400, height: Double = 800, pinned: Bool = false) -> RibbonProxyWindow {
      RibbonProxyWindow(id: WindowID(rawValue: id), appID: "", processID: 1,
        from: Rect(x: x, y: y, width: width, height: height), to: Rect(x: x, y: y - 900, width: width, height: height),
        pinned: pinned)
    }
    let pin = window(1, x: 308, width: 300, pinned: true)
    let clips = ribbonProxyPinClips(
      [pin, window(2, x: 416), window(3, x: 150), window(4, x: 616), window(5, x: 416, y: 933),
        // The bottom of a stack above, nearer the pin's top than half a screen.
        window(8, x: 416, y: -330, height: 260)],
      under: [pin.id], cornerRadii: [pin.id: 10])
    let layer = CALayer()
    layer.frame = CGRect(x: 416, y: 33, width: 400, height: 800)
    layer.crop(to: 182...450)
    #expect(layer.frame == CGRect(x: 598, y: -67, width: 268, height: 1_000) && layer.drawnFrame == CGRect(x: 416, y: 33, width: 400, height: 800))
    layer.uncrop()
    #expect(layer.frame == CGRect(x: 416, y: 33, width: 400, height: 800) && !layer.masksToBounds)
    // Resized by the mouse, the display's pin takes the workspace's one with it, not the other way round.
    let display = window(6, x: 8, width: 300, pinned: true)
    #expect(ribbonProxyPinFollows(pin, resized: display) && !ribbonProxyPinFollows(display, resized: pin))
    var wide = window(7, x: 1_100, width: 300, pinned: true)
    #expect(ribbonProxyPinFollows(wide, resized: display))
    wide.pinnedRight = true
    #expect(!ribbonProxyPinFollows(wide, resized: display))
    // Partly under, wholly under; the next column and the workspace sliding in keep their width.
    #expect(clips == [WindowID(rawValue: 2): 598..<866, WindowID(rawValue: 3): 598..<598])
  }

  @Test func enteringWindowTravelsWithTheSharedNavigationMotion() {
    let a = WindowID(rawValue: 1), b = WindowID(rawValue: 2)
    let plan = windowProxyMotion(
      ribbonTargets: [a: Rect(x: -800, y: 40, width: 1000, height: 900),
        b: Rect(x: 220, y: 40, width: 1000, height: 900)],
      otherTargets: [:],
      previousLogical: [a: Rect(x: 200, y: 40, width: 1000, height: 900)],
      // Native clamping made the visible window 20 px taller and lower.
      observed: [a: Rect(x: 200, y: 50, width: 1000, height: 920),
        b: Rect(x: 2559, y: 50, width: 1000, height: 920)])
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[a]?.from == Rect(x: 200, y: 50, width: 1000, height: 920))
    #expect(byID[a]?.to == Rect(x: -800, y: 50, width: 1000, height: 920))
    // Parked natively at the edge, it enters 1000 px further right than its target.
    #expect(byID[b]?.from == Rect(x: 1220, y: 40, width: 1000, height: 920))
    #expect(byID[b]?.to == Rect(x: 220, y: 40, width: 1000, height: 920))
  }

  @Test func openedColumnRidesTheScrollOfItsLeftNeighbour() {
    let left = WindowID(rawValue: 1), opened = WindowID(rawValue: 2), right = WindowID(rawValue: 3)
    func column(_ x: Double) -> Rect { Rect(x: x, y: 37, width: 744, height: 895) }
    // Opened after the focused column: the ribbon scrolls 744 pt left, the right column
    // also moves aside by the new column's width.
    let plan = windowProxyMotion(
      ribbonTargets: [left: column(18), opened: column(762), right: column(1506)],
      otherTargets: [:],
      previousLogical: [left: column(762), right: column(1506)],
      observed: [left: column(762), opened: Rect(x: 120, y: 350, width: 640, height: 472), right: column(1506)])
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[opened]?.from == column(1506))
    #expect(byID[opened]?.to == column(762))
  }

  @Test func `A window entering without a left neighbour rides the same motion on every launch`() {
    func column(_ x: Double) -> Rect { Rect(x: x, y: 40, width: 100, height: 800) }
    let entering = WindowID(rawValue: 100), known = (1...20).map { WindowID(rawValue: $0) }
    let previous = Dictionary(uniqueKeysWithValues: known.map { ($0, column(Double($0.rawValue) * 200)) })
    // Each neighbour moves by its own number of points.
    var targets = Dictionary(uniqueKeysWithValues: known.map { ($0, column(Double($0.rawValue) * 201)) })
    targets[entering] = column(0)
    let plan = windowProxyMotion(ribbonTargets: targets, otherTargets: [:], previousLogical: previous,
      observed: previous.merging([entering: column(2_559)]) { $1 })
    #expect(plan.first { $0.id == entering }?.from == column(-1))
  }

  // Tags and parents read from macOS 27.3 as each window showed.
  @Test(arguments: [
    (0x300_0001_0048_2001, 0, true),  // a window
    (0x300_0001_0008_2401, 0, true),  // a window without a title bar (Electron)
    (0x1_0048_2001, 0, false),  // a fixed-size settings window
    (0x1_0048_6001, 0, false),  // a panel
    (0x1_0008_2001, 0, false),  // a splash screen, an open panel
    (0x1_400c_2081, 118_166, false),  // a child window, a popover
    (0x84_0401_000c_2000, 0, false),  // the surface of a fullscreen zoom
  ] as [(UInt64, UInt32, Bool)])
  func onlyAWindowTheRibbonOpensHoldsTheScreen(tags: UInt64, parentID: UInt32, holds: Bool) {
    let frame = Rect(x: 606, y: 412, width: 688, height: 524)
    #expect(shownWindowOpensColumn(layer: 0, frame: frame, alpha: 1, traits: (tags, parentID)) == holds)
    #expect(!shownWindowOpensColumn(layer: 3, frame: frame, alpha: 1, traits: (tags, parentID)))
    #expect(!shownWindowOpensColumn(layer: 0, frame: frame, alpha: 1, traits: nil))
  }

  // Tags read from macOS 27.3 between when an app makes a window and when it shows.
  @Test(arguments: [
    (0x1_0000_0000, 0, false, .made),
    (0x1_0000_0000, 118_166, false, .other),
    (0x300_0001_0048_0001, 0, false, .likely),  // a window, before it is ordered in
    (0x300_0001_0048_2001, 0, false, .likely),  // the same, ordered in
    (0x300_0001_0048_0001, 0, true, .other),  // a new tab, over its group's window
    (0x1_0048_6001, 0, false, .other),  // a panel
    (0x84_0401_000c_2000, 0, false, .other),  // the surface of a fullscreen zoom
  ] as [(UInt64, UInt32, Bool, ComingWindow)])
  func aWindowNotDrawnYetTellsWhatItIs(tags: UInt64, parentID: UInt32, sized: Bool, expected: ComingWindow) {
    let frame = Rect(x: 120, y: 160, width: sized ? 640 : 0, height: sized ? 440 : 0)
    #expect(ComingWindow(layer: 0, frame: frame, traits: (tags, parentID)) == expected)
    #expect(ComingWindow(layer: 3, frame: frame, traits: (tags, parentID)) == .other)
    #expect(ComingWindow(layer: 0, frame: frame, traits: nil) == .other)
  }

  @Test func aNewWindowIsFollowedUntilItShowsEndsOrIsLate() {
    func window(_ number: CGWindowID, _ coming: ComingWindow, sized: Bool = false, shows: Bool = false) -> NewestWindow {
      NewestWindow(number: number, coming: coming, hasNoSizeYet: !sized, showsAsColumn: shows)
    }
    func follow(_ reads: [[NewestWindow]], number: CGWindowID? = nil, launching: Bool = false, endsAt: Double = .infinity)
      -> (shows: Bool, said: [ComingWindow], next: [CGWindowID?], lasted: Double) {
      var time = 0.0, left = reads[...], said: [ComingWindow] = [], next: [CGWindowID?] = []
      let shows = windowShowsAsColumn(number, opening: 0, launching: launching, hasEnded: { time >= endsAt }, read: { _ in
        left.count > 1 ? left.removeFirst() : left.first!
      }, report: { said.append($1); next.append($2) }, now: { time }, pause: { _ in time += 0.01 })
      return (shows, said, next, time)
    }
    let made = window(7, .made), likely = window(7, .likely, sized: true)
    let shown = window(7, .other, sized: true, shows: true), panel = window(7, .other, sized: true)

    let opened = follow([[], [made], [made], [likely], [shown]])
    #expect(opened.shows && opened.said == [.made, .likely])
    #expect(follow([[made], [panel]]).said == [.made, .other])
    let stuck = follow([[made]])
    #expect(!stuck.shows && stuck.said == [.made] && (0.12..<0.14).contains(stuck.lasted))
    let ended = follow([[made]], endsAt: 0.03)
    #expect(!ended.shows && ended.lasted < 0.05)
    // Windows shown before have a size: nothing is being made, and the wait is shorter.
    let others = follow([[window(3, .likely, sized: true), window(4, .other, sized: true, shows: true)]])
    #expect(!others.shows && others.said.isEmpty && others.lasted < 0.06)
    #expect(follow([[likely], [shown]], number: 7).shows)

    // An app being launched takes longer, and AppKit makes a helper next to its window: the hold passes on.
    let launch = follow(Array(repeating: [], count: 30) + [[window(6, .made), made], [window(6, .other), likely], [shown]],
      launching: true)
    #expect(launch.shows && launch.said == [.made, .made, .other, .likely] && launch.next[2] == 7)
    #expect((0.9..<1.1).contains(follow([[]], launching: true).lasted))
    // Font Book: menu bar windows first, then its own, shown 0.5 s after it is made.
    let menuBar = window(1, .other)
    let slow = follow([[menuBar]] + Array(repeating: [menuBar, made], count: 55) + [[shown]], launching: true)
    #expect(slow.shows && slow.said == [.other, .made])
    // An app that hands over to its running copy closes its window unshown: nothing is left to hold for.
    let closed = follow([[menuBar, window(6, .made), made], [menuBar, window(6, .made)], []], launching: true)
    #expect(closed.said == [.other, .made, .made, .other, .other] && closed.next[3] == 6 && closed.next[4] == nil)
    // An app that keeps making windows it never shows is not followed for ever.
    let endless = follow((1...600).map { [window(CGWindowID($0), .made)] }, launching: true)
    #expect(!endless.shows && (1.9..<2.1).contains(endless.lasted))
  }

  @Test func aWindowAccessibilityAnnouncedStillHoldsTheScreenWhenItShows() {
    let announcedFirst: CGWindowID = 4_000_001, shownFirst: CGWindowID = 4_000_002
    #expect(!windowOpenedBefore(announcedFirst, processID: 1))
    #expect(!windowOpenedBefore(announcedFirst, processID: 1, shown: true))
    #expect(windowOpenedBefore(announcedFirst, processID: 1, shown: true))
    #expect(!windowOpenedBefore(shownFirst, processID: 1, shown: true))
    #expect(windowOpenedBefore(shownFirst, processID: 1))
  }

  @Test func aBubbleShownAgainAndAgainOutlivesTheWindowsForgotten() {
    var opened = OpenedWindowNumbers()
    _ = opened.note(1, processID: 1, shown: true)
    for number in 2...CGWindowID(5 * OpenedWindowNumbers.limit) {
      _ = opened.note(number, processID: 1, shown: true)
      guard number.isMultiple(of: 100) else { continue }
      let known = opened.note(1, processID: 1, shown: true)
      #expect(known)
    }
    #expect(opened.count <= OpenedWindowNumbers.limit)
    opened.forget(1)
    #expect(opened.count == 0)
  }

  @Test func openedWindowLandsAtItsSlotHeightNotItsSpawnHeight() {
    let previous = WindowID(rawValue: 1), opened = WindowID(rawValue: 2)
    func column(_ x: Double) -> Rect { Rect(x: x, y: 37, width: 744, height: 895) }
    // Opened just inside the window before it, as Ghostty does: 12 pt shorter.
    let plan = windowProxyMotion(
      ribbonTargets: [previous: column(18), opened: column(762)],
      otherTargets: [:],
      previousLogical: [previous: column(762)],
      observed: [previous: column(762), opened: Rect(x: 768, y: 43, width: 732, height: 883)],
      opened: [opened])
    #expect(Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })[opened]?.to == column(762))
  }

    @Test func anotherWorkspacesParkedWindowStaysPutWhenTheRibbonMoves() {
    let a = WindowID(rawValue: 1), parked = WindowID(rawValue: 2)
    let corner = Rect(x: 1511, y: 907, width: 746, height: 898)
    let plan = windowProxyMotion(
      ribbonTargets: [a: Rect(x: 304, y: 40, width: 1000, height: 900)],
      otherTargets: [parked: corner],
      previousLogical: [a: Rect(x: 4, y: 40, width: 1000, height: 900)],
      observed: [a: Rect(x: 4, y: 40, width: 1000, height: 900), parked: corner])
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[parked]?.from == corner)
    #expect(byID[parked]?.to == corner)
  }

  @Test func learnedAppPlacementPutsThePictureExactlyOnTheWindow() {
    let a = WindowID(rawValue: 1)
    let target = Rect(x: 220, y: 40, width: 1000, height: 900)
    // Last landing at this size, the app sat 4 pt lower and 6 pt shorter on its cell grid.
    let settle = RibbonProxySettle(target: target, native: Rect(x: 220, y: 44, width: 1000, height: 894))
    #expect(RibbonProxySettle(target: target, native: target) == nil)
    let plan = windowProxyMotion(ribbonTargets: [a: target], otherTargets: [:],
      previousLogical: [a: Rect(x: 1220, y: 40, width: 1000, height: 900)],
      observed: [a: Rect(x: 1220, y: 44, width: 1000, height: 894)], settled: [a: settle!])
    #expect(plan.first?.from == Rect(x: 1220, y: 44, width: 1000, height: 894))
    #expect(plan.first?.to == Rect(x: 220, y: 44, width: 1000, height: 894))
    // Another size: the learned offset no longer applies to the target.
    let wider = windowProxyMotion(ribbonTargets: [a: Rect(x: 220, y: 40, width: 1200, height: 900)],
      otherTargets: [:], previousLogical: [a: target], observed: [a: target], settled: [a: settle!])
    #expect(wider.first?.to == Rect(x: 220, y: 40, width: 1200, height: 900))
  }

  @Test func verticalSwitchInferredFromLeavingWindowsMovesThemTogether() {
    let leaving = WindowID(rawValue: 1), arriving = WindowID(rawValue: 2)
    let plan = windowProxyMotion(
      ribbonTargets: [arriving: Rect(x: 10, y: 40, width: 800, height: 900)],
      otherTargets: [leaving: Rect(x: 10, y: -1400, width: 800, height: 900)],
      previousLogical: [leaving: Rect(x: 10, y: 40, width: 800, height: 900)],
      observed: [leaving: Rect(x: 10, y: 40, width: 800, height: 900),
        arriving: Rect(x: 2559, y: 40, width: 800, height: 900)])
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[leaving]?.to.y == -1400)
    #expect(byID[arriving]?.from.y == 1480)
    #expect(byID[arriving]?.to.y == 40)
  }

  @Test func springRateIsTheSlopeOfTheRemainingTravel() {
    for ratio in [0.5, 0.9, 1] {
      for launch in [0.0, 20, -40] {
        let spring = AnimationConfig(stiffness: 800, dampingRatio: ratio)
        #expect(spring.remaining(after: 0, velocity: launch) == 1)
        #expect(abs(spring.rate(after: 0, velocity: launch) - launch) < 1e-9)
        for t in stride(from: 0.01, to: 0.5, by: 0.03) {
          let slope = (spring.remaining(after: t - 1e-6, velocity: launch)
            - spring.remaining(after: t + 1e-6, velocity: launch)) / 2e-6
          #expect(abs(slope - spring.rate(after: t, velocity: launch)) < 1e-3)
        }
      }
    }
    // The default barely overshoots: under two points on a 1,300-point column step.
    let overshoot = stride(from: 0, to: 0.6, by: 0.001).map { -AnimationConfig().remaining(after: $0) }.max()!
    #expect(overshoot > 0 && overshoot * 1_300 < 2)
  }

  @Test func retargetKeepsTheSpringVelocity() {
    let from = CGPoint(x: 0, y: 0), to = CGPoint(x: 1000, y: 0)
    #expect(ribbonProxySpringVelocity(from: from, to: to, elapsed: 0) == .zero)
    let moving = ribbonProxySpringVelocity(from: from, to: to, elapsed: 0.05)
    #expect(moving.x > 5_000 && moving.y == 0)
    #expect(ribbonProxySpringVelocity(from: from, to: to, elapsed: 0.6).x < 50)
  }

  @Test func windowEnteringMidFlightStartsBesideItsDrawnNeighbour() {
    func column(_ x: Double) -> CGRect { CGRect(x: x, y: 40, width: 744, height: 900) }
    // The left neighbour is drawn 95 pt behind its planned start, moving left.
    let left: RibbonProxyDrawn = (column(18), column(113), CGPoint(x: -3_000, y: 0), .zero, false)
    let far: RibbonProxyDrawn = (column(-1_500), column(-1_480), CGPoint(x: -100, y: 0), .zero, false)
    let above: RibbonProxyDrawn = (CGRect(x: 780, y: -900, width: 744, height: 900),
      CGRect(x: 790, y: -900, width: 744, height: 900), .zero, .zero, false)
    let entering = ribbonProxyEnteringStart(column(774), to: column(18), beside: [far, above, left])
    #expect(entering?.from == column(869))
    #expect(entering?.velocity == CGPoint(x: -3_000, y: 0))
    #expect(ribbonProxyEnteringStart(column(774), to: column(18), beside: [above]) == nil)
    // Parked on another workspace, it stays put: riding a neighbour would fly it across the screen.
    #expect(ribbonProxyEnteringStart(column(774), to: column(774), beside: [far, above, left]) == nil)
  }

  @Test func fullWidthColumnSwapIsTheNeighbourCrossingBeneathIt() {
    let area = Rect(x: 0, y: 0, width: 2560, height: 1440)
    let column = Rect(x: 16, y: 40, width: 2528, height: 1384)
    let left = Rect(x: -2528, y: 40, width: 2528, height: 1384)
    let right = Rect(x: 2560, y: 40, width: 2528, height: 1384)
    func swap(_ selected: (Rect, Rect), _ neighbour: (Rect, Rect)) -> CGFloat? {
      ribbonColumnSwap(selected: WindowID(rawValue: 1), windows: [
        RibbonProxyWindow(id: WindowID(rawValue: 1), appID: "a", processID: 1, from: selected.0, to: selected.1),
        RibbonProxyWindow(id: WindowID(rawValue: 2), appID: "b", processID: 2, from: neighbour.0, to: neighbour.1),
      ], area: area)?.direction
    }
    // Moved left, the column stays put while its left neighbour ends on its right.
    #expect(swap((column, column), (left, right)) == -1)
    #expect(swap((column, column), (right, left)) == 1)
    // A narrower column, or one moving itself, already shows the move.
    let narrow = Rect(x: 680, y: 40, width: 1200, height: 1384)
    #expect(swap((narrow, narrow), (left, right)) == nil)
    #expect(swap((column, Rect(x: 40, y: 40, width: 2528, height: 1384)), (left, right)) == nil)
    // A neighbour staying on one side, or leaving with a workspace switch, swapped nothing.
    #expect(swap((column, column), (left, left)) == nil)
    #expect(swap((column, column), (left, Rect(x: 2560, y: -1400, width: 2528, height: 1384))) == nil)
  }

  @Test func macOSActivatedSwitchSlidesLeavingWindowsOffVertically() {
    let leaving = WindowID(rawValue: 1), arriving = WindowID(rawValue: 2)
    let plan = windowProxyMotion(
      ribbonTargets: [arriving: Rect(x: 10, y: 40, width: 800, height: 900)],
      // Natively the leaving window parks on the right edge.
      otherTargets: [leaving: Rect(x: 2559, y: 40, width: 800, height: 900)],
      previousLogical: [leaving: Rect(x: 10, y: 40, width: 800, height: 900)],
      observed: [leaving: Rect(x: 10, y: 40, width: 800, height: 900),
        arriving: Rect(x: 2559, y: 40, width: 800, height: 900)],
      verticalShift: 1440)
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[leaving]?.to == Rect(x: 10, y: 1480, width: 800, height: 900))
    #expect(byID[arriving]?.from == Rect(x: 10, y: -1400, width: 800, height: 900))
    #expect(byID[arriving]?.to == Rect(x: 10, y: 40, width: 800, height: 900))
  }

  @Test func leavingWindowWithoutRibbonHistorySlidesVerticallyIntoAnEmptyWorkspace() {
    let leaving = WindowID(rawValue: 1)
    let plan = windowProxyMotion(
      ribbonTargets: [:],
      // Natively it parks off the left edge; the overlay must still slide it with the switch.
      otherTargets: [leaving: Rect(x: -745, y: 40, width: 746, height: 898)],
      previousLogical: [:],
      observed: [leaving: Rect(x: 4, y: 40, width: 746, height: 898)],
      verticalShift: -982)
    #expect(plan.first?.from == Rect(x: 4, y: 40, width: 746, height: 898))
    #expect(plan.first?.to == Rect(x: 4, y: -942, width: 746, height: 898))
  }

  @Test func parkedEdgeStripDoesNotCountAsOnScreen() {
    let bounds = CGRect(x: 0, y: 0, width: 1512, height: 940)
    #expect(!ribbonProxyShows(CGRect(x: 1511, y: 43, width: 1496, height: 898), in: bounds))
    for sliver in [CGRect(x: 1511, y: -850, width: 1496, height: 898), CGRect(x: -1495, y: 43, width: 1496, height: 898)] {
      let clear = ribbonProxyClearOfEdge(sliver, in: bounds)
      #expect(clear.insetBy(dx: -40, dy: 0).intersection(bounds).isEmpty && clear.minY == sliver.minY)
    }
    #expect(ribbonProxyClearOfEdge(CGRect(x: 1215, y: 47, width: 489, height: 898), in: bounds).minX == 1215)
    #expect(!ribbonProxyShows(CGRect(x: 8, y: -935, width: 1496, height: 898), in: bounds))
    #expect(ribbonProxyShows(CGRect(x: 8, y: -888, width: 1496, height: 898), in: bounds))
    #expect(ribbonProxyShows(CGRect(x: 1215, y: 47, width: 489, height: 898), in: bounds))
  }

  @Test func overlayLayersUseABottomLeftOrigin() {
    let area = Rect(x: 0, y: 34, width: 2560, height: 1368)
    // A window just under the menu bar sits at the top of the overlay.
    #expect(ribbonProxyLocal(Rect(x: 4, y: 34, width: 1000, height: 1360), in: area)
      == CGRect(x: 4, y: 8, width: 1000, height: 1360))
    // Moving the pointer down lowers its overlay y.
    #expect(ribbonProxyLocal(CGPoint(x: 10, y: 100), in: area).y
      > ribbonProxyLocal(CGPoint(x: 10, y: 400), in: area).y)
  }

  @Test func stackingStartsFromNativeClampedHeightWithoutJumping() {
    let stacked = WindowID(rawValue: 1)
    // A terminal snapped 4 pt lower and 10 pt shorter on its cell grid before stacking.
    let plan = windowProxyMotion(
      ribbonTargets: [stacked: Rect(x: 10, y: 720, width: 800, height: 674)],
      otherTargets: [:],
      previousLogical: [stacked: Rect(x: 10, y: 34, width: 800, height: 1360)],
      observed: [stacked: Rect(x: 10, y: 38, width: 800, height: 1350)])
    #expect(plan.first?.from == Rect(x: 10, y: 38, width: 800, height: 1350))
    #expect(plan.first?.to == Rect(x: 10, y: 720, width: 800, height: 674))
  }

  @Test func aDroppedWindowLandsOnItsSlotNotWhereItWasReleased() {
    let dropped = WindowID(rawValue: 1)
    let plan = windowProxyMotion(
      ribbonTargets: [dropped: Rect(x: 4, y: 34, width: 1270, height: 1360)],
      otherTargets: [:],
      previousLogical: [dropped: Rect(x: 4, y: 34, width: 1270, height: 1360)],
      observed: [dropped: Rect(x: 601, y: 295, width: 1270, height: 1360)])
    #expect(plan.first?.to == Rect(x: 4, y: 34, width: 1270, height: 1360))
  }

  @Test func aDroppedWindowSettlesWhereItsNeighboursSettleOnANotchedDisplay() {
    let dropped = WindowID(rawValue: 1), b = WindowID(rawValue: 2), c = WindowID(rawValue: 3)
    // The display clamps every 941-pt window 13 pt above its ribbon place.
    let plan = windowProxyMotion(
      ribbonTargets: [dropped: Rect(x: 3564, y: -932, width: 488, height: 915),
        b: Rect(x: 2564, y: -932, width: 488, height: 915), c: Rect(x: 3064, y: -932, width: 488, height: 915)],
      otherTargets: [:],
      previousLogical: [dropped: Rect(x: 3064, y: -932, width: 489, height: 915),
        b: Rect(x: 2564, y: -932, width: 489, height: 915), c: Rect(x: 3564, y: -932, width: 489, height: 915)],
      observed: [dropped: Rect(x: 3300, y: -790, width: 489, height: 941),
        b: Rect(x: 2564, y: -945, width: 489, height: 941), c: Rect(x: 3564, y: -945, width: 489, height: 941)],
      dropped: dropped)
    let byID = Dictionary(uniqueKeysWithValues: plan.map { ($0.id, $0) })
    #expect(byID[dropped]?.to == Rect(x: 3564, y: -945, width: 488, height: 941))
    #expect(byID[c]?.to == Rect(x: 3064, y: -945, width: 488, height: 941))
  }

  /// macOS zooms past the gaps: keeping that height landed the window too tall, then snapped it.
  @Test func aWindowMacOSZoomedLandsAtTheLayoutHeight() {
    let zoomed = WindowID(rawValue: 1)
    let target = Rect(x: 12, y: 38, width: 1488, height: 975)
    let plan = windowProxyMotion(
      ribbonTargets: [zoomed: target], otherTargets: [:],
      previousLogical: [zoomed: Rect(x: 12, y: 38, width: 1200, height: 975)],
      observed: [zoomed: Rect(x: 0, y: 30, width: 1512, height: 999)], dropped: zoomed, zoomed: zoomed)
    #expect(plan.first?.to == target)
  }

  @Test func aLearnedPlacementSurvivesAColumnReflowedOnePointNarrower() {
    let dropped = WindowID(rawValue: 1)
    let settle = RibbonProxySettle(target: Rect(x: 3064, y: -932, width: 489, height: 915),
      native: Rect(x: 3064, y: -945, width: 489, height: 941))
    let plan = windowProxyMotion(
      ribbonTargets: [dropped: Rect(x: 3564, y: -932, width: 488, height: 915)], otherTargets: [:],
      previousLogical: [dropped: Rect(x: 3064, y: -932, width: 489, height: 915)],
      observed: [dropped: Rect(x: 3300, y: -790, width: 489, height: 941)],
      settled: [dropped: settle!], dropped: dropped)
    #expect(plan.first?.to == Rect(x: 3564, y: -945, width: 488, height: 941))
  }

  @Test func theEdgeColourWeighsTheRightAndBottomBordersEqually() throws {
    func edge(blueBottomRows: Int) throws -> [CGFloat] {
      let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let context = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
      context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 100, height: blueBottomRows))
      let image = try #require(context.makeImage())
      return try #require(ribbonProxyEdgeColor(image)?.components)
    }
    let blue = try edge(blueBottomRows: 100)
    #expect(blue[2] > 0.9 && blue[0] < 0.1)
    let split = try edge(blueBottomRows: 2)
    #expect(abs(split[0] - split[2]) < 0.1)
  }

  /// The colour is read before the first frame of a resize: the pixels converted to sRGB must
  /// not follow the picture's size.
  @Test func theEdgeColourConvertsABoundedNumberOfPixels() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let context = try #require(CGContext(data: nil, width: 2_560, height: 2_788, bitsPerComponent: 8,
      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let samples = try #require(ribbonProxyEdgeSamples(image))
    // Whole borders are 51 by 2 628 and 2 400 by 51 pixels.
    #expect(samples.right.width == 51 && samples.right.height == 251)
    #expect(samples.bottom.width == 251 && samples.bottom.height == 51)
    #expect(samples.right.colorSpace == space && samples.bottom.colorSpace == space)
  }

  @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.itur_2020].map { $0 as String },
    [(2_400, 300), (300, 2_400), (90, 70), (9, 7)])
  func theEdgeColourIsTheMeanOfBothBorders(space: String, size: (width: Int, height: Int)) throws {
    let own = try #require(CGColorSpace(name: space as CFString))
    let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let (width, height) = size
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    func context(_ width: Int, _ height: Int, _ space: CGColorSpace) throws -> CGContext {
      try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
    /// Every pixel of a border, converted to sRGB.
    func mean(_ image: CGImage, _ rect: CGRect) throws -> SIMD4<Double> {
      let crop = try #require(image.cropping(to: rect)), copy = try context(crop.width, crop.height, srgb)
      copy.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
      let data = try #require(copy.data)
      var sum = SIMD4<Double>.zero
      for y in 0..<crop.height {
        for x in 0..<crop.width {
          let pixel = (data + y * copy.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
          sum += SIMD4(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]), Double(pixel[3]))
        }
      }
      return sum / Double(crop.width * crop.height)
    }
    for alpha in [1, 0.6] {
      for picture in ["gradient", "frame line", "rows"] {
        let canvas = try context(width, height, own)
        canvas.setFillColor(CGColor(srgbRed: 0.95, green: 0.97, blue: 1, alpha: alpha))
        canvas.fill(bounds)
        canvas.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.4, alpha: alpha))
        canvas.setBlendMode(.copy)
        switch picture {
        case "gradient":
          let colors = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha),
            CGColor(srgbRed: 0.9, green: 0.3, blue: 0.1, alpha: alpha),
            CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: alpha)] as CFArray
          canvas.drawLinearGradient(try #require(CGGradient(colorsSpace: srgb, colors: colors, locations: nil)),
            start: .zero, end: CGPoint(x: width, y: height), options: [])
        case "frame line":
          canvas.fill(CGRect(x: width - 1, y: 0, width: 1, height: height))
          canvas.fill(CGRect(x: 0, y: 0, width: width, height: 1))
        default:
          for y in stride(from: 0, to: height, by: 34) { canvas.fill(CGRect(x: 0, y: y, width: width, height: 12)) }
        }
        let image = try #require(canvas.makeImage())
        let strip = max(width / 50, 2), corner = min(80, width / 4, height / 4)
        let right = try mean(image, CGRect(x: width - strip, y: corner, width: strip, height: height - 2 * corner))
        let bottom = try mean(image, CGRect(x: corner, y: height - strip, width: width - 2 * corner, height: strip))
        let both = bottom * 0.5 + right * (1 - 0.5 * bottom.w / 255)
        let color = try #require(ribbonProxyEdgeColor(image)?.components)
        for channel in 0..<3 {
          #expect(abs(color[channel] * 255 - both[channel] / both.w * 255) <= 2, "\(picture), alpha \(alpha)")
        }
        #expect(abs(color[3] * 255 - both.w) <= 2, "\(picture), alpha \(alpha)")
      }
    }
  }

  @Test func roundedCornersLeaveAnOpaqueWindowsFillOpaque() throws {
    let context = try #require(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      cornerWidth: 52, cornerHeight: 52, transform: nil))
    context.fillPath()
    let image = try #require(context.makeImage())
    #expect(ribbonProxyEdgeColor(image)?.alpha == 1)
  }

  @Test func quittingWaitsForARunningScreenRead() {
    let reads = ScreenReads(), started = DispatchSemaphore(value: 0), end = DispatchSemaphore(value: 0)
    Thread.detachNewThread { reads.read { started.signal(); end.wait() } }
    started.wait()
    #expect(!reads.stopAndWait(atMost: 0))
    #expect(reads.read { true } == nil)
    end.signal()
    #expect(reads.stopAndWait(atMost: 5))
  }

  @Test func onlyAnAppWithParkedWindowsBringsThemWithTheFocus() {
    #expect(parkingFollowsFocus(of: 1, raisesOnly: false, parkedOwners: [1, 2]))
    #expect(!parkingFollowsFocus(of: 1, raisesOnly: true, parkedOwners: [1, 2]))
    #expect(!parkingFollowsFocus(of: 3, raisesOnly: false, parkedOwners: [1, 2]))
  }

  @Test func aShadowOnAVisibleWindowIsGivenBackAndItsCornerRedrawn() throws {
    func image(_ draw: (CGContext) -> Void) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      draw(context)
      return try #require(context.makeImage())
    }
    let whole = CGRect(x: 0, y: 0, width: 100, height: 100)
    let picture = try image { $0.setFillColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1); $0.fill(whole) }
    let shadows = try image { $0.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.2); $0.fill(CGRect(x: 0, y: 0, width: 50, height: 100)) }
    let shapes = try image {
      $0.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); $0.fill(whole); $0.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
    }
    let lift = try #require(parkingShadowLift(picture, shadows: shadows, shapes: shapes, over: [whole],
      under: [CGRect(x: 0, y: 0, width: 20, height: 20)], size: whole.size))
    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
      let data = image.dataProvider!.data! as Data, at = y * image.bytesPerRow + x * 4
      return [data[at], data[at + 3]]
    }
    // A fifth is gone: a quarter of what shows is missing.
    #expect(abs(lift.gain - 0.25) < 0.001)
    #expect(pixel(lift.region, 40, 50) == [255, 255] && pixel(lift.share, 40, 50) == [255, 255])
    #expect(pixel(lift.region, 70, 50) == [0, 0])
    #expect(lift.bounds == CGRect(x: 0, y: 0, width: 50, height: 100))
    // Under a window in front of the parked one.
    #expect(pixel(lift.region, 10, 10) == [0, 0])
    #expect(pixel(lift.region, 1, 98) == [0, 0] && pixel(lift.corners, 1, 98) == [204, 255])
    #expect(pixel(lift.corners, 40, 50) == [0, 0])
    // Ready before the cover comes under the corner, which then gets light like the rest.
    let early = try #require(parkingShadowLift(picture, shadows: shadows, shapes: nil, over: [whole], size: whole.size))
    #expect(pixel(early.region, 1, 98) == [255, 255] && pixel(early.corners, 1, 98) == [0, 0])
  }

  @Test func aBlackDesktopIsAWallpaperOnceItLasts() {
    #expect(parkingBlackIsWallpaper(space: 1, seenFor: 0.5))
    #expect(!parkingBlackIsWallpaper(space: 1, seenFor: 0.1))
    #expect(!parkingBlackIsWallpaper(space: 0, seenFor: 5))
  }

  @Test func aBlackCaptureReadsBlackAndALitOneDoesNot() throws {
    func image(_ red: CGFloat, dot: Bool = false) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(CGColor(srgbRed: red, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
      if dot {
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 140, y: 90, width: 20, height: 20))
      }
      return try #require(context.makeImage())
    }
    #expect(ribbonProxyImageIsBlack(try image(0)))
    #expect(!ribbonProxyImageIsBlack(try image(0.5)))
    #expect(!ribbonProxyImageIsBlack(try image(0.5, dot: true)))
  }

  @Test func theEdgeColourOnlyFillsAFrameLargerThanItsPicture() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    let picture = WindowPicture(contents: try #require(context.makeImage()),
      size: CGSize(width: 40, height: 40), capturedAt: 0)
    #expect(ribbonProxyEdgeFill(picture, covering: CGSize(width: 40, height: 40)) == nil)
    let fill = try #require(ribbonProxyEdgeFill(picture, covering: CGSize(width: 60, height: 40))?.components)
    #expect(fill[1] > 0.9 && fill[0] < 0.1)
  }

  @Test func aStillLayerGetsNoSpring() {
    let layer = CALayer(), frame = CGRect(x: 10, y: 20, width: 300, height: 200)
    ribbonProxyMove(layer, from: frame, to: frame)
    #expect(layer.animationKeys() == nil && layer.frame == frame)
    ribbonProxyMove(layer, from: frame, to: frame.offsetBy(dx: 100, dy: 0))
    #expect(layer.animationKeys() == ["position"])
  }

  @Test func aReverseFlickLaunchesNoFasterThanTheSpring() {
    let layer = CALayer(), frame = CGRect(x: 0, y: 0, width: 300, height: 200)
    let omega = RibbonProxyStore.shared.spring.omega
    let reverse = ribbonProxyMove(layer, from: frame, to: frame.offsetBy(dx: 10, dy: 0),
      velocity: CGPoint(x: -50_000, y: 0))
    #expect(reverse.position == -omega)
    let forward = ribbonProxyMove(layer, from: frame, to: frame.offsetBy(dx: 10, dy: 0),
      velocity: CGPoint(x: 50_000, y: 0))
    #expect(forward.position == omega)
  }

  @Test func resizeRetargetKeepsSizeVelocityCoherentWithPosition() {
    let layer = CALayer()
    let from = CGRect(x: 0, y: 0, width: 500, height: 800)
    let to = CGRect(x: 0, y: 0, width: 900, height: 800)
    let sizeVel = ribbonProxySpringSizeVelocity(from: CGSize(width: 300, height: 800), to: from.size, elapsed: 0.05)
    #expect(sizeVel.width > 500 && sizeVel.height == 0)
    let launched = ribbonProxyMove(layer, from: from, to: to,
      velocity: CGPoint(x: sizeVel.width / 2, y: 0), sizeVelocity: sizeVel)
    #expect(launched.size > 0)
    #expect(abs(launched.position - launched.size) < 1e-6)
    let sizeAnim = layer.animation(forKey: "bounds.size") as? CASpringAnimation
    #expect(sizeAnim != nil && abs((sizeAnim?.initialVelocity ?? 0) - launched.size) < 1e-6)
  }

  @Test func stackedColumnWindowsShareSelectionGroupAndNudgeTogether() {
    let area = Rect(x: 0, y: 0, width: 2560, height: 1440)
    let top = WindowID(rawValue: 1), bottom = WindowID(rawValue: 2), neighbor = WindowID(rawValue: 3)
    let windows = [
      RibbonProxyWindow(id: top, appID: "a", processID: 1,
        from: Rect(x: 16, y: 40, width: 2528, height: 684), to: Rect(x: 16, y: 40, width: 2528, height: 684)),
      RibbonProxyWindow(id: bottom, appID: "b", processID: 2,
        from: Rect(x: 16, y: 740, width: 2528, height: 684), to: Rect(x: 16, y: 740, width: 2528, height: 684)),
      RibbonProxyWindow(id: neighbor, appID: "c", processID: 3,
        from: Rect(x: 2560, y: 40, width: 2528, height: 1384), to: Rect(x: -2528, y: 40, width: 2528, height: 1384)),
    ]
    #expect(ribbonSelectedColumnWindowIDs(selected: top, windows: windows) == [top, bottom])
    #expect(ribbonColumnSwap(selected: top, windows: windows, area: area)?.direction == 1)
  }

  @Test func onlyAWindowLargerThanALinkBubbleHoldsTheScreen() {
    func holds(_ sizes: [CGSize?]) -> Bool {
      var time = 0.0, reads = sizes[...]
      return outgrowsBubble(until: 3, bounds: {
        let size = reads.count > 1 ? reads.removeFirst() : reads.first!
        return size.map { CGRect(origin: .zero, size: $0) }
      }, now: { time }, pause: { time += 1 })
    }
    let bubble = CGSize(width: 1142, height: 43), window = CGSize(width: 800, height: 600)
    #expect(!holds([bubble]))
    #expect(holds([window]))
    #expect(holds([CGSize(width: 1, height: 1), window]))
    #expect(holds([.zero]))
    #expect(holds([nil]))
  }

  @Test func landingFadeDurationReflectsResizedAndVeiledWindows() {
    #expect(ribbonProxyLandingFadeDuration(veiled: false, resized: false) == 0.06)
    #expect(ribbonProxyLandingFadeDuration(veiled: false, resized: true) == 0.11)
    #expect(ribbonProxyLandingFadeDuration(veiled: true, resized: false) == 0.18)
    #expect(ribbonProxyLandingFadeDuration(veiled: true, resized: true) == 0.18)
  }

  @Test func landingMicroAdjustmentMatchesFadeDuration() {
    // A commit on any other thread removes the animations of a layer on no screen: note them as they are added.
    final class RecordingLayer: CALayer {
      var durations: [String: CFTimeInterval] = [:]
      override func add(_ animation: CAAnimation, forKey key: String?) { durations[key ?? ""] = animation.duration }
    }
    let layer = RecordingLayer()
    let from = CGRect(x: 10, y: 40, width: 800, height: 900)
    let to = CGRect(x: 10, y: 44, width: 800, height: 896)
    ribbonProxyGlide(layer, from: from, to: to, duration: 0.11, timing: .easeOut)
    #expect(layer.durations == ["position": 0.11, "bounds.size": 0.11])
  }

  @Test(arguments: [16.0, 26]) @NavigationActor
  func pictureArrivingInUnevenCornersIsClippedToThem(bottomLeft: Double) throws {
    let layer = CALayer(), content = CALayer()
    layer.addSublayer(content)
    content.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
    layer.setValue(WindowCorners(top: 16, bottomLeft: bottomLeft, bottomRight: 16), forKey: ribbonProxyCornersKey)
    let picture = WindowPicture(contents: try solidImage(40, green: 1), size: CGSize(width: 40, height: 40), capturedAt: 0)
    RibbonProxyPresenter(display: 0).show(picture, in: content)
    #expect(content.masksToBounds == (bottomLeft != 16))
  }

  @Test func previewContentMaskStaysClippedWhileGrowingBack() {
    let picture = CGSize(width: 800, height: 1000)
    let half = CGSize(width: 800, height: 492)
    // Shrinking into a stack clips.
    #expect(ribbonProxyNeedsContentMask(picture: picture, from: picture, to: half))
    // Growing back to full height still clips until the frame finishes expanding.
    #expect(ribbonProxyNeedsContentMask(picture: picture, from: half, to: picture))
    // Unchanged full size needs no mask.
    #expect(!ribbonProxyNeedsContentMask(picture: picture, from: picture, to: picture))
  }

  @Test func horizontalStretchResizesColumnSiblingsInLockstep() {
    let base = Rect(x: 500, y: 40, width: 600, height: 450)
    let held = Rect(x: 500, y: 40, width: 750, height: 450)
    let sibling = Rect(x: 500, y: 500, width: 600, height: 450)
    let right = Rect(x: 1110, y: 40, width: 600, height: 910)
    let left = Rect(x: -110, y: 40, width: 600, height: 910)
    #expect(ribbonStretchWindowRect(sibling, held: held, originalBase: base) == Rect(x: 500, y: 500, width: 750, height: 450))
    #expect(ribbonStretchWindowRect(right, held: held, originalBase: base) == Rect(x: 1260, y: 40, width: 600, height: 910))
    #expect(ribbonStretchWindowRect(left, held: held, originalBase: base) == left)
  }

  @Test func theWholeStripFollowsThePinnedColumnBeingResized() {
    let base = Rect(x: 0, y: 40, width: 400, height: 900), held = Rect(x: 0, y: 40, width: 500, height: 900)
    let pin = PinnedColumnReach(edge: .left, maximumWidth: 700, before: 300, after: 200)
    let beneath = Rect(x: 100, y: 40, width: 500, height: 900)
    #expect(ribbonStretchWindowRect(beneath, held: held, originalBase: base, pin: pin).x == 200)
  }

  @Test(arguments: [ColumnPin.left, .right])
  func `The cover of a workspace's pin stays within it while the display's at the other edge widens`(edge: ColumnPin) throws {
    let area = Rect(x: 0, y: 0, width: 1_000, height: 800), settings = LayoutSettings()
    let own: ColumnPin = edge.isLeft ? .workspaceRight : .workspaceLeft
    var columns = [(1, 0.25), (2, 0.5), (3, 0.4)].map { Column(window: WindowID(rawValue: $0.0), width: .fraction($0.1)) }
    columns[0].pin = edge; columns[2].pin = own
    var workspace = Workspace(id: WorkspaceID(rawValue: "w"), columns: columns)
    normalizeColumnPins(&workspace)
    let reach = try #require(pinnedColumnReaches(workspace, viewport: area, windowsByID: [:], settings: settings)[edge])
    let windows = computeLayout(workspace: workspace, viewport: area, windows: [], settings: settings).map {
      RibbonProxyWindow(id: $0.windowID, appID: "", processID: 1, from: $0.frame, to: $0.frame,
        pinned: $0.windowID.rawValue != 2, pinnedRight: $0.windowID.rawValue == (edge.isLeft ? 3 : 1))
    }
    func coversAtStart(_ windows: [RibbonProxyWindow], slot: Rect?) -> [ClosedRange<Double>] {
      ribbonProxyPinCovers(ribbonProxyPinsBeside(windows, resized: WindowID(rawValue: 1), slot: slot, pin: reach),
        area: area, cornerRadii: [WindowID(rawValue: 3): 10])
    }
    let covers = coversAtStart(windows, slot: nil)
    // A fast drag resized the native window before the overlay starts: the covers start from its place all the same.
    var dragged = windows
    let held = try #require(dragged.firstIndex { $0.id.rawValue == 1 }), slot = dragged[held].to
    dragged[held].to.width += 60
    if !edge.isLeft { dragged[held].to.x -= 60 }
    dragged[held].from = dragged[held].to
    #expect(coversAtStart(dragged, slot: slot) == covers && coversAtStart(dragged, slot: nil) != covers)
    #expect(covers.count == 2)
    let cover = try #require(edge.isLeft ? covers.last : covers.first), width = cover.upperBound - cover.lowerBound
    #expect(width > 140 && width < 260)
    #expect(edge.isLeft ? cover.upperBound == 1_000 : cover.lowerBound == 0)
    // On the resized side it follows the inner edge.
    let side = RibbonProxyPinCover(layer: CALayer(), span: edge.isLeft ? 0...240 : 760...1_000,
      bounds: CGSize(width: 1_000, height: 800), wallpaper: CGRect(x: 0, y: 0, width: 1, height: 1))
    side.follow(edge.isLeft ? 100 : -100, left: edge.isLeft)
    #expect(side.layer.frame == CGRect(x: edge.isLeft ? 0 : 660, y: 0, width: 340, height: 800))
    #expect(abs(side.layer.contentsRect.minX - (edge.isLeft ? 0 : 0.66)) < 1e-9)
  }

  @Test func layoutTransformSpringIsCriticallyDampedAndRespectsSlowerUserConfig() {
    let defaultLayout = ribbonLayoutTransformSpring(AnimationConfig())
    #expect(defaultLayout.dampingRatio == 1.0)
    // Zero overshoot across the whole settle curve (matching Niri's window-resize / window-movement defaults).
    #expect(stride(from: 0.0, to: 0.8, by: 0.01).allSatisfy { defaultLayout.remaining(after: $0) >= -1e-9 })
    let slowUser = ribbonLayoutTransformSpring(AnimationConfig(stiffness: 300, dampingRatio: 1.0))
    #expect(slowUser.stiffness == 300 && slowUser.dampingRatio == 1.0)
  }

  @Test func theCardRingHugsTheWindowLikeTheNativeRing() throws {
    let layer = CALayer(), ring = CALayer()
    ring.name = "border"; ring.borderWidth = 4
    layer.addSublayer(ring)
    layer.setValue(WindowCorners(16), forKey: ribbonProxyCornersKey)
    let frames = ribbonProxySublayerFrames(layer, size: CGSize(width: 800, height: 600),
      borderStyle: WindowBorderStyle(config: BordersConfig(placement: "outside")))
    #expect(frames.first?.1 == CGRect(x: -4, y: -4, width: 808, height: 608))
    #expect(ring.cornerRadius == 20)
  }

  @Test(.timeLimit(.minutes(1))) func aBlockedCaptureDoesNotHoldTheMotionPastItsWait() async {
    // Freed only once the wait has returned, as WindowServer frees a capture long after the deadline.
    let (freed, free) = AsyncStream.makeStream(of: Void.self)
    let blocked = await ribbonProxyWait(atMost: 0.001) { for await _ in freed {}; return true }
    free.finish()
    #expect(blocked == nil)
    #expect(await ribbonProxyWait(atMost: 60) { true } == true)
  }

  @Test func resizeCommitReadyRejectsUnpaintedBackingBufferOnWiden() throws {
    func makeImage(width: Int, height: Int, paintRightStrip: Bool, titleBar: Int = 0, shade: UInt8 = 20) -> CGImage {
      var pixels = [UInt8](repeating: shade, count: width * height * 4)
      for i in 0..<(titleBar * width * 4) { pixels[i] = 60 }
      for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
      if paintRightStrip {
        for y in 40..<(height - 40) {
          for x in (width - 80)..<(width - 40) {
            let offset = (y * width + x) * 4
            pixels[offset] = 220; pixels[offset + 1] = 220; pixels[offset + 2] = 220
          }
        }
      }
      let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      return context.makeImage()!
    }
    let from = CGSize(width: 200, height: 200), wider = CGSize(width: 400, height: 200)
    let blankWiden = makeImage(width: 400, height: 200, paintRightStrip: false)
    let paintedWiden = makeImage(width: 400, height: 200, paintRightStrip: true)
    let unchanged = makeImage(width: 200, height: 200, paintRightStrip: false)
    let shrunk = makeImage(width: 120, height: 200, paintRightStrip: false)
    #expect(!ribbonProxyResizeCommitReady(blankWiden, from: from, to: wider, scale: 1))
    // AppKit widens the title bar before the app paints under it.
    #expect(!ribbonProxyResizeCommitReady(makeImage(width: 400, height: 200, paintRightStrip: false, titleBar: 28),
      from: from, to: wider, scale: 1))
    #expect(ribbonProxyResizeCommitReady(paintedWiden, from: from, to: wider, scale: 1))
    #expect(ribbonProxyResizeCommitReady(blankWiden, from: from, to: wider, scale: 1, resizedFor: 0.06))
    #expect(!ribbonProxyResizeCommitReady(unchanged, from: from, to: wider, scale: 1, resizedFor: 0.06))
    #expect(!ribbonProxyResizeCommitReady(unchanged, from: from, to: wider, scale: 1))
    #expect(ribbonProxyResizeCommitReady(shrunk, from: from, to: CGSize(width: 120, height: 200), scale: 1))
    let light = makeImage(width: 400, height: 200, paintRightStrip: false, titleBar: 28, shade: 255)
    let written = makeImage(width: 400, height: 200, paintRightStrip: true, shade: 255)
    #expect(ribbonProxyLightAndEmpty(light, scale: 1))
    #expect(!ribbonProxyLightAndEmpty(written, scale: 1) && !ribbonProxyLightAndEmpty(blankWiden, scale: 1))
    // macOS zooms a window it opens: 900x632 first reads as 892x627.
    #expect(!ribbonProxyResizeCommitReady(makeImage(width: 892, height: 627, paintRightStrip: true),
      from: CGSize(width: 900, height: 632), to: CGSize(width: 1260, height: 1328), scale: 1, opening: true))
    #expect(!ribbonProxyResized(CGSize(width: 900, height: 632), to: CGSize(width: 892, height: 627), opening: true))
    #expect(ribbonProxyResized(CGSize(width: 2560, height: 1400), to: CGSize(width: 2552, height: 1400), opening: false),
      "A small resize is one, however wide the window")
  }

  @Test @NavigationActor func transparentUnmanagedStillDrawsNoShadowDimBorderOrEdgeFill() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    func makeImage(alpha: CGFloat, centerDot: Bool = false) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      if alpha > 0 {
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
      }
      if centerDot {
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 56, y: 56, width: 8, height: 8))
      }
      return try #require(context.makeImage())
    }
    let presenter = RibbonProxyPresenter(display: 0)
    let borderStyle = WindowBorderStyle(config: BordersConfig(
      enabled: true, inactiveEnabled: true, inactiveDim: 0.25))
    let frame = Rect(x: 0, y: 0, width: 120, height: 120)
    // Captured 1 pt smaller than native frame (still accepted by ribbonProxyPictureMatches).
    let transparent = WindowPicture(contents: try makeImage(alpha: 0, centerDot: true),
      size: CGSize(width: 119, height: 119), capturedAt: 0)
    let unmanaged = RibbonProxyWindow(id: WindowID(rawValue: 86), appID: "", processID: 42,
      from: frame, to: frame, unmanaged: true)
    let layer = presenter.makeLayer()
    _ = presenter.style(layer, for: unmanaged, selected: false, dimFrom: 0.25, leaves: false,
      picture: transparent, borderStyle: borderStyle)
    let sublayers = Dictionary((layer.sublayers ?? []).compactMap { s in s.name.map { ($0, s) } }) { a, _ in a }
    #expect(sublayers["shadow"]?.isHidden == true)
    #expect(sublayers["dim"]?.opacity == 0)
    #expect(sublayers["border"]?.isHidden == true)
    #expect(sublayers["content"]?.backgroundColor == nil)

    // An opaque unmanaged window (e.g. a dialog or floating app) keeps its shadow,
    // while still getting no Defi dim or border.
    let opaque = WindowPicture(contents: try makeImage(alpha: 1),
      size: CGSize(width: 120, height: 120), capturedAt: 0)
    _ = presenter.style(layer, for: unmanaged, selected: false, dimFrom: 0.25, leaves: false,
      picture: opaque, borderStyle: borderStyle)
    #expect(sublayers["shadow"]?.isHidden == false)
    #expect(sublayers["dim"]?.opacity == 0)
    #expect(sublayers["border"]?.isHidden == true)

    // A managed inactive window keeps shadow, dim, and inactive border.
    let managed = RibbonProxyWindow(id: WindowID(rawValue: 87), appID: "com.example.app", processID: 43,
      from: frame, to: frame)
    _ = presenter.style(layer, for: managed, selected: false, dimFrom: 0.25, leaves: false,
      picture: opaque, borderStyle: borderStyle)
    #expect(sublayers["shadow"]?.isHidden == false)
    #expect(sublayers["dim"]?.opacity == 0.25)
    #expect(sublayers["border"]?.isHidden == false)
  }

  @Test func transparentPictureEdgeDoesNotBecomeOpaqueBlack() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    func makeImage(alpha: CGFloat) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      if alpha > 0 {
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
      }
      return try #require(context.makeImage())
    }
    #expect(ribbonProxyEdgeColor(try makeImage(alpha: 0)) == nil)
    let translucent = try #require(ribbonProxyEdgeColor(try makeImage(alpha: 0.5)))
    #expect(translucent.alpha > 0.1 && translucent.alpha < 0.99)
  }

  @Test @NavigationActor func transparentManagedWindowKeepsTransparencyInsteadOfBlackEdgeFill() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8,
      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0))
    context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 56, y: 56, width: 8, height: 8))
    let picture = WindowPicture(contents: try #require(context.makeImage()),
      size: CGSize(width: 119, height: 119), capturedAt: 0)
    let frame = Rect(x: 0, y: 0, width: 120, height: 120)
    let managed = RibbonProxyWindow(id: WindowID(rawValue: 88), appID: "com.mitchellh.ghostty", processID: 44,
      from: frame, to: frame)
    let layer = RibbonProxyPresenter(display: 0).makeLayer()
    _ = RibbonProxyPresenter(display: 0).style(layer, for: managed, selected: true, dimFrom: 0, leaves: false,
      picture: picture)
    let content = layer.sublayers?.first { $0.name == "content" }
    let shadow = layer.sublayers?.first { $0.name == "shadow" }
    #expect(content?.backgroundColor == nil)
    #expect(shadow?.isHidden == true)
  }

  @Test func opaqueInteriorDistinguishesNormalWindowsFromTransparentOverlays() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    func makeImage(
      alpha: CGFloat,
      cornerRadius: CGFloat = 0,
      centerDot: Bool = false,
      bitmapInfo: CGImageAlphaInfo = .premultipliedLast
    ) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo.rawValue))
      if alpha > 0 {
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: alpha))
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        if cornerRadius > 0 {
          context.addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
          context.fillPath()
        } else {
          context.fill(rect)
        }
      }
      if centerDot {
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 56, y: 56, width: 8, height: 8))
      }
      return try #require(context.makeImage())
    }
    #expect(ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 1)))
    #expect(ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 1, cornerRadius: 16)))
    #expect(ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 0.85)))
    #expect(ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 1, bitmapInfo: .noneSkipLast)))
    #expect(!ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 0)))
    #expect(!ribbonProxyImageHasOpaqueInterior(try makeImage(alpha: 0, centerDot: true)))
  }

  @Test func onScreenWindowListSkipsZeroAlphaWindows() {
    let bounds: NSDictionary = ["X": 0.0, "Y": 0.0, "Width": 1440.0, "Height": 900.0]
    let invisible: NSDictionary = [
      kCGWindowNumber as String: 86,
      kCGWindowOwnerPID as String: 42,
      kCGWindowLayer as String: 0,
      kCGWindowBounds as String: bounds,
      kCGWindowAlpha as String: 0.0,
    ]
    let visible: NSDictionary = [
      kCGWindowNumber as String: 87,
      kCGWindowOwnerPID as String: 42,
      kCGWindowLayer as String: 0,
      kCGWindowBounds as String: bounds,
      kCGWindowAlpha as String: 1.0,
    ]
    #expect(ribbonProxyOnScreenWindow(from: invisible) == nil)
    #expect(ribbonProxyOnScreenWindow(from: visible)?.id == WindowID(rawValue: 87))
  }

  @Test func aPrivateWindowReadThatDisagreesWithThePublicListIsNotUsed() {
    func window(_ id: CGWindowID, processID: pid_t = 42, layer: Int = 0, x: Double = 0) -> ScreenWindow {
      ScreenWindow(id: id, processID: processID, layer: layer, alpha: 1, bounds: CGRect(x: x, y: 0, width: 800, height: 600))
    }
    let described = (1...6).map { window($0) } + [window(7, processID: 665, layer: 24)]
    // WindowServer's own windows come without a process.
    let read = (1...6).map { window($0) } + [window(7, processID: 0, layer: 24)]
    #expect(screenWindowsAgree(read, described))
    #expect(screenWindowsAgree([window(1, x: 40)] + read.dropFirst(), described), "one window moved between both reads")
    #expect(!screenWindowsAgree(read.map { window($0.id, processID: 1) }, described))
    #expect(!screenWindowsAgree(read.map { window($0.id, layer: 3) }, described))
    #expect(!screenWindowsAgree(read.map { window($0.id, x: 999) }, described))
    #expect(!screenWindowsAgree(read.reversed(), described), "the order says what covers what")
    #expect(!screenWindowsAgree([window(1)], described))
    #expect(!screenWindowsAgree([], described))
  }

  @Test func aSheetRidesTheManagedWindowItHangsFrom() {
    // macOS 27: the alert's window 65 is a child of a hidden host 64, the sheet of window 62.
    let parents: [UInt32: UInt32] = [65: 64, 64: 62, 70: 9]
    var queries = 0
    let owners = ribbonProxyAttachedOwners(
      [WindowID(rawValue: 65), WindowID(rawValue: 70), WindowID(rawValue: 71)],
      managed: [WindowID(rawValue: 62)]) { ids in
        queries += 1
        return parents.filter { ids.contains($0.key) }
      }
    #expect(owners == [WindowID(rawValue: 65): WindowID(rawValue: 62)])
    #expect(queries == 2)

    let path = ribbonProxyAttachedPath(Rect(x: 1118, y: 172, width: 410, height: 272),
      ownerNative: Rect(x: 1023, y: 42, width: 600, height: 532),
      ownerFrom: Rect(x: 1700, y: 42, width: 600, height: 532),
      ownerTo: Rect(x: 200, y: 42, width: 620, height: 532))
    #expect(path.from == Rect(x: 1795, y: 172, width: 410, height: 272))
    #expect(path.to == Rect(x: 305, y: 172, width: 410, height: 272))
  }

  @Test func aGlassSheetKeepsItsBackdropOnlyWithinItsOwnShape() throws {
    func image(_ fill: (CGContext) -> Void) throws -> CGImage {
      let context = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      fill(context)
      return try #require(context.makeImage())
    }
    let composite = try image { context in
      context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
    }
    // The direct capture: an opaque grey card on the left, transparent margin on the right.
    let direct = try image { context in
      context.setFillColor(CGColor(gray: 0.5, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    let masked = try #require(ribbonProxyImageMasked(composite, by: direct))
    var pixels = [UInt8](repeating: 0, count: 8)
    let context = try #require(CGContext(data: &pixels, width: 2, height: 1, bitsPerComponent: 8,
      bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(masked, in: CGRect(x: 0, y: 0, width: 2, height: 1))
    #expect(pixels[0] > 240 && pixels[1] < 15 && pixels[3] == 255)
    #expect(pixels[7] == 0)
  }

  @Test func theFillStaysUntilTheCardShowsAPictureThatCoversIt() throws {
    let content = CALayer()
    content.contents = try solidImage(40, green: 0.5); content.contentsScale = 2
    let landed = WindowPicture(contents: try solidImage(60, green: 0.5), size: CGSize(width: 60, height: 60), capturedAt: 0)
    let card = CGSize(width: 60, height: 60)
    #expect(ribbonProxyDrawnSize(content) == CGSize(width: 20, height: 20))
    #expect(ribbonProxyEdgeFill(landed, drawn: ribbonProxyDrawnSize(content), covering: card) != nil)
    content.contents = landed.contents; content.contentsScale = 1
    #expect(ribbonProxyEdgeFill(landed, drawn: ribbonProxyDrawnSize(content), covering: card) == nil)
  }

  /// The card at rest over a red desktop, then its new picture: any red in a frame is the desktop showing through.
  @Test(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: [
    OpeningCard(name: "smaller", old: 40), OpeningCard(name: "larger", old: 160), OpeningCard(name: "same size", old: 100),
    OpeningCard(name: "no picture yet", old: nil), OpeningCard(name: "other pixel scale", old: 80, oldScale: 2),
    OpeningCard(name: "see-through", old: 40, alpha: 0.4),
  ])
  func aCardDissolvesIntoItsNewPictureWithoutShowingTheDesktop(_ card: OpeningCard) async throws {
    let side = 100, bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
    let texture = try #require(device.makeTexture(descriptor: descriptor))
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])

    func picture(_ pixels: Int, scale: CGFloat, green: CGFloat) throws -> WindowPicture {
      let points = CGFloat(pixels) / scale
      var picture = WindowPicture(contents: try solidImage(pixels, green: green, alpha: card.alpha),
        size: CGSize(width: points, height: points), capturedAt: 0)
      picture.pixelScale = scale
      return picture
    }
    let old = try card.old.map { try picture($0, scale: card.oldScale, green: 0.4) }
    let new = try picture(side, scale: 1, green: 0.8)
    let desktop = CALayer(), content = CALayer()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    desktop.frame = bounds; desktop.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    content.frame = bounds; content.contentsGravity = .topLeft; content.masksToBounds = true
    content.contents = old?.contents; content.contentsScale = old?.pixelScale ?? 1
    content.backgroundColor = old.map { ribbonProxyEdgeFill($0, covering: bounds.size) }
      ?? CGColor(srgbRed: 0, green: 0.4, blue: 0, alpha: 1)
    desktop.addSublayer(content)
    renderer.layer = desktop; renderer.bounds = bounds
    CATransaction.commit(); CATransaction.flush()

    func frame(at time: CFTimeInterval) -> [(red: Int, green: Int)] {
      renderer.beginFrame(atTime: time, timeStamp: nil)
      renderer.addUpdate(bounds); renderer.render(); renderer.endFrame()
      let done = queue.makeCommandBuffer()
      done?.commit(); done?.waitUntilCompleted()
      // Inside and outside the old picture, whichever corner the texture starts from.
      return [(10, 10), (10, 90), (30, 30), (30, 70), (90, 10), (90, 90)].map { x, y in
        var pixel = [UInt8](repeating: 0, count: 4)
        texture.getBytes(&pixel, bytesPerRow: 4 * side, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return (Int(pixel[2]), Int(pixel[1]))
      }
    }
    let start = CACurrentMediaTime()
    var previous = frame(at: start)
    // Only this runs on the navigation actor: rendering there held it for seconds on CI's virtual GPU.
    let started = await dissolve(UncheckedSendable(value: content), into: UncheckedSendable(value: new))
    let opaque = card.alpha == 1
    for step in 0...12 {
      let shown = frame(at: started + Double(step) * 0.02)
      for (before, now) in zip(previous, shown) {
        if opaque { #expect(now.red < 4, "\(card.name): the desktop shows at \(step * 20) ms") }
        // One dissolve from the old look to the new one: no cut, no step back.
        #expect(now.green >= before.green - 2 && now.green - before.green < 50 && now.red <= before.red + 2,
          "\(card.name): \(before) then \(now) at \(step * 20) ms")
      }
      previous = shown
    }
    #expect(previous.allSatisfy { abs($0.green - Int(204 * card.alpha)) <= 3 }, "\(card.name): \(previous)")
  }

  @NavigationActor private func dissolve(
    _ content: UncheckedSendable<CALayer>, into picture: UncheckedSendable<WindowPicture>
  ) -> CFTimeInterval {
    RibbonProxyPresenter(display: 0).show(picture.value, in: content.value, dissolve: 0.2)
    CATransaction.flush()
    return CACurrentMediaTime()
  }

  struct OpeningCard: Sendable, CustomTestStringConvertible {
    var name: String, old: Int?, oldScale: CGFloat = 1, alpha: CGFloat = 1
    var testDescription: String { name }
  }

  private func solidImage(_ side: Int, green: CGFloat, alpha: CGFloat = 1) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0, green: green, blue: 0, alpha: alpha))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    return try #require(context.makeImage())
  }
}
