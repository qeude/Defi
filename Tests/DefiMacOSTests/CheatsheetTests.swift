import AppKit
import ApplicationServices
import DefiConfig
import DefiModel
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct CheatsheetHotKeyTests {
  @Test(arguments: [false, true])
  func helpShowsMouseBindingsAlongsideKeyboardBindings(displayMod: Bool) {
    let config = Config(keys: [
      "mouseback": "focus-column left", "mouseforward": "focus-column right",
      "mod-mousemiddle": "toggle-overview", "mod-mouse6": "toggle-overview", "mouse32": "center-column",
      "swipe3left": "focus-column left", "mod-swipe4up": "toggle-overview",
    ])
    let rows = shortcutGroups(config: config, displayMod: displayMod).flatMap(\.rows)
    let modifiers = displayMod ? "✧" : "⌃⌥"
    #expect(rows.contains(ShortcutRow(modifiers: "", key: "Mouse Back", action: "Column left", shifted: nil)))
    #expect(rows.contains(ShortcutRow(modifiers: "", key: "3 Fingers ←", action: "Column left", shifted: nil)))
    #expect(rows.contains(ShortcutRow(modifiers: "", key: "Mouse Forward", action: "Column right", shifted: nil)))
    for key in ["O", "Mouse Middle", "Button 6", "4 Fingers ↑"] {
      #expect(rows.contains(ShortcutRow(modifiers: modifiers, key: key, action: "Overview", shifted: nil)))
    }
    #expect(rows.contains(ShortcutRow(modifiers: "", key: "Button 32", action: "Center column", shifted: nil)))
    let resolution = ShortcutResolution(config: config, layout: nil)
    #expect(shortcutKeyLabel("mod-mousemiddle", aliases: config.modifierAliases,
      displayMod: displayMod, resolved: resolution) == modifiers + "Mouse Middle")
  }

  @Test
  func `Tap normalizes modifier aliases and captures Escape only while help is visible`() throws {
    let flags: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl]
    let key = try Key(accelerator: "hyper-a", aliases: ["hyper": "Alt + Cmd + Ctrl"])
    let inputs = Mutex<[CheatsheetInput]>([])
    let context = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(),
      pointerMotionTracker: PointerMotionTracker(), tracksPointerWindowTransitions: false,
      cheatsheetModifierBits: key.modifierBits,
      deliverCheatsheet: { input in inputs.withLock { $0.append(input) } },
      deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in },
      tapReenabled: { _ in }
    )
    context.setHotKeysRegistered(true)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
    event.flags = [.maskAlternate]
    #expect(context.handle(type: .flagsChanged, event: event) != nil)
    event.flags = flags
    #expect(context.handle(type: .flagsChanged, event: event) != nil)
    #expect(context.handle(type: .keyDown, event: event) != nil)
    context.setCheatsheetVisible(true)
    #expect(context.intercept(type: .keyDown, event: event) == nil)
    event.flags = []
    #expect(context.handle(type: .flagsChanged, event: event) != nil)
    #expect(inputs.withLock { $0 } == [
      .modifiersChanged(matches: false, released: false),
      .modifiersChanged(matches: true, released: false),
      .keyDown(modifiersHeld: true), .dismiss,
      .modifiersChanged(matches: false, released: true),
    ])
    for type: CGEventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown] {
      inputs.withLock { $0.removeAll() }
      event.type = type
      #expect(context.handle(type: type, event: event) != nil)
      #expect(inputs.withLock { $0 } == [.dismiss])
    }
  }

  @Test
  func `Help groups shortcuts by action and shows each Shift chord in full`() {
    let groups = shortcutGroups(config: Config())
    #expect(groups.map(\.title) == [
      "Columns", "Windows in a column", "Workspaces", "Displays", "Size", "Floating", "Other",
    ])

    let allRows = groups.flatMap(\.rows)
    #expect(!allRows.isEmpty)
    #expect(allRows.allSatisfy { !$0.action.isEmpty && !$0.key.isEmpty })
    #expect(Set(allRows.map { "\($0.modifiers)|\($0.key)" }).count == allRows.count)

    let columns = try? #require(groups.first { $0.title == "Columns" }?.rows)
    #expect(columns?.contains { $0.key == "←" && $0.action == "Column left" } == true)

    let movedRow = allRows.compactMap(\.shifted).first { $0.action == "Move column left" }
    #expect(movedRow?.modifiers == "⌃⌥⌘")
  }

  @Test
  func `A chord with its own companion keeps its row`() {
    let config = Config(keys: [
      "ctrl-g": "focus-column left", "ctrl-cmd-g": "move-column left",
      "ctrl-cmd-shift-g": "center-column",
    ])
    let rows = shortcutGroups(config: config).flatMap(\.rows)
    #expect(rows.contains(ShortcutRow(modifiers: "⌃", key: "G", action: "Column left", shifted: nil)))
    #expect(rows.contains(ShortcutRow(modifiers: "⌃⌘", key: "G", action: "Move column left",
      shifted: ShiftedShortcut(modifiers: "⌃⇧⌘", action: "Center column"))))
  }

  @Test
  func `Help includes configured overrides and can abbreviate mod`() {
    let config = Config(
      mod: "alt+cmd+ctrl",
      keys: ["mod-left": "focus-column first", "mod-slash": "toggle-cheatsheet"]
    )
    let groups = shortcutGroups(config: config, displayMod: true)
    let rows = groups.flatMap(\.rows)
    // A Hyper mod already holds Command, so the move layer takes Shift.
    #expect(rows.contains(ShortcutRow(modifiers: "✧", key: "←", action: "First column",
      shifted: ShiftedShortcut(modifiers: "✧⇧", action: "Move column left"))))
    #expect(groups.last == ShortcutGroup(title: "Other", rows: [
      ShortcutRow(modifiers: "✧", key: "/", action: "Shortcuts",
        shifted: ShiftedShortcut(modifiers: "✧⇧", action: "Shortcuts")),
      ShortcutRow(modifiers: "✧", key: "Drag", action: "Move window", shifted: nil),
    ]))
    #expect(!shortcutGroups(config: Config(input: InputConfig(modDragMovesWindows: false)))
      .flatMap(\.rows).contains { $0.key == "Drag" })
    #expect(!rows.contains { $0.action == "Column left" && $0.key == "←" })
    #expect(rows.contains { $0.action == "Column left" && $0.key == "H" })
  }

  @Test
  func `Help keeps named workspaces apart and shows shortcuts outside the default modifier`() {
    let config = Config(keys: [
      "ctrl-alt-1": "workspace mail", "ctrl-alt-2": "focus-workspace-position 2",
      "ctrl-alt-shift-g": "toggle-overview", "ctrl-g": "maximize-column",
      "ctrl-alt-c": "center-column", "ctrl-alt-j": "focus-window-or-workspace down",
      "ctrl-alt-p": "focus-workspace-previous",
    ])
    let rows = shortcutGroups(config: config).flatMap(\.rows)
    #expect(rows.contains(ShortcutRow(modifiers: "⌃⌥", key: "C", action: "Center column", shifted: nil)))
    #expect(rows.contains(ShortcutRow(
      modifiers: "⌃⌥", key: "J", action: "Window or workspace down", shifted: nil)))
    #expect(rows.contains(ShortcutRow(
      modifiers: "⌃⌥", key: "P", action: "Previous workspace", shifted: nil)))
    #expect(rows.contains(ShortcutRow(modifiers: "⌃⌥", key: "1", action: "Workspace mail",
      shifted: ShiftedShortcut(modifiers: "⌃⌥⌘", action: "Move column to workspace 1"))))
    #expect(rows.contains(ShortcutRow(modifiers: "⌃⌥", key: "2–9", action: "Workspace 2–9",
      shifted: ShiftedShortcut(modifiers: "⌃⌥⌘", action: "Move column to workspace 2–9"))))
    #expect(rows.contains(ShortcutRow(modifiers: "⌃⌥⇧", key: "G", action: "Overview", shifted: nil)))
    #expect(rows.contains(ShortcutRow(modifiers: "⌃", key: "G", action: "Maximize column", shifted: nil)))
  }
}

// real-time: the panel fades on the main run loop, which the Swift Testing runner never turns.
@MainActor
private func turnMainRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

// Serialized: both tests find their panel by title, and a closing panel stays visible while it fades.
// These order a real panel on screen, so they run in CI and with DEFI_E2E=1, never on a developer's desktop.
@MainActor @Suite(.serialized, .enabled(
  if: desktopVisibleTestsRun, "Shows the real cheat sheet panel on screen"))
struct CheatsheetPanelTests {
  @Test
  func `Panel fits its content and never restores a closed panel or takes focus`() async throws {
    let wasActive = NSApplication.shared.isActive
    let controller = CheatsheetController(config: Config(
      mod: "alt+cmd+ctrl"
    ))
    defer { controller.close() }
    func visiblePanel() -> NSWindow? {
      NSApplication.shared.windows.first { $0.title == "Defi keyboard shortcuts" && $0.isVisible }
    }
    controller.show(on: nil)
    let first = try #require(visiblePanel())
    #expect(!first.canBecomeKey)
    #expect(!first.canBecomeMain)
    #expect(!first.styleMask.contains(.titled))
    controller.close()
    controller.show(on: nil)
    let current = try #require(visiblePanel())
    let screen = try #require(current.screen)
    let deadline = ContinuousClock.now + .seconds(2)
    // The fit can follow an opaque panel (no fade under Reduce Motion), and on a small
    // screen it keeps the largest frame: wait for the frame to hold still instead.
    var settled = current.frame, stableSince = ContinuousClock.now
    // real-time: waits for a real AppKit panel to settle
    while (first !== current && first.isVisible) || current.alphaValue < 0.99
      || ContinuousClock.now - stableSince < .milliseconds(150), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
      turnMainRunLoop()
      if current.frame != settled { settled = current.frame; stableSince = ContinuousClock.now }
    }
    #expect(first === current || !first.isVisible, "A closed panel must not reappear")
    #expect(abs(current.alphaValue - 1) < 0.01)
    #expect(NSApplication.shared.isActive == wasActive, "Showing the panel must not activate Defi")
    #expect(current.frame.height <= screen.visibleFrame.height - 48)
    #expect(current.frame.width <= screen.visibleFrame.width - 48)
    #expect(current.frame.width > 600)
    #expect(abs(current.frame.midX - screen.visibleFrame.midX) <= 1)
    #expect(abs(current.frame.midY - screen.visibleFrame.midY) <= 1)
    let fitted = current.frame
    // real-time: proves a real panel stays still after showing
    try await Task.sleep(for: .milliseconds(200))
    #expect(current.frame == fitted, "The fitted panel must not resize after showing")
    controller.close()
    // Its own deadline: under load the one above has passed before the closing fade starts.
    let closed = ContinuousClock.now + .seconds(3)
    // real-time: waits for a real AppKit panel fade
    while current.isVisible, ContinuousClock.now < closed {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!current.isVisible)
  }

  @Test
  func `Panel opens on the requested display`() async throws {
    let controller = CheatsheetController(config: Config())
    defer { controller.close() }
    func visiblePanels() -> [NSWindow] {
      NSApplication.shared.windows.filter { $0.title == "Defi keyboard shortcuts" && $0.isVisible }
    }
    for screen in NSScreen.screens {
      let number = try #require(
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint64Value)
      // The previous panel fades out before the next one is checked.
      let deadline = ContinuousClock.now + .seconds(2)
      // real-time: waits for a real AppKit panel fade
      while !visiblePanels().isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      controller.show(on: MonitorID(rawValue: number))
      let panel = try #require(visiblePanels().first)
      #expect(panel.screen == screen, "Panel must open on display \(number)")
      #expect(screen.visibleFrame.contains(panel.frame), "Panel must open inside display \(number)")
      controller.close()
    }
  }
}

struct CheatsheetLayoutTests {
  // Natural sizes with one to four columns, measured from the default bindings.
  let sizes = [
    CGSize(width: 760, height: 1300), CGSize(width: 1427, height: 745),
    CGSize(width: 1692, height: 462), CGSize(width: 2100, height: 400),
  ]

  @Test
  func `Layout prefers the column count shaped like the screen`() {
    #expect(CheatsheetLayout(contentSizes: sizes, available: CGSize(width: 2512, height: 1367)).columns == 2)
    #expect(CheatsheetLayout(contentSizes: sizes, available: CGSize(width: 1392, height: 2470)).columns == 1)
    #expect(CheatsheetLayout(contentSizes: sizes, available: CGSize(width: 5072, height: 1367)).columns == 3)
  }

  @Test
  func `Layout shrinks the best fit down to a readable floor, then scrolls`() {
    let small = CheatsheetLayout(contentSizes: sizes, available: CGSize(width: 1232, height: 715))
    #expect(small.columns == 2)
    #expect(small.scale < 1 && small.scale >= CheatsheetLayout.minimumScale)
    #expect(small.panelSize == small.scaledSize)
    let tiny = CheatsheetLayout(contentSizes: sizes, available: CGSize(width: 600, height: 400))
    #expect(tiny.scale == CheatsheetLayout.minimumScale)
    #expect(tiny.panelSize == CGSize(width: 600, height: 400))
  }
}

@Test func everyConfigurableCommandHasATranslatableLabel() {
  // Without an entry in the label table, Settings and the cheatsheet show the raw command name in every language.
  // A keyword is English text, so each keyword command needs its own entry; data arguments join the family label.
  let commands = commandSpecs.filter(\.isConfigurable).flatMap { spec -> [String] in
    guard case .keywords(let keywords) = spec.argument else { return [spec.name] }
    return keywords.map { "\(spec.name) \($0)" }
  }
  let missing = commands.filter { command in !shortcutLabels.contains { $0.command == command } }
  #expect(missing.isEmpty, "Add cheatsheet labels for: \(missing)")
}
