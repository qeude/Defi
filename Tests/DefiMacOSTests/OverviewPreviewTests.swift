import AppKit
import CoreGraphics
import DefiConfig
import DefiCore
import DefiModel
import Testing
import ScreenCaptureKit
@testable import DefiMacOS
@testable import DefiUI

/// Takes about ten minutes, so a zoom has barely moved when a test looks at it.
private let stillSpring = OverviewSpring(velocity: 0, remaining: 1, stiffness: 0.000_24)

private let windowPixelsBitmapInfo = CGBitmapInfo(rawValue:
  CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)

struct OverviewPreviewTests {
  @MainActor @Test func emptyWorkspaceClosingZoomsWallpaperToFullScreen() throws {
    let screen = try #require(NSScreen.main)
    let workspaceID = WorkspaceID(rawValue: "empty")
    let projection = OverviewProjection(monitorID: MonitorID(rawValue: 1), workspaces: [
      OverviewWorkspaceProjection(workspaceID: workspaceID,
        frame: Rect(x: 100, y: 80, width: 320, height: 200), windows: []),
    ])
    let wallpaper = NSImage(size: NSSize(width: 16, height: 10), flipped: false) { rect in
      NSColor.systemBlue.setFill(); rect.fill(); return true
    }
    #expect(OverviewPreviewClosingScene(projection: projection, workspaceID: workspaceID,
      screen: screen, previews: [:], targets: [], windows: [:]) == nil)
    let scene = try #require(OverviewPreviewClosingScene(projection: projection,
      workspaceID: workspaceID, screen: screen, previews: [:], wallpaper: wallpaper,
      targets: [], windows: [:]))
    let item = try #require(scene.layer.sublayers?.first)
    #expect(item.frame == CGRect(x: 100, y: 80, width: 320, height: 200))
    scene.animate()
    #expect(abs(item.frame.width - scene.layer.bounds.width) < 0.5)
    #expect(abs(item.frame.height - scene.layer.bounds.height) < 0.5)
    #expect(item.frame.origin == .zero)
    #expect(item.cornerRadius == 0)
    // A scale would stretch the cropped wallpaper: the card grows its bounds instead.
    #expect(CATransform3DIsIdentity(item.transform))
  }

  /// One tiled and one floating window, described on the real display without existing there.
  @MainActor
  private final class UnshownDesk {
    let screen: NSScreen
    let monitorID: MonitorID
    let display: Rect
    let tiled: WindowID, floating: WindowID
    let shown: Workspace
    private(set) var windows: [WindowID: Window]
    private var frames: [WindowID: Rect] = [:]

    init() throws {
      screen = try #require(NSScreen.main)
      let number = try #require(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
      monitorID = MonitorID(rawValue: number.uint64Value)
      let origin = overviewScreenOrigin(screen)
      display = Rect(x: origin.x, y: origin.y, width: screen.frame.width, height: screen.frame.height)
      (tiled, floating) = (WindowID(rawValue: 9_000_001), WindowID(rawValue: 9_000_002))
      shown = Workspace(id: WorkspaceID(rawValue: "shown"),
        columns: [Column(window: tiled, width: .fraction(0.5))], floatingWindows: [floating])
      windows = [
        tiled: Window(id: tiled, appID: "test", title: "Tiled", frame: display, processID: getpid()),
        floating: Window(id: floating, appID: "test", title: "Floating",
          frame: Rect(x: display.x + 80, y: display.y + 90, width: 400, height: 300), processID: getpid()),
      ]
      windows[floating]?.floating = true
      frames[floating] = windows[floating]?.frame
      overviewWindowDescriptions = { [unowned self] in $0.compactMap(describe) }
      try place(tiled, asIn: shown)
    }

    private func describe(_ number: CGWindowID) -> NSDictionary? {
      frames[WindowID(rawValue: UInt64(number))].map { frame in
        [kCGWindowNumber: number, kCGWindowOwnerPID: getpid(),
          kCGWindowBounds: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height).dictionaryRepresentation]
      }
    }

    func addWindow() -> WindowID {
      let id = WindowID(rawValue: floating.rawValue + UInt64(windows.count))
      windows[id] = Window(id: id, appID: "test", title: "Added", frame: display, processID: getpid())
      return id
    }

    /// Moves a window to where `workspace` lays it out.
    func place(_ id: WindowID, asIn workspace: Workspace) throws {
      frames[id] = try #require(computeLayout(workspace: workspace, viewport: display, windows: Array(windows.values),
        settings: LayoutSettings()).first { $0.windowID == id }?.frame)
    }

    /// At the size it had before a resize in the Overview, which reaches it only on its way back.
    func park(_ id: WindowID) {
      frames[id]?.x = display.x + display.width - 1
      frames[id]?.width /= 2
    }

    func close() { overviewWindowDescriptions = ribbonProxyWindowDescriptions }

    func snapshot(_ workspaces: [Workspace]) -> OverviewSnapshot {
      OverviewSnapshot(monitors: [Monitor(id: monitorID, workspaces: workspaces, activeWorkspace: shown.id)],
        monitorFrames: [monitorID: display], windows: windows, activeMonitorID: monitorID)
    }

    func zoomScene(pictures: [WindowID: WindowPicture] = [:], showsPictures: Bool = true) throws -> OverviewSurfaceScene {
      let projection = projectOverview(snapshot: snapshot([shown]), monitorID: monitorID,
        bounds: Rect(x: 0, y: 0, width: display.width, height: display.height), viewport: OverviewViewport(),
        layout: LayoutSettings(), zoom: 0.5)
      return try #require(OverviewSurfaceScene(projection: projection, workspaceID: shown.id, screen: screen,
        pictures: pictures, windows: windows, showsPictures: showsPictures))
    }
  }

  @MainActor private func withMotion(_ body: () throws -> Void) rethrows {
    // CI machines reduce motion, which leaves no animation to check.
    let options = AccessibilityDisplayOptions.shared, reduceMotion = options.reduceMotion
    options.reduceMotion = false
    defer { options.reduceMotion = reduceMotion }
    try body()
  }

  @MainActor @Test func closingZoomsBackAWorkspaceWithAFloatingWindow() throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      let controller = makeController(notificationCenter: NotificationCenter())
      controller.offscreenClock = { 0 }
      controller.open(snapshot: desk.snapshot([desk.shown, Workspace(id: WorkspaceID(rawValue: "below"), columns: [])]),
        layout: LayoutSettings(), windowPreviewsEnabled: false)
      defer { controller.releaseIdleOverviewResources() }
      // Another workspace in view: the opening's own zoom cannot simply run backward.
      controller.handleKey(.workspaceDown)
      controller.renderFrame(on: desk.monitorID, at: 1, interval: 1.0 / 120)
      controller.close()
      #expect(controller.previewClosingCount == 1, "\(controller.openingTransitionHistory)")
    }
  }

  @MainActor @Test func closingZoomsBackAWorkspaceWithATabbedColumn() throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      // Both windows as the tabs of one column: the second is hidden behind the first.
      let column = Column(windows: [desk.tiled, desk.floating], focusedWindow: 0, width: .fraction(0.33), display: .tabbed)
      let next = desk.addWindow(), last = desk.addWindow()
      let shown = Workspace(id: desk.shown.id,
        columns: [column, Column(window: next, width: .fraction(0.33)), Column(window: last, width: .fraction(0.5))])
      for id in [desk.tiled, next, last] { try desk.place(id, asIn: shown) }
      let controller = makeController(notificationCenter: NotificationCenter())
      controller.offscreenClock = { 0 }
      controller.open(snapshot: desk.snapshot([shown, Workspace(id: WorkspaceID(rawValue: "below"), columns: [])]),
        layout: LayoutSettings(), windowPreviewsEnabled: false)
      defer { controller.releaseIdleOverviewResources() }
      controller.handleKey(.workspaceDown)
      controller.renderFrame(on: desk.monitorID, at: 1, interval: 1.0 / 120)
      controller.close()
      #expect(controller.previewClosingCount == 1, "\(controller.openingTransitionHistory)")
    }
  }

  /// With the scroll settled, then while it runs. The daemon keeps the focused column in view, so a
  /// scroll that hides it lands back where it was, and one that keeps it lands where it was going.
  @MainActor @Test(arguments: [2, 0.05], [false, true])
  func closingZoomsOntoTheStripWhereItRests(drawnAt: TimeInterval, staysInView: Bool) throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      let ids = [desk.tiled, desk.floating, desk.addWindow()]
      var shown = Workspace(id: desk.shown.id, columns: ids.map {
        Column(window: $0, width: .fraction(staysInView ? 0.4 : 0.8))
      })
      shown.focusedColumn = staysInView ? 1 : 0
      for id in ids { try desk.place(id, asIn: shown) }
      var committed: [Double?] = []
      let controller = makeController(notificationCenter: NotificationCenter(),
        commitScrollOffsets: { committed.append($0[desk.monitorID]?[shown.id]) })
      controller.offscreenClock = { 0 }
      controller.open(snapshot: desk.snapshot([shown]), layout: LayoutSettings(), windowPreviewsEnabled: false)
      defer { controller.releaseIdleOverviewResources() }
      controller.handleKey(.right)
      controller.renderFrame(on: desk.monitorID, at: drawnAt, interval: 1.0 / 120)
      // The daemon moves the windows after this: they are still where the Overview left them.
      controller.close()
      #expect(controller.previewClosingCount == 1, "\(controller.openingTransitionHistory)")
      let offset = try #require(committed.first ?? nil)
      #expect(abs(offset - (staysInView ? 0.2 : 0)) < 1e-9)
    }
  }

  /// Without a picture of the desktop the windows are parked while the Overview is open, and return as
  /// it closes: straight back, or after another workspace was in view.
  @MainActor @Test(arguments: [false, true])
  func closingZoomsBackOntoParkedWindows(navigates: Bool) throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      let shown = Workspace(id: desk.shown.id, columns: desk.shown.columns)
      let controller = makeController(notificationCenter: NotificationCenter())
      controller.screenCaptureAccess = ScreenCaptureAccess(check: { false })
      controller.offscreenClock = { 0 }
      controller.open(snapshot: desk.snapshot([shown, Workspace(id: WorkspaceID(rawValue: "below"), columns: [])]),
        layout: LayoutSettings(), windowPreviewsEnabled: false)
      defer { controller.releaseIdleOverviewResources() }
      desk.park(desk.tiled)
      if navigates {
        controller.handleKey(.workspaceDown)
        controller.renderFrame(on: desk.monitorID, at: 1, interval: 1.0 / 120)
      }
      controller.close()
      #expect(controller.openingTransitionHistory.contains(navigates ? "close(preview" : "close(surface)"),
        "\(controller.openingTransitionHistory)")
    }
  }

  /// A window with a picture turns into its card and back; without one its card stands in throughout.
  @MainActor @Test(arguments: [true, false])
  func aZoomWithoutPreviewsShowsThePlainCards(hasPicture: Bool) throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let frame = try #require(desk.windows[desk.floating]?.frame)
    let picture = WindowPicture(contents: try makeRGBImage(width: 40, height: 30),
      size: CGSize(width: frame.width, height: frame.height), capturedAt: 0)
    let scene = try desk.zoomScene(pictures: hasPicture ? [desk.floating: picture] : [:], showsPictures: false)
    let card = CALayer()
    card.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
    scene.cover(at: 0) { $0 == desk.floating ? card : nil }
    let cover = try #require(card.superlayer)
    #expect(cover.opacity == (hasPicture ? 0 : 1), "The zoom starts on the windows")
    scene.setProgress(0.25)
    #expect(cover.opacity == (hasPicture ? 0.25 : 1))
    scene.animate(opening: true)
    #expect(cover.opacity == 1)
    #expect(scene.finishOpening() == [desk.tiled, desk.floating], "At rest the Overview's own cards show")
    scene.animate(opening: false)
    #expect(cover.opacity == (hasPicture ? 0 : 1))
  }

  @MainActor @Test func aScrollDuringTheOpeningSlidesTheZoomAlong() throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      let shown = Workspace(id: desk.shown.id, columns: [desk.tiled, desk.floating].map {
        Column(window: $0, width: .fraction(0.8))
      })
      for id in [desk.tiled, desk.floating] { try desk.place(id, asIn: shown) }
      let controller = makeController(notificationCenter: NotificationCenter())
      controller.offscreenClock = { 0 }
      controller.open(snapshot: desk.snapshot([shown]), layout: LayoutSettings(), windowPreviewsEnabled: false)
      // Left open, its motion would hold back the frame reads of every later test.
      defer { controller.close(); controller.releaseIdleOverviewResources() }
      controller.handleKey(.right)
      controller.renderFrame(on: desk.monitorID, at: 0.05, interval: 1.0 / 120)
      #expect(!controller.openingTransitionHistory.contains("interrupted"), "\(controller.openingTransitionHistory)")
    }
  }

  @MainActor @Test func aCarriedPictureMovesAsFarAsItsCard() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let scene = try desk.zoomScene(), picture = try #require(scene.layer.sublayers?.first)
    func card(_ projection: OverviewProjection) throws -> Rect {
      try #require(projection.workspaces.first?.windows.first { $0.windowID == desk.tiled }).frame
    }
    func projection(zoom: Double) -> OverviewProjection {
      projectOverview(snapshot: desk.snapshot([desk.shown]), monitorID: desk.monitorID,
        bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height),
        viewport: OverviewViewport(horizontalOffsets: [desk.shown.id: 0.1]), layout: LayoutSettings(), zoom: zoom)
    }
    let scrolled = projection(zoom: 0.5)
    #expect(scene.canCarry(to: scrolled) && !scene.canCarry(to: projection(zoom: 0.4)))
    scene.carry(to: scrolled)
    let slide = try #require(picture.animation(forKey: "overview-carry") as? CABasicAnimation)
    let moved = try #require(slide.toValue as? NSValue).pointValue, distance = try card(scrolled).x - card(scene.projection).x
    #expect(slide.isAdditive && distance != 0 && moved == NSPoint(x: distance, y: 0))

    let emptied = try desk.zoomScene()
    emptied.carry(to: projectOverview(snapshot: desk.snapshot([Workspace(id: desk.shown.id)]), monitorID: desk.monitorID,
      bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height), viewport: OverviewViewport(),
      layout: LayoutSettings(), zoom: 0.5))
    #expect(emptied.isCarried, "The pictures of windows closed during the zoom must leave at its end")
  }

  @MainActor @Test func closingDuringTheOpeningLeavesFromThePoseOnScreen() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let panel = OverviewPanel(monitorID: desk.monitorID, screen: desk.screen, usesCapturedDesktop: false,
      offscreen: true, delegate: makeController())
    defer { panel.close() }
    let opening = try desk.zoomScene()
    let desktop = try #require(opening.shownFrames[desk.floating])
    panel.presentSurfaceScene(opening, windowIDs: [desk.tiled, desk.floating])
    // Slow enough that the zoom has barely left the desktop when the closing replaces it.
    panel.finishSurfaceOpening(spring: stillSpring)
    let window = try #require(desk.windows[desk.floating]?.frame)
    let targets = computeLayout(workspace: desk.shown, viewport: desk.display, windows: Array(desk.windows.values),
      settings: LayoutSettings()) + [FrameAssignment(windowID: desk.floating, frame: window)]
    let closing = try #require(OverviewPreviewClosingScene(projection: opening.projection, workspaceID: desk.shown.id,
      screen: desk.screen, previews: [:], targets: targets, windows: desk.windows, focusedWindowID: desk.floating,
      floatingWindowIDs: [desk.floating], borderStyle: WindowBorderStyle(config: BordersConfig(enabled: true))))
    panel.hidePreviewScene(closing, fromRest: true, spring: stillSpring)
    let ring = try #require(closing.layer.sublayers?.first { $0.name == "ring" })
    let zoom = try #require(ring.animation(forKey: "overview-preview-close") as? CAAnimationGroup)
    let start = try #require(zoom.animations?.compactMap { $0 as? CABasicAnimation }
      .first { $0.keyPath == "transform" }?.fromValue as? NSValue).caTransform3DValue
    #expect(abs(start.m11 * window.width - desktop.width) < 2, "The card must not jump to its place in the Overview")
  }

  @MainActor @Test(arguments: [true, false])
  func aClosingSwipeFollowsTheFingersAfterAScroll(commit: Bool) throws {
    try withMotion {
      let desk = try UnshownDesk()
      defer { desk.close() }
      let controller = makeController(notificationCenter: NotificationCenter())
      controller.offscreenClock = { 0 }
      // Opened without its zoom, which would still be under way.
      AccessibilityDisplayOptions.shared.reduceMotion = true
      controller.open(snapshot: desk.snapshot([desk.shown, Workspace(id: WorkspaceID(rawValue: "below"), columns: [])]),
        layout: LayoutSettings(), windowPreviewsEnabled: false)
      AccessibilityDisplayOptions.shared.reduceMotion = false
      defer { controller.close(); controller.releaseIdleOverviewResources() }
      controller.handleKey(.workspaceDown)
      controller.renderFrame(on: desk.monitorID, at: 1, interval: 1.0 / 120)
      controller.handleSwipe(.began(opening: false))
      controller.handleSwipe(.changed(progress: 0.4))
      controller.handleSwipe(.ended(commit: commit))
      #expect(controller.openingTransitionHistory.contains("follows:true"), "\(controller.openingTransitionHistory)")
      #expect(controller.isOpen == !commit && controller.previewClosingCount == (commit ? 1 : 0))
    }
  }

  @MainActor @Test func aReleasedClosingSwipeGoesOnFromThePoseTheFingersHeld() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let panel = OverviewPanel(monitorID: desk.monitorID, screen: desk.screen, usesCapturedDesktop: false,
      offscreen: true, delegate: makeController())
    defer { panel.close() }
    let window = try #require(desk.windows[desk.floating]?.frame)
    let projection = projectOverview(snapshot: desk.snapshot([desk.shown]), monitorID: desk.monitorID,
      bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height), viewport: OverviewViewport(),
      layout: LayoutSettings(), zoom: 0.5)
    let targets = computeLayout(workspace: desk.shown, viewport: desk.display, windows: Array(desk.windows.values),
      settings: LayoutSettings()) + [FrameAssignment(windowID: desk.floating, frame: window)]
    func scene() throws -> OverviewPreviewClosingScene {
      try #require(OverviewPreviewClosingScene(projection: projection, workspaceID: desk.shown.id,
        screen: desk.screen, previews: [:], targets: targets, windows: desk.windows))
    }
    let held = try scene(), card = try #require(held.shownFrames[desk.floating])
    #expect(panel.beginPreviewClosing(held))
    #expect(panel.view.suppressedSurfaceWindowIDs == [desk.tiled, desk.floating], "No second copy of a card under the zoom")
    held.setProgress(0)
    #expect(abs(try #require(held.shownFrames[desk.floating]).width - window.width) < 0.5)
    held.setProgress(0.5)
    let scrolled = projectOverview(snapshot: desk.snapshot([desk.shown]), monitorID: desk.monitorID,
      bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height),
      viewport: OverviewViewport(workspaceOffset: 0.2), layout: LayoutSettings(), zoom: 0.5)
    let scrolledCard = try #require(scrolled.workspaces.first?.windows.first { $0.windowID == desk.floating }).frame
    let before = try #require(held.shownFrames[desk.floating])
    panel.moveScene(to: scrolled)
    #expect(abs(try #require(held.shownFrames[desk.floating]).minY - before.minY - (scrolledCard.y - card.minY) / 2) < 0.5,
      "A scroll still settling carries the card while the fingers rest")
    CATransaction.flush()

    let released = try scene()
    panel.hidePreviewScene(released, fromRest: false, spring: stillSpring)
    let starts = (released.layer.sublayers ?? []).compactMap {
      (($0.animation(forKey: "overview-preview-close") as? CAAnimationGroup)?.animations?
        .compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "transform" }?.fromValue as? NSValue)?
        .caTransform3DValue.m11
    }
    let middle = (card.width + window.width) / 2 / card.width
    #expect(starts.contains { abs($0 - middle) < 0.02 }, "\(starts) should hold \(middle)")
  }

  @MainActor @Test func aCancelledClosingSwipeWithoutPreviewsGivesTheCardsBack() async throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let panel = OverviewPanel(monitorID: desk.monitorID, screen: desk.screen, usesCapturedDesktop: false,
      offscreen: true, delegate: makeController())
    defer { panel.close() }
    let scene = try desk.zoomScene(showsPictures: false), brief = OverviewSpring(velocity: 0, remaining: 1, stiffness: 100_000)
    panel.presentSurfaceScene(scene, windowIDs: [desk.tiled, desk.floating])
    panel.finishSurfaceOpening(spring: brief)
    await panel.surfaceTask?.value
    #expect(panel.beginSurfaceClosing() && !panel.view.suppressedSurfaceWindowIDs.isEmpty)
    panel.setSurfaceProgress(0.5)
    panel.restoreSurfaceScene(spring: brief)
    await panel.surfaceTask?.value
    #expect(panel.view.suppressedSurfaceWindowIDs.isEmpty && scene.layer.superlayer == nil,
      "Copies left over the cards would keep old titles")
  }

  @MainActor @Test func theClosingZoomsRingLandsAsWideAsTheDesktops() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let window = try #require(desk.windows[desk.floating]?.frame)
    let projection = projectOverview(snapshot: desk.snapshot([desk.shown]), monitorID: desk.monitorID,
      bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height), viewport: OverviewViewport(),
      layout: LayoutSettings(), zoom: 0.5)
    let targets = computeLayout(workspace: desk.shown, viewport: desk.display, windows: Array(desk.windows.values),
      settings: LayoutSettings()) + [FrameAssignment(windowID: desk.floating, frame: window)]
    let scene = try #require(OverviewPreviewClosingScene(projection: projection, workspaceID: desk.shown.id,
      screen: desk.screen, previews: [:], targets: targets, windows: desk.windows, focusedWindowID: desk.floating,
      floatingWindowIDs: [desk.floating], borderStyle: WindowBorderStyle(config: BordersConfig(enabled: true))))
    scene.animate()
    let ring = try #require(scene.layer.sublayers?.first { $0.name == "ring" })
    #expect(CATransform3DIsIdentity(ring.transform) && ring.bounds.size == CGSize(width: window.width, height: window.height))
  }

  @MainActor @Test func reopeningDuringTheClosingZoomContinuesFromThePoseOnScreen() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let panel = OverviewPanel(monitorID: desk.monitorID, screen: desk.screen, usesCapturedDesktop: false,
      offscreen: true, delegate: makeController())
    defer { panel.close() }
    let first = try desk.zoomScene(), ids: Set = [desk.tiled, desk.floating]
    panel.presentSurfaceScene(first, windowIDs: ids)
    panel.finishSurfaceOpening()
    first.setProgress(1)
    CATransaction.flush()
    // Slow enough that the zoom has barely left the Overview when the next opening replaces it.
    #expect(panel.hideSurfaceSceneIfUnchanged(focusedWindowID: nil, fromRest: true, spring: stillSpring))

    let second = try desk.zoomScene(), card = try #require(second.layer.sublayers?.first)
    let desktop = card.frame.width
    panel.presentSurfaceScene(second, windowIDs: ids)
    panel.finishSurfaceOpening(spring: stillSpring)
    #expect(panel.glassView.alphaValue == 1 && panel.glassView.layer?.animation(forKey: "overview-glass-fade") == nil,
      "The glass hides the windows being parked again")
    let overview = try #require(second.projection.workspaces.first?.windows.first).frame.width
    let zoom = try #require(card.animation(forKey: "overview-surface") as? CAAnimationGroup)
    let start = try #require(zoom.animations?.compactMap { $0 as? CABasicAnimation }
      .first { $0.keyPath == "transform" }?.fromValue as? NSValue).caTransform3DValue
    #expect(abs(start.m11 * desktop - overview) < 2, "The card must leave from the closing zoom's pose")
  }

  @MainActor @Test func theOpeningPicturesDissolveOnTheirMovingCards() throws {
    let desk = try UnshownDesk()
    defer { desk.close() }
    let panel = OverviewPanel(monitorID: desk.monitorID, screen: desk.screen, usesCapturedDesktop: false,
      offscreen: true, delegate: makeController())
    defer { panel.close() }
    let scene = try desk.zoomScene(), picture = try #require(scene.layer.sublayers?.first)
    panel.presentSurfaceScene(scene, windowIDs: [desk.tiled, desk.floating])
    scene.setProgress(1)
    let rest = picture.position
    let scrolled = projectOverview(snapshot: desk.snapshot([desk.shown]), monitorID: desk.monitorID,
      bounds: Rect(x: 0, y: 0, width: desk.display.width, height: desk.display.height),
      viewport: OverviewViewport(horizontalOffsets: [desk.shown.id: 0.1]), layout: LayoutSettings(), zoom: 0.4)
    panel.invalidateSurfaceScene(ifProjectionChanged: scrolled)
    panel.moveScene(to: scrolled)
    let card = try #require(scrolled.workspaces.first?.windows.first { $0.windowID == desk.tiled }).frame
    #expect(picture.position == CGPoint(x: card.x, y: card.y) && picture.position != rest)
  }

  @Test func theClosingZoomLightsTheWindowThatGetsTheFocus() {
    let monitor = MonitorID(rawValue: 1), ids = [1, 2, 3].map { WindowID(rawValue: $0) }
    let shown = Workspace(id: WorkspaceID(rawValue: "shown"),
      columns: [Column(window: ids[0], width: .fraction(0.5)), Column(window: ids[1], width: .fraction(0.5))])
    let other = Workspace(id: WorkspaceID(rawValue: "other"), columns: [Column(window: ids[2], width: .fraction(0.5))])
    let snapshot = OverviewSnapshot(monitors: [Monitor(id: monitor, workspaces: [shown, other], activeWorkspace: shown.id)],
      monitorFrames: [:], windows: [:], activeMonitorID: monitor)
    #expect(overviewLandingFocus(
      chosen: .window(windowID: ids[1], monitorID: monitor, workspaceID: shown.id), in: snapshot) == ids[1])
    #expect(overviewLandingFocus(chosen: nil, in: snapshot) == ids[0], "A cancel leaves the focus where it was")
  }

  @Test func parkedWindowsZoomFromTheirPlaceInTheStrip() {
    let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let visible = (native: CGRect(x: 4, y: 34, width: 2552, height: 1356),
      target: CGRect(x: 500, y: 300, width: 1276, height: 678))
    // Parked at the left edge, its column is right of the visible one.
    let parked = CGRect(x: -1269, y: 34, width: 1270, height: 1356)
    let parkedTarget = CGRect(x: 1784, y: 300, width: 635, height: 678)
    #expect(overviewWindowIsParked(parked, in: screen))
    #expect(!overviewWindowIsParked(CGRect(x: 1800, y: 34, width: 1270, height: 1356), in: screen))
    #expect(overviewZoomSource(native: visible.native, target: visible.target, screen: screen,
      anchor: visible) == visible.native)
    #expect(overviewZoomSource(native: parked, target: parkedTarget, screen: screen, anchor: visible)
      == CGRect(x: 2572, y: 34, width: 1270, height: 1356))
    #expect(overviewZoomSource(native: parked, target: parkedTarget, screen: screen, anchor: nil) == nil)
  }

  @MainActor
  private func makeController(
    idlePreparationRequested: (@MainActor () -> Void)? = nil,
    notificationCenter: NotificationCenter = .default,
    commitScrollOffsets: @escaping OverviewController.ScrollCommitHandler = { _ in }
  ) -> OverviewController {
    OverviewController(
      focusWindow: { _, _, _, _ in }, focusWorkspace: { _, _ in },
      drop: { _, _, _, _, _ in }, activateMonitor: { _ in }, openStateChanged: { _ in },
      idlePreparationRequested: idlePreparationRequested ?? {},
      notificationCenter: notificationCenter, commitScrollOffsets: commitScrollOffsets)
  }

  private func waitForQueued(_ limiter: OverviewCaptureLimiter) async {
    for _ in 0..<1_000 {
      if await limiter.waitingCount == 1 { break }
      await Task.yield()
    }
  }

  private func makeRGBImage(width: Int, height: Int, draw: ((CGContext) -> Void)? = nil) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    draw?(context)
    return try #require(context.makeImage())
  }

  private func refresh(_ id: WindowID, width: Double = 650, height: Double = 350) -> RibbonProxyRefresh {
    RibbonProxyRefresh(id: id, appID: "app", processID: 42,
      frame: Rect(x: 0, y: 0, width: width, height: height), distance: 0)
  }

  @MainActor @Test func pressureRecoveryRequestsPreloadingWithoutAnotherOpening() {
    var preparations = 0
    let controller = makeController(idlePreparationRequested: { preparations += 1 },
      notificationCenter: NotificationCenter())
    controller.handleMemoryPressure(.normal)
    #expect(preparations == 0)
    controller.handleMemoryPressure(.warning)
    controller.handleMemoryPressure(.critical)
    controller.handleMemoryPressure(.normal)
    #expect(preparations == 1)
    controller.handleMemoryPressure(.normal)
    #expect(preparations == 1)
  }

  @Test func deniedCaptureStopsAllQueuedAndFutureAttempts() async {
    let limiter = OverviewCaptureLimiter(limit: 1)
    #expect(await limiter.acquire())
    let queued = Task { await limiter.acquire() }
    await waitForQueued(limiter)
    #expect(await limiter.waitingCount == 1)
    await limiter.release(error: NSError(domain: SCStreamErrorDomain, code: -3801))
    #expect(await queued.value == false)
    #expect(await limiter.authorizationDeclined)
    #expect(await limiter.acquire() == false)
  }

  @Test func cancelledWaiterFinishesWhileNativeCaptureIsStillPending() async {
    let limiter = OverviewCaptureLimiter(limit: 1)
    #expect(await limiter.acquire())
    let queued = Task { await limiter.acquire() }
    await waitForQueued(limiter)
    #expect(await limiter.waitingCount == 1)
    queued.cancel()
    #expect(await queued.value == false)
    await limiter.release()
    #expect(await limiter.acquire())
    await limiter.release()
  }

  @MainActor @Test func hungNativeCaptureFailsAtDeadlineInsteadOfHoldingTheSlot() async throws {
    await #expect(throws: OverviewCaptureTimeoutError.self) {
      try await withOverviewCaptureTimeout(seconds: 0.05) {
        // real-time: a capture that never answers, cut by the timeout under test
        try await Task.sleep(for: .seconds(60)); return 1
      }
    }
    #expect(try await withOverviewCaptureTimeout(seconds: 5) { 7 } == 7)
  }

  @MainActor @Test func timedOutCaptureReleasesTheLimiterSlotToQueuedCapture() async {
    let limiter = OverviewCaptureLimiter(limit: 1)
    #expect(await limiter.acquire())
    let queued = Task { await limiter.acquire() }
    await waitForQueued(limiter)
    do {
      _ = try await withOverviewCaptureTimeout(seconds: 0.05) {
        // real-time: a capture that never answers, cut by the timeout under test
        try await Task.sleep(for: .seconds(60)); return 1
      }
    } catch { await limiter.release(error: error as NSError) }
    #expect(await queued.value)
    #expect(await limiter.authorizationDeclined == false)
    await limiter.release()
  }

  @MainActor @Test func titleRasterCacheReusesLabelsAndBoundsMemory() throws {
    let cache = OverviewTitleCache(maximumBytes: 12_000)
    let id = WindowID(rawValue: 1)
    let label = try #require(cache.label(for: id, text: "Finder", fontSize: 13,
      maximumWidth: 200, scale: 2))
    for _ in 0..<120 {
      let repeated = try #require(cache.label(for: id, text: "Finder", fontSize: 13,
        maximumWidth: 200, scale: 2))
      #expect(repeated.image === label.image)
    }
    let smaller = try #require(cache.label(for: id, text: "Finder", fontSize: 10,
      maximumWidth: 200, scale: 2))
    #expect(smaller.image === label.image)
    #expect(abs(smaller.intrinsicSize.width - label.intrinsicSize.width * 10 / 13) < 0.001)
    #expect(cache.rasterizationCount == 1)
    let changed = try #require(cache.label(for: id, text: "Downloads", fontSize: 13,
      maximumWidth: 200, scale: 2))
    #expect(changed.image !== label.image)
    #expect(cache.rasterizationCount == 2)
    for value in 2..<50 {
      _ = cache.label(for: WindowID(rawValue: UInt64(value)), text: "Downloads",
        fontSize: 13, maximumWidth: 200, scale: 2)
      cache.trim()
      #expect(cache.byteCount <= 12_000)
    }
    cache.prune(windowIDs: [])
    #expect(cache.byteCount == 0)
  }

  @MainActor @Test func titlesInViewAreDrawnOncePastTheCacheLimit() {
    let limit = 4 * 1024 * 1024
    let ids = (1...60).map { WindowID(rawValue: UInt64($0)) }
    let windows = ids.map {
      Window(id: $0, appID: "test", title: "\($0.rawValue) " + String(repeating: "long title ", count: 40),
        frame: Rect(x: 0, y: 0, width: 200, height: 150))
    }
    let snapshot = OverviewSnapshot(monitors: [], monitorFrames: [:],
      windows: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }))
    let monitorID = MonitorID(rawValue: 1)
    let view = OverviewView(monitorID: monitorID, delegate: makeController())
    func render(_ shown: some Sequence<WindowID>, x: Double) {
      let cards = shown.map {
        OverviewWindowProjection(windowID: $0, frame: Rect(x: x, y: 0, width: 200, height: 150),
          layer: .tiled(columnIndex: 0, windowIndex: 0), isNativeFullscreen: false, canDrag: true)
      }
      let workspace = OverviewWorkspaceProjection(workspaceID: WorkspaceID(rawValue: "a"),
        frame: Rect(x: 0, y: 0, width: 800, height: 600), windows: cards)
      view.update(snapshot: snapshot, projection: OverviewProjection(monitorID: monitorID, workspaces: [workspace]),
        selection: nil, drag: nil, borderStyle: WindowBorderStyle(config: BordersConfig()),
        windowCornerRadius: 12, previews: [:], previewOpacities: [:])
      view.updateLayer()
    }
    for x in 0..<5 { render(ids, x: Double(x)) }
    #expect(view.titleRasterizationCount == ids.count)
    #expect(view.titleByteCount > limit)
    render(ids.prefix(2), x: 0)
    #expect(view.titleByteCount <= limit, "Titles out of view keep to the limit")
    render(ids.prefix(2), x: 1)
    #expect(view.titleRasterizationCount == ids.count, "The titles still in view were kept")
    render(ids, x: 0)
    view.discardPreviewImages()
    #expect(view.titleByteCount <= limit, "A closed Overview keeps to the limit")
  }

  @Test @MainActor
  func unchangedOverviewPresentationDoesNotRequestAnotherDraw() {
    let monitorID = MonitorID(rawValue: 1)
    let view = OverviewView(monitorID: monitorID, delegate: makeController())
    let snapshot = OverviewSnapshot(monitors: [], monitorFrames: [:], windows: [:])
    let projection = OverviewProjection(monitorID: monitorID, workspaces: [])
    func update(radius: Double) -> Bool {
      view.update(snapshot: snapshot, projection: projection, selection: nil, drag: nil,
        borderStyle: WindowBorderStyle(config: BordersConfig()),
        windowCornerRadius: radius, previews: [:], previewOpacities: [:])
    }
    #expect(update(radius: 12))
    #expect(update(radius: 12) == false)
    #expect(update(radius: 14))
  }

  @Test @MainActor
  func searchBarReservesABandOnlyWhenEnabled() {
    let view = OverviewView(monitorID: MonitorID(rawValue: 1), delegate: makeController())
    view.frame = NSRect(x: 0, y: 0, width: 1_200, height: 800)
    #expect(view.projectionBounds.minY > 0)
    #expect(!view.filterField.isHidden, "The bar invites typing before the first key")
    view.showsSearchBar = false
    #expect(view.projectionBounds == view.bounds && view.filterField.isHidden)
    view.filter = OverviewFilterPresentation(query: "mail", matchCount: 1)
    #expect(!view.filterField.isHidden, "Without the bar, the field still shows the query")
    let window = NSWindow(contentRect: view.frame, styleMask: [], backing: .buffered, defer: true)
    window.contentView = view
    window.makeFirstResponder(view.filterField)
    view.filter = OverviewFilterPresentation(query: "", matchCount: 0)
    #expect(view.filterField.isHidden)
    #expect(window.firstResponder === view.filterField, "Clearing the query keeps keyboard input")
  }

  @Test("Without Screen Recording, or anything that takes pictures, the Overview parks windows; permission is requested once")
  func overviewDegradesWithoutCapturePermission() {
    for (previews, animations, granted, parks) in [
      (true, true, true, false), (false, true, true, false), (true, false, true, false),
      (false, false, true, true), (true, true, false, true), (false, true, false, true),
    ] {
      #expect(overviewUsesWorkspaceParking(windowPreviewsEnabled: previews, animationsEnabled: animations,
        screenCaptureAccessGranted: granted) == parks, "\(previews) \(animations) \(granted)")
    }
    #expect(overviewShouldRequestCapturePermission(screenCaptureAccessGranted: false, hasRequestedPermission: false))
    #expect(!overviewShouldRequestCapturePermission(screenCaptureAccessGranted: false, hasRequestedPermission: true))
    #expect(!overviewShouldRequestCapturePermission(screenCaptureAccessGranted: true, hasRequestedPermission: false))
  }

  @Test
  func `Capture budget keeps recent windows sharp, reduces older ones, then drops`() {
    func entry(_ id: UInt64, bytes: Int, reducible: Bool, shown: TimeInterval) -> WindowCaptureBudgetEntry {
      WindowCaptureBudgetEntry(id: WindowID(rawValue: id), bytes: bytes, reducible: reducible, shownAt: shown)
    }
    let entries = [
      entry(1, bytes: 40, reducible: true, shown: 30),
      entry(2, bytes: 40, reducible: true, shown: 20),
      entry(3, bytes: 20, reducible: true, shown: 10),
      entry(4, bytes: 40, reducible: true, shown: 5),
      // Older but small enough to fit: still reduced, recency alone decides.
      entry(6, bytes: 3, reducible: true, shown: 1),
      // Already reduced: costs nothing against the cap and is kept.
      entry(7, bytes: 0, reducible: false, shown: 0),
      entry(5, bytes: 11, reducible: false, shown: 0),
    ]
    let plan = windowCaptureBudgetPlan(entries, limit: 90)
    #expect(plan.reduce == [3, 4, 6].map { WindowID(rawValue: $0) })
    #expect(plan.drop == [WindowID(rawValue: 5)])
    let roomy = windowCaptureBudgetPlan(entries, limit: 1_000)
    #expect(roomy.reduce.isEmpty && roomy.drop.isEmpty)
  }

  @Test
  func `Store reduces the least recently shown picture, then releases all under pressure`() async throws {
    func picture() throws -> WindowPicture {
      WindowPicture(contents: try makeRGBImage(width: 2_048, height: 2_048),
        size: CGSize(width: 1_024, height: 1_024), capturedAt: 1, pixelScale: 2)
    }
    let full = try picture()
    let store = WindowCaptureStore(byteLimit: full.byteCost + full.byteCost / 2, isMoving: { false })
    let old = WindowID(rawValue: 1), recent = WindowID(rawValue: 2)
    store.markShown([old], at: 1)
    store.setPicture(full, for: refresh(old, width: 1_024, height: 1_024))
    store.markShown([recent], at: 2)
    store.setPicture(try picture(), for: refresh(recent, width: 1_024, height: 1_024))
    store.waitForPixelWork()
    #expect(store.byteCount < full.byteCost + full.byteCost / 2)
    store.applyMemoryPressure(.critical)
    #expect(store.count == 0)
  }

  /// A WindowServer-layout capture (BGRA, premultiplied): runs of pixels, like window content.
  private func windowServerPicture(width: Int, height: Int) throws -> WindowPicture {
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: space, bitmapInfo: windowPixelsBitmapInfo.rawValue))
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt32.self)
    for index in 0..<(width * height) { pixels[index] = 0xFF00_0000 | UInt32(index / 16 & 0x00FF_FFFF) }
    return WindowPicture(contents: try #require(context.makeImage()),
      size: CGSize(width: width / 2, height: height / 2), capturedAt: 3, pixelScale: 2)
  }

  private func bytes(_ image: CGImage?) -> [UInt8] {
    guard let image, let context = CGContext(data: nil, width: image.width, height: image.height,
      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: image.colorSpace!,
      bitmapInfo: windowPixelsBitmapInfo.rawValue) else { return [] }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
      count: image.width * image.height * 4))
  }

  @Test
  func `Reduced picture restores its full pixels, size and colours`() throws {
    var full = try windowServerPicture(width: 1_300, height: 700)
    full.appID = "app"; full.processID = 42
    let reduced = try #require(full.reduced())
    #expect(reduced.isReduced && reduced.full != nil)
    let compressed = try #require(reduced.full?.data.count)
    #expect(compressed < full.byteCost)
    let restored = try #require(reduced.restored())
    #expect(!restored.isReduced && restored.buffer != nil)
    #expect(restored.size == full.size && restored.pixelScale == 2 && restored.capturedAt == 3)
    #expect(restored.appID == "app" && restored.processID == 42)
    #expect(restored.image?.colorSpace?.name == CGColorSpace.displayP3)
    #expect(bytes(restored.image) == bytes(full.image))
    // Reducing it again reuses the compressed pixels instead of compressing anew.
    #expect(restored.reduced()?.full?.data == reduced.full?.data)
    // And its own stand-in: no new scale for a picture not recaptured since.
    #expect(restored.reduced()?.image === reduced.image)
  }

  @Test
  func `Icons of quit apps are dropped with the pictures`() throws {
    let icon = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: windowPixelsBitmapInfo.rawValue)?.makeImage())
    let store = WindowCaptureStore()
    let alive = getpid(), gone = Int32.max
    store.setIcon(icon, for: alive)
    store.setIcon(icon, for: gone)
    store.retainPictures([])
    #expect(store.icon(alive) != nil)
    #expect(store.icon(gone) == nil)
  }

  @Test
  func `Cap holds three screens of the largest display`() async throws {
    let picture = try windowServerPicture(width: 1_300, height: 700)
    let screen = RibbonProxyScreen(displayID: 1, frame: Rect(x: 0, y: 0, width: 650, height: 350),
      visibleFrame: Rect(x: 0, y: 0, width: 650, height: 350), scale: 2)
    let store = WindowCaptureStore(byteLimit: picture.byteCost, isMoving: { false })
    store.fit([screen])
    for id in 1...3 { store.setPicture(picture, for: refresh(WindowID(rawValue: UInt64(id)))) }
    // Fitted to the screen, the cap keeps all three sharp.
    store.waitForPixelWork()
    #expect(store.reducedCount == 0)
    store.fit([])
    store.waitForPixelWork()
    #expect(store.reducedCount == 2)
  }

  @Test
  func `Memory pressure keeps two screens' worth of pictures full`() async throws {
    let picture = try windowServerPicture(width: 1_300, height: 700)
    let window = refresh(WindowID(rawValue: 1))
    let screen = RibbonProxyScreen(displayID: 1, frame: Rect(x: 0, y: 0, width: 650, height: 350),
      visibleFrame: Rect(x: 0, y: 0, width: 650, height: 350), scale: 2)
    let kept = WindowCaptureStore(byteLimit: picture.byteCost * 2, isMoving: { false })
    kept.setPicture(picture, for: window)
    kept.applyMemoryPressure(.warning, screens: [screen])
    let quartered = WindowCaptureStore(byteLimit: picture.byteCost * 2, isMoving: { false })
    quartered.setPicture(picture, for: window)
    quartered.applyMemoryPressure(.warning, screens: [])
    quartered.waitForPixelWork(); kept.waitForPixelWork()
    #expect(quartered.reducedCount == 1 && kept.reducedCount == 0)
  }

  @Test
  func `Store restores only the reduced pictures the cap keeps full`() async throws {
    let picture = try windowServerPicture(width: 1_300, height: 700)
    let store = WindowCaptureStore(byteLimit: picture.byteCost + picture.byteCost / 2, isMoving: { false })
    let first = WindowID(rawValue: 1), second = WindowID(rawValue: 2)
    store.markShown([first], at: 1)
    store.setPicture(picture, for: refresh(first))
    store.markShown([second], at: 2)
    store.setPicture(try windowServerPicture(width: 1_300, height: 700), for: refresh(second))
    store.waitForPixelWork()
    #expect(store.picture(first)?.isReduced == true)
    // Not the most recent: restoring it would not fit, so it stays reduced.
    #expect(store.restore([first]).isEmpty)
    store.waitForPixelWork()
    #expect(store.picture(first)?.isReduced == true)
    // Shown again: it is restored, and the other one gives up its full resolution.
    store.markShown([first], at: 3)
    #expect(store.restore([first]) == [first])
    store.waitForPixelWork()
    #expect(store.picture(first)?.isReduced == false && store.picture(first)?.capturedAt == 3)
    #expect(store.picture(second)?.isReduced == true)
  }

  @Test
  func `Reduced picture keeps its point size for every consumer`() throws {
    var picture = WindowPicture(contents: try makeRGBImage(width: 2_048, height: 1_024),
      size: CGSize(width: 1_024, height: 512), capturedAt: 7, pixelScale: 2)
    picture.appID = "app"; picture.processID = 42
    let reducedBytes = try #require(picture.reducedByteCost)
    let reduced = try #require(picture.reduced())
    #expect(reduced.isReduced && reduced.reducedByteCost == nil)
    #expect(reduced.size == picture.size && reduced.capturedAt == 7)
    #expect(reduced.pixelScale == 1 && reduced.byteCost == reducedBytes)
    #expect(reduced.appID == "app" && reduced.processID == 42)
    #expect(ribbonProxyPictureMatches(captured: reduced.size, native: Rect(x: 0, y: 0, width: 1_024, height: 512)))
  }

  /// Memory the system may take back, but until then as real as any: no footprint counts it.
  private func volatileBytes() throws -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO_PURGEABLE), $0, &count)
      }
    }
    try #require(result == KERN_SUCCESS)
    return Int(info.purgeable_volatile_resident)
  }

  @Test
  func `Reducing and blurring pictures leaves no copy of them behind`() throws {
    let picture = try windowServerPicture(width: 3_000, height: 2_000)
    // The reading covers the whole process, where other tests keep pictures too: only a leak grows on every pass.
    var growth = Int.max
    for _ in 0..<5 where growth >= picture.byteCost {
      let before = try volatileBytes()
      for _ in 0..<4 {
        try autoreleasepool {
          let image = try #require(windowServerPicture(width: 3_000, height: 2_000).image)
          let shown = WindowPicture(contents: image, size: picture.size, capturedAt: 1, pixelScale: 2)
          _ = try #require(shown.reduced())
          _ = try #require(overviewBlurredPreview(image))
        }
      }
      growth = try volatileBytes() - before
    }
    #expect(growth < picture.byteCost)
  }

  @Test
  func `Blurred title band copy is small and keeps the picture aspect`() throws {
    let image = try makeRGBImage(width: 1_600, height: 1_000) { context in
      context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 800, height: 1_000))
    }
    let blurred = try #require(overviewBlurredPreview(image))
    #expect(blurred.width == 256 && blurred.height == 160)
    // The band asked for, from the top, blurred across the edge.
    let band = try #require(overviewBlurredPreview(
      makeRGBImage(width: 1_600, height: 1_000) { context in
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 500, width: 800, height: 500))
      }, rows: 0...0.25))
    let color = NSBitmapImageRep(cgImage: band)
    let (left, edge) = (try #require(color.colorAt(x: 40, y: 2)), try #require(color.colorAt(x: 128, y: 2)))
    #expect(band.height == 40 && left.redComponent > 0.5 && left.alphaComponent == 1)
    #expect(edge.redComponent > 0.3 && edge.redComponent < left.redComponent)
  }

  @Test(arguments: [0...0.25, 0.3...0.6, 0.8...1] as [ClosedRange<CGFloat>])
  func `A band blurs as it does in the whole picture`(rows: ClosedRange<CGFloat>) throws {
    let image = try makeRGBImage(width: 1_600, height: 1_000) { context in
      for row in 0..<25 {
        context.setFillColor(CGColor(red: CGFloat(row * 7 % 10) / 10, green: CGFloat(row) / 25, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: row * 30, y: row * 40, width: 900, height: 40))
      }
    }
    func pixels(_ image: CGImage) throws -> [UInt8] {
      let data = try #require(image.dataProvider?.data as Data?)
      return (0..<image.height).flatMap { data[($0 * image.bytesPerRow)..<($0 * image.bytesPerRow + image.width * 4)] }
    }
    let band = try #require(overviewBlurredRows(image, rows: rows))
    let whole = try #require(overviewBlurredRows(image, rows: 0...1))
    let same = try #require(whole.cropping(to: CGRect(x: 0, y: (CGFloat(whole.height) * rows.lowerBound).rounded(.down),
      width: CGFloat(band.width), height: CGFloat(band.height))))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let copy = try #require(CGContext(data: nil, width: band.width, height: band.height, bitsPerComponent: 8,
      bytesPerRow: band.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    func drawn(_ image: CGImage) throws -> [UInt8] {
      copy.clear(CGRect(x: 0, y: 0, width: band.width, height: band.height))
      copy.draw(image, in: CGRect(x: 0, y: 0, width: band.width, height: band.height))
      let image = try #require(copy.makeImage())
      return try pixels(image)
    }
    let difference = zip(try drawn(band), try drawn(same)).map { abs(Int($0) - Int($1)) }.max()
    #expect(difference ?? 255 <= 2)
  }

  @Test
  func `Preview reveal fades in and respects reduced motion`() {
    #expect(overviewPreviewOpacity(startedAt: 10, now: 10, reduceMotion: false) == 0)
    #expect(overviewPreviewOpacity(startedAt: 10, now: 10.1, reduceMotion: false) < 0.25)
    let midpoint = overviewPreviewOpacity(startedAt: 10, now: 10.225, reduceMotion: false)
    #expect(midpoint > 0.45 && midpoint < 0.55)
    #expect(overviewPreviewOpacity(startedAt: 10, now: 10.45, reduceMotion: false) == 1)
    #expect(overviewPreviewOpacity(startedAt: 10, now: 10, reduceMotion: true) == 1)
  }

}
