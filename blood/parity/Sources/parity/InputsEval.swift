import ApplicationServices
import DefiConfig
import DefiModel
import Foundation
import Synchronization
@testable import DefiMacOS

/// The clock of both sides: nothing waits for real.
private final class InputsClock: @unchecked Sendable {
  let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  private(set) var now = 0.0
  private var pending: [(due: Double, body: () -> Void)] = []
  var stamp: UInt64 { start + UInt64(now * 1_000_000_000) }
  var uptime: Double { Double(stamp) / 1_000_000_000 }
  func after(_ delay: TimeInterval, _ body: @escaping () -> Void) { pending.append((now + delay, body)) }
  func advance(by seconds: Double) {
    let end = now + seconds
    while let next = pending.indices.min(by: { pending[$0].due < pending[$1].due }), pending[next].due <= end {
      let (due, body) = pending.remove(at: next)
      now = max(now, due)
      body()
    }
    now = end
  }
}

private func shown(_ d: Direction) -> String { "Direction.\(d.rawValue.capitalized)" }
private func shown(_ t: WorkspaceTarget) -> String {
  switch t {
  case .relative(let d): "WorkspaceTarget.Relative { 0: \(shown(d)) }"
  case .position(let p): "WorkspaceTarget.Position { 0: \(p) }"
  case .named(let n): "WorkspaceTarget.Named { 0: \(n) }"
  case .lastActive: "WorkspaceTarget.LastActive"
  }
}
private func shown(_ k: OverviewKeyAction) -> String {
  func one(_ name: String, _ value: String) -> String { "OverviewKey.\(name) { 0: \(value) }" }
  return switch k {
  case .left: "OverviewKey.Left"
  case .right: "OverviewKey.Right"
  case .up: "OverviewKey.Up"
  case .down: "OverviewKey.Down"
  case .firstColumn: "OverviewKey.FirstColumn"
  case .lastColumn: "OverviewKey.LastColumn"
  case .workspaceUp: "OverviewKey.WorkspaceUp"
  case .workspaceDown: "OverviewKey.WorkspaceDown"
  case .workspace(let t): one("Workspace", shown(t))
  case .monitor(let d): one("Monitor", shown(d))
  case .moveToMonitor(let d): one("MoveToMonitor", shown(d))
  case .moveUp: "OverviewKey.MoveUp"
  case .moveDown: "OverviewKey.MoveDown"
  case .select: "OverviewKey.Select"
  case .cancel: "OverviewKey.Cancel"
  case .escape: "OverviewKey.Escape"
  case .layout(let c): one("Layout", shown(c))
  case .filter(.text(let t)): one("Typed", t)
  case .filter(.set(let t)): "set \(t)"
  case .filter(.deleteBackward): "OverviewKey.DeleteBackward"
  case .filter(.deleteWord): "OverviewKey.DeleteWord"
  case .filter(.next): "OverviewKey.NextMatch"
  case .filter(.previous): "OverviewKey.PreviousMatch"
  }
}

private final class InputsLog: Sendable {
  private let lines = Mutex<[String]>([])
  func withLock<T: Sendable>(_ body: (inout [String]) -> T) -> T { lines.withLock { body(&$0) } }
  func add(_ line: String) { lines.withLock { $0.append(line) } }
}

private struct InputsModes: Sendable { var settingsText = false, overviewText = false, secure = false, captured = false }

/// The two languages round `hypot` differently in its last bit.
private func rough(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 + 0 }

private let commandBit = CGEventFlags.maskCommand.rawValue, controlBit = CGEventFlags.maskControl.rawValue
private let optionBit = CGEventFlags.maskAlternate.rawValue, shiftBit = CGEventFlags.maskShift.rawValue

private func inputsConfig(_ random: inout Random) -> String {
  var lines = ["mod = \"\(["ctrl+alt+cmd", "alt", "lalt", "ctrl+alt", "cmd"].randomElement(using: &random)!)\"", "[input]"]
  if random.chance(0.8) {
    lines.append("scroll_gestures = true")
    lines.append("scroll_gesture_fingers = \([2, 3, 3, 4].randomElement(using: &random)!)")
    if random.chance(0.7) { lines.append("scroll_gesture_modifier = \"\(["none", "alt", "mod", "ctrl+cmd"].randomElement(using: &random)!)\"") }
    lines.append("scroll_gesture_speed = \([0.5, 1.0, 1.75].randomElement(using: &random)!)")
  }
  if random.chance(0.7) {
    lines.append("overview_gesture = true")
    lines.append("overview_gesture_fingers = \([3, 4].randomElement(using: &random)!)")
  }
  if random.chance(0.2) { lines.append("mod_drag_moves_windows = false") }
  if random.chance(0.02) { lines.append("mod_drag_moves_windows = 3") }
  lines.append("[keys]")
  let chords = [
    "alt-h", "lalt-h", "ralt-h", "alt-shift-h", "lcmd-ralt-j", "alt-tab", "alt-shift-tab", "ctrl-1", "cmd-w", "f12", "mod-return",
    "mousemiddle", "alt-mousemiddle", "lalt-mousemiddle", "mouseback", "mouseforward",
  ]
  let commands = [
    "focus-column left", "focus-column right", "recent-windows next", "recent-windows previous", "recent-windows confirm", "toggle-cheatsheet", "toggle-overview",
    "focus-workspace 2", "close-window", "focus-window down", "cycle-width right", "move-column left", "focus-monitor left",
  ]
  for chord in chords where random.chance(0.35) { lines.append("\"\(chord)\" = \"\(commands.randomElement(using: &random)!)\"") }
  return lines.joined(separator: "\n") + "\n"
}

/// Random keys, clicks, scrolls and touches through the event taps of both, on one clock.
@MainActor func checkInputs(_ random: inout Random) {
  let toml = inputsConfig(&random)
  let clock = InputsClock()
  var fields = ["inputs", toml, "\(getpid())", "\(clock.start)", systemNaturalScrolling() ? "1" : "0"]
  guard let config = try? Config.decode(Data(toml.utf8)), let keys = try? configuredHotKeys(config) else {
    let got = blood(fields)
    return expect(fields, got == "bad" || got.hasPrefix("refused") ? "refused" : got, "refused")
  }
  let mouse = Dictionary(uniqueKeysWithValues: config.mouseBindings.compactMap { accelerator, command in
    MouseButtonKey(accelerator: accelerator, aliases: config.modifierAliases).map { ($0, command) }
  })
  let modBits = try? Key(accelerator: "mod-a", aliases: config.modifierAliases).modifierBits
  let gestureBits = config.scrollGestureModifier == "none" ? 0
    : try? Key(accelerator: "\(config.scrollGestureModifier)-a", aliases: config.modifierAliases).modifierBits
  let strip = config.input.scrollGestures && gestureBits != nil && (gestureBits != 0 || config.input.scrollGestureFingers >= 3)
  let log = InputsLog(), modes = Mutex(InputsModes()), window = Mutex<UInt64>(0)
  let tracker = UserInputTracker(), pointer = PointerMotionTracker()
  let monitor = InputMonitor(
    bindings: keys.mapValues(\.command), mouseBindings: mouse, userInputTracker: tracker, pointerMotionTracker: pointer, tracksPointerWindowTransitions: false,
    cheatsheetModifierBits: modBits,
    deliverCheatsheet: { input in
      log.withLock {
        switch input {
        case .dismiss: $0.append("sheet dismiss")
        case .keyDown(let held): $0.append("sheet key \(held)")
        case .modifiersChanged(let matches, let released): $0.append("sheet held \(matches) \(released)")
        default: break
        }
      }
    },
    scrollGestureModifierBits: strip ? gestureBits : nil, scrollGestureFingers: config.input.scrollGestureFingers, systemSwipes: { _ in (false, false) },
    scrollGestureSpeed: config.input.scrollGestureSpeed, overviewGestureFingers: config.input.overviewGestureActive ? config.input.overviewGestureFingers : nil,
    deliverOverviewSwipe: { event in
      log.withLock {
        switch event {
        case .began(let opening): $0.append("swipe \(opening)")
        case .changed(let progress): $0.append("swipe at \(rough(progress))")
        case .ended(let commit, let velocity): $0.append("swipe ended \(commit) \(rough(velocity))")
        case .scrolled(let dx, let dy): $0.append("swipe scrolled \(rough(dx)) \(rough(dy))")
        case .magnified: break
        }
      }
    },
    deliverScrollGesture: { action in
      log.withLock {
        switch action {
        case .panBegan(let id, let vertical, let at, let time): $0.append("pan \(id) \(vertical) \(at.x) \(at.y) \(time)")
        case .panEnded(let id, let travel, let velocity, let time): $0.append("pan ended \(id) \(rough(travel)) \(rough(velocity)) \(time)")
        case .panCancelled(let id): $0.append("pan cancelled \(id)")
        case .focusColumn(let d, let time): $0.append("column \(d == .right) \(time)")
        case .focusWorkspace(let d, let time): $0.append("workspace \(d == .down) \(time)")
        }
      }
    },
    modDragModifierBits: config.input.modDragMovesWindows ? modBits : nil,
    deliverModDrag: { event in
      log.withLock {
        switch event {
        case .pressed(let id, let at, let time): $0.append("drag \(id.rawValue) \(at.x) \(at.y) \(time)")
        case .began: $0.append("drag began")
        case .ended(let at): $0.append("drag ended \(at.x) \(at.y)")
        case .cancelled: $0.append("drag cancelled")
        }
      }
    },
    modDragWindow: { _ in window.withLock { $0 == 0 ? nil : WindowID(rawValue: $0) } },
    deliver: { run in log.withLock { $0.append("run \(run.command) \(run.timestamp) \(run.sourceProcessID ?? 0)") } },
    deliverOverview: { key in log.withLock { $0.append("overview \(shown(key))") } },
    deliverPointerMotion: { _ in }, tapReenabled: { _ in },
    closeIntent: { time, pid in log.withLock { $0.append("closes \(pid ?? 0) \(time)") } },
    textInputFocused: { modes.withLock { $0.settingsText } }, overviewTextInputFocused: { modes.withLock { $0.overviewText } },
    keyboardCaptured: { modes.withLock { $0.captured } }, secureInputEnabled: { modes.withLock { $0.secure } },
    uptime: { clock.uptime }, afterPendingTouches: clock.after)
  defer {
    ShortcutCapture.captureHandler.withLock { $0 = nil }
    MouseButtonCapture.captureHandler.withLock { $0 = nil }
  }
  log.withLock {
    $0.append((keys.map { "\($0.key.code) \($0.key.modifierBits) \($0.value.command)" }
      + mouse.map { "\(0x10000 + $0.key.buttonNumber) \($0.key.modifierBits) \($0.value)" }).sorted().joined(separator: "\n"))
  }

  func note() {
    let s = tracker.snapshot
    let focus = s.latestFocusIntent.map { intent -> String in
      switch intent.source {
      case .keyboard: "\(intent.timestamp) key"
      case .mouse(let id): "\(intent.timestamp) \(id?.rawValue ?? 0)"
      }
    } ?? "-"
    log.withLock { $0.append("\(s.latestEventTimestamp) \(s.latestCapturedCommandTimestamp) \(focus) \(s.latestCloseIntent) \(s.latestTyping) \(s.latestPress) \(s.latestSwitchInput)") }
  }
  func wait(_ seconds: Double) {
    fields.append("wait \(seconds)")
    clock.advance(by: seconds)
    note()
  }
  func mode(_ which: Int, _ on: Bool) {
    fields.append("mode \(which) \(on ? 1 : 0)")
    switch which {
    case 1: monitor.setOverviewModeEnabled(on)
    case 2: monitor.setCheatsheetVisible(on)
    case 4: monitor.setRecentWindowsOpen(on)
    case 8: monitor.setMouseButtonsEnabled(!on)
    case 16:
      let record: (@Sendable (UInt16, UInt64, Bool) -> Void) = { code, _, repeats in log.add("recorded \(code) \(repeats)") }
      ShortcutCapture.captureHandler.withLock { $0 = on ? record : nil }
    case 32:
      let record: (@Sendable (Int, UInt64) -> Void) = { button, _ in
        // The recorder refuses these, which macOS never sends as other buttons.
        if button >= 2 { log.add("recorded button \(button)") }
      }
      MouseButtonCapture.captureHandler.withLock { $0 = on ? record : nil }
    case 64: modes.withLock { $0.settingsText = on }
    case 128: modes.withLock { $0.overviewText = on }
    default: monitor.setHotKeysRegistered(on)
    }
    note()
  }
  func send(_ kind: CGEventType, flags: UInt64 = 0, code: Int64 = 0, repeats: Bool = false, source: Int64 = 0, target: Int64 = 0, over: UInt64 = 0,
    at: CGPoint = CGPoint(x: 700, y: 300), phase: Int64 = 0, momentum: Int64 = 0, dx: Double = 0, dy: Double = 0, lineX: Int64 = 0, lineY: Int64 = 0, text: String = "") {
    let event = kind == .scrollWheel
      ? CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!
      : kind == .keyDown || kind == .flagsChanged ? CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!
      : CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: CGMouseButton(rawValue: UInt32(code)) ?? .center)!
    event.type = kind
    event.flags = CGEventFlags(rawValue: flags)
    event.location = at
    event.timestamp = clock.stamp
    event.setIntegerValueField(.eventSourceUnixProcessID, value: source)
    event.setIntegerValueField(.eventTargetUnixProcessID, value: target)
    let scalars = Array(text.unicodeScalars)
    switch kind {
    case .keyDown, .flagsChanged:
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
      let units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
    case .scrollWheel:
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
      event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: lineY)
      event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: lineX)
      event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
      event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
    default:
      event.setIntegerValueField(.mouseEventButtonNumber, value: code)
      event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(over))
      window.withLock { $0 = over }
    }
    let point = event.location
    let (secure, captured) = modes.withLock { ($0.secure, $0.captured) }
    var words = ["event", "\(kind.rawValue)", "\(Double(event.timestamp) / 1_000_000_000)", "\(event.flags.rawValue)", "\(code)", repeats ? "1" : "0", "\(source)", "\(target)", "\(over)"]
    words += ["\(point.x)", "\(point.y)", "\(phase)", "\(momentum)", "\(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2))"]
    words += ["\(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1))", "\(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))"]
    words += ["\(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))", secure ? "1" : "0", captured ? "1" : "0"]
    fields.append((words + scalars.map { "\($0.value)" }).joined(separator: " "))
    if kind == .mouseMoved {
      _ = monitor.handle(type: kind, event: event)
      return note()
    }
    let left = [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains(kind)
    let kept = (left ? monitor.interceptModDrag(type: kind, event: event) : monitor.intercept(type: kind, event: event)) == nil
    if !kept, ![.leftMouseUp, .leftMouseDragged, .otherMouseUp].contains(kind) { _ = monitor.handle(type: kind, event: event) }
    log.withLock { $0.append(kept ? "kept" : "passed") }
    note()
  }
  var held: UInt64 = 0
  func hold(_ flags: UInt64) {
    held = flags
    send(.flagsChanged, flags: flags, code: random.chance(0.05) ? 57 : 58, target: 0)
  }
  func sides(_ bits: UInt64) -> UInt64 {
    var out = bits & ~0x207f
    for (bit, left, right) in [(commandBit, 0x8, 0x10), (optionBit, 0x20, 0x40), (controlBit, 0x1, 0x2000), (shiftBit, 0x2, 0x4)] as [(UInt64, UInt64, UInt64)] where bits & bit != 0 {
      let named = bits & (left | right)
      out |= named != 0 ? named : [left, right, left | right].randomElement(using: &random)!
    }
    return out
  }
  func swipe() {
    if random.chance(0.6) { hold(sides(gestureBits ?? 0)) }
    if random.chance(0.2) { mode(1, random.chance(0.6)) }
    let count = random.chance(0.4) ? config.input.scrollGestureFingers : random.chance(0.7) ? config.input.overviewGestureFingers : Int.random(in: 2...5, using: &random)
    var at = (0..<count).map { CGPoint(x: 0.2 + Double($0) * 0.12, y: Double.random(in: 0.3...0.6, using: &random)) }
    var down = random.chance(0.4) ? [0] : Array(0..<count)
    let rests = random.chance(0.15) ? count - 1 : -1
    let angle = [0, .pi, .pi / 2, -.pi / 2].randomElement(using: &random)! + Double.random(in: -0.3...0.3, using: &random)
    var speed = Double.random(in: 0.001...0.02, using: &random)
    let first = Int.random(in: 0...1_000, using: &random) * 10
    for step in 0..<Int.random(in: 5...45, using: &random) {
      wait(random.chance(0.02) ? 0.13 : 0.008)
      if down.count < count, step > 0, random.chance(0.6) { down.append(down.count) }
      if random.chance(0.02), down.count > 1 { down.removeLast() }
      if random.chance(0.05) { speed *= -0.5 }
      if random.chance(0.03) { speed = 0 }
      for i in at.indices where i != rests { at[i].x += cos(angle) * speed; at[i].y += sin(angle) * speed }
      if random.chance(0.02) { mode(1, random.chance(0.5)) }
      let event = CGEvent(source: nil)!
      event.timestamp = clock.stamp
      event.flags = CGEventFlags(rawValue: held)
      event.location = CGPoint(x: 700, y: 300)
      let touches = down.map { (id: first + $0, position: at[$0]) }
      let announced = random.chance(0.1) ? (gestureBits ?? 0) : 0
      fields.append((["touch", "\(eventSeconds(event.timestamp))", "\(event.flags.rawValue)", "\(announced)", "700", "300"]
        + touches.flatMap { ["\($0.id)", "\($0.position.x)", "\($0.position.y)"] }).joined(separator: " "))
      monitor.follow(event, touches: touches, aspect: 0.625, modifierBits: strip && config.input.scrollGestureFingers >= 3 ? gestureBits : nil, announcedModifierBits: announced)
      note()
    }
    if random.chance(0.6) { send(.scrollWheel, flags: held, phase: 4) }
    wait(random.chance(0.5) ? 0.07 : 0.7)
  }
  func scroll() {
    if random.chance(0.6) { hold(sides(gestureBits ?? 0)) }
    let sign = random.chance(0.5) ? 1.0 : -1.0, across = random.chance(0.5)
    if random.chance(0.4) {
      for _ in 0..<3 {
        wait(random.chance(0.5) ? 0.05 : 0.2)
        send(.scrollWheel, flags: held, lineX: across ? Int64(sign) : 0, lineY: across ? 0 : Int64(sign))
      }
      return
    }
    for (index, phase) in ([1] + Array(repeating: 2, count: Int.random(in: 0...12, using: &random)) + [random.chance(0.9) ? 4 : 8]).enumerated() {
      wait(0.008)
      let by = index == 0 ? 0 : sign * Double.random(in: 0...30, using: &random).rounded()
      send(.scrollWheel, flags: held, phase: Int64(phase), dx: across ? by : by / 10, dy: across ? by / 10 : by)
    }
    if random.chance(0.6) { for m in [1, 2, 2, 3] { wait(0.008); send(.scrollWheel, flags: held, momentum: Int64(m), dx: across ? sign * 5 : 0, dy: across ? 0 : sign * 5) } }
  }

  mode(256, true)
  for _ in 0..<Int.random(in: 4...18, using: &random) {
    wait(random.chance(0.5) ? 0.01 : 0.2)
    switch Int.random(in: 0..<15, using: &random) {
    case 0: hold([0, 0, 0, optionBit, shiftBit].randomElement(using: &random)!)
    case 1: hold(sides(modBits ?? optionBit))
    case 2:
      let which = [1, 1, 2, 4, 4, 8, 16, 32, 64, 128, 256].randomElement(using: &random)!
      mode(which, which == 256 ? random.chance(0.7) : random.chance(0.5))
      if which == 8 || which == 16 || which == 32 {
        send(.keyDown, flags: held, code: 0, target: 4_242, text: "a")
        send(.otherMouseDown, flags: held, code: 2)
        if random.chance(0.8) { mode(which, false) }
      }
    case 3: modes.withLock { $0.captured = random.chance(0.15); $0.secure = random.chance(0.15) }
    case 4, 5, 6:
      // On a shortcut's keys half of the time.
      if let key = keys.keys.sorted(by: { ($0.code, $0.modifierBits) < ($1.code, $1.modifierBits) }).randomElement(using: &random), random.chance(0.6) {
        hold(sides(key.modifierBits))
        send(.keyDown, flags: held, code: Int64(key.code), repeats: random.chance(0.1), source: random.chance(0.1) ? 4_321 : 0, target: random.chance(0.2) ? Int64(getpid()) : 4_242)
        if random.chance(0.4) { hold(0) }
      } else {
        let (code, text) = [(53, "\u{1b}"), (36, "\r"), (123, "\u{f702}"), (124, "\u{f703}"), (125, "\u{f701}"), (0, "a"), (31, "o"), (1, "s"), (13, "w"), (12, "q"),
          (48, "\t"), (51, "\u{7f}"), (14, "é"), (15, "e\u{301}"), (9, "😀")].randomElement(using: &random)!
        if random.chance(0.6) { hold([0, commandBit, commandBit, optionBit, shiftBit].randomElement(using: &random)!) }
        send(.keyDown, flags: held, code: Int64(code), target: [0, 4_242, Int64(getpid())].randomElement(using: &random)!, text: text)
      }
    case 7:
      let button = Int64(Int.random(in: 1...5, using: &random)), flags = random.chance(0.5) ? held : mouse.keys.first(where: { $0.buttonNumber == Int(button) }).map { sides($0.modifierBits) } ?? 0
      send(.otherMouseDown, flags: flags, code: button, over: 9)
      if random.chance(0.3) { send(.keyDown, flags: flags, code: [124, 0, 53].randomElement(using: &random)!, target: 4_242) }
      if random.chance(0.9) { send(.otherMouseUp, flags: flags, code: button, over: 9) }
    case 8:
      if random.chance(0.7) { hold(sides(modBits ?? 0)) }
      send(.leftMouseDown, flags: held, over: random.chance(0.8) ? 5 : 0)
      for step in 1...Int.random(in: 1...4, using: &random) { send(.leftMouseDragged, flags: held, over: 5, at: CGPoint(x: 700 + Double(step) * 3, y: 300)) }
      if random.chance(0.2) { send(.keyDown, flags: held, code: 53, target: 4_242) }
      if random.chance(0.1) {
        fields.append("forget")
        monitor.forgetHeldModifiers()
        note()
      }
      if random.chance(0.9) { send(.leftMouseUp, flags: held, over: 5) }
    case 9:
      if let key = keys.keys.filter({ !$0.namesSide }).sorted(by: { ($0.code, $0.modifierBits) < ($1.code, $1.modifierBits) }).randomElement(using: &random) {
        if random.chance(0.3) { send(.mouseMoved, over: 3) }
        let was = modes.withLock { $0 }
        modes.withLock { $0.secure = true; $0.captured = false }
        fields.append("carbon \(key.code) \(key.modifierBits)")
        monitor.handleCarbonHotKey(key)
        modes.withLock { $0 = was }
        note()
      }
    case 10, 11: scroll()
    default: swipe()
    }
  }
  let expected = log.withLock { $0.joined(separator: "\n") }
  for (name, sign) in [
    ("tap command", "\nrun focus"), ("tap overview key", "\noverview "), ("tap filter", "OverviewKey.Typed"), ("tap switcher", "run recent-windows confirm"), ("tap drag", "drag began"),
    ("tap closes", "\ncloses"), ("tap recorded", "\nrecorded"), ("pan", "\npan 1"), ("pan ended", "\npan ended"), ("pan cancelled", "\npan cancelled"), ("wheel column", "\ncolumn"),
    ("wheel workspace", "\nworkspace"), ("swipe opened", "\nswipe true"), ("swipe closed", "\nswipe false"), ("swipe committed", "swipe ended true"), ("swipe scrolled", "swipe scrolled"),
  ] { cover(name, expected.contains(sign)) }
  expect(fields, blood(fields), expected)
}

/// What the pointer is over, and where a warp goes.
@MainActor func checkCursor(_ random: inout Random) {
  let displays = [Rect(x: 0, y: 0, width: 1_920, height: 1_080)] + (random.chance(0.5) ? [Rect(x: 1_920, y: 0, width: 1_440, height: 900)] : [])
  let dock: pid_t = 10, centre: pid_t = 11
  let at = CGPoint(x: random.points(0...2_500), y: random.points(0...1_100)), notice = random.chance(0.3)
  var managed: [WindowID: Rect?] = [:]
  let records = (1...Int.random(in: 1...9, using: &random)).map { i -> CGWindowRecord in
    let display = displays.randomElement(using: &random)!
    let kind = Int.random(in: 0..<7, using: &random)
    let frame = kind < 3 && random.chance(0.8) ? display : kind == 3 ? Rect(x: at.x - 5, y: at.y - 5, width: random.points(20...80), height: 30) : random.rect(-200...1_500, -100...700, 100...1_900, 100...1_000)
    if kind > 4 { managed[WindowID(rawValue: UInt64(i))] = .some(random.chance(0.3) ? random.rect(0...1_500, 0...700, 100...1_000, 100...900) : nil) }
    return CGWindowRecord(
      id: CGWindowID(i), processID: kind == 0 ? dock : kind == 1 ? centre : 99, ownerName: kind == 3 && random.chance(0.8) ? "Window Server" : "App",
      layer: kind == 3 ? Int(CGWindowLevelForKey(.cursorWindow)) : kind < 3 ? [0, 20, 20].randomElement(using: &random)! : 0,
      title: kind == 0 && random.chance(0.5) ? "Dock" : kind == 3 && random.chance(0.5) ? "Cursor" : random.chance(0.8) ? "" : "x",
      frame: frame, memoryUsage: random.chance(0.8) ? [2_448, 129_600, 200_000, 8_294_400].randomElement(using: &random)! : nil, alpha: random.chance(0.1) ? 0 : 1)
  }
  let passes = transparentDockOverlayWindowIDs(records: records, dockProcessIDs: [dock], monitorFrames: displays)
    .union(notice ? [] : transparentNotificationCenterOverlayWindowIDs(records: records, notificationCenterProcessIDs: [centre], monitorFrames: displays))
    .union(invisibleWindowIDs(records: records)).union(transparentPointerOverlayWindowIDs(records: records))
  let hit = managedPointerHitTest(at: at, records: records, managedWindowIDs: Set(managed.keys), nonblockingWindowIDs: passes) { record in
    managed[WindowID(rawValue: UInt64(record.id))].flatMap { $0 } ?? record.frame
  }
  let to = random.rect(0...1_500, 0...700, 0...1_500, 0...800)
  let found: UInt64 = if case .managed(let id) = hit { id.rawValue } else { 0 }
  let warp = cursorWarpDestination(frame: to, currentLocation: at)
  func row(_ r: Rect) -> String { numbers(r).map { "\($0)" }.joined(separator: " ") }
  let fields = [
    "cursor", displays.map(row).joined(separator: ";"),
    managed.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)" + ($0.value.map { " " + row($0) } ?? "") }.joined(separator: ";"), row(to),
    (["under\u{1d}1\u{1d}\(at.x)\u{1d}\(at.y)\u{1d}\(notice ? 1 : 0)"] + records.map { r in
      ["\(r.id)", r.processID == dock ? "dock" : r.processID == centre ? "centre" : "", "\(r.layer)", "\(r.alpha)", "\(r.frame.x)", "\(r.frame.y)", "\(r.frame.width)", "\(r.frame.height)", "0",
        r.memoryUsage.map { "\($0)" } ?? "", r.ownerName, r.title].joined(separator: "\u{1d}")
    }).joined(separator: "\u{1e}"),
  ]
  cover("pointer over a window", found != 0)
  cover("pointer blocked", hit == .blocked)
  cover("pointer through an overlay", found != 0 && records.contains { passes.contains($0.id) && $0.id < found && $0.frame.x <= at.x && $0.frame.x + $0.frame.width >= at.x })
  expect(fields, blood(fields), "\(found) \(warp.map { "\($0.x) \($0.y)" } ?? "-")")
}
