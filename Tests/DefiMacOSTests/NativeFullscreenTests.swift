import ApplicationServices
import CoreGraphics
import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Foundation
import QuartzCore
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct NativeFullscreenTests {
  private let monitor = MonitorSnapshot(
    id: MonitorID(rawValue: 1),
    frame: Rect(x: 0, y: 23, width: 1_512, height: 959),
    physicalFrame: Rect(x: 0, y: 0, width: 1_512, height: 982)
  )

  struct DetectionCase: CustomTestStringConvertible, Sendable {
    let name: String
    let windows: [Window]
    var surfaces: [CGWindowRecord] = []
    var lastFocused: [Int32: WindowID] = [:]
    let fullscreen: Set<WindowID>

    var testDescription: String { name }
  }

  static let visible = Rect(x: 0, y: 23, width: 1_512, height: 959)
  static let physical = Rect(x: 0, y: 0, width: 1_512, height: 982)

  static func window(_ id: UInt64, _ frame: Rect, processID: Int32 = 10, floating: Bool = false) -> Window {
    Window(id: WindowID(rawValue: id), appID: "app", title: "Window \(id)", frame: frame, processID: processID,
      floating: floating)
  }

  static func surface(
    _ id: CGWindowID, _ frame: Rect, processID: Int32 = 10, ownerName: String = "", layer: Int = 0,
    title: String = "", onscreen: Bool = true
  ) -> CGWindowRecord {
    CGWindowRecord(id: id, processID: processID, ownerName: ownerName, layer: layer, title: title, frame: frame,
      isOnscreen: onscreen)
  }

  static let menuBand = Rect(x: 0, y: 0, width: 1_512, height: 33)
  static let belowBand = Rect(x: 0, y: 33, width: 1_512, height: 949)
  static let detectionCases = [
    DetectionCase(name: "a window covering the physical screen", windows: [window(1, physical)],
      fullscreen: [WindowID(rawValue: 1)]),
    DetectionCase(name: "duplicate observations of one window", windows: [window(1, physical), window(1, physical)],
      fullscreen: [WindowID(rawValue: 1)]),
    DetectionCase(name: "a visible-frame window alone", windows: [window(1, visible)],
      lastFocused: [10: WindowID(rawValue: 1)], fullscreen: []),
    DetectionCase(name: "a late fullscreen surface for the focused window", windows: [window(1, visible)],
      surfaces: [surface(99, physical)], lastFocused: [10: WindowID(rawValue: 1)], fullscreen: [WindowID(rawValue: 1)]),
    DetectionCase(name: "a visible frame and picture in picture",
      windows: [window(1, visible), window(2, Rect(x: 900, y: 500, width: 400, height: 300), floating: true)],
      fullscreen: []),
    DetectionCase(name: "a maximized surface without the menu band", windows: [window(1, visible)],
      surfaces: [surface(99, visible)], fullscreen: []),
    DetectionCase(name: "adjacent surfaces covering the screen", windows: [window(1, visible)],
      surfaces: [surface(99, belowBand), surface(100, menuBand)], fullscreen: [WindowID(rawValue: 1)]),
    DetectionCase(name: "stale offscreen surfaces behind a visible parent", windows: [window(1, visible)],
      surfaces: [surface(99, belowBand, onscreen: false), surface(100, menuBand, onscreen: false),
        surface(1, visible, title: "Window 1")], lastFocused: [10: WindowID(rawValue: 1)], fullscreen: []),
    DetectionCase(name: "an edge-to-edge tiled window with an offscreen menu band", windows: [window(1, belowBand)],
      surfaces: [surface(100, menuBand, onscreen: false), surface(1, belowBand, onscreen: true)],
      lastFocused: [10: WindowID(rawValue: 1)], fullscreen: []),
    DetectionCase(name: "leftover offscreen split surfaces are not fullscreen", windows: [window(1, belowBand)],
      surfaces: [surface(100, menuBand, onscreen: false), surface(1, belowBand, onscreen: false)],
      lastFocused: [10: WindowID(rawValue: 1)], fullscreen: []),
    DetectionCase(name: "a helper surface picks the process's last focused window",
      windows: [window(1, visible), window(2, visible)], surfaces: [surface(99, physical)],
      lastFocused: [10: WindowID(rawValue: 2)], fullscreen: [WindowID(rawValue: 2)]),
    DetectionCase(name: "an ambiguous helper surface does not guess", windows: [window(1, visible), window(2, visible)],
      surfaces: [surface(99, physical)], fullscreen: []),
    DetectionCase(name: "an exact surface wins over stale process focus",
      windows: [window(1, visible), window(2, physical)], surfaces: [surface(2, physical)],
      lastFocused: [10: WindowID(rawValue: 1)], fullscreen: [WindowID(rawValue: 2)]),
    DetectionCase(name: "a remapped surface keeps the logical window identity", windows: [window(99, physical)],
      lastFocused: [10: WindowID(rawValue: 1)], fullscreen: [WindowID(rawValue: 1)]),
  ]

  @Test(arguments: detectionCases)
  func `Native fullscreen detection matches surfaces to the right window`(_ scenario: DetectionCase) {
    #expect(nativeFullscreenWindowIDs(windows: scenario.windows, cgWindows: scenario.surfaces, monitors: [monitor],
      lastFocusedWindowByProcess: scenario.lastFocused) == scenario.fullscreen)
  }

  @NavigationActor @Test
  func `Discovery grace bridges delayed fullscreen recognition`() throws {
    let config = Config(), fullscreenID = WindowID(rawValue: 2)
    let windows = (1...3).map { Self.window(UInt64($0), monitor.frame) }
    var state = RuntimeState(config: config)
    state.attachMonitor(monitor.id)
    for window in windows { try discoverWindow(window, decision: RuleDecision(), state: &state) }
    let originalColumnIndex = try #require(
      state.monitors[0].workspaces[0].columns.firstIndex { $0.windows.contains(fullscreenID) })

    let missingIDs: Set<WindowID> = [WindowID(rawValue: 1), WindowID(rawValue: 3)]
    let initialRetention = retainedWindowIDsWithinGracePeriod(missingIDs, previousDeadlines: [:], now: 10)
    let delayedRetention = retainedWindowIDsWithinGracePeriod(
      missingIDs, previousDeadlines: initialRetention.deadlines, now: 10.7)
    #expect(delayedRetention.windowIDs == missingIDs)

    let target = try #require(state.windows[fullscreenID])
    reconcileWindows(
      windows.filter { $0.id == fullscreenID || delayedRetention.windowIDs.contains($0.id) },
      config: config, state: &state)
    let detected = nativeFullscreenWindowIDs(
      windows: [target], cgWindows: [Self.surface(99, monitor.physicalFrame, title: "Fullscreen")],
      monitors: [monitor], lastFocusedWindowByProcess: [10: fullscreenID])
    reconcileWindows([target], config: config, nativeFullscreenWindowIDs: detected, state: &state)
    let platform = MacOSPlatform()
    platform.targetFrames[fullscreenID] = target.frame
    platform.updateNativeFullscreenWindowIDs(detected)
    platform.apply([FrameAssignment(windowID: fullscreenID, frame: monitor.frame)])

    #expect(detected == [fullscreenID])
    #expect(state.nativeFullscreenWindowIDs == [fullscreenID])
    #expect(state.nativeFullscreenTiledPlacements[fullscreenID]?.columnIndex == originalColumnIndex)
    #expect(Set(state.windows.keys) == Set([1, 2, 3].map { WindowID(rawValue: $0) }))
  }

  @Test(arguments: [true, false])
  func `Active fullscreen window requires an onscreen surface`(isOnscreen: Bool) {
    let windowID = WindowID(rawValue: 1)
    let surface = Self.surface(1, Self.belowBand, title: "Video", onscreen: isOnscreen)
    let hiddenMenuBand = Self.surface(99, Self.menuBand, onscreen: false)
    #expect(activeNativeFullscreenWindowIDs(
      processIDsByWindowID: [windowID: 10], cgWindows: [surface, hiddenMenuBand], monitors: [monitor]
    ) == (isOnscreen ? [windowID] : []))
  }

  @NavigationActor @Test
  func `Fullscreen skips automatic focus but honors explicit activation after layout`() {
    let windowID = WindowID(rawValue: 1), platform = MacOSPlatform()
    platform.updateNativeFullscreenWindowIDs([windowID])
    var result: NativeFocusResult?
    #expect(platform.focus(windowID, completion: { result = $0 }) == nil)
    #expect(result == .completedWithoutMutation)

    platform.nativeFullscreenActivationWindowID = WindowID(rawValue: 2)
    #expect(platform.focus(windowID) == nil)
    #expect(platform.nativeFullscreenActivationWindowID == WindowID(rawValue: 2))

    platform.nativeFullscreenActivationWindowID = windowID
    platform.stageWindowBorderSelection(windowID, enqueuePresentation: false)
    result = nil
    // Past the fullscreen guard, an unobserved window fails on its missing AX element.
    platform.apply([], focusWindowIDAfterCommit: windowID, focusCompletionAfterCommit: { result = $0 })
    #expect(result == .failed)
    #expect(platform.nativeFullscreenActivationWindowID == nil)
  }

  @NavigationActor @Test
  func `Frame application preserves fullscreen target`() {
    let windowID = WindowID(rawValue: 1), original = Self.physical, platform = MacOSPlatform()
    platform.targetFrames[windowID] = original
    platform.updateNativeFullscreenWindowIDs([windowID])
    platform.apply([FrameAssignment(windowID: windowID, frame: Rect(x: 100, y: 100, width: 600, height: 700))])
    #expect(platform.targetFrames[windowID] == original)
  }

  @NavigationActor @Test
  func `Fullscreen exit starts frame settlement`() {
    let windowID = WindowID(rawValue: 1), platform = MacOSPlatform()
    platform.updateNativeFullscreenWindowIDs([windowID])
    #expect(platform.initialFrameSettlementRemaining(for: windowID) != nil)
    platform.updateNativeFullscreenWindowIDs([])
    #expect(platform.initialFrameSettlementRemaining(for: windowID) != nil)
  }

  @MainActor @Test
  func placeholderBadgeDrawsItsContent() throws {
    let image = try #require(nativeFullscreenPlaceholderBadge(appID: "com.apple.finder", title: "Notes",
      width: 352, scale: 2, selected: true))
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    #expect((0..<(image.width * image.height)).filter { pixels[$0 * 4] > 128 }.count > 200)
    // Its icon's shadow fades out before the edge: nothing is cut.
    #expect((0..<image.width).allSatisfy { pixels[$0 * 4 + 3] == 0 })
  }

  @NavigationActor @Test
  func `A fullscreen slot draws its card once per look, whatever its size or workspace`() throws {
    let platform = MacOSPlatform(), id = WindowID(rawValue: 9_100_001)
    platform.updateNativeFullscreenWindowIDs([id])
    let monitor = WindowProxyMonitor(viewport: Rect(x: 0, y: 0, width: 800, height: 600), windowIDs: [id])
    func card(width: Double = 1400, title: String = "Notes", selected: Bool) throws -> NativeFullscreenPlaceholderCard {
      platform.desiredSelectedWindowID = selected ? id : nil
      platform.nativeFullscreenRibbonPlaceholders = [id: NativeFullscreenPlaceholder(windowID: id,
        monitorID: MonitorID(rawValue: 1), appID: "com.apple.finder", title: title,
        frame: Rect(x: 0, y: 0, width: width, height: 900))]
      return try #require(platform.nativeFullscreenProxies(monitor, from: [:]).first?.card)
    }
    let selected = try card(selected: true), plain = try card(selected: false)
    #expect(selected.badge !== plain.badge && selected.surface === plain.surface)
    // Both looks are one size, so the icon and the title stay in place when the slot gains or loses the focus.
    #expect(selected.badge.height == plain.badge.height && selected.badge.width == plain.badge.width)
    // Its workspace leaves the screen and comes back.
    platform.nativeFullscreenRibbonPlaceholders = [:]
    #expect(platform.nativeFullscreenProxies(monitor, from: [:]).isEmpty)
    #expect(try card(selected: true).badge === selected.badge && card(selected: false).badge === plain.badge)
    // The slot's panel shows the same card, though AppKit rounds its size up.
    let slot = try card(width: 1400.2, selected: true)
    let panel = try #require(NativeFullscreenPlaceholderCards.shared.card(appID: "com.apple.finder", title: "Notes",
      size: CGSize(width: 1401, height: 900), scale: slot.scale, accentColor: slot.accentColor, for: id, selected: true))
    #expect(panel.badge === slot.badge && panel.surface === slot.surface)
    #expect(try card(width: 700, selected: true).badge === selected.badge)
    // At most a badge and a thumbnail: never a bitmap of the slot.
    #expect(selected.badge.width * selected.badge.height + selected.surface.width * selected.surface.height < 1_000_000)
    #expect(try card(title: "Other", selected: true).badge !== selected.badge)
    platform.updateNativeFullscreenWindowIDs([])
    platform.nativeFullscreenRibbonPlaceholders = [:]
    _ = platform.nativeFullscreenProxies(monitor, from: [:])
    #expect(try card(selected: true).badge !== selected.badge)
  }

  @NavigationActor @Test
  func `A card's layer shows its selection and gives way when its window comes back`() throws {
    let presenter = RibbonProxyPresenter(display: 0), layer = presenter.makeLayer()
    let id = WindowID(rawValue: 9_100_002), frame = Rect(x: 0, y: 0, width: 1400, height: 900)
    func style(card selected: Bool?) throws {
      let card = try selected.map { try #require(NativeFullscreenPlaceholderCards.shared.card(
        appID: "com.apple.finder", title: "Notes", size: CGSize(width: 1400, height: 900), scale: 2,
        accentColor: 0x7aa2f7, for: id, selected: $0)) }
      _ = presenter.style(layer, for: RibbonProxyWindow(id: id, appID: "com.apple.finder", processID: 1,
        from: frame, to: frame, card: card), selected: selected == true, dimFrom: 0, leaves: false)
    }
    func sublayer(_ name: String) -> CALayer? { layer.sublayers?.first { $0.name == name } }
    try style(card: false)
    #expect(sublayer("card")?.borderWidth == 1 && sublayer("content")?.isHidden == true)
    try style(card: true)
    #expect(sublayer("card")?.borderWidth == 2)
    #expect(sublayer("card")?.borderColor == srgbCGColor(argb: 0x7aa2f7, alpha: 1))
    let badge = try #require(ribbonProxySublayerFrames(layer, size: CGSize(width: 1400, height: 900), borderStyle: nil)
      .first { $0.0.name == "badge" }?.1)
    #expect(badge.midX == 700 && abs(badge.midY - 450) <= 0.5 && badge.width == 460)
    try style(card: nil)
    #expect(sublayer("card") == nil && sublayer("badge") == nil && sublayer("content")?.isHidden == false)
  }

  @MainActor @Test(.enabled(if: desktopVisibleTestsRun, "Shows real placeholder panels on screen"))
  func `Placeholder manager tracks only current fullscreen slots`() {
    var reads = 0
    let manager = NativeFullscreenPlaceholderManager(readWindows: { reads += 1; return [] })
    // One command lays out, focuses and activates: one WindowServer read serves them all.
    #expect(manager.onScreenWindows().isEmpty && manager.onScreenWindows().isEmpty && reads == 1)
    let windowID = WindowID(rawValue: 1), siblingID = WindowID(rawValue: 2), otherID = WindowID(rawValue: 3)
    func slot(_ id: WindowID, monitor: UInt64, _ title: String, x: Double) -> NativeFullscreenPlaceholder {
      NativeFullscreenPlaceholder(windowID: id, monitorID: MonitorID(rawValue: monitor),
        appID: "com.apple.TextEdit", title: title, frame: Rect(x: x, y: 100, width: 600, height: 700))
    }
    let placeholders = [
      slot(windowID, monitor: 1, "Document", x: 100),
      slot(siblingID, monitor: 1, "Sibling", x: 800),
      slot(otherID, monitor: 2, "Other monitor", x: 1_600),
    ]
    let allIDs = Set(placeholders.map(\.windowID))
    // A monitor showing a fullscreen Space orders nothing in: it would land on that Space.
    manager.sync(Array(placeholders.dropFirst()), selectedWindowID: siblingID, stackingWindowID: nil,
      suppressedMonitorIDs: [MonitorID(rawValue: 1)], accentColor: 0xffc0_99ff)
    #expect(manager.visibleWindowIDs == [otherID])

    manager.sync(placeholders, selectedWindowID: windowID, stackingWindowID: nil, accentColor: 0xffc0_99ff)
    #expect(manager.visibleWindowIDs == allIDs)

    // Panels already on the desktop stay there, out of sight, for the way back.
    manager.sync(placeholders, selectedWindowID: windowID, stackingWindowID: nil,
      suppressedMonitorIDs: [MonitorID(rawValue: 1)], accentColor: 0xffc0_99ff)
    #expect(manager.visibleWindowIDs == allIDs)

    manager.sync([], selectedWindowID: nil, stackingWindowID: nil, accentColor: 0xffc0_99ff)
    #expect(manager.visibleWindowIDs.isEmpty)
    manager.hide()
  }

  @Test
  func `Fullscreen exit observation converges within the 750 ms grace`() {
    let windowID = WindowID(rawValue: 1)
    let entered = stabilizedNativeFullscreenWindowIDs(
      detectedWindowIDs: [windowID], previousExitDeadlines: [:], explicitlyRemovedWindowIDs: [], now: 10)
    let gap = stabilizedNativeFullscreenWindowIDs(
      detectedWindowIDs: [], previousExitDeadlines: entered.exitDeadlines, explicitlyRemovedWindowIDs: [], now: 10.5)
    let exited = stabilizedNativeFullscreenWindowIDs(
      detectedWindowIDs: [], previousExitDeadlines: gap.exitDeadlines, explicitlyRemovedWindowIDs: [], now: 10.75)

    #expect(gap.windowIDs == [windowID])
    #expect(gap.exitDeadlines[windowID] == 11.25)
    #expect(exited.windowIDs == [windowID])
    #expect(stabilizedNativeFullscreenWindowIDs(detectedWindowIDs: [],
      previousExitDeadlines: exited.exitDeadlines, explicitlyRemovedWindowIDs: [], now: 11.25).windowIDs.isEmpty)
  }

  @Test
  func `Mission Control is told apart by its Spaces bar`() {
    let spacesBar = Self.surface(1, Rect(x: 0, y: 0, width: 1_512, height: 220),
      processID: 5, ownerName: "WindowManager", layer: 14)
    let backdrop = Self.surface(2, monitor.physicalFrame, processID: 5, ownerName: "WindowManager", layer: -2_147_483_622)
    let strip = Self.surface(3, Rect(x: 0, y: 80, width: 200, height: 800),
      processID: 5, ownerName: "WindowManager", layer: 14)
    #expect(missionControlIsShown(cgWindows: [backdrop, spacesBar], monitors: [monitor]))
    #expect(!missionControlIsShown(cgWindows: [backdrop, strip], monitors: [monitor]))
    #expect(!missionControlIsShown(cgWindows: [
      Self.surface(4, monitor.physicalFrame, processID: 5, ownerName: "WindowManager", layer: 14),
    ], monitors: [monitor]))
    #expect(!missionControlIsShown(cgWindows: [
      Self.surface(1, spacesBar.frame, processID: 5, ownerName: "WindowManager", layer: 14, onscreen: false),
    ], monitors: [monitor]))
  }

  @Test
  func `Fullscreen exit ends once the window is back at its own size`() {
    let windowID = WindowID(rawValue: 1)
    let entered = stabilizedNativeFullscreenWindowIDs(
      detectedWindowIDs: [windowID], previousExitDeadlines: [:], explicitlyRemovedWindowIDs: [], now: 10)
    func stabilize(_ frame: Rect) -> Set<WindowID> {
      let record = Self.surface(1, frame, processID: 7)
      return stabilizedNativeFullscreenWindowIDs(
        detectedWindowIDs: [], previousExitDeadlines: entered.exitDeadlines, explicitlyRemovedWindowIDs: [],
        restoredWindowIDs: restoredNativeFullscreenWindowIDs(cgWindows: [record], monitors: [monitor]), now: 10.1
      ).windowIDs
    }
    #expect(stabilize(Self.physical) == [windowID])
    // Mid Space switch, WindowServer reports the fullscreen surface on screen, offset sideways.
    #expect(stabilize(Rect(x: 738, y: 0, width: 1_512, height: 982)) == [windowID])
    #expect(stabilize(Rect(x: 762, y: 37, width: 746, height: 895)).isEmpty)
  }

  @Test
  func `Fullscreen identity follows the detected window and survives an inactive space while the process covers the display`() {
    let stale = WindowID(rawValue: 1), fullscreen = WindowID(rawValue: 2), processID: Int32 = 10
    #expect(retainedNativeFullscreenProcessIDsByWindowID(detectedWindowIDs: [fullscreen], previous: [stale: processID],
      observedProcessIDs: [stale: processID, fullscreen: processID], fullscreenProcessIDs: [processID],
      explicitlyRemovedWindowIDs: []) == [fullscreen: processID])
    let retained = retainedNativeFullscreenProcessIDsByWindowID(detectedWindowIDs: [], previous: [stale: processID],
      observedProcessIDs: [:], fullscreenProcessIDs: [processID], explicitlyRemovedWindowIDs: [])
    #expect(retained == [stale: processID])
  }

  @Test
  func `A fullscreen window on a hidden Space stays while its app shows another window on the desktop`() {
    let hidden = Self.surface(79, Self.physical, title: "full.txt", onscreen: false)
    let desktop = Self.surface(46, Rect(x: 12, y: 42, width: 469, height: 714), title: "other.txt")
    let records = [hidden, desktop], fullscreen = WindowID(rawValue: 79)
    func retained(_ records: [CGWindowRecord], processID: Int32 = 10) -> [WindowID: Int32] {
      retainedNativeFullscreenProcessIDsByWindowID(detectedWindowIDs: [], previous: [fullscreen: processID],
        observedProcessIDs: [:],
        fullscreenProcessIDs: nativeFullscreenProcessIDs(cgWindows: records, monitors: [monitor]),
        fullscreenSurfaceProcessIDs: nativeFullscreenSurfaceProcessIDs(cgWindows: records, monitors: [monitor]),
        explicitlyRemovedWindowIDs: [])
    }

    #expect(nativeFullscreenProcessIDs(cgWindows: records, monitors: [monitor]).isEmpty)
    #expect(retained(records) == [fullscreen: 10])
    #expect(retained(records, processID: 11).isEmpty)
    #expect(retained([desktop]).isEmpty)
  }

  @Test
  func `Closed window is not retained as fullscreen by leftover offscreen menu and tiled surfaces`() {
    let leftover = [
      Self.surface(1, Self.menuBand, onscreen: false),
      Self.surface(2, Self.belowBand, onscreen: false),
    ]
    let processes = nativeFullscreenProcessIDs(cgWindows: leftover, monitors: [monitor])
    #expect(processes.isEmpty)
    #expect(retainedNativeFullscreenProcessIDsByWindowID(
      detectedWindowIDs: [],
      previous: [WindowID(rawValue: 99): 10],
      observedProcessIDs: [:],
      fullscreenProcessIDs: processes,
      explicitlyRemovedWindowIDs: []
    ).isEmpty)

    // Space metadata still retains a real split-surface fullscreen window on a hidden Space
    // until it is explicitly removed or disappears from WindowServer.
    let fullscreen = WindowID(rawValue: 99)
    #expect(retainedNativeFullscreenProcessIDsByWindowID(
      detectedWindowIDs: [fullscreen],
      previous: [fullscreen: 10],
      observedProcessIDs: [fullscreen: 10],
      fullscreenProcessIDs: [],
      confirmedFullscreenWindowIDs: [fullscreen],
      explicitlyRemovedWindowIDs: []
    ) == [fullscreen: 10])
    #expect(retainedNativeFullscreenProcessIDsByWindowID(
      detectedWindowIDs: [fullscreen],
      previous: [fullscreen: 10],
      observedProcessIDs: [fullscreen: 10],
      fullscreenProcessIDs: [],
      confirmedFullscreenWindowIDs: [fullscreen],
      explicitlyRemovedWindowIDs: [fullscreen]
    ).isEmpty)
  }

  @Test
  func `A restored window WindowServer no longer lists closed while no daemon ran`() {
    let hidden = Self.surface(79, Self.physical, title: "full.txt", onscreen: false)
    let restored: Set<WindowID> = [WindowID(rawValue: 79), WindowID(rawValue: 80)]
    #expect(missingWindowIDs(restored, cgWindows: [hidden]) == [WindowID(rawValue: 80)])
    #expect(missingWindowIDs(restored, cgWindows: nil).isEmpty)
  }

  @Test
  func `Element fullscreen keeps the browser window it ordered out`() {
    let browser = Self.surface(108, Rect(x: -999, y: 42, width: 1_000, height: 657),
      processID: 7, title: "Page", onscreen: false)
    let confirmed = { (fullscreen: Bool) in
      retentionConfirmedWindowIDs(processID: 7, records: [browser], listedInInventory: { _ in false },
        processShowsNativeFullscreen: fullscreen)
    }

    #expect(confirmed(true) == [WindowID(rawValue: 108)])
    #expect(confirmed(false).isEmpty)
    #expect(retentionConfirmedWindowIDs(processID: 7, records: [browser], listedInInventory: nil,
      processShowsNativeFullscreen: false) == [WindowID(rawValue: 108)])
  }

  @Test
  func `Fullscreen space retains focus resources from masked spaces`() {
    let visibleID = WindowID(rawValue: 1), maskedID = WindowID(rawValue: 2), removedID = WindowID(rawValue: 3)
    #expect(fullscreenMaskedWindowIDs(
      previousWindowIDs: [visibleID, maskedID, removedID],
      nativeFullscreenWindowIDs: [visibleID], explicitlyRemovedWindowIDs: [removedID]
    ) == [visibleID, maskedID])
    #expect(fullscreenMaskedWindowIDs(
      previousWindowIDs: [visibleID, maskedID], nativeFullscreenWindowIDs: [], explicitlyRemovedWindowIDs: []
    ).isEmpty)
  }

  @Test
  func `Closing a fullscreen window keeps the desktop's windows until its Space is back`() {
    let fullscreenID = WindowID(rawValue: 1), desktopID = WindowID(rawValue: 2)
    let masked = { (deadline: TimeInterval, now: TimeInterval) in
      fullscreenMaskedWindowIDs(previousWindowIDs: [fullscreenID, desktopID], nativeFullscreenWindowIDs: [],
        explicitlyRemovedWindowIDs: [fullscreenID], desktopIsReturning: now < deadline)
    }
    let closed = desktopReturnDeadline(previous: 0, previousFullscreenWindowIDs: [fullscreenID],
      closedWindowIDs: [fullscreenID], now: 10)
    let next = desktopReturnDeadline(previous: closed, previousFullscreenWindowIDs: [],
      closedWindowIDs: [fullscreenID], now: 10.3)

    #expect(masked(closed, 10) == [desktopID])
    #expect(masked(next, 10.3) == [desktopID])
    #expect(masked(next, 10.75).isEmpty)
    #expect(desktopReturnDeadline(previous: 0, previousFullscreenWindowIDs: [],
      closedWindowIDs: [desktopID], now: 10) == 0)
  }
}

struct SkyLightSpaceObserverTests {
  private static func observer(
    spaces: [SkyLightDisplaySpace]? = nil,
    types: [UInt64: Int] = [:],
    displayUUIDs: [MonitorID: String] = [:],
    windowSpaces: [UInt32: [UInt64]] = [:],
    windowSpacesAvailable: Bool = true
  ) -> SkyLightSpaceObserver {
    SkyLightSpaceObserver(
      displaySpaces: { spaces },
      spaceType: { types[$0] },
      displayUUID: { displayUUIDs[$0] },
      spaceIDsForWindow: { windowSpacesAvailable ? (windowSpaces[$0] ?? []) : nil }
    )
  }

  private static let offline = observer(windowSpacesAvailable: false)

  @Test
  func `A fullscreen Space is told apart from a desktop Space`() {
    let desktop = MonitorID(rawValue: 1), fullscreen = MonitorID(rawValue: 2)
    let observer = Self.observer(
      spaces: [
        SkyLightDisplaySpace(displayUUID: "DISPLAY-1", currentSpaceType: 0, currentSpaceID: 1),
        SkyLightDisplaySpace(displayUUID: "DISPLAY-2", currentSpaceType: fullscreenSpaceType, currentSpaceID: 2),
      ],
      displayUUIDs: [desktop: "display-1", fullscreen: "DISPLAY-2"]
    )

    #expect(observer.fullscreenDisplayIDs(among: [desktop, fullscreen]) == [fullscreen])
    #expect(observer.fullscreenDisplayIDs(among: [desktop]) == [])
  }

  @Test
  func `Each display reports its own Space type`() {
    let displays = (1...3).map { MonitorID(rawValue: UInt64($0)) }
    let observer = Self.observer(
      spaces: [
        SkyLightDisplaySpace(displayUUID: "A", currentSpaceType: fullscreenSpaceType, currentSpaceID: 1),
        SkyLightDisplaySpace(displayUUID: "B", currentSpaceType: 0, currentSpaceID: 2),
        SkyLightDisplaySpace(displayUUID: "C", currentSpaceType: fullscreenSpaceType, currentSpaceID: 3),
      ],
      displayUUIDs: [displays[0]: "A", displays[1]: "B", displays[2]: "C"]
    )

    #expect(observer.fullscreenDisplayIDs(among: Set(displays)) == [displays[0], displays[2]])
    #expect(observer.fullscreenDisplayIDs(among: [displays[1]]) == [])
  }

  @Test
  func `A shared Main Space row applies across displays when separate Spaces are off`() {
    let displays = [MonitorID(rawValue: 1), MonitorID(rawValue: 2)]
    let observer = Self.observer(
      spaces: [SkyLightDisplaySpace(displayUUID: "Main", currentSpaceType: fullscreenSpaceType, currentSpaceID: 9)],
      displayUUIDs: [displays[0]: "UUID-1", displays[1]: "UUID-2"]
    )

    #expect(observer.fullscreenDisplayIDs(among: Set(displays)) == Set(displays))
  }

  @Test
  func `Malformed display rows or unknown Space IDs fall back`() {
    let monitorID = MonitorID(rawValue: 7), mapped = Self.observer(displayUUIDs: [monitorID: "DISPLAY-7"])
    #expect(SkyLightSpaceParser.displaySpaces(from: []) == [])
    #expect(SkyLightSpaceParser.displaySpaces(from: [
      ["Display Identifier": "DISPLAY-7", "Current Space": ["type": 4] as NSDictionary],
    ]) == [SkyLightDisplaySpace(displayUUID: "DISPLAY-7", currentSpaceType: 4, currentSpaceID: nil)])
    #expect(SkyLightSpaceParser.displaySpaces(from: [
      ["Display Identifier": "DISPLAY-7", "Current Space": ["id64": 42] as NSDictionary],
    ]) == [SkyLightDisplaySpace(displayUUID: "DISPLAY-7", currentSpaceType: nil, currentSpaceID: 42)])
    #expect(SkyLightSpaceParser.displaySpaces(from: [["Display Identifier": "DISPLAY-7"]]) == nil)
    #expect(SkyLightSpaceParser.displaySpaces(from: [["Current Space": ["type": 4] as NSDictionary]]) == nil)
    #expect(SkyLightSpaceParser.displaySpaces(from: [
      ["Display Identifier": "DISPLAY-7", "Current Space": NSDictionary()],
    ]) == nil)
    #expect(mapped.fullscreenDisplayIDs(among: [monitorID]) == nil)
    #expect(Self.offline.fullscreenDisplayIDs(among: [monitorID]) == nil)
  }

  @Test
  func `Windows in a fullscreen Space are told apart from desktop windows`() {
    let desktop = WindowID(rawValue: 10), fullscreen = WindowID(rawValue: 20), both = WindowID(rawValue: 30)
    let observer = Self.observer(
      types: [5: 0, 6: fullscreenSpaceType],
      windowSpaces: [10: [5], 20: [6], 30: [5, 6]]
    )

    #expect(observer.fullscreenWindowIDs(among: [desktop, fullscreen, both]) == [fullscreen, both])
    #expect(observer.fullscreenWindowIDs(among: [desktop]) == [])
    #expect(Self.offline.fullscreenWindowIDs(among: [fullscreen]) == nil)
  }

  @Test
  func `Only a window on a desktop its display does not show counts as elsewhere`() {
    let ids = (10...15).map { WindowID(rawValue: $0) }
    func elsewhere(_ spaces: [SkyLightDisplaySpace]?) -> Set<WindowID> {
      // On each desktop, on both, closed, in full screen, and on the second display.
      Self.observer(spaces: spaces, windowSpaces: [10: [1], 11: [2], 12: [1, 2], 13: [], 14: [3], 15: [7]])
        .windowIDsOnOtherDesktops(among: Set(ids))
    }
    func display(_ current: UInt64, type: Int = 0) -> SkyLightDisplaySpace {
      SkyLightDisplaySpace(displayUUID: "A", currentSpaceType: type, currentSpaceID: current, desktopSpaceIDs: [1, 2])
    }
    let second = SkyLightDisplaySpace(displayUUID: "B", currentSpaceType: 0, currentSpaceID: 7, desktopSpaceIDs: [7, 8])
    #expect(elsewhere([display(1), second]) == [ids[1]])
    #expect(elsewhere([display(2), second]) == [ids[0]])
    #expect(elsewhere([display(3, type: fullscreenSpaceType), second]).isEmpty, "Full screen only covers the desktop")
    #expect(elsewhere([second]).isEmpty && elsewhere(nil).isEmpty)
    #expect(SkyLightSpaceParser.displaySpaces(from: [[
      "Display Identifier": "A", "Current Space": ["id64": 1, "type": 0] as NSDictionary,
      "Spaces": [["id64": 1, "type": 0], ["ManagedSpaceID": 2, "type": 0], ["id64": 3, "type": 4]] as [NSDictionary],
    ]]) == [display(1)])
  }

  @Test
  func `Space metadata names a fullscreen display the surface list misses`() {
    let monitorID = MonitorID(rawValue: 42)
    let observer = Self.observer(
      spaces: [SkyLightDisplaySpace(displayUUID: "DISPLAY-42", currentSpaceType: fullscreenSpaceType,
        currentSpaceID: nil)],
      displayUUIDs: [monitorID: "DISPLAY-42"]
    )

    #expect(monitorsShowingFullscreenSpace(
      [WindowID(rawValue: 1): 10],
      cgWindowInfos: [], spaceObserver: observer, displayIDs: [monitorID]
    ) == [monitorID])
    #expect(monitorsShowingFullscreenSpace(
      [WindowID(rawValue: 1): 10],
      cgWindowInfos: [], spaceObserver: Self.offline, displayIDs: [monitorID]
    ).isEmpty)
  }

  @Test
  func `Main display row maps on two-display setups and partial window query failures do not void the set`() {
    let main = MonitorID(rawValue: 1), secondary = MonitorID(rawValue: 2)
    let observer = Self.observer(
      spaces: [
        SkyLightDisplaySpace(displayUUID: "Main", currentSpaceType: fullscreenSpaceType, currentSpaceID: nil),
        SkyLightDisplaySpace(displayUUID: "DISPLAY-2", currentSpaceType: 0, currentSpaceID: nil),
      ],
      types: [6: fullscreenSpaceType],
      displayUUIDs: [main: "DISPLAY-1", secondary: "DISPLAY-2"],
      windowSpaces: [1: [6]]
    )
    #expect(observer.fullscreenDisplayIDs(among: [main, secondary], mainDisplayID: main) == [main])
    #expect(observer.fullscreenWindowIDs(among: [WindowID(rawValue: 1), WindowID(rawValue: 99)]) == [WindowID(rawValue: 1)])
    // When Space IDs resolve but every spaceType lookup fails, return nil so callers fall back.
    let missingTypes = Self.observer(types: [:], windowSpaces: [1: [6]])
    #expect(missingTypes.fullscreenWindowIDs(among: [WindowID(rawValue: 1)]) == nil)
  }

  @Test
  func `Untitled HTML5 element-fullscreen companion windows are filtered out`() {
    let monitor = MonitorSnapshot(
      id: MonitorID(rawValue: 1),
      frame: Rect(x: 0, y: 25, width: 2560, height: 1415),
      physicalFrame: Rect(x: 0, y: 0, width: 2560, height: 1440),
      name: "Main"
    )
    let browserID = WindowID(rawValue: 8786)
    let companionID = WindowID(rawValue: 8868)
    let browser = Window(
      id: browserID, appID: "com.apple.Safari",
      title: "Big Buck Bunny - YouTube", frame: Rect(x: 0, y: 25, width: 1270, height: 1344),
      processID: 42
    )
    let companion = Window(
      id: companionID, appID: "com.apple.Safari",
      title: "", frame: monitor.physicalFrame,
      processID: 42
    )

    let filtered = elementFullscreenCompanionWindowIDs(
      windows: [browser, companion],
      previousWindowIDs: [browserID],
      lastFocusedWindowByProcess: [42: browserID],
      monitors: [monitor],
      fullscreenSpaceWindowIDs: [companionID]
    )
    #expect(filtered == [companionID])

    // A previously known desktop window that enters fullscreen is never filtered out.
    let keptWhenKnown = elementFullscreenCompanionWindowIDs(
      windows: [browser, companion],
      previousWindowIDs: [browserID, companionID],
      lastFocusedWindowByProcess: [42: browserID],
      monitors: [monitor],
      fullscreenSpaceWindowIDs: [companionID]
    )
    #expect(keptWhenKnown.isEmpty)

    // On startup or restart (empty previousWindowIDs), untitled fullscreen windows are kept.
    let keptOnStartup = elementFullscreenCompanionWindowIDs(
      windows: [browser, companion],
      previousWindowIDs: [],
      lastFocusedWindowByProcess: [42: browserID],
      monitors: [monitor],
      fullscreenSpaceWindowIDs: [companionID]
    )
    #expect(keptOnStartup.isEmpty)

    // Focusing another managed window of the same process preserves the original companion-to-host
    // binding, and only that host is exempted from restoration.
    let secondBrowserID = WindowID(rawValue: 8799)
    let secondBrowser = Window(
      id: secondBrowserID, appID: "com.apple.Safari",
      title: "Docs", frame: Rect(x: 1280, y: 25, width: 1270, height: 1344),
      processID: 42
    )
    let cgRecordsForHost = [
      CGWindowRecord(id: 8786, processID: 42, ownerName: "Safari", layer: 0,
        title: "Big Buck Bunny - YouTube", frame: browser.frame, isOnscreen: true),
      CGWindowRecord(id: 8799, processID: 42, ownerName: "Safari", layer: 0,
        title: "Docs", frame: secondBrowser.frame, isOnscreen: true),
      CGWindowRecord(id: 8868, processID: 42, ownerName: "Safari", layer: 0,
        title: "", frame: monitor.physicalFrame, isOnscreen: false),
    ]
    let initialHosts = resolvedCompanionFullscreenHosts(
      activeCompanionIDs: [companionID],
      previous: [:],
      cgWindows: cgRecordsForHost,
      windows: [browser, secondBrowser],
      lastFocusedWindowByProcess: [42: browserID]
    )
    #expect(initialHosts == [companionID: browserID])
    let preservedHosts = resolvedCompanionFullscreenHosts(
      activeCompanionIDs: [companionID],
      previous: initialHosts,
      cgWindows: cgRecordsForHost,
      windows: [browser, secondBrowser],
      lastFocusedWindowByProcess: [42: secondBrowserID]
    )
    #expect(preservedHosts == [companionID: browserID])

    // While the off-Space companion window still lives in a fullscreen Space, its process stays
    // fullscreen even though the host browser window is visible on the desktop Space.
    let cgRecords = [
      CGWindowRecord(id: 8786, processID: 42, ownerName: "Safari", layer: 0,
        title: "Big Buck Bunny - YouTube", frame: browser.frame, isOnscreen: true),
      CGWindowRecord(id: 8868, processID: 42, ownerName: "Safari", layer: 0,
        title: "", frame: monitor.physicalFrame, isOnscreen: false),
    ]
    let observer = Self.observer(types: [9: fullscreenSpaceType], windowSpaces: [8868: [9]])
    let companions = elementFullscreenCompanions(
      cgWindows: cgRecords, monitors: [monitor], spaceObserver: observer
    )
    #expect(companions.processIDs == [42] && companions.windowIDs == [companionID])
    // When SkyLight is unavailable, the public fallback still recognizes an off-Space untitled
    // full-display layer-0 window whose process owns another window, while ignoring onscreen ones.
    let offlineCompanions = elementFullscreenCompanions(
      cgWindows: cgRecords, monitors: [monitor], spaceObserver: Self.offline
    )
    #expect(offlineCompanions.processIDs == [42] && offlineCompanions.windowIDs == [companionID])
    let onscreenOnly = [
      CGWindowRecord(id: 8786, processID: 42, ownerName: "Safari", layer: 0,
        title: "Big Buck Bunny - YouTube", frame: browser.frame, isOnscreen: true),
      CGWindowRecord(id: 8868, processID: 42, ownerName: "Safari", layer: 0,
        title: "", frame: monitor.physicalFrame, isOnscreen: true),
    ]
    let offlineOnscreen = elementFullscreenCompanions(
      cgWindows: onscreenOnly, monitors: [monitor], spaceObserver: Self.offline
    )
    #expect(offlineOnscreen.processIDs.isEmpty && offlineOnscreen.windowIDs.isEmpty)
  }

  @Test
  func `A video window back on the desktop no longer holds its browser fullscreen`() {
    let monitor = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 25, width: 2560, height: 1415),
      physicalFrame: Rect(x: 0, y: 0, width: 2560, height: 1440))
    let browser = Window(id: WindowID(rawValue: 10), appID: "com.apple.Safari", title: "Video",
      frame: Rect(x: 12, y: 42, width: 1260, height: 431), processID: 42)
    let video = WindowID(rawValue: 20)
    func fullscreen(_ observer: SkyLightSpaceObserver) -> Set<WindowID> {
      let records = [
        NativeFullscreenTests.surface(10, browser.frame, processID: 42, title: "Video"),
        NativeFullscreenTests.surface(20, monitor.physicalFrame, processID: 42),
      ]
      let returned = returnedCompanionWindowIDs(among: [video], cgWindows: records, monitors: [monitor],
        spaceObserver: observer)
      let surfaces = records.filter { !returned.contains(WindowID(rawValue: UInt64($0.id))) }
      let detected = nativeFullscreenWindowIDs(windows: [browser], cgWindows: surfaces, monitors: [monitor],
        lastFocusedWindowByProcess: [42: browser.id])
      return Set(retainedNativeFullscreenProcessIDsByWindowID(
        detectedWindowIDs: detected, previous: [browser.id: 42], observedProcessIDs: [browser.id: 42],
        fullscreenProcessIDs: nativeFullscreenProcessIDs(cgWindows: surfaces, monitors: [monitor]),
        fullscreenSurfaceProcessIDs: nativeFullscreenSurfaceProcessIDs(cgWindows: surfaces, monitors: [monitor]),
        explicitlyRemovedWindowIDs: []).keys)
    }
    func observer(shown: UInt64, video: UInt64) -> SkyLightSpaceObserver {
      Self.observer(
        spaces: [SkyLightDisplaySpace(displayUUID: "A", currentSpaceType: nil, currentSpaceID: shown)],
        types: [1: 0, 4: fullscreenSpaceType], displayUUIDs: [monitor.id: "A"], windowSpaces: [20: [video]])
    }

    #expect(fullscreen(observer(shown: 4, video: 4)) == [browser.id], "The video plays")
    #expect(fullscreen(observer(shown: 4, video: 1)) == [browser.id], "The video window left its Space, the desktop still slides in")
    #expect(fullscreen(observer(shown: 1, video: 4)).isEmpty, "The desktop is back before the video window left its Space")
    #expect(fullscreen(observer(shown: 1, video: 1)).isEmpty, "The video window is on the desktop for its last frames")
    #expect(returnedCompanionWindowIDs(among: [video],
      cgWindows: [NativeFullscreenTests.surface(20, monitor.physicalFrame, processID: 42, onscreen: false)],
      monitors: [monitor], spaceObserver: observer(shown: 1, video: 4)).isEmpty, "The user went back to the desktop mid-video")
    #expect(fullscreen(Self.offline) == [browser.id], "Without Space metadata, the surface decides as before")
  }

  @Test
  func `A video below the notch holds its browser fullscreen, a tiled window there does not`() {
    let monitor = MonitorSnapshot(id: MonitorID(rawValue: 1), frame: Rect(x: 0, y: 38, width: 1728, height: 1079),
      physicalFrame: Rect(x: 0, y: 0, width: 1728, height: 1117), notchHeight: 32)
    let belowNotch = Rect(x: 0, y: 32, width: 1728, height: 1085)
    let browser = WindowID(rawValue: 10), video = WindowID(rawValue: 20)
    func records(videoOnscreen: Bool) -> [CGWindowRecord] {
      [NativeFullscreenTests.surface(10, Rect(x: 12, y: 50, width: 800, height: 340), processID: 42, title: "Video"),
        NativeFullscreenTests.surface(20, belowNotch, processID: 42, onscreen: videoOnscreen)]
    }
    func observer(shown: UInt64, video: UInt64) -> SkyLightSpaceObserver {
      Self.observer(
        spaces: [SkyLightDisplaySpace(displayUUID: "A", currentSpaceType: nil, currentSpaceID: shown)],
        types: [1: 0, 4: fullscreenSpaceType], displayUUIDs: [monitor.id: "A"], windowSpaces: [20: [video]])
    }
    func companions(_ observer: SkyLightSpaceObserver, videoOnscreen: Bool = true) -> Set<WindowID> {
      elementFullscreenCompanions(cgWindows: records(videoOnscreen: videoOnscreen), monitors: [monitor],
        spaceObserver: observer).windowIDs
    }
    func returned(shown: UInt64) -> Set<WindowID> {
      returnedCompanionWindowIDs(among: [video], cgWindows: records(videoOnscreen: true), monitors: [monitor],
        spaceObserver: observer(shown: shown, video: 4))
    }
    func newlyListed(subrole: String) -> Set<WindowID> {
      elementFullscreenCompanionWindowIDs(
        windows: [Window(id: browser, appID: "com.apple.Safari", title: "Video", frame: records(videoOnscreen: true)[0].frame, processID: 42),
          Window(id: video, appID: "com.apple.Safari", title: "", frame: belowNotch, subrole: subrole, processID: 42)],
        previousWindowIDs: [browser], lastFocusedWindowByProcess: [42: browser], monitors: [monitor])
    }
    func active(videoOnscreen: Bool) -> Set<WindowID> {
      activeNativeFullscreenWindowIDs(processIDsByWindowID: [browser: 42], companionHosts: [video: browser],
        cgWindows: records(videoOnscreen: videoOnscreen), monitors: [monitor])
    }

    #expect(companions(observer(shown: 4, video: 4)) == [video])
    #expect(companions(observer(shown: 1, video: 1)).isEmpty, "A tiled window filling the area below the notch")
    #expect(companions(Self.offline, videoOnscreen: false).isEmpty, "Without Space metadata, it could be a tiled window")
    #expect(newlyListed(subrole: kAXDialogSubrole) == [video], "Listed before macOS moves it to its Space")
    #expect(newlyListed(subrole: kAXStandardWindowSubrole).isEmpty)
    #expect(returned(shown: 4).isEmpty)
    #expect(returned(shown: 1) == [video])
    #expect(active(videoOnscreen: true) == [browser])
    #expect(active(videoOnscreen: false).isEmpty, "The user went back to the desktop mid-video")
  }

  @Test
  func `A fullscreen window back on the desktop is told apart from a video's host`() {
    let display = CGRect(x: 0, y: 0, width: 2_560, height: 1_440)
    let browser = WindowID(rawValue: 10), video = WindowID(rawValue: 20)
    func returned(_ frame: CGRect, hosts: [WindowID: WindowID] = [:], _ observer: SkyLightSpaceObserver) -> Set<WindowID> {
      returnedFullscreenWindowIDs(among: [browser: MonitorID(rawValue: 1)], videoWindowHosts: hosts, cgWindowInfos: [[
        kCGWindowNumber as String: 10, kCGWindowLayer as String: 0,
        kCGWindowBounds as String: frame.dictionaryRepresentation,
      ] as NSDictionary], displayFrame: { $0.rawValue == 1 ? display : display.offsetBy(dx: 2_560, dy: 0) }, spaceObserver: observer)
    }
    let slot = CGRect(x: 12, y: 42, width: 2_536, height: 1_386)
    let playing = Self.observer(types: [4: fullscreenSpaceType], windowSpaces: [20: [4]])
    let ended = Self.observer(types: [1: 0], windowSpaces: [20: [1]])

    #expect(returned(slot, playing) == [browser], "Firefox leaves fullscreen with its own window")
    #expect(returned(slot, hosts: [video: browser], ended) == [browser], "Its transition window is not a video still playing")
    #expect(returned(CGRect(x: 0, y: 30, width: 2_560, height: 1_410), playing) == [browser], "Maximized without gaps")
    #expect(returned(slot, hosts: [video: browser], playing).isEmpty, "Safari's page waits under its card")
    #expect(returned(slot, hosts: [video: browser], Self.offline).isEmpty, "Without Space metadata, the card stays")
    #expect(returned(display, playing).isEmpty, "Still fullscreen")
    #expect(returned(display.offsetBy(dx: 1_400, dy: 0), playing).isEmpty, "Its Space slides out")
  }

  @Test
  func `Surface check tracks sliding fullscreen windows and ignores desktop host windows`() {
    let displayID = CGMainDisplayID()
    let displayBounds = CGDisplayBounds(displayID)
    let monitorID = MonitorID(rawValue: UInt64(displayID))
    let tracked = WindowID(rawValue: 901)
    let slidingFrame = CGRect(
      x: displayBounds.minX + displayBounds.width * 0.35,
      y: displayBounds.minY,
      width: displayBounds.width,
      height: displayBounds.height
    )
    let slidingInfo: NSDictionary = [
      kCGWindowNumber as String: 901,
      kCGWindowLayer as String: 0,
      kCGWindowOwnerPID as String: 55,
      kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(slidingFrame) as NSDictionary,
    ]
    #expect(monitorsShowingFullscreenSpace(
      [tracked: 55],
      matchingProcess: false,
      cgWindowInfos: [slidingInfo],
      spaceObserver: Self.offline,
      displayIDs: [monitorID]
    ) == [monitorID])

    let hostFrame = CGRect(
      x: displayBounds.minX,
      y: displayBounds.minY + 30,
      width: displayBounds.width * 0.5,
      height: displayBounds.height - 60
    )
    let hostInfo: NSDictionary = [
      kCGWindowNumber as String: 901,
      kCGWindowLayer as String: 0,
      kCGWindowOwnerPID as String: 55,
      kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(hostFrame) as NSDictionary,
    ]
    #expect(monitorsShowingFullscreenSpace(
      [tracked: 55],
      matchingProcess: false,
      cgWindowInfos: [hostInfo],
      spaceObserver: Self.offline,
      displayIDs: [monitorID]
    ).isEmpty)
  }
}
