import Testing
import AppKit
import DefiConfig
import class SwiftUI.NSHostingController
import class SwiftUI.NSHostingMenu

@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct MenuBarTests {
  @Test
  func swiftUIMenuKeepsWorkspaceSelectionAndCommandRouting() throws {
    _ = NSApplication.shared
    var commands: [String] = []
    let state = MenuBarState(accessibilityState: { .granted }, detectConflictingWindowManagers: { [] })
    state.update(monitors: [MenuMonitor(id: 1, isFocused: true, activeWorkspace: "dev",
      workspaces: [MenuWorkspace(id: "dev", label: "Dev"), MenuWorkspace(id: "web", label: "Web")])])
    let menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: { commands.append($0) }))
    menu.update()
    #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["Workspaces", "Settings…", "-", "Support Defi…", "-", "Quit Defi"])
    #expect(menu.items.allSatisfy { $0.image == nil })
    let settings = try #require(menu.items.first { $0.title == "Settings…" })
    #expect(settings.keyEquivalent == ",")
    #expect(settings.keyEquivalentModifierMask == .command)
    let workspaces = try #require(menu.items.first { $0.title == "Workspaces" }?.submenu)
    workspaces.update()
    #expect(workspaces.items.first { $0.title == "Dev" }?.state == .on)
    workspaces.performActionForItem(at: try #require(workspaces.items.firstIndex { $0.title == "Web" }))
    menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Quit Defi" }))
    let deadline = Date().addingTimeInterval(1)
    // real-time: NSMenu actions dispatch on the main run loop
    while commands.count < 2, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    #expect(commands == ["workspace web", "quit"])
  }

  @Test
  func swiftUIMenuShowsAndQuitsConflictingWindowManagers() throws {
    _ = NSApplication.shared
    var quitNames: [String] = []
    let magnet = ConflictingWindowManager(
      name: "Magnet", bundleIdentifier: "com.crowdcafe.windowmagnet", processID: 99)
    let state = MenuBarState(
      accessibilityState: { .granted },
      detectConflictingWindowManagers: { [magnet] },
      onQuitConflictingWindowManager: { quitNames.append($0.name) }
    )
    let menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: { _ in }))
    menu.update()
    let quitIndex = try #require(menu.items.firstIndex { $0.title == "Quit Magnet (Conflicts with Defi)" })
    menu.performActionForItem(at: quitIndex)
    let deadline = Date().addingTimeInterval(1)
    // real-time: NSMenu actions dispatch on the main run loop
    while quitNames.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    #expect(quitNames == ["Magnet"])
    #expect(state.conflictingWindowManagers.isEmpty)
  }

  @Test
  func stripShowsEveryDisplayAndHitsTheClickedWorkspace() throws {
    let state = MenuBarState(accessibilityState: { .granted }, detectConflictingWindowManagers: { [] })
    let left = MenuMonitor(id: 1, isFocused: false, activeWorkspace: "1",
      workspaces: [MenuWorkspace(id: "1", label: "1"), MenuWorkspace(id: "2", label: "2", isEmpty: true)])
    let right = MenuMonitor(id: 2, isFocused: true, activeWorkspace: "web",
      workspaces: [MenuWorkspace(id: "dev", label: "dev", icon: "terminal", position: 1),
        MenuWorkspace(id: "web", label: "web", icon: "not.a.real.defi.symbol", position: 2),
        MenuWorkspace(id: "3", label: "3", position: 3, isEmpty: true)])
    state.update(monitors: [left, right], config: MenuBarConfig(show: .all))
    #expect(state.activeLabel == "web")
    #expect(state.workspaces.map(\.id) == ["dev", "web", "3"])

    let dots = menuBarLayout(state.displayedMonitors, config: state.config)
    #expect(dots.marks.map(\.workspaceID) == ["1", "2", "dev", "web", "3"])
    #expect(dots.dividers.count == 1)
    let web = try #require(dots.marks.first { $0.workspaceID == "web" })
    let dev = try #require(dots.marks.first { $0.workspaceID == "dev" })
    #expect(web.knockout && web.rect.width > dev.rect.width && dev.contentAlpha == 0)
    // An empty workspace is a ring, an occupied one a dot, and the unfocused display is dimmer.
    let empty = try #require(dots.marks.first { $0.workspaceID == "3" })
    #expect(empty.fill == 0 && empty.stroke > 0 && dev.fill > 0 && dev.stroke == 0)
    #expect(dots.marks[0].fill < 1 && dots.marks[0].knockout)
    for mark in dots.marks {
      #expect(dots.workspace(atX: mark.rect.midX) == mark.workspaceID)
    }
    // A click inside a wide mark wins over a nearer dot's looser tap area.
    #expect(dots.workspace(atX: web.rect.minX + 1) == "web")
    #expect(dots.workspace(atX: dots.size.width + 20) == nil)

    state.update(monitors: [left, right], config: MenuBarConfig(workspaceStyle: .icon, indicator: .pill, show: .current))
    let pills = menuBarLayout(state.displayedMonitors, config: state.config)
    #expect(pills.marks.map(\.workspaceID) == ["dev", "web", "3"] && pills.dividers.isEmpty)
    #expect(pills.marks.allSatisfy { $0.rect.height > 6 && $0.contentAlpha > 0 })
    #expect(pills.marks.map(\.label) == [nil, nil, "3"])
    #expect(menuBarSymbol("not.a.real.defi.symbol") != nil)
    #expect(menuBarImage(pills).isTemplate)

    // The update arrow belongs to no workspace, so a click on it opens the menu.
    let update = menuBarLayout(state.displayedMonitors, config: state.config, updateAvailable: true)
    let arrow = try #require(update.marks.last)
    #expect(update.marks.count == pills.marks.count + 1 && arrow.rect.maxX < update.size.width)
    #expect(update.workspace(atX: arrow.rect.midX) == nil)

    let circles = menuBarLayout(state.displayedMonitors, config: MenuBarConfig(indicator: .circle, show: .current))
    #expect(circles.marks.map(\.label) == ["1", "2", "3"])
    #expect(circles.marks.allSatisfy { $0.rect.width == $0.rect.height && $0.icon == nil })
    let iconCircles = menuBarLayout(state.displayedMonitors,
      config: MenuBarConfig(workspaceStyle: .iconAndName, indicator: .circle, show: .current))
    #expect(iconCircles.marks.map(\.label) == [nil, nil, "3"] && iconCircles.marks[0].icon == "terminal")
    let boxes = menuBarLayout(state.displayedMonitors,
      config: MenuBarConfig(indicator: .box, inactiveStyle: .outlined, equalWidth: true, show: .current))
    #expect(Set(boxes.marks.map(\.rect.width)).count == 1 && boxes.marks[0].radius < boxes.marks[0].rect.height / 2)
    #expect(boxes.marks[0].stroke > 0 && !boxes.marks[0].knockout && boxes.marks[1].knockout)
    state.update(monitors: [left, right], config: MenuBarConfig(show: .active))
    let active = menuBarLayout(state.displayedMonitors, config: state.config)
    #expect(active.marks.map(\.workspaceID) == ["web"] && active.marks[0].knockout && active.dividers.isEmpty)
  }

  @Test(arguments: ["curlybraces", "hammer", "wrench.and.screwdriver", "terminal", "envelope", "square.grid.2x2", "globe", nil])
  func circleCentersItsContentOffTheRim(icon: String?) throws {
    let workspace = MenuWorkspace(id: "a", label: "a", icon: icon, position: 12)
    let layout = menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: "a", workspaces: [workspace])],
      config: MenuBarConfig(workspaceStyle: .icon, indicator: .circle))
    let rect = try #require(layout.marks.first).rect
    let scale: CGFloat = 4
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(layout.size.width * scale),
      pixelsHigh: Int(layout.size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = layout.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    menuBarImage(layout).draw(in: CGRect(origin: .zero, size: layout.size))
    NSGraphicsContext.restoreGraphicsState()
    let radius = rect.width / 2 - 0.75
    let rim = stride(from: 0, to: 2 * CGFloat.pi, by: .pi / 60).map { angle in
      bitmap.colorAt(x: Int((rect.midX + radius * cos(angle)) * scale),
        y: Int((rect.midY + radius * sin(angle)) * scale))?.alphaComponent ?? 0
    }
    #expect(rim.allSatisfy { $0 > 0.95 })
    // The cut-out content, as pixels: its box must share the circle's center.
    let holes = (0..<bitmap.pixelsHigh).flatMap { y in (0..<bitmap.pixelsWide).map { (x: $0, y: y) } }.filter {
      let x = (CGFloat($0.x) + 0.5) / scale, y = (CGFloat($0.y) + 0.5) / scale
      return hypot(x - rect.midX, y - rect.midY) < radius && (bitmap.colorAt(x: $0.x, y: $0.y)?.alphaComponent ?? 1) < 0.5
    }
    let xs = holes.map(\.x), ys = holes.map(\.y)
    let centerX = CGFloat(try #require(xs.min()) + (try #require(xs.max())) + 1) / 2 / scale
    let centerY = CGFloat(try #require(ys.min()) + (try #require(ys.max())) + 1) / 2 / scale
    #expect(abs(centerX - rect.midX) < 0.2 && abs(centerY - rect.midY) < 0.2)
  }

  @Test(arguments: [
    (WorkspaceLabelStyle.name, "Code" as String?, nil as String?),
    (.icon, nil, "terminal"),
    (.iconAndName, "Code", "terminal"),
    (.number, "1", nil),
    (.none, nil, nil),
  ])
  func defaultSettingsPreviewDemonstratesWorkspaceLabels(
    style: WorkspaceLabelStyle, label: String?, icon: String?
  ) throws {
    var config = Config()
    config.menuBar.workspaceStyle = style
    let monitors = SettingsMenuBarPreview.sampleMonitors(config, displays: 1)
    let marks = menuBarLayout(monitors, config: config.menuBar).marks
    let active = try #require(marks.first)
    #expect(active.label == label && active.icon == icon && active.contentAlpha > 0)
    #expect(marks.dropFirst().map(\.label) == (style == .none ? [nil, nil] : ["2", "3"]))
  }

  @Test(arguments: [60.0, 300])
  func settingsPreviewNeverWidensItsPage(columnsWidth: Double) {
    var config = Config()
    config.workspaces.names = ["dev", "web", "a-long-workspace-name"]
    config.workspaces.icons = ["dev": "curlybraces", "web": "globe", "a-long-workspace-name": "hammer"]
    config.menuBar.workspaceStyle = .iconAndName
    config.menuBar.indicator = .box
    config.menuBar.equalWidth = true
    config.menuBar.columns = true
    config.menuBar.columnsWidth = columnsWidth
    let preview = NSHostingController(rootView: SettingsMenuBarPreview(config: config, displayCount: 1))
    #expect(preview.sizeThatFits(in: CGSize(width: 600, height: 400)).width == 600)
  }

  @Test
  func increaseContrastDarkensFaintMarksBelowTheActiveOne() {
    let left = MenuMonitor(id: 1, isFocused: false, activeWorkspace: "1", workspaces: [MenuWorkspace(id: "1", label: "1")])
    let right = MenuMonitor(id: 2, isFocused: true, activeWorkspace: "a",
      workspaces: [MenuWorkspace(id: "a", label: "a"), MenuWorkspace(id: "b", label: "b", isEmpty: true)])
    let config = MenuBarConfig(indicator: .pill, inactiveStyle: .outlined)
    let plain = menuBarLayout([left, right], config: config)
    let contrast = menuBarLayout([left, right], config: config, increaseContrast: true)
    func mark(_ layout: MenuBarLayout, _ id: String) -> MenuBarMark? { layout.marks.first { $0.workspaceID == id } }
    let (before, after) = (mark(plain, "b"), mark(contrast, "b"))
    #expect(after!.stroke > before!.stroke && after!.stroke < 1)
    #expect(after!.contentAlpha > before!.contentAlpha && after!.contentAlpha < 1)
    // The unfocused display dims less.
    #expect(mark(contrast, "1")!.fill > mark(plain, "1")!.fill)
    #expect(mark(contrast, "a") == mark(plain, "a"))
    #expect(menuBarContrastAlpha(0, increaseContrast: true) == 0)
  }

  @Test
  func idleDisplaysAndMissingDisplaysStayReadable() {
    let state = MenuBarState(accessibilityState: { .granted }, detectConflictingWindowManagers: { [] })
    let busy = MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [MenuWorkspace(id: "1", label: "1")])
    let idle = MenuMonitor(id: 2, isFocused: false, activeWorkspace: "2",
      workspaces: [MenuWorkspace(id: "2", label: "1", isEmpty: true)])
    state.update(monitors: [busy, idle])
    #expect(state.displayedMonitors.map(\.id) == [1])
    state.update(monitors: [MenuMonitor(id: 1, isFocused: false, activeWorkspace: "1",
      workspaces: [MenuWorkspace(id: "1", label: "1", isEmpty: true)]), MenuMonitor(id: 2, isFocused: true,
      activeWorkspace: "2", workspaces: [MenuWorkspace(id: "2", label: "1", isEmpty: true)])])
    #expect(state.displayedMonitors.map(\.id) == [2])
    // Before Accessibility is granted the daemon knows no display; the item must not shrink to nothing.
    #expect(menuBarImage(menuBarLayout([], config: MenuBarConfig())).size.width >= 10)
  }

  /// The indicator jumped in tint or place when its animation started or ended.
  @Test
  func morphFramesMatchTheButtonsOwnDrawing() throws {
    let monitor = MenuMonitor(id: 1, isFocused: true, activeWorkspace: "2",
      workspaces: [MenuWorkspace(id: "1", label: "1", icon: "terminal"), MenuWorkspace(id: "2", label: "web", icon: "globe")],
      columns: [MenuColumn(x: 0, width: 500, windows: 2, windowID: 1), MenuColumn(x: 500, width: 700, windows: 1, windowID: 2)],
      focusedColumn: 0, screenWidth: 1000)
    let marks = menuBarLayout([monitor], config: MenuBarConfig(workspaceStyle: .iconAndName, indicator: .pill))
    let icons = MenuMonitor(id: 1, isFocused: true, activeWorkspace: "2", workspaces: [],
      columns: monitor.columns.map { column in
        MenuColumn(x: column.x, width: column.width, windows: column.windows.map { MenuWindow(id: $0.id, processID: getpid()) })
      },
      focusedColumn: 0, screenWidth: 1000)
    for image in [menuBarImage(marks), menuBarColumnsImage(menuBarColumnsLayout(monitor, maxWidth: 60)),
      menuBarColumnsImage(menuBarColumnsLayout(icons, maxWidth: 60, style: .icons)),
      menuBarColumnsImage(menuBarColumnsLayout(icons, maxWidth: 60, style: .icons, appColors: true))] {
      for appearance in [NSAppearance.Name.vibrantDark, .vibrantLight, .darkAqua, .aqua] {
        let button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: image.size.width + 13, height: 24))
        // As in the menu bar: without a layer the button draws upside down, and glyphs land elsewhere.
        button.wantsLayer = true
        button.imagePosition = .imageOnly
        button.image = image
        button.appearance = NSAppearance(named: appearance)
        button.displayIfNeeded()
        let cell = try #require(button.cell as? NSButtonCell)
        let own = try #require(button.menuBarBitmap { cell.draw(withFrame: button.bounds, in: button) })
        let frame = NSBitmapImageRep(cgImage: try #require(button.menuBarFrames([image]).first))
        for y in 0..<own.pixelsHigh {
          for x in 0..<own.pixelsWide {
            let expected = try #require(own.colorAt(x: x, y: y)), drawn = try #require(frame.colorAt(x: x, y: y))
            guard abs(expected.alphaComponent - drawn.alphaComponent) > 0.02
              || abs(expected.alphaComponent * expected.brightness - drawn.alphaComponent * drawn.brightness) > 0.02
            else { continue }
            Issue.record("pixel \(x),\(y) is \(drawn) instead of \(expected) in \(appearance.rawValue)")
            return
          }
        }
      }
    }
  }

  @Test
  func aMorphShownBeforeIsNotDrawnAgain() throws {
    let workspaces = [MenuWorkspace(id: "1", label: "1"), MenuWorkspace(id: "2", label: "2")]
    let layouts = ["1", "2"].map {
      menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: $0, workspaces: workspaces)], config: MenuBarConfig())
    }
    let drawn = DrawnMenuBarMorphs(), button = NSStatusBarButton(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
    var draws = 0
    func show(_ from: Int, _ to: Int, tint: NSColor = .white) throws {
      let look = MenuBarLook(bounds: button.bounds, place: button.bounds, scale: 2, tint: tint, appearance: .aqua)
      let image = try #require(button.menuBarBitmap {}?.cgImage)
      _ = drawn.frames(from: layouts[from], to: layouts[to], count: 1, spring: AnimationConfig(), look: look) {
        draws += 1
        return [image]
      }
    }
    try show(0, 1); try show(1, 0); try show(0, 1); try show(1, 0)
    #expect(draws == 2)
    try show(0, 1, tint: .black)
    #expect(draws == 3, "the menu bar changed colour")
  }

  @Test
  func animationMorphsMarksBetweenLayouts() {
    let config = MenuBarConfig()
    let workspaces = [MenuWorkspace(id: "1", label: "1"), MenuWorkspace(id: "2", label: "2")]
    let from = menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: workspaces)], config: config)
    let to = menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: "2", workspaces: workspaces)], config: config)
    #expect(interpolate(from, to, 0) == from)
    #expect(interpolate(from, to, 1) == to)
    let middle = interpolate(from, to, 0.5)
    #expect(middle.marks[1].rect.width > to.marks[0].rect.width && middle.marks[1].rect.width < to.marks[1].rect.width)
    let grown = menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: workspaces + [MenuWorkspace(id: "3", label: "3")])], config: config)
    let growing = interpolate(from, grown, 0.5)
    #expect(growing.size.width == grown.size.width)
    func anchored(_ layout: MenuBarLayout) -> CGFloat {
      menuBarItemKeepsRightEdge ? layout.size.width - layout.marks[0].rect.minX : layout.marks[0].rect.minX
    }
    #expect(abs(anchored(growing) - (anchored(from) + anchored(grown)) / 2) < 0.01)

    // A renamed workspace fades its old label out before the new one fades in, never both at full strength.
    let renamed = menuBarLayout([MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: [MenuWorkspace(id: "1", label: "web"), workspaces[1]])], config: config)
    let early = interpolate(from, renamed, 0.1).marks[0]
    #expect(early.outgoing?.label == "1" && early.outgoing!.alpha > 0 && early.contentAlpha == 0)
    let late = interpolate(from, renamed, 0.9).marks[0]
    #expect(late.label == "web" && late.outgoing?.alpha == 0 && late.contentAlpha > 0)
  }

  @Test
  func morphStartsAndEndsOnItsLayouts() {
    func layout(_ x: CGFloat) -> MenuBarLayout { MenuBarLayout(size: CGSize(width: 40, height: 18), marks: [], dividers: [x]) }
    let morph = MenuBarMorph(from: layout(0), to: layout(8), mix: interpolate, spring: AnimationConfig())
    #expect(morph.layout(at: morph.start - 1) == layout(0))
    // In step with the strip's spring all the way.
    for time in [0.03, 0.1, 0.15] {
      let expected = 8 * (1 - AnimationConfig().remaining(after: time))
      #expect(morph.layout(at: morph.start + time).dividers.first.map { abs($0 - expected) < 0.001 } == true)
    }
    #expect(morph.layout(at: morph.start + morph.duration + 0.001) == layout(8))

    // A bouncy spring passes its target early: a shrinking item keeps its width until the end.
    let narrow = MenuBarLayout(size: CGSize(width: 20, height: 18), marks: [], dividers: [])
    let bouncy = MenuBarMorph(from: layout(0), to: narrow, mix: interpolate,
      spring: AnimationConfig(stiffness: 100, dampingRatio: 0.5))
    #expect(stride(from: 0, to: bouncy.duration, by: 0.01).allSatisfy { bouncy.layout(after: $0).size.width == 40 })
  }

  @Test
  func refreshesAccessibilityPermissionWhenMenuOpens() {
    var access = AccessibilityPermissionState.denied
    let state = MenuBarState(accessibilityState: { access }, detectConflictingWindowManagers: { [] })
    #expect(state.needsAccessibilityPermission)

    access = .limited
    state.refreshAccessibilityPermission()
    #expect(state.needsAccessibilityPermission)
    #expect(state.accessibilityState == .limited)

    access = .granted
    state.refreshAccessibilityPermission()
    #expect(!state.needsAccessibilityPermission)
  }

  @Test
  func menuOffersToAllowAllAppsWhenAccessIsLimited() throws {
    _ = NSApplication.shared
    let state = MenuBarState(accessibilityState: { .limited }, detectConflictingWindowManagers: { [] })
    let menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: { _ in }))
    menu.update()
    #expect(menu.items.first?.title == "Allow Defi to Control All Apps…")
  }

  @Test
  func menuOffersSetupWhenAccessIsDenied() throws {
    _ = NSApplication.shared
    let state = MenuBarState(accessibilityState: { .denied }, detectConflictingWindowManagers: { [] })
    let menu = NSHostingMenu(rootView: MenuBarContent(state: state, commandHandler: { _ in }))
    menu.update()
    if #available(macOS 27.3, *) {
      #expect(menu.items.first?.title == "Set Up System & App Protection Override…")
    } else {
      #expect(menu.items.first?.title == "Grant Accessibility Permission…")
    }
  }


  @Test
  func smallIconsLoseTheirMarginAndKeepTheirMainColor() throws {
    // A green plate with a white glyph, in the transparent margin macOS icons have.
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.8, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 8, y: 8, width: 48, height: 48))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 12, y: 12, width: 36, height: 36))
    let icon = MenuBarAppIcon(try #require(context.makeImage()))
    #expect(icon.image.size == NSSize(width: 48, height: 48))
    let color = try #require(icon.color.usingColorSpace(.sRGB))
    #expect(abs(color.greenComponent - 0.8) < 0.02 && color.redComponent < 0.15)
  }

  @Test
  func columnsItemFramesTheColumnsOnScreenAndHitsTheClickedOne() throws {
    // A 1000-point strip scrolled one column right: column 1 (focused) and 2 are on screen.
    let columns = [MenuColumn(x: -500, width: 500, windows: 1, windowID: 10),
      MenuColumn(x: 0, width: 500, windows: 1, windowID: 11),
      MenuColumn(x: 500, width: 500, windows: 2, windowID: 12),
      MenuColumn(x: 1000, width: 330, windows: 1, windowID: 13)]
    let monitor = MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
      columns: columns, focusedColumn: 1, screenWidth: 1000)
    let layout = menuBarColumnsLayout(monitor, maxWidth: 60)
    #expect(layout.cells.map(\.alpha) == [0.28, 1, 0.55, 0.55, 0.28])
    #expect(layout.frame.minX < layout.bars[1].rect.minX && layout.bars[2].rect.maxX < layout.frame.maxX)
    #expect(layout.frame.maxX < layout.bars[3].rect.minX && layout.bars[0].rect.maxX < layout.frame.minX)
    for bar in layout.bars { #expect(layout.windowID(atX: bar.rect.midX) == bar.windowID) }
    // A click near the edge of a wide bar stays on it, even when a narrow neighbor's middle is closer.
    let edge = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
      columns: [MenuColumn(x: 0, width: 2000, windows: 1, windowID: 1), MenuColumn(x: 2000, width: 100, windows: 1, windowID: 2)],
      focusedColumn: 0, screenWidth: 1000), maxWidth: 60)
    #expect(edge.windowID(atX: edge.bars[0].rect.maxX - 0.5) == 1)

    // A column half off the left edge: the frame starts in its middle, not at the focused one.
    let partial = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
      columns: [MenuColumn(x: -250, width: 500, windows: 1, windowID: 1), MenuColumn(x: 250, width: 750, windows: 1, windowID: 2)],
      focusedColumn: 1, screenWidth: 1000), maxWidth: 60)
    #expect(abs(partial.frame.minX - (partial.bars[0].rect.midX - 1.5)) < 0.01)
    #expect(abs(partial.frame.maxX - (partial.bars[1].rect.maxX + 1.5)) < 0.01)

    // A maximized window between gaps, its neighbor settled 0.2 points wider: the frame hugs it evenly.
    let maximized = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
      columns: [MenuColumn(x: -1207, width: 1201.2, windows: 1, windowID: 1), MenuColumn(x: 6, width: 1504, windows: 1, windowID: 2)],
      focusedColumn: 1, screenWidth: 1512), maxWidth: 30)
    #expect(abs((maximized.bars[1].rect.minX - maximized.frame.minX)
      - (maximized.frame.maxX - maximized.bars[1].rect.maxX)) < 0.1)

    // Scrolling slides the frame over the bars; a new column fades in.
    let scrolled = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
      columns: columns.map { MenuColumn(x: $0.x - 500, width: $0.width, windows: $0.windows) }
        + [MenuColumn(x: 830, width: 300, windows: 1, windowID: 14)],
      focusedColumn: 2, screenWidth: 1000), maxWidth: 60)
    #expect(interpolate(layout, scrolled, 0) == layout && interpolate(layout, scrolled, 1) == scrolled)
    let halfway = interpolate(layout, scrolled, 0.5)
    // The image keeps its widest size, so the item lays out once.
    #expect(halfway.size.width == max(layout.size.width, scrolled.size.width))
    // Its content keeps the edge macOS moves the item from.
    func anchored(_ layout: MenuBarColumnsLayout) -> CGFloat {
      menuBarItemKeepsRightEdge ? layout.size.width - layout.frame.minX : layout.frame.minX
    }
    #expect(abs(anchored(halfway) - (anchored(layout) + anchored(scrolled)) / 2) < 0.01)
    #expect(halfway.cells.last?.alpha == (scrolled.cells.last?.alpha ?? 0) / 2)

    let many = (0..<40).map { MenuColumn(x: Double($0) * 500, width: 500, windows: 1, windowID: UInt64($0)) }
    let crowded = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: [], columns: Array(many.prefix(12)), focusedColumn: 0, screenWidth: 1000), maxWidth: 60)
    #expect(crowded.size.width <= 60)
    let wide = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: [], columns: Array(many.prefix(12)), focusedColumn: 0, screenWidth: 1000), maxWidth: 120)
    #expect(wide.size.width > crowded.size.width && wide.size.width <= 120)
    let packed = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: [], columns: many, focusedColumn: 0, screenWidth: 1000), maxWidth: 60)
    #expect(packed.bars.allSatisfy { $0.rect.width >= 2 })
    #expect(menuBarColumnsLayout(nil, maxWidth: 60).bars.isEmpty)

    // Bars with icons keep the columns' proportions while there is room, and always fit a centered icon.
    let icons = menuBarColumnsLayout(monitor, maxWidth: 80, style: .icons)
    #expect(icons.size.width <= 80)
    let roomyIcons = menuBarColumnsLayout(monitor, maxWidth: 120, style: .icons)
    #expect(roomyIcons.size.width <= 120 && roomyIcons.bars[0].rect.width > roomyIcons.bars[3].rect.width)
    #expect(icons.bars.allSatisfy { $0.rect.width >= 14 && $0.rect.width.truncatingRemainder(dividingBy: 2) == 0 })
    #expect(icons.frame.minX < icons.bars[1].rect.minX && icons.bars[2].rect.maxX < icons.frame.maxX)
    let crowdedIcons = menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1",
      workspaces: [], columns: many, focusedColumn: 0, screenWidth: 1000), maxWidth: 60, style: .icons)
    #expect(crowdedIcons.bars.allSatisfy { $0.rect.width == 14 })

    // Stacked windows share the bar evenly; a taller stack shows the three around the focused one.
    func stack(_ count: Int, focused: Int) -> [MenuBarColumnsLayout.Cell] {
      menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
        columns: [MenuColumn(x: 0, width: 1000, windows: (1...count).map { MenuWindow(id: UInt64($0), processID: nil) },
          focusedWindow: focused)], focusedColumn: 0, screenWidth: 1000), maxWidth: 80, style: .icons).cells
    }
    #expect(stack(2, focused: 1).map(\.rect.height) == [6.5, 6.5])
    #expect(stack(3, focused: 2).map(\.rect.height) == [4, 4, 4])
    #expect(stack(3, focused: 1).last?.rect.maxY == 16)
    #expect(stack(5, focused: 0).map(\.windowID) == [1, 2, 3])
    #expect(stack(5, focused: 2).map(\.windowID) == [2, 3, 4])
    #expect(stack(5, focused: 4).map(\.windowID) == [3, 4, 5])
    #expect(stack(5, focused: 4).map(\.focus) == [0, 0, 1])
  }

  /// Joining two columns, or changing workspace, used to swap the bars in one frame.
  @Test(arguments: [MenuBarColumnsStyle.bars, .icons])
  func columnsMorphWindowByWindow(style: MenuBarColumnsStyle) throws {
    func layout(_ columns: [[UInt64]]) -> MenuBarColumnsLayout {
      menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
        columns: columns.enumerated().map { index, windows in
          MenuColumn(x: Double(index) * 500, width: 500, windows: windows.map { MenuWindow(id: $0, processID: Int32($0)) })
        }, focusedColumn: 0, screenWidth: 1000), maxWidth: 80, style: style)
    }
    func cell(_ layout: MenuBarColumnsLayout, _ window: UInt64) throws -> MenuBarColumnsLayout.Cell {
      try #require(layout.cells.first { $0.windowID == window })
    }
    let apart = layout([[1], [2]]), joined = layout([[1, 2]])
    let joining = interpolate(apart, joined, 0.5)
    #expect(joining.cells.count == 2)
    let dx = menuBarItemKeepsRightEdge ? joining.size.width - joined.size.width : 0
    #expect(try cell(joining, 2).rect.midX == (cell(apart, 2).rect.midX + cell(joined, 2).rect.midX + dx) / 2)
    #expect(try cell(joining, 2).rect.height == (cell(apart, 2).rect.height + cell(joined, 2).rect.height) / 2)

    // Another workspace: its first column takes over the first one, the second column has no heir and fades.
    let other = interpolate(apart, layout([[7]]), 0.25)
    #expect(try cell(other, 7).rect.height == cell(apart, 1).rect.height)
    #expect(try cell(other, 2).alpha == cell(apart, 2).alpha * 0.75)
    if style == .icons {
      #expect(try cell(other, 7).replaced == .init(processID: 1, iconAlpha: 0.75, progress: 0.25))
    }
  }

  /// That frame stays on screen when the item keeps its size, and an error of one ulp would snap to another pixel.
  @Test func theLastMorphFrameLandsOnTheTarget() {
    func layout(focused: Int) -> MenuBarColumnsLayout {
      menuBarColumnsLayout(MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [],
        columns: [MenuColumn(x: 0, width: 500, windows: (1...4).map { MenuWindow(id: $0, processID: nil) }, focusedWindow: focused)],
        focusedColumn: 0, screenWidth: 1000), maxWidth: 80, style: .icons)
    }
    let last = interpolate(layout(focused: 1), layout(focused: 2), CGFloat(1).nextDown)
    for target in layout(focused: 2).cells {
      #expect(last.cells.first { $0.windowID == target.windowID }?.rect == target.rect)
    }
  }

  @Test func aTransparentAppIconGetsAGrayPlate() throws {
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let icon = MenuBarAppIcon(try #require(context.makeImage()))
    #expect(icon.plateColor(dark: true, focused: false, increaseContrast: false) == NSColor(white: 0.8, alpha: 1))
  }
}

private extension MenuColumn {
  /// Windows whose apps do not matter; the first one is focused.
  init(x: Double, width: Double, windows: Int, windowID: UInt64) {
    self.init(x: x, width: width, windows: (0..<windows).map { MenuWindow(id: windowID + UInt64($0) << 32, processID: nil) })
  }
}

private extension NSColor {
  var brightness: CGFloat { usingColorSpace(.genericGray)?.whiteComponent ?? 0 }
}
