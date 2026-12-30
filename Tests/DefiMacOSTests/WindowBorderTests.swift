import AppKit
import CoreGraphics
import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime
import Synchronization
import Metal
import QuartzCore
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct WindowBorderTests {
  @Test func overviewReusesConstraintsWithoutBlockingMetadataReads() {
    let previous = Window(id: WindowID(rawValue: 1), appID: "test", title: "Window",
      frame: Rect(x: 0, y: 0, width: 800, height: 600),
      minimumTiledWidth: 400, maximumTiledWidth: 1000, maximumTiledHeight: 900,
      minimumTiledHeight: 300)
    var reads = 0
    let fresh = WindowSizeConstraints(minimumWidth: 500, maximumWidth: 1100, maximumHeight: 950, minimumHeight: nil)
    for _ in 0..<20 {
      let reused = windowSizeConstraintsForSnapshot(previousWindow: previous, overviewActive: true) {
        reads += 1
        return fresh
      }
      #expect(reused == WindowSizeConstraints(
        minimumWidth: 400, maximumWidth: 1000, maximumHeight: 900, minimumHeight: 300))
    }
    #expect(reads == 0)
    #expect(windowSizeConstraintsForSnapshot(previousWindow: nil, overviewActive: true) {
      reads += 1
      return fresh
    } == nil)
    #expect(reads == 0)
    #expect(windowSizeConstraintsForSnapshot(previousWindow: previous, overviewActive: false) {
      reads += 1
      return fresh
    } == fresh)
    #expect(reads == 1)
  }

  @Test
  func pendingGeometryCoalescesProcessesAndCanScheduleAfterDelivery() {
    let first = WindowID(rawValue: 1), second = WindowID(rawValue: 2)
    var pending = PendingBorderGeometry()
    let emptyScheduled = pending.enqueue([])
    let firstScheduled = pending.enqueue([first])
    let secondScheduled = pending.enqueue([first, second])
    #expect(!emptyScheduled)
    #expect(firstScheduled)
    #expect(!secondScheduled)
    let delivered = pending.take()
    #expect(delivered.windowIDs == [first, second])
    #expect(delivered.nativeReadWindowIDs.isEmpty)
    let nextScheduled = pending.enqueue([second])
    #expect(nextScheduled)
    let next = pending.take()
    #expect(next.windowIDs == [second])
    let empty = pending.take()
    #expect(empty.windowIDs.isEmpty)
  }

  private let monitor = Rect(x: 0, y: 0, width: 1_512, height: 900)
  private let style = WindowBorderStyle(
    enabled: true,
    width: 4,
    activeColor: 0xffff_ffff,
    inactiveEnabled: false,
    inactiveColor: 0x66ff_ffff,
    captureEnabled: false
  )

  // enabled, active color, inactive enabled, window count, selected, hidden -> active, inactive count, tracked count
  @Test(arguments: [
    (true, 0xffff_ffff, false, 2, 2, [], 2, 0, 2),
    // inactive borders are opt-in and skip hidden windows
    (true, 0xffff_ffff, true, 500, 2, [3], 2, 498, 499),
    // a stale hidden snapshot cannot undecorate the selection
    (true, 0xffff_ffff, false, 1, 1, [1], 1, 0, 1),
    (false, 0xffff_ffff, true, 1, 1, [], nil, 0, 0),
    // a transparent active color keeps inactive borders
    (true, 0x00ff_ffff, true, 1, 1, [], nil, 1, 1),
  ] as [(Bool, UInt32, Bool, Int, UInt64, [UInt64], UInt64?, Int, Int)])
  func borderPlanFollowsStyleSelectionAndVisibility(enabled: Bool, activeColor: UInt32, inactiveEnabled: Bool,
    windows: Int, selected: UInt64, hidden: [UInt64], active: UInt64?, inactive: Int, tracked: Int) {
    let frames = (1...windows).map {
      FrameAssignment(windowID: WindowID(rawValue: UInt64($0)), frame: Rect(x: 10, y: 20, width: 500, height: 800))
    }
    let plan = planWindowBorders(frames: frames, selectedWindowID: WindowID(rawValue: selected),
      hiddenWindowIDs: Set(hidden.map(WindowID.init(rawValue:))), monitorFrames: [monitor],
      style: WindowBorderStyle(enabled: enabled, width: 4, activeColor: activeColor, inactiveEnabled: inactiveEnabled,
        inactiveColor: 0x66ff_ffff, captureEnabled: false))
    #expect(plan.active?.windowID.rawValue == active)
    #expect(plan.active.map { $0.frame } == active.map { frames[Int($0) - 1].frame })
    #expect(plan.inactive.count == inactive)
    #expect(plan.inactive.allSatisfy { !hidden.contains($0.windowID.rawValue) })
    #expect(plan.tracked.count == tracked)
  }

  @Test(arguments: [false, true])
  func inactiveDimCoversEveryVisibleTiledWindowButTheSelection(bordersEnabled: Bool) {
    let frames = (1...4).map {
      FrameAssignment(windowID: WindowID(rawValue: UInt64($0)), frame: Rect(x: 10, y: 20, width: 500, height: 800))
    }
    let plan = planWindowBorders(frames: frames, selectedWindowID: WindowID(rawValue: 2),
      hiddenWindowIDs: [WindowID(rawValue: 3)], monitorFrames: [monitor],
      floatingWindowIDs: [WindowID(rawValue: 4)],
      style: WindowBorderStyle(enabled: bordersEnabled, width: 4, activeColor: 0xffff_ffff, inactiveEnabled: false,
        inactiveColor: 0x66ff_ffff, inactiveDim: 0.3, captureEnabled: false, placement: .outside))
    #expect(plan.dimmed.map(\.windowID.rawValue) == [1])
    #expect(plan.tracked.map(\.windowID.rawValue) == [1, 2, 4])
    #expect(plan.active?.windowID.rawValue == (bordersEnabled ? 2 : nil))
    #expect(plan.inactive.isEmpty)

    // A refused resize rings the selection alone, keeping the dim, whatever the config draws;
    // a ring the config lacks lies inside the window, where no layout reserved room for it.
    let ringing = planWindowBorders(frames: frames, selectedWindowID: WindowID(rawValue: 2),
      hiddenWindowIDs: [WindowID(rawValue: 3)], monitorFrames: [monitor], floatingWindowIDs: [WindowID(rawValue: 4)],
      style: plan.style.ringingFocusedWindow)
    #expect(ringing.active?.windowID.rawValue == 2)
    #expect(ringing.inactive.isEmpty)
    #expect(ringing.dimmed == plan.dimmed)
    #expect(ringing.style.width == 4)
    #expect(ringing.style.placement == (bordersEnabled ? .outside : .inside))

    // A floating window, such as an app-modal dialog under another app, is never dimmed or ringed
    // inactive; selected, it takes the focus ring like any window.
    let floating = planWindowBorders(frames: frames, selectedWindowID: WindowID(rawValue: 4),
      hiddenWindowIDs: [WindowID(rawValue: 3)], monitorFrames: [monitor], floatingWindowIDs: [WindowID(rawValue: 4)],
      style: WindowBorderStyle(enabled: true, width: 4, activeColor: 0xffff_ffff, inactiveEnabled: true,
        inactiveColor: 0x66ff_ffff, inactiveDim: 0.3, captureEnabled: false))
    #expect(floating.active?.windowID.rawValue == 4)
    #expect(floating.dimmed.map(\.windowID.rawValue) == [1, 2])
    #expect(floating.inactive.map(\.windowID.rawValue) == [1, 2])

    // Another monitor's selection stays lit, still ringed inactive.
    let otherMonitor = planWindowBorders(frames: frames, selectedWindowID: WindowID(rawValue: 2),
      hiddenWindowIDs: [], monitorFrames: [monitor], otherMonitorSelections: [WindowID(rawValue: 3)],
      style: floating.style)
    #expect(otherMonitor.dimmed.map(\.windowID.rawValue) == [1, 4])
    #expect(otherMonitor.inactive.map(\.windowID.rawValue) == [1, 3, 4])
  }

  @Test
  func selectionLeavesMonitorOnlyAcrossDisplays() {
    let left = Rect(x: 0, y: 0, width: 1000, height: 800), right = Rect(x: 1000, y: 0, width: 1000, height: 800)
    let a = Rect(x: 10, y: 10, width: 400, height: 700), b = Rect(x: 500, y: 10, width: 400, height: 700)
    let c = Rect(x: 1100, y: 10, width: 400, height: 700)
    #expect(!selectionLeavesMonitor(from: a, to: b, monitorFrames: [left, right]))
    #expect(selectionLeavesMonitor(from: a, to: c, monitorFrames: [left, right]))
    #expect(!selectionLeavesMonitor(from: a, to: nil, monitorFrames: [left, right]))
  }

  @Test
  func temporaryRingKeepsTheReservedPlacementOfConfiguredBorders() {
    // Borders reserve room outside the window even when their active colour is clear.
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0x00ff_ffff, inactiveEnabled: true,
      inactiveColor: 0x66ff_ffff, inactiveDim: 0, captureEnabled: false, placement: .outside)
    #expect(!style.ringsFocusedWindow)
    #expect(style.ringingFocusedWindow.placement == .outside)
  }

  @Test
  func refusalRingFollowsTheFocusedWindowsBorderColor() {
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0x00ff_ffff, floatingColor: 0xffff_ffff,
      inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    #expect(!style.ringsFocusedWindow(floating: false))
    #expect(style.ringsFocusedWindow(floating: true))
    #expect(style.ringingFocusedWindow(floating: true) == style)
    let flashing = style.ringingFocusedWindow(floating: false)
    #expect(flashing.activeColor == 0x01ff_ffff && flashing.floatingColor == 0x01ff_ffff)
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func refocusMovesTheDimAndRingWithoutNewPanels() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let dimStyle = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xffff_ffff, inactiveEnabled: false,
      inactiveColor: 0x66ff_ffff, inactiveDim: 0.3, captureEnabled: false)
    let one = WindowID(rawValue: 1), two = WindowID(rawValue: 2)
    let frames = [
      FrameAssignment(windowID: one, frame: Rect(x: 100, y: 100, width: 400, height: 600)),
      FrameAssignment(windowID: two, frame: Rect(x: 520, y: 100, width: 400, height: 600)),
    ]
    let displayed = Dictionary(uniqueKeysWithValues: frames.map { ($0.windowID, $0.frame) })
    manager.prepareForSelection(one, displayedFrame: displayed[one])
    manager.sync(
      planWindowBorders(frames: frames, selectedWindowID: one, hiddenWindowIDs: [], monitorFrames: [monitor],
        style: dimStyle),
      displayedFrames: displayed, stacking: frontmostStacking(for: one))
    #expect(manager.dimmedWindowIDs == [two])
    #expect(manager.performance.visible == 2)
    let allocated = manager.performance.allocated

    // The fast path moves the dim and the ring before the next plan arrives.
    manager.prepareForSelection(two, displayedFrame: displayed[two])
    manager.revealPendingBorders()
    #expect(manager.dimmedWindowIDs == [one])
    #expect(manager.showsActiveRing(for: two))
    manager.sync(
      planWindowBorders(frames: frames, selectedWindowID: two, hiddenWindowIDs: [], monitorFrames: [monitor],
        style: dimStyle),
      displayedFrames: displayed, stacking: frontmostStacking(for: two))
    #expect(manager.dimmedWindowIDs == [one])
    #expect(manager.performance.allocated == allocated)

    // A floating window losing focus on the fast path stays undimmed.
    manager.sync(
      planWindowBorders(frames: frames, selectedWindowID: two, hiddenWindowIDs: [], monitorFrames: [monitor],
        floatingWindowIDs: [two], style: dimStyle),
      displayedFrames: displayed, stacking: frontmostStacking(for: two))
    manager.prepareForSelection(one, displayedFrame: displayed[one])
    manager.revealPendingBorders()
    #expect(manager.dimmedWindowIDs.isEmpty)

    // Between floating windows, the ring shows on the new one before macOS raises it.
    manager.sync(
      planWindowBorders(frames: frames, selectedWindowID: one, hiddenWindowIDs: [], monitorFrames: [monitor],
        floatingWindowIDs: [one, two], style: dimStyle),
      displayedFrames: displayed, stacking: frontmostStacking(for: one))
    manager.prepareForSelection(two, displayedFrame: displayed[two], raisesOverFloating: true)
    #expect(manager.showsActiveRing(for: two))
    manager.prepareForSelection(one, displayedFrame: displayed[one], raisesOverFloating: true)
    #expect(manager.showsActiveRing(for: one))
    #expect(manager.dimmedWindowIDs.isEmpty)

    // Switching tabs hides the previous tab and hands off the ring in place without dimming it.
    let tabFrame = displayed[one]!
    manager.sync(
      planWindowBorders(frames: [FrameAssignment(windowID: one, frame: tabFrame)], selectedWindowID: one,
        hiddenWindowIDs: [two], monitorFrames: [monitor], style: dimStyle),
      displayedFrames: [one: tabFrame], stacking: frontmostStacking(for: one))
    manager.prepareForSelection(
      two, displayedFrame: Rect(x: -399, y: 100, width: 400, height: 600),
      plannedFrame: tabFrame, previousActiveIsHidden: true)
    #expect(manager.dimmedWindowIDs.isEmpty)
    #expect(manager.showsActiveRing(for: two))
  }

  @Test
  func increaseContrastMakesTheFocusRingOpaqueAndDeepensTheDim() {
    let config = BordersConfig(color: "#80C099FF", inactiveEnabled: true, inactiveDim: 0.1)
    let contrast = WindowBorderStyle(config: config, increaseContrast: true)
    #expect(WindowBorderStyle(config: config).activeColor == 0x80c0_99ff)
    #expect(contrast.activeColor == 0xffc0_99ff)
    #expect(contrast.inactiveColor == WindowBorderStyle(config: config).inactiveColor)
    #expect(contrast.inactiveDim == 0.3)
    #expect(contrast.width == config.width)
    #expect(overviewWindowBorderAppearance(isSelected: true, style: contrast, scale: 1)?.color == 0xffc0_99ff)
    // A ring or dim turned off stays off.
    let off = WindowBorderStyle(config: BordersConfig(color: "#00C099FF", inactiveDim: 0), increaseContrast: true)
    #expect(off.activeColor == 0x00c0_99ff)
    #expect(off.inactiveDim == 0)
    #expect(WindowBorderStyle(config: BordersConfig(inactiveDim: 0.6), increaseContrast: true).inactiveDim == 0.6)
  }

  @Test
  func floatingBorderColorFollowsColorUntilConfigured() {
    let fallback = WindowBorderStyle(config: BordersConfig(color: "#80C099FF"))
    #expect(fallback.floatingColor == fallback.activeColor)
    #expect(fallback.activeColor(floating: true) == fallback.activeColor)

    let configured = WindowBorderStyle(config: BordersConfig(color: "#80C099FF", floatingColor: "#40112233"))
    #expect(configured.activeColor == 0x80c0_99ff)
    #expect(configured.floatingColor == 0x4011_2233)
    #expect(configured.activeColor(floating: false) == 0x80c0_99ff)
    #expect(configured.activeColor(floating: true) == 0x4011_2233)

    let contrast = WindowBorderStyle(
      config: BordersConfig(color: "#80C099FF", floatingColor: "#40112233"), increaseContrast: true)
    #expect(contrast.floatingColor == 0xff11_2233)
    let clear = WindowBorderStyle(
      config: BordersConfig(color: "#00C099FF", floatingColor: "#00112233"), increaseContrast: true)
    #expect(clear.floatingColor == 0x0011_2233)
  }

  @Test
  func floatingBorderColorControlsTheFocusedFloatingRing() {
    let tiled = FrameAssignment(windowID: WindowID(rawValue: 1), frame: Rect(x: 10, y: 20, width: 500, height: 800))
    let floating = FrameAssignment(windowID: WindowID(rawValue: 2), frame: Rect(x: 520, y: 20, width: 500, height: 800))
    let frames = [tiled, floating]
    let ringsFloating = WindowBorderStyle(enabled: true, width: 4, activeColor: 0x00ff_ffff,
      floatingColor: 0xffff_ffff, inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    let floatingPlan = planWindowBorders(frames: frames, selectedWindowID: floating.windowID,
      hiddenWindowIDs: [], monitorFrames: [monitor], floatingWindowIDs: [floating.windowID], style: ringsFloating)
    #expect(floatingPlan.active?.windowID == floating.windowID)
    let tiledPlan = planWindowBorders(frames: frames, selectedWindowID: tiled.windowID,
      hiddenWindowIDs: [], monitorFrames: [monitor], floatingWindowIDs: [floating.windowID], style: ringsFloating)
    #expect(tiledPlan.active == nil)

    let ringsTiled = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xffff_ffff,
      floatingColor: 0x00ff_ffff, inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    let hiddenFloatingRing = planWindowBorders(frames: frames, selectedWindowID: floating.windowID,
      hiddenWindowIDs: [], monitorFrames: [monitor], floatingWindowIDs: [floating.windowID], style: ringsTiled)
    #expect(hiddenFloatingRing.active == nil)
    let visibleTiledRing = planWindowBorders(frames: frames, selectedWindowID: tiled.windowID,
      hiddenWindowIDs: [], monitorFrames: [monitor], floatingWindowIDs: [floating.windowID], style: ringsTiled)
    #expect(visibleTiledRing.active?.windowID == tiled.windowID)
  }

  @Test
  func overviewReusesConfiguredWindowBorderPolicy() {
    let active = overviewWindowBorderAppearance(isSelected: true, style: style, scale: 0.5)
    #expect(active?.color == style.activeColor && active?.width == style.width * 0.5)
    #expect(overviewWindowBorderAppearance(isSelected: false, style: style, scale: 0.5) == nil)
    let inactiveStyle = WindowBorderStyle(enabled: true, width: 2, activeColor: 0xff11_2233,
      inactiveEnabled: true, inactiveColor: 0x8044_5566, captureEnabled: false)
    let inactive = overviewWindowBorderAppearance(isSelected: false, style: inactiveStyle, scale: 0.5)
    #expect(inactive?.color == inactiveStyle.inactiveColor && inactive?.width == inactiveStyle.width * 0.5)
  }

  @Test
  func overviewUsesTheFloatingBorderColorForFocusedFloatingCards() {
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xff11_2233, floatingColor: 0x8044_5566,
      inactiveEnabled: true, inactiveColor: 0x6600_0000, captureEnabled: false)
    #expect(overviewWindowBorderAppearance(isSelected: true, isFloating: true, style: style, scale: 1)?.color
      == 0x8044_5566)
    #expect(overviewWindowBorderAppearance(isSelected: true, isFloating: false, style: style, scale: 1)?.color
      == 0xff11_2233)
    #expect(overviewWindowBorderAppearance(isSelected: true, style: style, scale: 1)?.color == 0xff11_2233)
    #expect(overviewWindowBorderAppearance(isSelected: false, isFloating: true, style: style, scale: 1)?.color
      == 0x6600_0000)

    let hiddenFloating = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xff11_2233,
      floatingColor: 0x0044_5566, inactiveEnabled: true, inactiveColor: 0x6600_0000, captureEnabled: false)
    #expect(overviewWindowBorderAppearance(isSelected: true, isFloating: true, style: hiddenFloating, scale: 1) == nil)
  }

  @Test
  func overviewOutsideBorderKeepsTheCardRadius() {
    let geometry = overviewWindowBorderGeometry(
      cardFrame: Rect(x: 100, y: 200, width: 800, height: 600), cardRadius: 9, width: 4, placement: .outside)
    #expect(geometry.frame == Rect(x: 98, y: 198, width: 804, height: 604) && geometry.radius == 11)
  }

  @Test
  func nativeBorderMetadataFallsBackIndependently() {
    let observed = Rect(x: 10, y: 20, width: 800, height: 600), planned = Rect(x: 30, y: 40, width: 900, height: 700)
    #expect(resolvedWindowBorderRadius(nativeRadius: 14) == 14)
    #expect(resolvedWindowBorderRadius(nativeRadius: nil) == defaultWindowCornerRadius)
    #expect(resolvedWindowBorderFrame(nativeFrame: nil, observedFrame: observed, plannedFrame: planned) == observed)
    #expect(resolvedWindowBorderFrame(nativeFrame: nil, observedFrame: nil, plannedFrame: planned) == planned)
  }

  @Test
  func cornerRadiusIsReadAgainUntilWindowServerKnowsIt() {
    let window = WindowID(rawValue: 1), square = WindowID(rawValue: 2)
    var reads = 0, now = 0.0
    // A window reads as nothing, then as square, until its first frame reaches WindowServer.
    var answers: [Double?] = [nil, 0, 16, 20]
    let provider = WindowCornerRadiusProvider(read: { id in
      guard id == window else { return 0 }
      reads += 1
      return answers.removeFirst()
    }, clock: { now })
    #expect([provider.radius(for: window), provider.radius(for: window)]
      == [defaultWindowCornerRadius, defaultWindowCornerRadius])
    #expect([provider.radius(for: window), provider.radius(for: window)] == [16, 16] && reads == 3)
    #expect(provider.radius(for: square) == defaultWindowCornerRadius)
    now = 1
    #expect(provider.radius(for: square) == 0)
    provider.retain(windowIDs: [])
    #expect(provider.radius(for: square) == 0, "Back from another workspace, it is still square")
  }

  @Test
  func titledWindowStaysRoundWhenWindowServerReadsZero() {
    let tab = WindowID(rawValue: 1), sibling = WindowID(rawValue: 2), alone = WindowID(rawValue: 3)
    var now = 0.0, tabRadius = 0.0
    // A window reads as square for as long as macOS fits its corners to the display's.
    let provider = WindowCornerRadiusProvider(
      read: { $0 == sibling ? 16 : $0 == tab ? tabRadius : 0 }, hasTitleBar: { _ in true },
      processID: { $0 == alone ? 20 : 10 }, clock: { now })
    #expect(provider.radius(for: tab) == defaultWindowCornerRadius && provider.radius(for: alone) == defaultWindowCornerRadius)
    #expect(provider.radius(for: sibling) == 16)
    now = 200
    provider.retain(windowIDs: [tab, alone])
    #expect(provider.radius(for: tab) == 16, "It takes the corners of its application's other windows")
    #expect(provider.radius(for: alone) == 16, "Else those of the last window read")
    tabRadius = 20
    #expect(provider.radius(for: tab) == 20)
  }

  /// Radii AppKit gave its own windows on a 1736 x 1133 display with 31-point corners (macOS 27.3).
  @Test(arguments: [
    (Rect(x: 10, y: 55, width: 852, height: 1068), 26.16, 16), (Rect(x: 874, y: 55, width: 852, height: 1068), 16, 26.16),
    (Rect(x: 10, y: 55, width: 1716, height: 1068), 26.16, 26.16), (Rect(x: 0, y: 0, width: 1736, height: 1133), 31, 31),
    (Rect(x: 5, y: 713, width: 600, height: 400), 21.32, 16), (Rect(x: 25, y: 723, width: 600, height: 400), 18.90, 16),
    (Rect(x: -20, y: 723, width: 600, height: 400), 21.32, 16), (Rect(x: 0, y: 702, width: 600, height: 400), 16, 16),
    (Rect(x: 0, y: 0, width: 600, height: 400), 16, 16),
  ])
  func bottomCornersFollowTheDisplay(_ frame: Rect, bottomLeft: Double, bottomRight: Double) {
    let screen = RoundScreen(frame: Rect(x: 0, y: 0, width: 1736, height: 1133), radius: 31)
    let corners = windowCorners(radius: 16, frame: frame, screens: [screen])
    #expect(corners.top == 16)
    #expect(abs(corners.bottomLeft - bottomLeft) < 0.01 && abs(corners.bottomRight - bottomRight) < 0.01, "\(corners)")
    #expect(windowCorners(radius: 16, frame: frame, screens: []) == WindowCorners(16))
    #expect(windowCorners(radius: 0, frame: frame, screens: [screen]) == WindowCorners(0))
  }

  @Test
  func onlyWindowsMacOSFitsToTheDisplayFollowItsCorners() {
    let window = WindowID(rawValue: 1), optedOut = WindowID(rawValue: 2), borderless = WindowID(rawValue: 3)
    let screens = [RoundScreen(frame: Rect(x: 0, y: 0, width: 1736, height: 1133), radius: 31)]
    let corner = Rect(x: 10, y: 55, width: 852, height: 1068), middle = Rect(x: 400, y: 55, width: 852, height: 900)
    var native = 16.0
    let provider = WindowCornerRadiusProvider(
      read: { $0 == window ? native : $0 == optedOut ? 16 : 0 }, hasTitleBar: { $0 != borderless }, clock: { 0 })
    // Parked first, so its own radius is known before macOS stops telling it.
    #expect(provider.corners(for: window, at: middle, screens: screens) == WindowCorners(16))
    native = 0
    #expect(provider.corners(for: window, at: corner, screens: screens).bottomLeft > 26)
    #expect(provider.corners(for: window, at: middle, screens: screens) == WindowCorners(16))
    #expect(provider.corners(for: optedOut, at: corner, screens: screens) == WindowCorners(16))
    _ = provider.corners(for: borderless, at: corner, screens: screens)
    #expect(!provider.fitsScreen(borderless) && !provider.fitsScreen(optedOut) && provider.fitsScreen(window))
  }

  @Test(arguments: [false, true]) @MainActor
  func overlayLearnsOfAFittedWindowBeforeItsFirstMotion(fittedAfterThePlan: Bool) {
    let window = WindowID(rawValue: 771), frame = Rect(x: -9990, y: -9945, width: 852, height: 1068)
    let screen = RoundScreen(frame: Rect(x: -10000, y: -10000, width: 1736, height: 1133), radius: 31)
    var native = 16.0
    let provider = WindowCornerRadiusProvider(read: { _ in native }, hasTitleBar: { _ in true }, clock: { 0 })
    let manager = WindowBorderManager(radiusProvider: provider, roundScreens: { [screen] })
    defer { manager.hide() }
    if !fittedAfterThePlan { native = 0 }
    let item = FrameAssignment(windowID: window, frame: frame)
    manager.sync(WindowBorderRenderPlan(active: item, inactive: [], tracked: [item], style: style),
      displayedFrames: [window: frame], stacking: .inactive(for: window))
    if fittedAfterThePlan {
      #expect(manager.reportedFitted.isEmpty)
      native = 0
      manager.prepareForSelection(window, displayedFrame: frame)
      manager.updateGeometry(frames: [window: frame], style: style)
    }
    #expect(manager.reportedFitted == [window])
  }

  @Test(arguments: [
    (RuleWindow.forceTiled, kAXStandardWindowSubrole), (.forceFloating, kAXStandardWindowSubrole),
    (nil, kAXDialogSubrole), (nil, kAXFloatingWindowSubrole),
  ])
  func windowsOutsideAutomaticTilingKeepTheirTitleBar(rule: RuleWindow?, subrole: String) {
    let engine = makeTestPlatform().snapshotEngine, reads = Mutex(0)
    let answers: [WindowButtonRead] = [.unavailable, .present(enabled: false)]
    var access = DiscoveryMeasurementAccess(now: { 0 }, applicationWindows: { _, _ in nil },
      windowAttributes: { _, _ in fatalError() }, relationships: { _ in (nil, []) })
    access.closeButton = { _ in reads.withLock { defer { $0 += 1 }; return answers[min($0, 1)] } }
    engine.discoveryMeasurementAccess = access
    let window = Window(id: WindowID(rawValue: 772), appID: "test", title: "Test",
      frame: Rect(x: 0, y: 0, width: 800, height: 600), role: kAXWindowRole,
      subrole: subrole)
    func classify() {
      _ = engine.windowDisposition(window, element: AXUIElementCreateApplication(-772), rule: rule,
        previousDisposition: nil, reuseCachedCapabilities: true, preparedModalState: false)
    }
    classify()
    #expect(!engine.hasTitleBar(window.id), "An application that does not answer is asked again")
    for _ in 0..<3 { classify() }
    #expect(engine.hasTitleBar(window.id))
    if subrole != kAXDialogSubrole { #expect(reads.withLock { $0 } == 2, "Asked once it has answered, never again") }
  }

  /// The overlay's ring image draws uneven corners even when layers no longer can.
  @Test @MainActor
  func everyCornerStaysEvenWhenLayersTakeOnlyOneRadius() {
    let screen = RoundTestScreen()
    #expect(screenCornerRadius(screen, layersTakeCornerRadii: true) == 31)
    #expect(screenCornerRadius(screen, layersTakeCornerRadii: false) == 0)
  }

  /// Fails when macOS changes the private corner property the resting ring relies on, or when the
  /// overlay's stretched ring no longer looks like it.
  @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
  func eachCornerOfARingIsDrawnWithItsOwnRadius() throws {
    let corners = WindowCorners(top: 20, bottomLeft: 40, bottomRight: 60)
    let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    let native = CALayer(), stretched = CALayer()
    native.borderWidth = 4; native.borderColor = red; native.cornerCurve = .continuous
    native.setWindowCorners(WindowCorners(60))
    native.setWindowCorners(corners)
    let image = try #require(WindowRingImage(corners: corners, width: 4, color: red, scale: 1))
    stretched.contents = image.contents; stretched.contentsScale = image.scale; stretched.contentsCenter = image.center
    let drawn = try drawnRed(native), copy = try drawnRed(stretched)
    /// Points along the diagonal from the corner to the ring.
    func distance(_ pixels: [[Int]], right: Bool, top: Bool) -> Int {
      (0..<150).first { pixels[top ? 299 - $0 : $0][right ? 299 - $0 : $0] > 128 } ?? -1
    }
    let topLeft = distance(drawn, right: false, top: true), topRight = distance(drawn, right: true, top: true)
    let bottomLeft = distance(drawn, right: false, top: false), bottomRight = distance(drawn, right: true, top: false)
    #expect(topLeft == topRight && topLeft > 0 && topRight < bottomLeft && bottomLeft < bottomRight,
      "\(topLeft) \(topRight) \(bottomLeft) \(bottomRight)")
    let differing = zip(drawn.joined(), copy.joined()).filter { abs($0 - $1) > 96 }.count
    #expect(differing < 12, "\(differing) pixels differ")
  }

  /// The red of each pixel of a 300-point layer over black, rows from the bottom.
  private func drawnRed(_ layer: CALayer) throws -> [[Int]] {
    let side = 300, bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
    let texture = try #require(device.makeTexture(descriptor: descriptor))
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
    let root = CALayer(), bottom = CALayer()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    root.frame = bounds; root.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    layer.frame = bounds
    // Tells which texture row is the bottom.
    bottom.frame = CGRect(x: 145, y: 20, width: 10, height: 10); bottom.backgroundColor = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    root.addSublayer(layer); root.addSublayer(bottom)
    renderer.layer = root; renderer.bounds = bounds
    CATransaction.commit(); CATransaction.flush()
    renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
    renderer.addUpdate(bounds); renderer.render(); renderer.endFrame()
    let done = try #require(queue.makeCommandBuffer())
    done.commit(); done.waitUntilCompleted()
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    texture.getBytes(&pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    let rows = (0..<side).map { y in (0..<side).map { Int(pixels[(y * side + $0) * 4 + 2]) } }
    return pixels[(25 * side + 150) * 4 + 1] > 128 ? rows : rows.reversed()
  }

  @Test
  func displayedBorderFramePrefersNewerWrittenPosition() {
    let observed = Rect(x: 4, y: 34, width: 1977, height: 1360)
    // An unverified position write after the observation moves the border.
    #expect(displayedWindowBorderFrame(observed: (observed, 1), written: (CGPoint(x: -292, y: 34), nil, 2))
      == Rect(x: -292, y: 34, width: 1977, height: 1360))
    // A newer observation still wins over an older write.
    #expect(displayedWindowBorderFrame(observed: (observed, 3), written: (CGPoint(x: -292, y: 34), nil, 2)) == observed)
    #expect(displayedWindowBorderFrame(observed: nil, written: (CGPoint(x: -292, y: 34), CGSize(width: 900, height: 800), 2))
      == Rect(x: -292, y: 34, width: 900, height: 800))
    #expect(displayedWindowBorderFrame(observed: nil, written: (CGPoint(x: -292, y: 34), nil, 2)) == nil)
    #expect(displayedWindowBorderFrame(observed: nil, written: nil) == nil)
  }

  @Test @MainActor
  func idleBorderFollowsObservationAfterCompletedWrite() {
    let platform = makeTestPlatform()
    let windowID = WindowID(rawValue: 1)
    let previous = Rect(x: 150, y: 30, width: 900, height: 800), observed = Rect(x: 0, y: 30, width: 1024, height: 800)
    platform.frameCoordinator.recordCompletedPosition(CGPoint(x: previous.x, y: previous.y), windowID: windowID)
    platform.frameCoordinator.recordCompletedSize(CGSize(width: previous.width, height: previous.height),
      windowID: windowID, incrementWriteCount: false, sizeWasReadBack: true)
    platform.latestObservedFrames[windowID] = observed
    platform.frameCoordinator.recordObservedBorderFrame(observed, windowID: windowID, sampledAt: ProcessInfo.processInfo.systemUptime)
    #expect(!platform.frameCoordinator.isBusy)
    #expect(platform.displayedBorderFrame(for: FrameAssignment(windowID: windowID, frame: previous), nativeFrame: nil) == observed)
    // A later position-only move must preserve the externally observed size,
    // rather than resurrecting the last size Defi wrote.
    platform.frameCoordinator.recordCompletedPosition(CGPoint(x: 200, y: observed.y), windowID: windowID)
    #expect(platform.displayedBorderFrame(for: FrameAssignment(windowID: windowID, frame: previous), nativeFrame: nil)
      == Rect(x: 200, y: observed.y, width: observed.width, height: observed.height))
    platform.frameCoordinator.invalidate(reason: "test")
    #expect(platform.frameCoordinator.latestBorderFrame(for: windowID) == nil)
  }

  @Test(arguments: [true, false]) @MainActor
  func idleBorderDoesNotRestoreObservationFromBeforeCompletedWrite(hasInitialObservation: Bool) {
    let platform = makeTestPlatform()
    let windowID = WindowID(rawValue: 1)
    let oldFrame = Rect(x: 0, y: 30, width: 900, height: 800), completed = Rect(x: 150, y: 30, width: 1024, height: 800)
    let sampledAt = ProcessInfo.processInfo.systemUptime
    platform.latestObservedFrames[windowID] = oldFrame
    if hasInitialObservation {
      platform.frameCoordinator.recordObservedBorderFrame(oldFrame, windowID: windowID, sampledAt: sampledAt)
    }
    platform.frameCoordinator.recordCompletedPosition(CGPoint(x: completed.x, y: completed.y), windowID: windowID)
    platform.frameCoordinator.recordCompletedSize(CGSize(width: completed.width, height: completed.height),
      windowID: windowID, incrementWriteCount: false, sizeWasReadBack: true)
    // A snapshot that started before the writes must not roll them back when it finishes.
    platform.frameCoordinator.recordObservedBorderFrame(oldFrame, windowID: windowID, sampledAt: sampledAt)
    #expect(!platform.frameCoordinator.isBusy)
    #expect(platform.displayedBorderFrame(for: FrameAssignment(windowID: windowID, frame: completed), nativeFrame: nil) == completed)
  }

  /// macOS confirmed Calculator at its new place; a WindowServer sample 51 µs later still had the old one.
  @Test(arguments: [true, false]) func aLateSampleDoesNotUndoAConfirmedPosition(readBackByTheWrite: Bool) {
    let coordinator = AXFrameCoordinator()
    let windowID = WindowID(rawValue: 1)
    let before = Rect(x: 640, y: 303, width: 230, height: 408), after = Rect(x: 215, y: 126, width: 230, height: 408)
    coordinator.recordObservedBorderFrame(before, windowID: windowID, sampledAt: 0)
    coordinator.recordCompletedPosition(CGPoint(x: after.x, y: after.y), windowID: windowID, positionWasReadBack: readBackByTheWrite)
    if !readBackByTheWrite {
      let element = AXUIElementCreateApplication(getpid())
      let target = BorderGeometryReadTarget(windowID: windowID, processID: getpid(), application: element, element: element,
        bindingRevision: 0)
      let readBack = BorderGeometryObservation(ticket: BorderGeometryReadTicket(target: target, generation: 0),
        sampledAt: ProcessInfo.processInfo.systemUptime, frame: after)
      #expect(coordinator.lock.withLock { coordinator.acceptBorderObservationLocked(readBack, completingWrite: true) })
    }
    let now = ProcessInfo.processInfo.systemUptime
    coordinator.recordObservedBorderFrame(before, windowID: windowID, sampledAt: now)
    #expect(coordinator.latestDisplayedBorderFrame(for: windowID) == after)
    coordinator.recordObservedBorderFrame(before, windowID: windowID, sampledAt: now + borderWriteFreshnessWindow)
    #expect(coordinator.latestDisplayedBorderFrame(for: windowID) == before)
  }

  @Test(arguments: [true, false])
  func unverifiedSizeWriteDoesNotChangeBorderGeometry(hasObservation: Bool) {
    let coordinator = AXFrameCoordinator()
    let windowID = WindowID(rawValue: 1)
    let observed = Rect(x: 0, y: 30, width: 400, height: 800)
    if hasObservation {
      coordinator.recordObservedBorderFrame(observed, windowID: windowID, sampledAt: 0)
    }
    coordinator.recordCompletedPosition(CGPoint(x: observed.x, y: observed.y), windowID: windowID)
    coordinator.recordCompletedSize(
      CGSize(width: 900, height: 800), windowID: windowID, incrementWriteCount: true, sizeWasReadBack: false
    )
    #expect(coordinator.latestBorderFrame(for: windowID) == (hasObservation ? observed : nil))
  }

  @Test
  func removedWindowCannotReuseCompletedBorderGeometry() {
    let coordinator = AXFrameCoordinator()
    let windowID = WindowID(rawValue: 1)
    coordinator.recordCompletedPosition(CGPoint(x: 100, y: 30), windowID: windowID)
    coordinator.recordCompletedSize(
      CGSize(width: 900, height: 800), windowID: windowID, incrementWriteCount: false, sizeWasReadBack: true
    )
    coordinator.retainBorderGeometry(for: [])
    #expect(coordinator.latestBorderFrame(for: windowID) == nil)
    #expect(coordinator.completedPosition(for: windowID) == nil)
    #expect(coordinator.completedSize(for: windowID) == nil)
  }

  @Test
  func segmentedBorderAllocatesOnlyNarrowEdgeSurfaces() {
    let geometries = windowBorderSegmentGeometries(windowFrame: Rect(x: 100, y: 200, width: 800, height: 600), width: 4, radius: 9)
    #expect(geometries == [
      WindowBorderSegmentGeometry(kind: .top, frame: Rect(x: 100, y: 200, width: 800, height: 13), pathOriginFromWindowBottom: CGPoint(x: 0, y: 587)),
      WindowBorderSegmentGeometry(kind: .bottom, frame: Rect(x: 100, y: 787, width: 800, height: 13), pathOriginFromWindowBottom: .zero),
      WindowBorderSegmentGeometry(kind: .left, frame: Rect(x: 100, y: 213, width: 13, height: 574), pathOriginFromWindowBottom: CGPoint(x: 0, y: 13)),
      WindowBorderSegmentGeometry(kind: .right, frame: Rect(x: 887, y: 213, width: 13, height: 574), pathOriginFromWindowBottom: CGPoint(x: 787, y: 13)),
    ])
  }

  @Test
  func outsidePlacementShiftsSegmentsPastWindowBounds() throws {
    let windowFrame = Rect(x: 100, y: 200, width: 800, height: 600), width = 4.0, radius = 9.0
    let geometries = windowBorderSegmentGeometries(windowFrame: windowFrame, width: width, radius: radius, placement: .outside)
    let ringFrame = Rect(x: windowFrame.x - width, y: windowFrame.y - width, width: windowFrame.width + width * 2, height: windowFrame.height + width * 2)
    #expect(geometries == windowBorderSegmentGeometries(windowFrame: ringFrame, width: width, radius: radius))
    #expect(try #require(geometries.first { $0.kind == .top }).frame == Rect(x: 96, y: 196, width: 808, height: 13))
    #expect(try #require(geometries.first { $0.kind == .bottom }).frame == Rect(x: 96, y: 791, width: 808, height: 13))
    let insidePixels = windowBorderSegmentGeometries(windowFrame: windowFrame, width: width, radius: radius).reduce(0) { $0 + Int($1.frame.width * $1.frame.height) }
    let outsidePixels = geometries.reduce(0) { $0 + Int($1.frame.width * $1.frame.height) }
    #expect(Double(outsidePixels) < Double(insidePixels) * 1.15)
  }

  @Test
  func windowServerBoundsBecomeValidatedBorderFrames() {
    #expect(normalizedWindowBorderFrame(CGRect(x: -120, y: 24, width: 1_200, height: 800)) == Rect(x: -120, y: 24, width: 1_200, height: 800))
    #expect(normalizedWindowBorderFrame(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 800)) == nil)
    #expect(normalizedWindowBorderFrame(CGRect(x: 0, y: 0, width: 0, height: 800)) == nil)
  }

  @Test
  func windowServerSizeConstraintsNormalizeUnboundedSentinels() {
    let cases: [(CGSize, CGSize, WindowSizeConstraints)] = [
      (CGSize(width: 500, height: 0), CGSize(width: 800, height: 100_000), .init(minimumWidth: 500, maximumWidth: 800, maximumHeight: nil, minimumHeight: nil)),
      (.zero, CGSize(width: 100_000, height: 900), .init(minimumWidth: nil, maximumWidth: nil, maximumHeight: 900, minimumHeight: nil)),
      (.zero, CGSize(width: 800, height: 900), .init(minimumWidth: nil, maximumWidth: 800, maximumHeight: 900, minimumHeight: nil)),
      (CGSize(width: 500, height: 446), CGSize(width: 100_000, height: 100_000), .init(minimumWidth: 500, maximumWidth: nil, maximumHeight: nil, minimumHeight: 446)),
      (CGSize(width: 196, height: 464), CGSize(width: 650, height: 1371), .init(minimumWidth: 196, maximumWidth: 650, maximumHeight: 1371, minimumHeight: 464)),
      (.zero, CGSize(width: CGFloat.infinity, height: CGFloat.nan), .init(minimumWidth: nil, maximumWidth: nil, maximumHeight: nil, minimumHeight: nil)),
      (CGSize(width: 723, height: 600), CGSize(width: 700, height: 500), .init(minimumWidth: 723, maximumWidth: 723, maximumHeight: 600, minimumHeight: 600)),
    ]
    for (minSize, maxSize, expected) in cases {
      #expect(normalizedWindowSizeConstraints(minimum: minSize, maximum: maxSize) == expected)
    }
  }

  @Test
  func nativeBoundsSnapshotQueriesEachWindowOnce() {
    let first = WindowID(rawValue: 1), second = WindowID(rawValue: 2)
    var queryCounts: [WindowID: Int] = [:]
    let snapshot = windowBorderFrameSnapshot(windowIDs: [first, second]) { windowID in
      queryCounts[windowID, default: 0] += 1
      return windowID == first ? Rect(x: 10, y: 20, width: 800, height: 600) : nil
    }
    #expect(snapshot[first] == Rect(x: 10, y: 20, width: 800, height: 600))
    #expect(snapshot[second] == nil)
    #expect(queryCounts == [first: 1, second: 1])
  }

  @MainActor
  private func syncSingle(_ manager: WindowBorderManager, id: WindowID, frame: Rect,
    prepare: Bool = true, reveal: Bool = false) {
    let plan = planWindowBorders(frames: [FrameAssignment(windowID: id, frame: frame)],
      selectedWindowID: id, hiddenWindowIDs: [], monitorFrames: [monitor], style: style)
    if prepare { manager.prepareForSelection(id, displayedFrame: frame) }
    manager.sync(plan, displayedFrames: [id: frame], stacking: frontmostStacking(for: id))
    if reveal { manager.revealPendingBorders() }
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func eachDisplayOverlayHidesOnlyItsOwnBordersUntilEveryOneLands() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    let plan = planWindowBorders(
      frames: [FrameAssignment(windowID: windowID, frame: frame)],
      selectedWindowID: windowID, hiddenWindowIDs: [], monitorFrames: [monitor], style: style
    )
    manager.prepareForSelection(windowID, displayedFrame: frame)
    manager.sync(plan, displayedFrames: [windowID: frame], stacking: frontmostStacking(for: windowID))
    manager.revealPendingBorders()
    #expect(manager.showsActiveRing(for: windowID))

    manager.setPresentationHidden([WindowID(rawValue: 2)], for: 2)
    #expect(manager.showsActiveRing(for: windowID))
    manager.setPresentationHidden([windowID], for: 1)
    #expect(!manager.showsActiveRing(for: windowID))
    // A ring the overlay stands in for stays put until the refresh made just before it shows.
    let moved = Rect(x: 300, y: 100, width: 800, height: 600)
    #expect(!manager.updateGeometry(frames: [windowID: moved], style: style))
    #expect(manager.updateGeometry(frames: [windowID: moved], style: style, includingHidden: true))
    manager.setPresentationHidden([windowID], for: 2)
    manager.setPresentationHidden([], for: 1)
    #expect(!manager.showsActiveRing(for: windowID))
    manager.setPresentationHidden([], for: 2)
    #expect(manager.showsActiveRing(for: windowID))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func bordersLeaveMissionControlOnceTheDesktopReturnsAfterTheSpaceSwitch() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    manager.sync(
      planWindowBorders(frames: [FrameAssignment(windowID: windowID, frame: frame)], selectedWindowID: windowID,
        hiddenWindowIDs: [], monitorFrames: [monitor], style: style),
      displayedFrames: [windowID: frame], stacking: frontmostStacking(for: windowID))
    manager.setFullscreenOrderingSuspended([windowID])
    #expect(manager.collectionBehaviors(for: windowID).allSatisfy { !$0.contains(.transient) })
    // The desktop Space already shows when the daemon releases the suspension.
    manager.setFullscreenOrderingSuspended([])
    let behaviors = manager.collectionBehaviors(for: windowID)
    #expect(!behaviors.isEmpty && behaviors.allSatisfy { $0.contains(.transient) })

    // A window that closes while suspended leaves a spare that a later window reuses.
    manager.setFullscreenOrderingSuspended([windowID])
    let next = WindowID(rawValue: 2)
    for id in [nil, next] {
      let frames = id.map { [FrameAssignment(windowID: $0, frame: frame)] } ?? []
      manager.sync(
        planWindowBorders(frames: frames, selectedWindowID: id, hiddenWindowIDs: [], monitorFrames: [monitor],
          style: style),
        displayedFrames: id.map { [$0: frame] } ?? [:], stacking: frontmostStacking(for: id ?? windowID))
    }
    manager.setFullscreenOrderingSuspended([])
    let reused = manager.collectionBehaviors(for: next)
    #expect(!reused.isEmpty && reused.allSatisfy { $0.contains(.transient) })
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func minimizingWindowRingGoesAsItsAnimationStarts() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1)
    syncSingle(manager, id: windowID, frame: Rect(x: 100, y: 100, width: 800, height: 600), reveal: true)
    manager.hideMinimizing { _ in false }
    #expect(manager.showsActiveRing(for: windowID))
    manager.hideMinimizing { $0 == windowID }
    #expect(!manager.showsActiveRing(for: windowID))
  }

  @Test func onlyATabOfTheSameAppTakesTheRingOfAWindowThatLeft() {
    let left = WindowID(rawValue: 1), other = WindowID(rawValue: 2)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    func takes(_ id: WindowID, _ processID: pid_t, _ place: Rect) -> Bool {
      tabTakesPlace(of: left, processID: 41, frame: frame,
        in: [(id: id, processID: processID, layer: 0, frame: place)])
    }
    #expect(takes(other, 41, frame))
    #expect(!takes(left, 41, frame))
    #expect(!takes(other, 42, frame))
    #expect(!takes(other, 41, Rect(x: 900, y: 100, width: 800, height: 600)))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func windowGoneFromTheScreenTakesItsRingAndBringsItBack() {
    var now = 0.0
    let manager = WindowBorderManager(now: { now })
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1), frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: windowID, frame: frame, reveal: true)
    // Another Space shows: the window is still there, and its ring slides back with it.
    manager.windowLeftScreen(windowID) { _ in false }
    #expect(manager.showsActiveRing(for: windowID))
    #expect(!manager.windowReturned(windowID))

    manager.windowLeftScreen(windowID) { _ in true }
    #expect(!manager.showsActiveRing(for: windowID))
    // Its app still lists it long after: a new plan draws nothing around the empty place.
    now = 5
    syncSingle(manager, id: windowID, frame: Rect(x: 104, y: 104, width: 792, height: 592), prepare: false, reveal: true)
    #expect(!manager.showsActiveRing(for: windowID))
    #expect(manager.windowReturned(windowID))
    syncSingle(manager, id: windowID, frame: frame, prepare: false, reveal: true)
    #expect(manager.showsActiveRing(for: windowID))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func closingWindowRingStaysHiddenWhilePlansStillTrackIt() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1), frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: windowID, frame: frame, reveal: true)
    #expect(manager.showsActiveRing(for: windowID))
    manager.hideClosing(windowID)
    #expect(!manager.showsActiveRing(for: windowID))
    syncSingle(manager, id: windowID, frame: Rect(x: 104, y: 104, width: 792, height: 592), prepare: false, reveal: true)
    #expect(!manager.showsActiveRing(for: windowID))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func selectionHandoffShowsTheNewWindowWhenOnlyTheOldOneWasHidden() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let hidden = WindowID(rawValue: 1), shown = WindowID(rawValue: 2)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: hidden, frame: frame, reveal: true)
    manager.setPresentationHidden([hidden], for: 1)
    syncSingle(manager, id: shown, frame: frame, reveal: true)
    #expect(manager.showsActiveRing(for: shown))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func suppressedBordersStayHiddenUntilRestored() {
    let manager = WindowBorderManager(), windowID = WindowID(rawValue: 1)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: windowID, frame: frame)
    #expect(manager.performance.visible == 1)
    manager.setSuppressed(true)
    syncSingle(manager, id: windowID, frame: frame, reveal: true)
    #expect(manager.performance.visible == 0)
    manager.setSuppressed(false)
    syncSingle(manager, id: windowID, frame: frame)
    #expect(manager.performance.visible == 1)
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func untrackedWindowBordersAreReusedInsteadOfCreatingPanels() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: WindowID(rawValue: 1), frame: frame)
    syncSingle(manager, id: WindowID(rawValue: 2), frame: frame)
    let panels = manager.transparentSurfaceWindowIDs
    syncSingle(manager, id: WindowID(rawValue: 3), frame: frame)
    #expect(manager.transparentSurfaceWindowIDs == panels)
    #expect(manager.performance.visible == 1)
  }

  @Test @MainActor
  func unchangedSelectionPreservesStacking() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let windowID = WindowID(rawValue: 1), frame = Rect(x: 100, y: 100, width: 800, height: 600)
    syncSingle(manager, id: windowID, frame: frame)
    let panels = NSApp.windows.filter { manager.transparentSurfaceWindowIDs.contains(CGWindowID($0.windowNumber)) }
    #expect(panels.count == 4 && panels.allSatisfy { $0.level == .floating })
    manager.prepareForSelection(windowID, displayedFrame: frame)
    #expect(panels.allSatisfy { $0.level == .floating })
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func selectionHandoffKeepsNativeBorderPanelsOrderedAndTransparent() {
    let overlay = BorderOverlay(windowID: WindowID(rawValue: 1))
    defer { overlay.hide() }
    overlay.sync(
      frame: Rect(x: 100, y: 100, width: 800, height: 600),
      width: 4, color: 0xffff_ffff, windowCorners: WindowCorners(12),
      captureEnabled: false, placement: .inside
    )
    overlay.applyCompositorFallback()
    overlay.revealPendingOpacity()
    let panels = NSApp.windows.filter {
      overlay.windowIDs.contains(CGWindowID($0.windowNumber))
    }
    #expect(panels.count == 4)
    #expect(panels.allSatisfy { $0.isVisible })

    overlay.retarget(to: WindowID(rawValue: 2), preservingBacking: true)

    #expect(panels.allSatisfy { $0.isVisible })
    #expect(panels.allSatisfy { $0.alphaValue == 0 })
    overlay.sync(
      frame: Rect(x: 120, y: 100, width: 800, height: 600),
      width: 4, color: 0xffff_ffff, windowCorners: WindowCorners(12),
      captureEnabled: false, placement: .inside
    )
    overlay.applyCompositorFallback()
    overlay.revealPendingOpacity()
    #expect(panels.allSatisfy { $0.isVisible && $0.alphaValue == 1 })
    overlay.hide()
    // Hidden panels stay ordered in, transparent and compacted, so hiding never waits
    // for a WindowServer ordering round trip.
    #expect(panels.allSatisfy { $0.alphaValue == 0 && $0.frame.width <= 1 })
    #expect(overlay.estimatedSurfacePixels == 0)
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func translationReusesBorderPathsAndSelectionBacking() {
    let manager = WindowBorderManager()
    let first = WindowID(rawValue: 1)
    let second = WindowID(rawValue: 2)
    let frame = Rect(x: 100, y: 100, width: 800, height: 600)
    let plan = planWindowBorders(
      frames: [FrameAssignment(windowID: first, frame: frame)],
      selectedWindowID: first, hiddenWindowIDs: [], monitorFrames: [monitor], style: style
    )
    manager.prepareForSelection(first, displayedFrame: frame)
    manager.sync(plan, displayedFrames: [first: frame], stacking: frontmostStacking(for: first))
    manager.revealPendingBorders()
    #expect(manager.activeWindowID == first)
    let panels = NSApp.windows.filter {
      manager.transparentSurfaceWindowIDs.contains(CGWindowID($0.windowNumber))
    }
    let layers = panels.compactMap { $0.contentView?.layer?.sublayers?.first }
    let initialFrames = layers.map(\.frame)
    #expect(layers.count == 4)
    #expect(layers.allSatisfy { $0.cornerCurve == .continuous && $0.borderWidth == style.width })
    let translated = Rect(x: 180, y: 130, width: 800, height: 600)
    manager.updateGeometry(frames: [first: translated], style: style)
    for (panel, (layer, initialFrame)) in zip(panels, zip(layers, initialFrames)) {
      let current = panel.contentView?.layer?.sublayers?.first
      #expect(current === layer)
      #expect(current?.frame == initialFrame)
    }
    let pixels = manager.performance.estimatedSurfacePixels
    manager.prepareForSelection(second, displayedFrame: translated)
    manager.revealPendingBorders()
    #expect(manager.activeWindowID == second)
    #expect(manager.performance.allocated == 1)
    #expect(manager.performance.estimatedSurfacePixels == pixels)
    for (panel, (layer, initialFrame)) in zip(panels, zip(layers, initialFrames)) {
      let current = panel.contentView?.layer?.sublayers?.first
      #expect(current === layer)
      #expect(current?.frame == initialFrame)
    }
    let resized = Rect(x: 180, y: 130, width: 900, height: 650)
    #expect(manager.updateGeometry(frames: [second: resized], style: style))
    for (panel, initialFrame) in zip(panels, initialFrames) {
      #expect(panel.contentView?.layer?.sublayers?.first?.frame != initialFrame)
    }
    #expect(!manager.updateGeometry(frames: [second: resized], style: style))
    // Reassert native geometry if AppKit moved one of our panels independently.
    if let panel = panels.first {
      let expected = panel.frame
      panel.setFrameOrigin(NSPoint(x: expected.minX + 20, y: expected.minY))
      manager.revealPendingBorders()
      #expect(panel.frame == expected)
    }
    manager.prepareForSelection(nil, displayedFrame: nil)
    #expect(manager.activeWindowID == nil)
    #expect(manager.performance.estimatedSurfacePixels == 0)
    #expect(manager.performance.visible == 0)
    manager.hide()
  }

  @Test @MainActor
  func boundsProbeWaitsForTheOwnedSurfaceToAcquireGeometry() {
    let nativeFrame = Mutex<CGRect?>(.zero)
    let provider = WindowServerBoundsProvider(
      boundsReader: { _ in nativeFrame.withLock { $0 } }, windowExists: { _ in true })
    let owned = WindowID(rawValue: 1)
    provider.probe(ownedWindowID: owned)
    #expect(!provider.isAvailable)
    let valid = CGRect(x: 20, y: 30, width: 4, height: 500)
    nativeFrame.withLock { $0 = valid }
    provider.probe(ownedWindowID: owned)
    #expect(provider.isAvailable)
    #expect(provider.frame(for: owned) == Rect(x: 20, y: 30, width: 4, height: 500))
    // Actual lookup failure still disables the optional path and returns nil
    // so callers immediately use public metadata/Accessibility.
    nativeFrame.withLock { $0 = nil }
    #expect(provider.frame(for: owned) == nil)
    #expect(!provider.isAvailable)
    nativeFrame.withLock { $0 = valid }
    provider.probe(ownedWindowID: owned)
    #expect(!provider.isAvailable)
    #expect(provider.frame(for: owned) == nil)
    #expect(provider.failureCount == 1)
  }

  /// Boxed numbers in the array match no window: every lookup failure then read as a close.
  @Test
  func publicWindowExistenceFindsAListedWindow() {
    let listed = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
    let numbers = listed.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    // Any single window, such as another test's, may close before its lookup.
    #expect(numbers.contains(where: publicWindowExists))
    #expect(!publicWindowExists(UInt32.max))
  }

  @Test(arguments: [UInt64.max, 2]) @MainActor
  func aFailedLookupForAnotherWindowKeepsTheOptionalBoundsBackend(lookup: UInt64) {
    let provider = WindowServerBoundsProvider(
      boundsReader: { $0 == 2 ? nil : CGRect(x: 20, y: 30, width: 800, height: 500) },
      windowExists: { $0 != 2 })
    let owned = WindowID(rawValue: 1)
    provider.probe(ownedWindowID: owned)
    #expect(provider.frame(for: WindowID(rawValue: lookup)) == nil)
    #expect(provider.isAvailable)
    #expect(provider.failureCount == 0)
    #expect(provider.frame(for: owned) == Rect(x: 20, y: 30, width: 800, height: 500))
  }

  @Test @MainActor
  func boundsReadsCanBeSharedByIndependentFrameLanes() async {
    let provider = WindowServerBoundsProvider(boundsReader: { _ in
      CGRect(x: 20, y: 30, width: 800, height: 500)
    })
    let owned = WindowID(rawValue: 1)
    provider.probe(ownedWindowID: owned)
    let expected = Rect(x: 20, y: 30, width: 800, height: 500)
    await withTaskGroup(of: Rect?.self) { group in
      for _ in 0..<40 { group.addTask { provider.frame(for: owned) } }
      for await frame in group { #expect(frame == expected) }
    }
    #expect(provider.successfulLookupCount == 40)
  }

  /// Snapshot passes read constraints per window off the main thread once the probe settled.
  @Test @MainActor
  func constraintReadsSettleOnceAndRunOffTheMainThread() async {
    let provider = WindowServerBoundsProvider(boundsReader: { _ in nil }, windowExists: { _ in true })
    #expect(!provider.constraintProbeSettled)
    provider.probe(ownedWindowID: WindowID(rawValue: UInt64(UInt32.max)))
    #expect(provider.constraintProbeSettled)
    let fallbacks = provider.constraintFallbackCount
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<40 {
        group.addTask { #expect(provider.sizeConstraints(for: WindowID(rawValue: 2)) == nil) }
      }
    }
    #expect(provider.constraintFallbackCount == fallbacks + 40)
  }

  @Test @MainActor
  func ownedSurfaceWindowIDRemainsReadableAfterRapidOverlayChanges() throws {
    let manager = WindowBorderManager(), frame = Rect(x: 100, y: 100, width: 800, height: 600)
    for rawWindowID in 1...24 {
      syncSingle(manager, id: WindowID(rawValue: UInt64(rawWindowID)), frame: frame, prepare: false)
      _ = manager.ownedSurfaceWindowID
    }
    let owned = try #require(manager.ownedSurfaceWindowID)
    #expect(manager.transparentSurfaceWindowIDs.contains(CGWindowID(owned.rawValue)))
  }

  @Test @MainActor
  func initialInactiveBorderBatchReservesEveryAllocation() {
    let manager = WindowBorderManager()
    let windowIDs = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let frames = Dictionary(uniqueKeysWithValues: windowIDs.enumerated().map {
      ($1, Rect(x: Double($0 * 400), y: 100, width: 380, height: 600))
    })
    let inactiveStyle = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xffff_ffff,
      inactiveEnabled: true, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    let plan = planWindowBorders(frames: frames.map { FrameAssignment(windowID: $0.key, frame: $0.value) },
      selectedWindowID: windowIDs[0], hiddenWindowIDs: [], monitorFrames: [monitor], style: inactiveStyle)
    manager.sync(plan, displayedFrames: frames, stacking: frontmostStacking(for: windowIDs[0]))
    #expect(manager.performance.allocated == 3 && manager.performance.visible == 3)
  }

  @Test @MainActor
  func borderPanelsFloatOnlyWhileActiveWindowIsFrontmost() {
    let target = WindowID(rawValue: 1), pictureInPicture = WindowID(rawValue: 2)
    let overlay = BorderOverlay(windowID: target)
    let normal = NSWindow.Level.normal.rawValue, floating = NSWindow.Level.floating.rawValue
    #expect(overlay.windowLevelRawValues.allSatisfy { $0 == normal })
    overlay.setStacking(frontmostStacking(for: target))
    #expect(overlay.windowLevelRawValues.allSatisfy { $0 == floating })
    overlay.setStacking(.inactive(for: target))
    #expect(overlay.windowLevelRawValues.allSatisfy { $0 == normal })
    overlay.setStacking(WindowBorderStacking(targetWindowID: target, activeWindowIsFrontmost: true,
      upperBoundWindowID: pictureInPicture, upperBoundLevel: floating))
    #expect(overlay.windowLevelRawValues.allSatisfy { $0 == floating })
    #expect(overlay.upperBoundWindowNumbers.allSatisfy { $0 == Int(pictureInPicture.rawValue) })
    overlay.setStacking(frontmostStacking(for: target))
    #expect(overlay.windowLevelRawValues.allSatisfy { $0 == floating })
    #expect(overlay.upperBoundWindowNumbers.allSatisfy { $0 == nil })
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func floatingBorderColorRingsTheFocusedFloatingWindowInSync() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let floating = WindowID(rawValue: 2)
    let frame = Rect(x: 100, y: 100, width: 400, height: 600)
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0x00ff_ffff, floatingColor: 0xffff_ffff,
      inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    let plan = planWindowBorders(frames: [FrameAssignment(windowID: floating, frame: frame)],
      selectedWindowID: floating, hiddenWindowIDs: [], monitorFrames: [monitor],
      floatingWindowIDs: [floating], style: style)
    manager.prepareForSelection(floating, displayedFrame: frame)
    manager.sync(plan, displayedFrames: [floating: frame], stacking: frontmostStacking(for: floating))
    manager.revealPendingBorders()
    #expect(manager.showsActiveRing(for: floating))
    #expect(manager.performance.activeOpacity == 1)
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func selectionRevealsTheFloatingBorderColorBeforeTheNextPlan() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let tiled = WindowID(rawValue: 1), floating = WindowID(rawValue: 2)
    let tiledFrame = Rect(x: 100, y: 100, width: 400, height: 600)
    let floatingFrame = Rect(x: 520, y: 100, width: 400, height: 600)
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0x00ff_ffff, floatingColor: 0xffff_ffff,
      inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    manager.prepareForSelection(tiled, displayedFrame: tiledFrame)
    let plan = planWindowBorders(frames: [
      FrameAssignment(windowID: tiled, frame: tiledFrame),
      FrameAssignment(windowID: floating, frame: floatingFrame),
    ], selectedWindowID: tiled, hiddenWindowIDs: [], monitorFrames: [monitor],
      floatingWindowIDs: [floating], style: style)
    manager.sync(plan, displayedFrames: [tiled: tiledFrame, floating: floatingFrame],
      stacking: frontmostStacking(for: tiled))
    manager.prepareForSelection(floating, displayedFrame: floatingFrame)
    manager.revealPendingBorders()
    #expect(manager.showsActiveRing(for: floating))
  }

  @Test(.enabled(if: desktopVisibleTestsRun, "Shows real border panels on screen")) @MainActor
  func tabHandoffUpdatesTheReusedRingToTheFloatingBorderColor() {
    let manager = WindowBorderManager()
    defer { manager.hide() }
    let tiled = WindowID(rawValue: 1), floating = WindowID(rawValue: 2)
    let frame = Rect(x: 100, y: 100, width: 400, height: 600)
    let style = WindowBorderStyle(enabled: true, width: 4, activeColor: 0xffff_ffff, floatingColor: 0x55ff_0000,
      inactiveEnabled: false, inactiveColor: 0x66ff_ffff, captureEnabled: false)
    let plan = planWindowBorders(frames: [FrameAssignment(windowID: tiled, frame: frame)],
      selectedWindowID: tiled, hiddenWindowIDs: [], monitorFrames: [monitor],
      floatingWindowIDs: [floating], style: style)
    manager.prepareForSelection(tiled, displayedFrame: frame)
    manager.sync(plan, displayedFrames: [tiled: frame], stacking: frontmostStacking(for: tiled))
    manager.revealPendingBorders()
    #expect(manager.performance.activeOpacity == 1)
    manager.prepareForSelection(
      floating, displayedFrame: Rect(x: -399, y: 100, width: 400, height: 600),
      plannedFrame: frame, previousActiveIsHidden: true)
    #expect(abs(manager.performance.activeOpacity - Double(0x55) / 255) < 0.001)
  }

  private func frontmostStacking(for windowID: WindowID) -> WindowBorderStacking {
    WindowBorderStacking(targetWindowID: windowID, activeWindowIsFrontmost: true, upperBoundWindowID: nil, upperBoundLevel: nil)
  }

  /// Runs `triggers` (in ms) against a fake clock; returns the pass times.
  @MainActor private func settlePasses(triggers: [Int], until end: Int) -> (passes: [Int], scheduled: Int) {
    var now = 0
    var pending: [(at: Int, cancelled: Bool, work: @MainActor () -> Void)] = []
    let settle = WindowBorderStackingSettle { delay, work in
      pending.append((now + delay, false, work))
      let index = pending.count - 1
      return { pending[index].cancelled = true }
    }
    var passes: [Int] = []
    settle.onPass = { passes.append(now) }
    for time in triggers + [end] {
      while let next = pending.indices
        .filter({ !pending[$0].cancelled && pending[$0].at <= time })
        .min(by: { pending[$0].at < pending[$1].at })
      {
        now = pending[next].at
        pending[next].cancelled = true
        pending[next].work()
      }
      now = time
      if time != end { settle.trigger() }
    }
    return (passes, pending.count)
  }

  @Test @MainActor func reorderSettlesAt16_40_80AndCoalescesALaterTrigger() {
    #expect(settlePasses(triggers: [0], until: 200) == ([16, 40, 80], 3))
    #expect(settlePasses(triggers: [0, 20], until: 200) == ([16, 36, 60, 100], 6))
  }

  @Test func borderAuditComparesEdgesWithWindowServerBounds() {
    let id = { WindowID(rawValue: $0) }
    let expected: [WindowID: [UInt32: Rect]] = [
      id(1): [10: Rect(x: 0, y: 0, width: 800, height: 8), 11: Rect(x: 0, y: 592, width: 800, height: 8)],
      id(2): [20: Rect(x: 900, y: 0, width: 800, height: 8)],
      id(3): [30: Rect(x: 0, y: 0, width: 10, height: 10)],
    ]
    let actual: [UInt32: Rect] = [
      10: Rect(x: 1, y: 0, width: 800, height: 8),
      11: Rect(x: 0, y: 592, width: 800, height: 8),
      20: Rect(x: 1_299, y: 0, width: 800, height: 8),
    ]
    #expect(
      windowBorderAuditReport(expected: expected, actual: actual, backend: "windowserver")
        == "backend=windowserver compared=2 mismatches>2pt=1 worst=399.00pt wid=2")
    #expect(
      windowBorderAuditReport(expected: [:], actual: [:], backend: "fallback:move")
        == "backend=fallback:move no-comparable-borders")
  }
}

private final class RoundTestScreen: NSScreen {
  @objc(_cornerRadius) var testCornerRadius: CGFloat { 31 }
}
