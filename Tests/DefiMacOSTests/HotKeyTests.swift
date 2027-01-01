import DefiRuntime
import DefiCore
import DefiModel
import ApplicationServices
import Carbon
import DefiConfig
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

private final class HotKeyInvocationRecorder: Sendable {
  private let invocations = Mutex<[HotKeyInvocation]>([])

  func append(_ invocation: HotKeyInvocation) {
    invocations.withLock { $0.append(invocation) }
  }

  var commands: [String] {
    invocations.withLock { $0.map(\.command) }
  }

  var timestamps: [TimeInterval] {
    invocations.withLock { $0.map(\.timestamp) }
  }
}

private func makeInputMonitor(
  bindings: [Key: String] = [:],
  mouseBindings: [MouseButtonKey: String] = [:],
  tracker: UserInputTracker = UserInputTracker(),
  router: DisplayPointerRouter? = nil,
  tracksPointer: Bool = false,
  cheatsheetModifierBits: UInt64 = 0,
  deliverCheatsheet: @escaping @Sendable (CheatsheetInput) -> Void = { _ in },
  deliver: @escaping @Sendable (HotKeyInvocation) -> Void = { _ in },
  deliverOverview: @escaping @Sendable (OverviewKeyAction) -> Void = { _ in },
  deliverPointerMotion: @escaping @Sendable (PointerMotionInvocation) -> Void = { _ in },
  closeIntent: @escaping @Sendable (TimeInterval, pid_t?) -> Void = { _, _ in },
  textInputFocused: @escaping @Sendable () -> Bool = { false },
  overviewTextInputFocused: @escaping @Sendable () -> Bool = { false },
  keyboardCaptured: @escaping @Sendable () -> Bool = { false },
  secureInputEnabled: @escaping @Sendable () -> Bool = { false },
  pointer: PointerMotionTracker = PointerMotionTracker(),
  uptime: @escaping @Sendable () -> TimeInterval = { 0 },
  modDragModifierBits: UInt64? = nil,
  deliverModDrag: @escaping @Sendable (ModDragEvent) -> Void = { _ in },
  registered: Bool = false
) -> InputMonitor {
  let monitor = InputMonitor(
    bindings: bindings, mouseBindings: mouseBindings, userInputTracker: tracker, pointerMotionTracker: pointer,
    displayPointerRouter: router, tracksPointerWindowTransitions: tracksPointer,
    cheatsheetModifierBits: cheatsheetModifierBits, deliverCheatsheet: deliverCheatsheet,
    modDragModifierBits: modDragModifierBits, deliverModDrag: deliverModDrag,
    modDragWindow: { $0.y == 7 ? WindowID(rawValue: 7) : nil },
    deliver: deliver, deliverOverview: deliverOverview, deliverPointerMotion: deliverPointerMotion,
    tapReenabled: { _ in }, closeIntent: closeIntent, textInputFocused: textInputFocused,
    overviewTextInputFocused: overviewTextInputFocused, keyboardCaptured: keyboardCaptured,
    secureInputEnabled: secureInputEnabled, uptime: uptime)
  if registered { monitor.setHotKeysRegistered(true) }
  return monitor
}

private func keyEvent(
  _ code: CGKeyCode, flags: CGEventFlags = [], down: Bool = true, timestamp: TimeInterval? = nil
) throws -> CGEvent {
  let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
  event.flags = flags
  if let timestamp { event.timestamp = CGEventTimestamp(timestamp * 1_000_000_000) }
  return event
}

@Suite(.serialized)
struct MouseButtonHotKeyTests {
  @Test(arguments: [("mousemiddle", 2), ("mouseback", 3), ("mouseforward", 4), ("mouse6", 5), ("mouse32", 31)])
  func canonicalMouseNamesMatchCoreGraphicsButtons(name: String, number: Int) throws {
    let key = try #require(MouseButtonKey(accelerator: name, aliases: [:]))
    #expect(key.buttonNumber == number)
    #expect(key.modifierBits == 0)
  }

  private func event(_ button: Int = 3, down: Bool = true, flags: CGEventFlags = []) throws -> CGEvent {
    let event = try #require(CGEvent(source: nil))
    event.type = down ? .otherMouseDown : .otherMouseUp
    event.flags = flags
    event.timestamp = 42_000_000_000
    event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
    event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 999)
    return event
  }

  @Test
  func mouseCheatsheetToggleClosesOnTheSecondClick() throws {
    let state = Mutex(CheatsheetState())
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "toggle-cheatsheet"],
      deliverCheatsheet: { input in state.withLock { $0.handle(input, holdEnabled: false) } },
      deliver: { invocation in
        if invocation.command == "toggle-cheatsheet" {
          state.withLock { $0.handle(.toggle, holdEnabled: false) }
        }
      })
    for visible in [true, false] {
      let press = try event(), release = try event(down: false)
      #expect(context.intercept(type: press.type, event: press) == nil)
      #expect(state.withLock { $0.isVisible } == visible)
      context.setCheatsheetVisible(visible)
      #expect(context.intercept(type: release.type, event: release) == nil)
    }
    #expect(context.capturedKeyCount == 2)
  }

  @Test
  func mouseShortcutCancelsThePendingCheatsheetHold() throws {
    let state = Mutex(CheatsheetState())
    let key = try #require(MouseButtonKey(accelerator: "ctrl-alt-mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "focus-column left"],
      deliverCheatsheet: { input in state.withLock { $0.handle(input, holdEnabled: true) } })
    state.withLock { $0.handle(.modifiersChanged(matches: true, released: false), holdEnabled: true) }
    #expect(state.withLock { $0.holdPending })
    let press = try event(flags: [.maskControl, .maskAlternate])
    #expect(context.intercept(type: press.type, event: press) == nil)
    state.withLock { $0.handle(.holdElapsed, holdEnabled: true) }
    #expect(!state.withLock { $0.isVisible })
  }

  @Test
  func secondQuickClickConfirmsWhenTheFirstSwitcherClosesLate() throws {
    let invocations = HotKeyInvocationRecorder()
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "recent-windows next"],
      deliver: { invocations.append($0) })
    let press = try event(), release = try event(down: false)
    #expect(context.intercept(type: press.type, event: press) == nil)
    context.setRecentWindowsOpen(true)
    #expect(context.intercept(type: release.type, event: release) == nil)
    #expect(context.intercept(type: press.type, event: press) == nil)
    context.setRecentWindowsOpen(false)
    #expect(context.intercept(type: release.type, event: release) == nil)
    let click = ["recent-windows next", "recent-windows confirm"]
    #expect(invocations.commands == click + click)
  }

  @Test
  func mouseSwitcherConfirmsOnModifierReleaseButNotOnShiftOrButtonRelease() throws {
    let invocations = HotKeyInvocationRecorder()
    let next = try #require(MouseButtonKey(accelerator: "alt-mouseback", aliases: [:]))
    let previous = try #require(MouseButtonKey(accelerator: "alt-shift-mouseforward", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [next: "recent-windows next", previous: "recent-windows previous"],
      deliver: { invocations.append($0) })
    for (button, flags) in [(3, CGEventFlags.maskAlternate), (4, [.maskAlternate, .maskShift])] {
      let press = try event(button, flags: flags), release = try event(button, down: false, flags: flags)
      #expect(context.intercept(type: press.type, event: press) == nil)
      context.setRecentWindowsOpen(true)
      #expect(context.intercept(type: release.type, event: release) == nil)
    }
    #expect(invocations.commands == ["recent-windows next", "recent-windows previous"])
    for flags: CGEventFlags in [.maskAlternate, [], []] {
      let changed = try keyEvent(58, flags: flags, timestamp: 43)
      changed.type = .flagsChanged
      _ = context.handle(type: changed.type, event: changed)
    }
    #expect(invocations.commands == ["recent-windows next", "recent-windows previous", "recent-windows confirm"])
    #expect(invocations.timestamps == [42, 42, 43])
    #expect(context.capturedKeyCount == 2)
  }

  @Test(arguments: ["next", "previous", "next app"])
  func unmodifiedMouseSwitcherConfirmsOnceOnItsOwnButtonRelease(action: String) throws {
    let invocations = HotKeyInvocationRecorder()
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "recent-windows \(action)"],
      deliver: { invocations.append($0) })
    let press = try event(), release = try event(down: false), other = try event(4, down: false)
    #expect(context.intercept(type: press.type, event: press) == nil)
    #expect(context.intercept(type: press.type, event: press) == nil)
    #expect(context.intercept(type: other.type, event: other) != nil)
    #expect(invocations.commands == ["recent-windows \(action)"])
    context.setRecentWindowsOpen(true)
    let letter = try keyEvent(13)
    #expect(context.intercept(type: letter.type, event: letter) == nil)
    #expect(context.intercept(type: release.type, event: release) == nil)
    #expect(context.intercept(type: release.type, event: release) != nil)
    #expect(context.intercept(type: letter.type, event: letter) != nil)
    #expect(invocations.commands == [
      "recent-windows \(action)", "recent-windows scope workspace", "recent-windows confirm",
    ])
    #expect(context.capturedKeyCount == 1)
  }

  @Test(arguments: ["escape", "command", "suspended", "overview"])
  func cancellingMouseSwitcherDoesNotConfirmOnLaterButtonRelease(reason: String) throws {
    let invocations = HotKeyInvocationRecorder()
    let next = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let cancel = try #require(MouseButtonKey(accelerator: "mouseforward", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [next: "recent-windows next", cancel: "recent-windows cancel"],
      deliver: { invocations.append($0) })
    let press = try event(), release = try event(down: false)
    #expect(context.intercept(type: press.type, event: press) == nil)
    context.setRecentWindowsOpen(true)
    if reason == "escape" {
      let escape = try keyEvent(53)
      #expect(context.intercept(type: escape.type, event: escape) == nil)
    } else if reason == "command" {
      let press = try event(4), release = try event(4, down: false)
      #expect(context.intercept(type: press.type, event: press) == nil)
      #expect(context.intercept(type: release.type, event: release) == nil)
    } else if reason == "suspended" {
      context.setMouseButtonsEnabled(false)
    } else {
      context.setOverviewModeEnabled(true)
    }
    #expect(context.intercept(type: release.type, event: release) == nil)
    let expected = ["escape", "command"].contains(reason)
      ? ["recent-windows next", "recent-windows cancel"] : ["recent-windows next"]
    #expect(invocations.commands == expected)
  }

  @Test
  func boundPressRunsOnceConsumesItsReleaseAndNeverTargetsThePointerWindow() throws {
    let invocations = HotKeyInvocationRecorder(), tracker = UserInputTracker()
    let key = try #require(MouseButtonKey(accelerator: "ctrl-mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "focus-column left"], tracker: tracker,
      deliver: { invocations.append($0) })
    let press = try event(flags: [.maskControl, .maskAlphaShift])
    #expect(context.intercept(type: press.type, event: press) == nil)
    #expect(context.intercept(type: press.type, event: press) == nil)
    #expect(invocations.commands == ["focus-column left"])
    #expect(tracker.snapshot.latestCapturedCommandTimestamp == 42)
    #expect(tracker.snapshot.latestFocusIntent == nil)
    context.setMouseButtonsEnabled(false)
    let release = try event(down: false)
    #expect(context.intercept(type: release.type, event: release) == nil)
    #expect(context.intercept(type: release.type, event: release) != nil)
    #expect(context.intercept(type: press.type, event: press) != nil)
    context.setMouseButtonsEnabled(true)
    #expect(context.intercept(type: press.type, event: press) == nil)
    #expect(invocations.commands.count == 2)
  }

  @Test
  func unboundModifiersAndButtonsPassThroughAndCaptureSuspendsCommands() throws {
    let invocations = HotKeyInvocationRecorder(), captured = Mutex(false)
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "focus-column left"],
      deliver: { invocations.append($0) }, keyboardCaptured: { captured.withLock { $0 } })
    for event in [try event(4), try event(4, down: false), try event(flags: .maskShift)] {
      #expect(context.intercept(type: event.type, event: event) != nil)
    }
    captured.withLock { $0 = true }
    let press = try event()
    #expect(context.intercept(type: press.type, event: press) != nil)
    #expect(invocations.commands.isEmpty)
  }

  @Test
  func overviewRoutesSupportedMouseCommandsAndRefusesOthers() throws {
    let invocations = HotKeyInvocationRecorder(), actions = Mutex<[OverviewKeyAction]>([])
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let other = try #require(MouseButtonKey(accelerator: "mouseforward", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "focus-column right", other: "spawn-sh true"],
      deliver: { invocations.append($0) }, deliverOverview: { action in actions.withLock { $0.append(action) } })
    context.setOverviewModeEnabled(true)
    for event in [try event(), try event(down: false), try event(4), try event(4, down: false)] {
      #expect(context.intercept(type: event.type, event: event) == nil)
    }
    #expect(actions.withLock { $0 } == [.right])
    #expect(invocations.commands.isEmpty)
  }

  @Test
  func mouseRecorderTakesPriorityAndStillConsumesReleaseAfterRecordingStops() throws {
    let seen = Mutex<[Int]>([]), invocations = HotKeyInvocationRecorder()
    MouseButtonCapture.captureHandler.withLock { handler in
      handler = { button, _ in seen.withLock { $0.append(button) } }
    }
    defer { MouseButtonCapture.captureHandler.withLock { $0 = nil } }
    let key = try #require(MouseButtonKey(accelerator: "mouseback", aliases: [:]))
    let context = makeInputMonitor(mouseBindings: [key: "focus-column left"], deliver: { invocations.append($0) })
    let press = try event(), release = try event(down: false)
    #expect(context.intercept(type: press.type, event: press) == nil)
    MouseButtonCapture.captureHandler.withLock { $0 = nil }
    #expect(context.intercept(type: release.type, event: release) == nil)
    #expect(seen.withLock { $0 } == [3])
    #expect(invocations.commands.isEmpty)
  }

  @Test
  func firstMouseBindingCanBeRecordedThroughPassiveObservation() throws {
    let seen = Mutex<[Int]>([]), invocations = HotKeyInvocationRecorder(), tracker = UserInputTracker()
    MouseButtonCapture.captureHandler.withLock { handler in
      handler = { button, _ in seen.withLock { $0.append(button) } }
    }
    defer { MouseButtonCapture.captureHandler.withLock { $0 = nil } }
    let context = makeInputMonitor(tracker: tracker, deliver: { invocations.append($0) })
    let press = try event()
    #expect(context.handle(type: press.type, event: press)?.takeUnretainedValue() === press)
    #expect(seen.withLock { $0 } == [3])
    #expect(invocations.commands.isEmpty)
    #expect(tracker.snapshot.latestFocusIntent == nil)
  }
}

@Suite
struct OverviewHotKeyTests {
  static let hyper = hotKeyModifierBits([.maskAlternate, .maskCommand, .maskControl])
  static let hyperShift = hyper | hotKeyModifierBits([.maskShift])

  // key code, modifiers, configured command -> action
  @Test(arguments: [
    (31, UInt64.max, "toggle-overview", .cancel),
    (33, hyper, "focus-column first", .firstColumn), (0, hyper, "focus-column first", .firstColumn),
    (30, hyper, "focus-column last", .lastColumn),
    (126, hyper, "focus-workspace up", .workspaceUp), (125, hyper, "focus-workspace down", .workspaceDown),
    (18, hyper, "workspace dev", .workspace(.named("dev"))),
    (19, hyper, "focus-workspace-position 2", .workspace(.position(2))),
    (20, hyper, "focus-workspace-name dev-secondary", .workspace(.named("dev-secondary"))),
    (123, 0, nil, .left), (123, hyper, "focus-column left", .left), (123, hyper, nil, nil),
    (50, hyper, "focus-workspace-previous", .workspace(.lastActive)),
    (125, hyper, "focus-window-or-workspace down", .down),
    (126, hyper, "focus-window-or-workspace up", .up),
    (4, hyper, "focus-column-or-monitor left", .left), (37, hyper, "focus-column-or-monitor right", .right),
    (38, hyper, "focus-window-or-workspace down", .down), (40, hyper, "focus-window-or-workspace up", .up),
    (123, hyperShift, "move-column left", .layout(.moveColumn(.left))),
    (126, hyperShift, "move-window up", .moveUp), (125, hyperShift, "move-window down", .moveDown),
    (40, hyper, "move-window up", .moveUp), (38, hyper, "move-window down", .moveDown),
    (38, hyper, "move-window-or-to-workspace down", .moveDown),
    (123, hyper, "focus-monitor left", .monitor(.left)),
    (124, hyperShift, "move-column-to-monitor right", .moveToMonitor(.right)),
    (125, hyperShift, "move-window-to-monitor down", .moveToMonitor(.down)),
    (124, hyper, "focus-column-or-monitor right", .right),
    (124, hyperShift, "move-column-or-to-monitor right", .layout(.moveColumn(.right))),
    (4, hyper, "focus-column left", .left), (37, hyper, "focus-column right", .right),
    (38, hyper, "focus-window down", .down), (40, hyper, "focus-window up", .up),
    (36, 0, nil, .select), (36, hyper, "focus-column left", .left), (53, 0, nil, .escape), (0, 0, nil, nil),
    (13, hotKeyModifierBits(.maskCommand), nil, .layout(.closeWindow(nil))), (13, 0, nil, nil),
    (12, hotKeyModifierBits(.maskCommand), nil, .quitApp), (13, hyper, nil, nil), (12, 0, nil, nil),
    (12, hotKeyModifierBits([.maskCommand, .maskShift]), nil, nil), (12, hotKeyModifierBits(.maskCommand), "toggle-overview", .cancel),
    (31, hyper, "close-window", .layout(.closeWindow(nil))),
    (13, hotKeyModifierBits(.maskCommand), "toggle-overview", .cancel),
  ] as [(CGKeyCode, UInt64, String?, OverviewKeyAction?)])
  func overviewKeyActionFollowsKeyAndBinding(keyCode: CGKeyCode, modifiers: UInt64, command: String?,
    action: OverviewKeyAction?) {
    #expect(overviewKeyAction(keyCode: keyCode, modifierBits: modifiers, configuredCommand: command) == action)
  }

  // key code, modifiers, characters -> filter key
  @Test(arguments: [
    (0, 0, "a", .text("a")), (0, hotKeyModifierBits(.maskShift), "A", .text("A")),
    (14, hotKeyModifierBits(.maskAlternate), "é", .text("é")), (49, 0, " ", .text(" ")),
    (0, hotKeyModifierBits(.maskCommand), "a", nil), (0, hotKeyModifierBits(.maskControl), "\u{1}", nil),
    (51, 0, "\u{8}", .deleteBackward), (51, hotKeyModifierBits(.maskAlternate), "\u{8}", .deleteWord),
    (48, 0, "\t", .next), (48, hotKeyModifierBits(.maskShift), "\t", .previous),
    (122, 0, "\u{F704}", nil), (53, 0, "\u{1B}", nil), (0, 0, "", nil),
  ] as [(CGKeyCode, UInt64, String, OverviewFilterKey?)])
  func overviewFilterKeyTakesPrintableTextDeleteAndTab(keyCode: CGKeyCode, modifiers: UInt64, characters: String,
    key: OverviewFilterKey?) {
    #expect(overviewFilterKey(keyCode: keyCode, modifierBits: modifiers, characters: characters) == key)
  }

  @Test
  func overviewModeSwallowsTypedTextButLeavesBoundAndCommandKeys() throws {
    let bound = try Key(accelerator: "shift-q", aliases: [:])
    let actions = Mutex<[OverviewKeyAction]>([]), invocations = HotKeyInvocationRecorder()
    let context = makeInputMonitor(bindings: [bound: "spawn-sh true"],
      deliver: { invocations.append($0) },
      deliverOverview: { action in actions.withLock { $0.append(action) } }, registered: true)
    func intercepted(_ code: CGKeyCode, _ text: String, _ flags: CGEventFlags = []) throws -> Bool {
      let event = try keyEvent(code, flags: flags)
      event.keyboardSetUnicodeString(stringLength: text.utf16.count, unicodeString: Array(text.utf16))
      return context.intercept(type: .keyDown, event: event) == nil
    }
    #expect(try !intercepted(0, "a"), "Closed, the Overview takes no keys")
    context.setOverviewModeEnabled(true)
    #expect(try intercepted(0, "a"))
    #expect(try !intercepted(0, "a", .maskCommand))
    #expect(try !intercepted(bound.code, "Q", .maskShift), "A bound key keeps its command")
    #expect(try intercepted(53, "\u{1B}"))
    #expect(actions.withLock { $0 } == [.filter(.text("a")), .escape])
  }

  @Test
  func overviewFilterFocusPassesUnboundKeysToIMEWhileKeepingBoundShortcuts() throws {
    let toggle = try Key(accelerator: "alt-o", aliases: [:])
    let left = try Key(accelerator: "alt-h", aliases: [:])
    let actions = Mutex<[OverviewKeyAction]>([])
    let focused = Mutex(true)
    let context = makeInputMonitor(
      bindings: [toggle: "toggle-overview", left: "focus-column left"],
      deliverOverview: { action in actions.withLock { $0.append(action) } },
      overviewTextInputFocused: { focused.withLock { $0 } },
      registered: true
    )
    func intercepted(_ code: CGKeyCode, _ text: String, _ flags: CGEventFlags = []) throws -> Bool {
      let event = try keyEvent(code, flags: flags)
      event.keyboardSetUnicodeString(stringLength: text.utf16.count, unicodeString: Array(text.utf16))
      return context.intercept(type: .keyDown, event: event) == nil
    }
    context.setOverviewModeEnabled(true)
    // Unbound keys pass through to the key OverviewPanel so macOS IME can compose them.
    #expect(try !intercepted(0, "a"))
    #expect(try !intercepted(49, " "))
    #expect(try !intercepted(36, "\r"))
    #expect(try !intercepted(53, "\u{1B}"))
    #expect(try !intercepted(123, ""))
    #expect(try !intercepted(48, "\t"))
    #expect(actions.withLock { $0 }.isEmpty)
    // Configured bindings and Command-W stay intercepted by the event tap.
    #expect(try intercepted(left.code, "h", .maskAlternate))
    #expect(try intercepted(13, "w", .maskCommand))
    #expect(try intercepted(toggle.code, "o", .maskAlternate))
    #expect(actions.withLock { $0 } == [.left, .layout(.closeWindow(nil)), .cancel])
    // Once the panel is no longer key, the tap falls back to swallowing filter keys directly.
    focused.withLock { $0 = false }
    #expect(try intercepted(0, "a"))
    #expect(try intercepted(53, "\u{1B}"))
    #expect(actions.withLock { $0 }.suffix(2) == [.filter(.text("a")), .escape])
  }

  @Test
  func heldCommandQInTheOverviewQuitsOneAppAndNeverReachesAnother() throws {
    let actions = Mutex<[OverviewKeyAction]>([]), closes = Mutex(0)
    let context = makeInputMonitor(deliverOverview: { action in actions.withLock { $0.append(action) } },
      closeIntent: { _, _ in closes.withLock { $0 += 1 } },
      textInputFocused: { true }, overviewTextInputFocused: { true }, registered: true)
    // Q sits on the A key of a French keyboard.
    context.setBindings([:], closeWindowKeyCodes: CloseWindowKeyCodes(quit: 0, close: 6))
    func reachesApp(held: Bool, settings: Bool = false) throws -> Bool {
      let event = try keyEvent(0, flags: .maskCommand)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: held ? 1 : 0)
      if settings { event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid())) }
      return context.intercept(type: .keyDown, event: event) != nil
    }
    #expect(try reachesApp(held: false), "Closed, the Overview leaves Command-Q to the app in front")
    context.setOverviewModeEnabled(true)
    #expect(try !reachesApp(held: true))
    #expect(actions.withLock { $0 }.isEmpty, "Held since before the Overview opened, it quits no card")
    #expect(try !reachesApp(held: false))
    for _ in 0..<3 { #expect(try !reachesApp(held: true)) }
    context.setOverviewModeEnabled(false)
    #expect(try !reachesApp(held: true), "Still held as the Overview closes, it must not quit the app in front")
    #expect(try !reachesApp(held: true, settings: true), "Nor Defi, from a text field in its Settings")
    #expect(actions.withLock { $0 } == [.quitApp] && closes.withLock { $0 } == 1)
    #expect(try reachesApp(held: false))
  }

  @Test
  func capturedShortcutIsKnownBeforeItsPressCountsAsInput() throws {
    let key = try Key(accelerator: "ctrl-alt-left", aliases: [:]), tracker = UserInputTracker()
    let pressedAt: TimeInterval = 42, pressSeenAsTyping = Mutex(false)
    // Sampled mid-callback, where an in-flight focus can observe the press.
    let context = makeInputMonitor(bindings: [key: "focus-column left"], tracker: tracker,
      keyboardCaptured: {
        let input = tracker.snapshot
        if input.latestEventTimestamp >= pressedAt && input.latestCapturedCommandTimestamp < pressedAt {
          pressSeenAsTyping.withLock { $0 = true }
        }
        return false
      }, registered: true)
    let event = try keyEvent(key.code, flags: [.maskAlternate, .maskControl], timestamp: pressedAt)
    _ = context.handle(type: .keyDown, event: event)
    #expect(pressSeenAsTyping.withLock { $0 } == false)
    #expect(tracker.snapshot.latestCapturedCommandTimestamp == pressedAt && tracker.latestEventTimestamp == pressedAt)
  }

  @Test
  func closeIntentFollowsTheSwappedKeyCodes() throws {
    let closes = Mutex(0)
    let context = makeInputMonitor(closeIntent: { _, _ in closes.withLock { $0 += 1 } })
    func press(_ code: CGKeyCode) throws { _ = context.handle(type: .keyDown, event: try keyEvent(code, flags: [.maskCommand])) }
    try press(13); try press(6)
    #expect(closes.withLock { $0 } == 1)
    context.setBindings([:], closeWindowKeyCodes: CloseWindowKeyCodes(quit: 0, close: 6))
    try press(6); try press(13)
    #expect(closes.withLock { $0 } == 2)
  }

  @Test
  func keyboardTypeChangesFireOncePerChangeAndSyntheticKeysAreIgnored() throws {
    let seen = Mutex<[UInt32]>([]), context = makeInputMonitor()
    context.onKeyboardTypeChange { type in seen.withLock { $0.append(type) } }
    for type: Int64 in [0, 91, 91, 0, 201, 201, 91] {
      let event = try keyEvent(0)
      event.setIntegerValueField(.keyboardEventKeyboardType, value: type)
      _ = context.handle(type: .keyDown, event: event)
    }
    #expect(seen.withLock { $0 } == [91, 201, 91])
  }

  @Test(arguments: [(false, false), (true, false), (false, true)])
  func boundKeysStaySilentWhileTypingInSettingsOrAnotherAppCapturesTheKeyboard(textFocused: Bool, captured: Bool) throws {
    let key = try Key(accelerator: "alt-left", aliases: [:]), invocations = HotKeyInvocationRecorder(), tracker = UserInputTracker()
    let context = makeInputMonitor(bindings: [key: "focus-column left"], tracker: tracker,
      deliver: { invocations.append($0) }, textInputFocused: { textFocused },
      keyboardCaptured: { captured }, registered: true)
    let event = try keyEvent(key.code, flags: [.maskAlternate], timestamp: 7)
    if !captured { event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid())) }
    let forwarded = context.handle(type: .keyDown, event: event), silent = textFocused || captured
    #expect(forwarded?.takeUnretainedValue() === event)
    #expect(invocations.commands == (silent ? [] : ["focus-column left"]) && context.capturedKeyCount == (silent ? 0 : 1))
    #expect(tracker.snapshot.latestCapturedCommandTimestamp == (silent ? 0 : 7))
  }

  @Test(arguments: [false, true])
  func secureInputHandsBoundKeysFromTheTapToCarbon(secure: Bool) throws {
    let key = try Key(accelerator: "ctrl-alt-right", aliases: [:]), invocations = HotKeyInvocationRecorder()
    let sheet = Mutex<[CheatsheetInput]>([]), actions = Mutex<[OverviewKeyAction]>([]), tracker = UserInputTracker()
    let pointer = PointerMotionTracker()
    let now = Mutex<TimeInterval>(0)
    let context = makeInputMonitor(bindings: [key: "focus-column right"], tracker: tracker,
      deliverCheatsheet: { input in sheet.withLock { $0.append(input) } },
      deliver: { invocations.append($0) }, deliverOverview: { action in actions.withLock { $0.append(action) } },
      secureInputEnabled: { secure }, pointer: pointer,
      uptime: { now.withLock { $0 } }, registered: true)
    // Carbon reports every registered press; exactly one path runs it.
    _ = context.handle(type: .keyDown, event: try keyEvent(key.code, flags: [.maskControl, .maskAlternate], timestamp: 1))
    context.handleCarbonHotKey(key)
    tracker.record(timestamp: 5, press: true)
    context.handleCarbonHotKey(key)
    // A press reads newer than any input the tap recorded, a click between presses included.
    #expect(invocations.timestamps == (secure ? [TimeInterval(1).nextUp, TimeInterval(5).nextUp] : [1]))
    #expect(Set(invocations.commands) == ["focus-column right"] && context.capturedKeyCount == (secure ? 2 : 1))
    // The held-modifier sheet learns of the press either way, so it closes as without Secure Input.
    #expect(sheet.withLock { $0 }.filter { $0 == .keyDown(modifiersHeld: true) }.count == (secure ? 3 : 1))
    // An open Overview takes the press as its own action.
    context.setOverviewModeEnabled(true)
    let before = tracker.latestEventTimestamp
    context.handleCarbonHotKey(key)
    #expect(actions.withLock { $0 }.count == (secure ? 1 : 0) && context.capturedKeyCount == (secure ? 3 : 1))
    #expect((tracker.latestEventTimestamp > before) == secure)
    // An open switcher takes the arrow, after pointer motion newer than any key.
    context.setOverviewModeEnabled(false)
    context.setRecentWindowsOpen(true)
    pointer.record(timestamp: 9)
    context.handleCarbonHotKey(key)
    #expect(invocations.commands.last == (secure ? "recent-windows next" : "focus-column right"))
    #expect(invocations.timestamps.last == (secure ? TimeInterval(9).nextUp : 1))
    // A shortcut supersedes an app activation seen before it, though no key outdates it.
    context.setRecentWindowsOpen(false)
    now.withLock { $0 = 12 }
    tracker.recordApplicationActivation(processID: 42, at: 12)
    context.handleCarbonHotKey(key)
    #expect((tracker.pendingApplicationActivation(frontmostProcessID: 42, at: 12.5) == nil) == secure)
  }

  @Test
  func typingExcludesCommandShortcuts() throws {
    let tracker = UserInputTracker(), context = makeInputMonitor(tracker: tracker)
    _ = context.handle(type: .keyDown, event: try keyEvent(45, flags: [.maskShift], timestamp: 3))
    _ = context.handle(type: .keyDown, event: try keyEvent(45, flags: [.maskCommand], timestamp: 5))
    // A scroll is input, but no press: a window it shows is not one the user opened.
    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4, wheel2: 0, wheel3: 0))
    scroll.timestamp = 6_000_000_000
    _ = context.handle(type: .scrollWheel, event: scroll)
    #expect(tracker.snapshot.latestTyping == 3 && tracker.snapshot.latestPress == 5 && tracker.snapshot.latestEventTimestamp == 6)
    #expect(tracker.snapshot.latestSwitchInput == 5, "typing and scrolling ask for no other window")

    // Pressing a modifier (e.g. Right-Command for rcmd) counts as a press; releasing it does not.
    let modifierDown = try keyEvent(54, flags: [.maskCommand], timestamp: 7)
    modifierDown.type = .flagsChanged
    _ = context.handle(type: .flagsChanged, event: modifierDown)
    let modifierUp = try keyEvent(54, flags: [], timestamp: 8)
    modifierUp.type = .flagsChanged
    _ = context.handle(type: .flagsChanged, event: modifierUp)
    #expect(tracker.snapshot.latestPress == 7 && tracker.snapshot.latestEventTimestamp == 8)
    #expect(tracker.snapshot.latestSwitchInput == 7)
  }

  @Test(arguments: [false, true])
  func cheatsheetModifierStaysSilentWhileAnotherAppCapturesTheKeyboard(captured: Bool) throws {
    let key = try Key(accelerator: "alt-left", aliases: [:]), inputs = Mutex<[CheatsheetInput]>([])
    let context = makeInputMonitor(cheatsheetModifierBits: key.modifierBits,
      deliverCheatsheet: { input in inputs.withLock { $0.append(input) } },
      keyboardCaptured: { captured }, registered: true)
    #expect(context.handle(type: .flagsChanged, event: try keyEvent(key.code, flags: [.maskAlternate])) != nil)
    #expect(inputs.withLock { $0 } == [.modifiersChanged(matches: !captured, released: false)])
  }

  @Test(arguments: [false, true])
  func interceptedModalKeysStillUpdateUserActivity(overview: Bool) throws {
    let tracker = UserInputTracker(), context = makeInputMonitor(tracker: tracker)
    context.setOverviewModeEnabled(overview)
    context.setCheatsheetVisible(!overview)
    #expect(context.intercept(type: .keyDown, event: try keyEvent(overview ? 125 : 53, timestamp: 7)) == nil)
    #expect(tracker.latestEventTimestamp == 7 && tracker.snapshot.latestCapturedCommandTimestamp == (overview ? 7 : 0))
  }

}

struct HotKeyTests {
  @Test(arguments: ["a", "alt-fn", "typo-left", "-left", "alt--left", "alt-left-", "", "broken-left"])
  func malformedAcceleratorsCannotBecomeNativeShortcuts(accelerator: String) {
    #expect(throws: HotKeyError.invalidAccelerator(accelerator)) {
      try Key(accelerator: accelerator, aliases: ["broken": "Ctrl + + Alt"])
    }
  }

  @Test(arguments: ["ctrl+alt+shift", "Shift + Control + Option"])
  func equivalentAcceleratorsRespectConfigurationPrecedence(modifier: String) throws {
    let config = Config(mod: modifier)
    let key = try Key(accelerator: "ctrl-alt-shift-left", aliases: [:])
    #expect(try configuredHotKeys(config)[key]?.command == "focus-column left")
    // An explicit binding wins even when its spelling sorts before the default.
    let overridden = Config(mod: modifier, keys: ["alt-ctrl-shift-left": "focus-column first"])
    #expect(try configuredHotKeys(overridden)[key]?.command == "focus-column first")
  }

  @Test(arguments: [CGEventType.mouseMoved, .leftMouseDragged])
  func routedPointerEventsDeliverDestinationWithoutStaleSourceFocus(type: CGEventType) async throws {
    let first = MonitorID(rawValue: 1), second = MonitorID(rawValue: 2)
    let desk = [
      first: Rect(x: 0, y: 0, width: 1_000, height: 700),
      second: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    let router = DisplayPointerRouter(warpPointer: { _ in .success })
    let motions = Mutex<[PointerMotionInvocation]>([])
    router.update(technical: isolatedDisplayArrangement(desk, primary: first), desk: desk)
    let context = makeInputMonitor(router: router, tracksPointer: true,
      deliverPointerMotion: { invocation in motions.withLock { $0.append(invocation) } })
    let event = try #require(CGEvent(
      mouseEventSource: nil, mouseType: type,
      mouseCursorPosition: CGPoint(x: 999, y: 350), mouseButton: .left
    ))
    event.setDoubleValueField(.mouseEventDeltaX, value: 5)
    event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 42)
    #expect(context.intercept(type: type, event: event) != nil)
    #expect(context.handle(type: type, event: event) != nil)
    #expect(router.warpCount == 1)
    #expect(event.location == CGPoint(x: 1_002, y: -350))
    if type == .mouseMoved {
      let deadline = ContinuousClock.now + .seconds(2)
      // real-time: the motion report arrives from a real event-tap queue
      while motions.withLock({ $0.isEmpty }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      let delivered = motions.withLock { $0 }
      #expect(delivered.count == 1)
      #expect(delivered.first?.windowID == nil)
      #expect(delivered.first?.location == event.location)
    } else {
      #expect(motions.withLock { $0.isEmpty })
    }
  }

  private let aliases = [
    "hyper": "Alt + Cmd + Ctrl"
  ]

  private func makeContext(
    bindings: [Key: String],
    closeIntent: @escaping @Sendable (TimeInterval, pid_t?) -> Void = { _, _ in }
  ) -> (InputMonitor, HotKeyInvocationRecorder) {
    let invocations = HotKeyInvocationRecorder()
    let context = makeInputMonitor(bindings: bindings, deliver: { invocations.append($0) },
      closeIntent: closeIntent, registered: true)
    return (context, invocations)
  }

  @Test(arguments: [
    ("hyper-left", 123, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-shift-1", 18, [.maskAlternate, .maskCommand, .maskControl, .maskShift],
      optionKey | cmdKey | controlKey | shiftKey),
    ("hyper-equal", 24, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-minus", 27, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-f", 3, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-backslash", 42, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-comma", 43, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("hyper-period", 47, [.maskAlternate, .maskCommand, .maskControl], optionKey | cmdKey | controlKey),
    ("alt-left", 123, [.maskAlternate], optionKey),
    ("ctrl-shift-right", 124, [.maskControl, .maskShift], controlKey | shiftKey),
  ] as [(String, CGKeyCode, CGEventFlags, Int)])
  func acceleratorsResolveKeyCodeAndModifiers(accelerator: String, code: CGKeyCode, flags: CGEventFlags,
    carbon: Int) throws {
    let key = try Key(accelerator: accelerator, aliases: aliases)
    #expect(key.code == code)
    #expect(key.modifierBits == flags.rawValue)
    #expect(key.carbonModifiers == UInt32(carbon))
  }

  @NavigationActor @Test
  func `Invalid binding disables hot keys but keeps pointer tracking configured`() {
    let config = Config(input: InputConfig(focusFollowsMouse: true), keys: ["unknown-no-such-key": "focus-column left"])
    let manager = HotKeyManager(config: config) { _ in }
    #expect(manager.bindingCount == 0 && manager.bindingError == .invalidAccelerator("unknown-no-such-key") && manager.tracksPointerMotion)
  }

  // key code, flags, registered -> commands; every event reaches the application unchanged
  @Test(arguments: [
    (18, [.maskAlternate, .maskCommand, .maskControl], true, ["workspace 1"]),
    (18, [.maskCommand], true, []),
    (19, [.maskAlternate, .maskCommand, .maskControl], true, []),
    (18, [.maskAlternate, .maskCommand, .maskControl], false, []),
  ] as [(CGKeyCode, CGEventFlags, Bool, [String])])
  func shortcutsTriggerOnlyTheirRegisteredChordAndForwardEveryEvent(code: CGKeyCode, flags: CGEventFlags,
    registered: Bool, commands: [String]) throws {
    let (context, invocations) = makeContext(bindings: [try Key(accelerator: "hyper-1", aliases: aliases): "workspace 1"])
    context.setHotKeysRegistered(registered)
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
    event.flags = flags
    #expect(context.handle(type: .keyDown, event: event)?.takeUnretainedValue() === event)
    #expect(context.intercept(type: .keyDown, event: event)?.takeUnretainedValue() === event)
    #expect(event.flags == flags)
    #expect(invocations.commands == commands)
    #expect(context.capturedKeyCount == commands.count)
    let modifierRelease = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: false))
    modifierRelease.type = .flagsChanged
    modifierRelease.flags = [.maskAlternate, .maskCommand]
    #expect(context.handle(type: .flagsChanged, event: modifierRelease)?.takeUnretainedValue() === modifierRelease)
  }

  // Real presses carry the device bit of the key beside the modifier: left Option 0x20, right Option 0x40.
  @Test(arguments: [
    (0x20, false, false, ["focus-column left"], true),
    (0x40, false, false, [], false),
    (0x60, false, false, ["focus-column left"], true),
    (0, false, false, [], false),
    (0x20, true, false, [], false),
    (0x20, false, true, [], false),
  ] as [(UInt64, Bool, Bool, [String], Bool)])
  func `A chord on one side is taken from the app, and the other side types`(
    side: UInt64, captured: Bool, secure: Bool, commands: [String], taken: Bool
  ) throws {
    let invocations = HotKeyInvocationRecorder()
    let context = makeInputMonitor(
      bindings: [try Key(accelerator: "mod-h", aliases: ["mod": "lalt"]): "focus-column left"],
      deliver: { invocations.append($0) }, keyboardCaptured: { captured }, secureInputEnabled: { secure }, registered: true)
    let event = try keyEvent(4, flags: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | side))
    let passed = context.intercept(type: .keyDown, event: event) != nil
    // The passive tap sees only what the filtering tap lets through.
    if passed { _ = context.handle(type: .keyDown, event: event) }
    #expect(passed == !taken)
    #expect(invocations.commands == commands)
  }

  @Test
  func `A chord naming a side wins over one for either side`() throws {
    let (context, invocations) = makeContext(bindings: [
      try Key(accelerator: "lalt-h", aliases: [:]): "focus-column left",
      try Key(accelerator: "alt-h", aliases: [:]): "focus-column right",
    ])
    for side: UInt64 in [0x20, 0x40] {
      let event = try keyEvent(4, flags: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | side))
      if context.intercept(type: .keyDown, event: event) != nil { _ = context.handle(type: .keyDown, event: event) }
    }
    #expect(invocations.commands == ["focus-column left", "focus-column right"])
  }

  @Test
  func `Secure input never runs the chord for either side in place of one naming a side`() throws {
    let invocations = HotKeyInvocationRecorder()
    let either = try Key(accelerator: "alt-h", aliases: [:]), other = try Key(accelerator: "alt-j", aliases: [:])
    let context = makeInputMonitor(
      bindings: [either: "focus-column right", other: "focus-window down",
                 try Key(accelerator: "lalt-h", aliases: [:]): "focus-column left"],
      deliver: { invocations.append($0) }, secureInputEnabled: { true }, registered: true)
    context.handleCarbonHotKey(either)
    context.handleCarbonHotKey(other)
    #expect(invocations.commands == ["focus-window down"])
  }

  @Test
  func `Only the named side shows the cheatsheet, and its release confirms the switcher`() throws {
    let alias = ["mod": "lalt"], inputs = Mutex<[CheatsheetInput]>([]), invocations = HotKeyInvocationRecorder()
    let context = makeInputMonitor(
      bindings: [try Key(accelerator: "mod-tab", aliases: alias): "recent-windows next"],
      cheatsheetModifierBits: try Key(accelerator: "mod-a", aliases: alias).modifierBits,
      deliverCheatsheet: { input in inputs.withLock { $0.append(input) } }, deliver: { invocations.append($0) }, registered: true)
    func flags(_ side: UInt64) throws {
      let event = try keyEvent(58, flags: CGEventFlags(rawValue: (side == 0 ? 0 : CGEventFlags.maskAlternate.rawValue) | side))
      event.type = .flagsChanged
      _ = context.handle(type: .flagsChanged, event: event)
    }
    try flags(0x40)
    try flags(0x20)
    #expect(inputs.withLock { $0 } == [
      .modifiersChanged(matches: false, released: false), .modifiersChanged(matches: true, released: false)])
    let tab = try keyEvent(48, flags: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20))
    #expect(context.intercept(type: .keyDown, event: tab) == nil)
    try flags(0x60)
    #expect(invocations.commands == ["recent-windows next"])
    try flags(0x40)
    #expect(invocations.commands == ["recent-windows next", "recent-windows confirm"])
  }

  @Test
  func replacedBindingsDispatchOnTheNewChordAtOnce() throws {
    let old = try Key(accelerator: "hyper-f", aliases: aliases)
    let moved = Key(code: 16, flags: old.modifierBits)
    let (context, invocations) = makeContext(bindings: [old: "maximize-column"])
    context.setBindings([moved: "maximize-column"])
    #expect(context.bindingCount == 1)
    for code: CGKeyCode in [3, 16] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      event.flags = [.maskAlternate, .maskCommand, .maskControl]
      _ = context.handle(type: .keyDown, event: event)
    }
    #expect(invocations.commands == ["maximize-column"])
    #expect(context.capturedKeyCount == 1)
  }

  @Test
  func overviewModeRoutesBoundKeysToOverviewWithoutCommands() throws {
    let bindings = Dictionary(uniqueKeysWithValues: try [
      ("hyper-left", "focus-column left"), ("hyper-1", "workspace dev"),
      ("hyper-2", "focus-workspace-position 2"), ("hyper-3", "focus-workspace-name web"),
    ].map { (try Key(accelerator: $0.0, aliases: aliases), $0.1) })
    let actions = Mutex<[OverviewKeyAction]>([]), invocations = HotKeyInvocationRecorder()
    let context = makeInputMonitor(bindings: bindings, deliver: { invocations.append($0) },
      deliverOverview: { action in actions.withLock { $0.append(action) } }, registered: true)
    context.setOverviewModeEnabled(true)
    for code: CGKeyCode in [123, 18, 19, 20] {
      let event = try keyEvent(code, flags: [.maskAlternate, .maskCommand, .maskControl])
      #expect(context.intercept(type: .keyDown, event: event) == nil)
      _ = context.handle(type: .keyDown, event: event)
    }
    #expect(actions.withLock { $0 } == [.left, .workspace(.named("dev")),
      .workspace(.position(2)), .workspace(.named("web"))])
    #expect(invocations.commands.isEmpty, "Overview keys must not mutate the native workspace")
    #expect(context.capturedKeyCount == 4)
  }

  @Test
  func heldCheatsheetShortcutTogglesOnceWhileOtherCommandsRepeat() throws {
    let toggle = try Key(accelerator: "hyper-slash", aliases: aliases)
    let focus = try Key(accelerator: "hyper-right", aliases: aliases)
    let (context, invocations) = makeContext(bindings: [toggle: "toggle-cheatsheet", focus: "focus-column right"])
    for key in [toggle, focus] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.modifierBits)
      _ = context.handle(type: .keyDown, event: event)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
      _ = context.handle(type: .keyDown, event: event)
    }
    #expect(invocations.commands == ["toggle-cheatsheet", "focus-column right", "focus-column right"])
  }

  @Test
  func `Releasing the switcher modifier confirms, Shift does not, Escape cancels`() throws {
    let next = try Key(accelerator: "alt-tab", aliases: aliases)
    let previous = try Key(accelerator: "alt-shift-tab", aliases: aliases)
    let (context, invocations) = makeContext(
      bindings: [next: "recent-windows next", previous: "recent-windows previous"])
    func press(_ key: Key) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: true))
      event.flags = CGEventFlags(rawValue: key.modifierBits)
      _ = context.handle(type: .keyDown, event: event)
    }
    func flags(_ flags: CGEventFlags) throws {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true))
      event.type = .flagsChanged
      event.flags = flags
      _ = context.handle(type: .flagsChanged, event: event)
    }

    try press(next)
    try flags([])
    try press(next)
    try press(next)
    try flags([.maskAlternate, .maskShift])
    try press(previous)
    try flags([.maskAlternate])
    try flags([])
    #expect(invocations.commands == [
      "recent-windows next", "recent-windows confirm",
      "recent-windows next", "recent-windows next", "recent-windows previous", "recent-windows confirm",
    ])

    // Escape is taken only while the daemon shows the switcher open.
    let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
    escape.flags = [.maskAlternate]
    #expect(context.intercept(type: .keyDown, event: escape) != nil)
    try press(next)
    context.setRecentWindowsOpen(true)
    // Arrows step while the switcher is open, with the modifier still held.
    for code: CGKeyCode in [124, 123] {
      let arrow = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      arrow.flags = [.maskAlternate]
      #expect(context.intercept(type: .keyDown, event: arrow) == nil)
    }
    #expect(context.intercept(type: .keyDown, event: escape) == nil)
    try flags([])
    #expect(invocations.commands.suffix(4) == [
      "recent-windows next", "recent-windows next", "recent-windows previous", "recent-windows cancel",
    ])
  }

  @Test
  func `Scope keys follow the layout, only while a shortcut holds the switcher open`() throws {
    let app = try Key(accelerator: "alt-grave", aliases: aliases)
    let (context, invocations) = makeContext(bindings: [app: "recent-windows next app"])
    // As on AZERTY, where A is on key 12 and W on key 6.
    let french = KeyboardLayout(characters: [[]: [12: "a", 6: "w", 31: "o", 1: "s", 0: "q"]])
    context.setBindings([app: "recent-windows next app"], recentWindowsScopeKeys: recentWindowsScopeKeys(layout: french))
    func key(_ code: CGKeyCode) throws -> CGEvent {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      event.flags = [.maskAlternate]
      return event
    }
    // Opened from the CLI: letters stay with the app.
    context.setRecentWindowsOpen(true)
    #expect(context.intercept(type: .keyDown, event: try key(12)) != nil)
    _ = context.handle(type: .keyDown, event: try key(app.code))
    for code: CGKeyCode in [12, 31, 6, 1] {
      #expect(context.intercept(type: .keyDown, event: try key(code)) == nil)
    }
    #expect(context.intercept(type: .keyDown, event: try key(0)) != nil)
    let release = try key(58)
    release.type = .flagsChanged
    release.flags = []
    _ = context.handle(type: .flagsChanged, event: release)
    #expect(invocations.commands == ["next app", "scope all", "scope monitor", "scope workspace", "scope next", "confirm"]
      .map { "recent-windows \($0)" })
  }

  @Test
  func `Command W as a scope key closes nothing`() throws {
    let next = try Key(accelerator: "cmd-alt-tab", aliases: aliases), closes = Mutex(0)
    let (context, invocations) = makeContext(
      bindings: [next: "recent-windows next"], closeIntent: { _, _ in closes.withLock { $0 += 1 } })
    let open = try #require(CGEvent(keyboardEventSource: nil, virtualKey: next.code, keyDown: true))
    open.flags = [.maskCommand, .maskAlternate]
    _ = context.handle(type: .keyDown, event: open)
    context.setRecentWindowsOpen(true)
    let scope = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: true))
    scope.flags = open.flags
    #expect(context.intercept(type: .keyDown, event: scope) == nil)
    #expect(invocations.commands.last == "recent-windows scope workspace" && closes.withLock { $0 } == 0)
  }

  @Test(arguments: [pid_t(0), 4242])
  func `Command W forwards the event and reports close intent`(rawProcessID: pid_t) throws {
    let intents = Mutex<[(timestamp: TimeInterval, processID: pid_t?)]>([])
    let (context, invocations) = makeContext(bindings: [:], closeIntent: { t, pid in intents.withLock { $0.append((t, pid)) } })
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: true))
    event.flags = [.maskCommand]
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(rawProcessID))
    let expectedTimestamp = Double(event.timestamp) / 1_000_000_000
    #expect(context.handle(type: .keyDown, event: event)?.takeUnretainedValue() === event)
    #expect(invocations.commands.isEmpty)
    #expect(intents.withLock { $0.map(\.timestamp) } == [expectedTimestamp])
    #expect(intents.withLock { $0.map(\.processID) } == [rawProcessID > 0 ? rawProcessID : nil])
  }

}

/// The app under the pointer gets a whole click or none of it.
@Suite(.serialized)
struct ModDragTapTests {
  private static let mod: CGEventFlags = [.maskControl, .maskAlternate]
  private final class Fixture: @unchecked Sendable {
    let events = Mutex<[ModDragEvent]>([])
    let tracker = UserInputTracker()
    let captured = Mutex(false)
    lazy var monitor = makeInputMonitor(tracker: tracker, keyboardCaptured: { [unowned self] in captured.withLock { $0 } },
      modDragModifierBits: hotKeyModifierBits(ModDragTapTests.mod),
      deliverModDrag: { [unowned self] event in events.withLock { $0.append(event) } }, registered: true)

    /// Whether Defi took the event from the app.
    func takes(_ type: CGEventType, x: Double = 100, flags: CGEventFlags = mod, window: Int64 = 7) throws -> Bool {
      let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type,
        mouseCursorPosition: CGPoint(x: x, y: Double(window)), mouseButton: .left))
      event.flags = flags
      return monitor.interceptModDrag(type: type, event: event) == nil
    }
    var names: [String] {
      events.withLock { $0 }.map { String(describing: $0).prefix { $0 != "(" } }.map(String.init)
    }
  }

  @Test
  func `A held modifier takes the press, its drags and its release, even once the modifier is up`() throws {
    let fixture = Fixture()
    #expect(try fixture.takes(.leftMouseDown))
    #expect(fixture.tracker.snapshot.latestFocusIntent?.source == .mouse(windowID: WindowID(rawValue: 7)))
    #expect(try fixture.takes(.leftMouseDragged, x: 104))
    #expect(fixture.names == ["pressed"], "A click's jitter moves nothing")
    #expect(try fixture.takes(.leftMouseDragged, x: 120, flags: []))
    #expect(try fixture.takes(.leftMouseDragged, x: 140, flags: []))
    #expect(try fixture.takes(.leftMouseUp, x: 140, flags: []))
    #expect(fixture.names == ["pressed", "began", "ended"])
    #expect(try !fixture.takes(.leftMouseDown, flags: []))
    #expect(try !fixture.takes(.leftMouseUp, flags: []))
  }

  @Test
  func `The pointer follows a taken drag while macOS keeps it where it was pressed`() throws {
    let fixture = Fixture()
    let frozen = CGPoint(x: 100, y: 7)
    func pointerX() -> Double { mousePointerLocation(system: frozen).x }
    #expect(try fixture.takes(.leftMouseDown))
    for x in [104.0, 120, 180] {
      #expect(try fixture.takes(.leftMouseDragged, x: x))
      #expect(pointerX() == x)
    }
    #expect(try fixture.takes(.leftMouseUp, x: 190))
    let system = try #require(modDragPointer.withLock { $0?.frozen })
    #expect(mousePointerLocation(system: system).x == 190, "macOS moves it only at the next event")
    #expect(mousePointerLocation(system: CGPoint(x: system.x + 30, y: system.y)).x == system.x + 30)
    #expect(mousePointerLocation(system: system) == system)

    #expect(try fixture.takes(.leftMouseDown))
    #expect(try fixture.takes(.leftMouseDragged, x: 180))
    fixture.monitor.forgetHeldModifiers()
    let cancelled = try #require(modDragPointer.withLock { $0?.frozen }, "The release may be missed")
    #expect(mousePointerLocation(system: CGPoint(x: cancelled.x + 30, y: cancelled.y)).x == cancelled.x + 30)
  }

  @Test
  func `Only a modifier key arms a click without flags, never a shortcut another app posts`() throws {
    let fixture = Fixture()
    func key(_ type: CGEventType, _ flags: CGEventFlags) throws {
      let event = try keyEvent(type == .flagsChanged ? 58 : 124, flags: flags)
      event.type = type
      _ = fixture.monitor.handle(type: type, event: event)
    }
    func takesClick() throws -> Bool {
      let press = try fixture.takes(.leftMouseDown, flags: [])
      #expect(try fixture.takes(.leftMouseUp, flags: []) == press)
      return press
    }
    try key(.keyDown, Self.mod)
    #expect(try !takesClick(), "No modifier release follows a posted shortcut")
    try key(.flagsChanged, Self.mod)
    #expect(try takesClick(), "A software Hyper leaves the flags out of clicks")
    try key(.keyDown, Self.mod)
    #expect(try takesClick(), "A shortcut keeps the held modifier")
    try key(.keyDown, [])
    #expect(try !takesClick(), "A plain key shows that the release was missed")
  }

  @Test
  func `A mod on one side leaves clicks with the other side to the app`() throws {
    let monitor = makeInputMonitor(modDragModifierBits: try Key(accelerator: "lalt-a", aliases: [:]).modifierBits, registered: true)
    func takes(_ side: UInt64, _ type: CGEventType = .leftMouseDown) throws -> Bool {
      let event = try #require(CGEvent(mouseEventSource: nil, mouseType: type,
        mouseCursorPosition: CGPoint(x: 100, y: 7), mouseButton: .left))
      event.flags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | side)
      return monitor.interceptModDrag(type: type, event: event) == nil
    }
    #expect(try !takes(0x40))
    #expect(try takes(0x20))
    #expect(try takes(0x20, .leftMouseUp))
  }

  @Test
  func `A press left to the app keeps its drags and its release`() throws {
    let fixture = Fixture()
    func passes(flags: CGEventFlags = Self.mod, window: Int64 = 7, _ label: String) throws {
      #expect(try !fixture.takes(.leftMouseDown, flags: flags, window: window), "\(label)")
      // The modifier pressed during the drag changes nothing.
      #expect(try !fixture.takes(.leftMouseDragged, x: 160), "\(label)")
      #expect(try !fixture.takes(.leftMouseUp, x: 160), "\(label)")
    }
    try passes(flags: [], "no modifier")
    try passes(flags: [.maskControl], "part of the modifier")
    try passes(flags: [.maskControl, .maskAlternate, .maskShift], "one more modifier")
    try passes(window: 8, "a window Defi does not place")
    fixture.captured.withLock { $0 = true }
    try passes("a virtual machine holds the keyboard")
    fixture.captured.withLock { $0 = false }
    fixture.monitor.setOverviewModeEnabled(true)
    try passes("the Overview is open")
    fixture.monitor.setOverviewModeEnabled(false)
    fixture.monitor.setHotKeysRegistered(false)
    try passes("shortcuts are suspended")
    #expect(fixture.names.isEmpty)
  }

  @Test
  func `Escape and a lost session cancel the move and still keep the release from the app`() throws {
    let fixture = Fixture()
    func escape() throws -> Bool {
      fixture.monitor.intercept(type: .keyDown, event: try keyEvent(53, flags: Self.mod)) == nil
    }
    #expect(try !escape())
    #expect(try fixture.takes(.leftMouseDown))
    #expect(try !escape(), "Nothing moves yet")
    #expect(try fixture.takes(.leftMouseDragged, x: 140))
    #expect(try escape())
    #expect(try !escape(), "Escape is the app's again")
    #expect(try fixture.takes(.leftMouseDragged, x: 300))
    #expect(try fixture.takes(.leftMouseUp, x: 300))
    #expect(fixture.names == ["pressed", "began", "cancelled"])

    #expect(try fixture.takes(.leftMouseDown))
    fixture.monitor.forgetHeldModifiers()
    #expect(try fixture.takes(.leftMouseUp))
    #expect(fixture.names.suffix(2) == ["pressed", "cancelled"])
  }

  @Test
  func `A monitor replacing one that holds a press swallows only that release`() throws {
    let old = Fixture(), new = Fixture()
    #expect(try old.takes(.leftMouseDown))
    #expect(old.monitor.holdsModDrag && !new.monitor.holdsModDrag)
    new.monitor.swallowHeldPress()
    #expect(try new.takes(.leftMouseDragged, x: 200, flags: []))
    #expect(try new.takes(.leftMouseUp, x: 200, flags: []))
    #expect(try !new.takes(.leftMouseUp, x: 200, flags: []))
    #expect(new.names.isEmpty)
  }
}

struct HotKeyModifierReleaseTests {
  private let hyper = hotKeyModifierBits([
    .maskAlternate,
    .maskCommand,
    .maskControl,
  ])

  // flags after capturing Hyper -> whether each change is new input
  @Test(arguments: [
    ([[.maskAlternate, .maskCommand], [.maskAlternate], []], [false, false, false]),
    ([[.maskAlternate, .maskCommand, .maskControl, .maskShift]], [true]),
    ([[.maskAlternate, .maskCommand], [.maskAlternate, .maskCommand, .maskControl]], [false, true]),
  ] as [([CGEventFlags], [Bool])])
  func onlyNewModifierPressesAfterACapturedChordBecomeInput(changes: [CGEventFlags], records: [Bool]) {
    var state = CapturedHotKeyModifierReleaseState()
    state.capture(modifierBits: hyper)
    #expect(changes.map { state.shouldRecord(flagsChangedTo: hotKeyModifierBits($0)) } == records)
    #expect(state.heldModifierBits == 0)
  }

}

@MainActor
struct HotKeyRegistrationStatusTests {
  @Test
  func recordingSuspensionReportsNoStatusChange() async throws {
    let reports = Mutex(0)
    let registration = HotKeyRegistration(bindings: [:], monitor: makeInputMonitor()) { _, _ in
      reports.withLock { $0 += 1 }
    }
    defer {
      ShortcutCapture.captureHandler.withLock { $0 = nil }
      registration.stop()
    }
    registration.start()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      DispatchQueue.main.async { continuation.resume() }
    }
    #expect(reports.withLock { $0 } == 1)
    ShortcutCapture.captureHandler.withLock { $0 = { _, _, _ in } }
    registration.refresh()
    #expect(reports.withLock { $0 } == 1, "A status report here rebuilds Settings and cancels the recorder")
    ShortcutCapture.captureHandler.withLock { $0 = nil }
    registration.refresh()
    #expect(reports.withLock { $0 } == 2, "Resuming must report the real registration result")
  }
}
