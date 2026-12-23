import AppKit
import CoreGraphics
import DefiConfig
import DefiCore
import DefiModel
import Testing
import ScreenCaptureKit
@testable import DefiMacOS
@testable import DefiUI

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
    scene.animate(duration: 0.22)
    #expect(abs(item.frame.width - scene.layer.bounds.width) < 0.5)
    #expect(abs(item.frame.height - scene.layer.bounds.height) < 0.5)
    #expect(item.frame.origin == .zero)
    #expect(item.cornerRadius == 0)
    // A scale would stretch the cropped wallpaper: the card grows its bounds instead.
    #expect(CATransform3DIsIdentity(item.transform))
  }

  @MainActor @Test func closingZoomsBackAWorkspaceWithAFloatingWindow() throws {
    let options = AccessibilityDisplayOptions.shared, reduceMotion = options.reduceMotion
    options.reduceMotion = false
    defer { options.reduceMotion = reduceMotion }
    let screen = try #require(NSScreen.main)
    let number = try #require(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
    let monitorID = MonitorID(rawValue: number.uint64Value), origin = overviewScreenOrigin(screen)
    let display = Rect(x: origin.x, y: origin.y, width: screen.frame.width, height: screen.frame.height)
    // Never ordered in: WindowServer knows their frames and the desktop shows nothing.
    let natives = (0..<2).map { _ in
      NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    }
    defer { for native in natives { native.close() } }
    for native in natives { native.isReleasedWhenClosed = false }
    let tiled = WindowID(rawValue: UInt64(natives[0].windowNumber))
    let floating = WindowID(rawValue: UInt64(natives[1].windowNumber))
    let shown = Workspace(id: WorkspaceID(rawValue: "shown"), columns: [Column(window: tiled, width: .fraction(0.5))],
      floatingWindows: [floating])
    let below = Workspace(id: WorkspaceID(rawValue: "below"), columns: [])
    var windows = [
      tiled: Window(id: tiled, appID: "test", title: "Tiled", frame: display, processID: getpid()),
      floating: Window(id: floating, appID: "test", title: "Floating",
        frame: Rect(x: display.x + 80, y: display.y + 90, width: 400, height: 300), processID: getpid()),
    ]
    windows[floating]?.floating = true
    let column = try #require(computeLayout(workspace: shown, viewport: display, windows: Array(windows.values),
      settings: LayoutSettings()).first?.frame)
    for (native, frame) in zip(natives, [column, try #require(windows[floating]?.frame)]) {
      native.setFrame(NSRect(x: frame.x, y: (NSScreen.screens.first?.frame.height ?? 0) - frame.y - frame.height,
        width: frame.width, height: frame.height), display: false)
    }
    let controller = makeController(notificationCenter: NotificationCenter())
    var time = 0.0
    controller.offscreenClock = { time }
    controller.open(snapshot: OverviewSnapshot(
      monitors: [Monitor(id: monitorID, workspaces: [shown, below], activeWorkspace: shown.id)],
      monitorFrames: [monitorID: display], windows: windows, activeMonitorID: monitorID),
      layout: LayoutSettings(), windowPreviewsEnabled: false)
    defer { controller.releaseIdleOverviewResources() }
    // Another workspace in view: the opening's own zoom cannot simply run backward.
    controller.handleKey(.workspaceDown)
    time = 1
    controller.renderFrame(on: monitorID, at: time, interval: 1.0 / 120)
    controller.close()
    #expect(controller.previewClosingCount == 1, "\(controller.openingTransitionHistory)")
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
    notificationCenter: NotificationCenter = .default
  ) -> OverviewController {
    OverviewController(
      focusWindow: { _, _, _, _ in }, focusWorkspace: { _, _ in },
      drop: { _, _, _, _, _ in }, activateMonitor: { _ in }, openStateChanged: { _ in },
      idlePreparationRequested: idlePreparationRequested ?? {},
      notificationCenter: notificationCenter, commitScrollOffsets: { _ in })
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
      #expect(cache.byteCount <= 12_000)
    }
    cache.prune(windowIDs: [])
    #expect(cache.byteCount == 0)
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

  @Test("Without previews or Screen Recording the Overview parks windows; permission is requested once")
  func overviewDegradesWithoutCapturePermission() {
    #expect(overviewUsesWorkspaceParking(windowPreviewsEnabled: false, screenCaptureAccessGranted: true))
    #expect(overviewUsesWorkspaceParking(windowPreviewsEnabled: true, screenCaptureAccessGranted: false))
    #expect(!overviewUsesWorkspaceParking(windowPreviewsEnabled: true, screenCaptureAccessGranted: true))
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
    #expect(store.picture(old)?.isReduced == true && store.picture(recent)?.isReduced == false)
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

  @Test
  func `Blurred title band copy is small and keeps the picture aspect`() throws {
    let image = try makeRGBImage(width: 1_600, height: 1_000) { context in
      context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 800, height: 1_000))
    }
    let blurred = try #require(overviewBlurredPreview(image))
    #expect(blurred.width == 256 && blurred.height == 160)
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
