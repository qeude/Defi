import AppKit
import ApplicationServices
import DefiConfig
import DefiModel
import Foundation
import Synchronization

package let settingsTextInputFocused = Mutex(false)
/// Windows a held modifier and a drag may move; the tap thread leaves every other window's click alone.
public let modDraggableWindowIDs = Mutex<Set<WindowID>>([])
/// macOS reports the button up while a tap keeps its press from the app.
let modDragHoldsLeftButton = Atomic<Bool>(false)
/// macOS keeps the pointer where it was while a tap keeps a mouse's drags from the app, and until the
/// next event after the release. Synthetic events move it all the same. Global top-left coordinates.
struct ModDragPointer {
  var location: CGPoint
  /// Where macOS left the pointer at the release or the cancel; nil while the press is held.
  var frozen: CGPoint?
}
let modDragPointer = Mutex<ModDragPointer?>(nil)

/// `system` is what macOS reports.
func mousePointerLocation(system: CGPoint) -> CGPoint {
  modDragPointer.withLock { held in
    guard let pointer = held else { return system }
    if let frozen = pointer.frozen, hypot(system.x - frozen.x, system.y - frozen.y) >= 0.5 {
      held = nil
      return system
    }
    return pointer.location
  }
}

package func mousePointerLocation() -> CGPoint? {
  (CGEvent(source: nil)?.location).map(mousePointerLocation(system:))
}
package let overviewTextInputFocused = Mutex(false)
/// A display shows a native fullscreen Space, where activating Defi would switch to the desktop.
package let nativeFullscreenSpaceShown = Mutex(false)

func hotKeyTargetIsCurrentApplication(
  _ targetPID: pid_t?, currentPID: pid_t, recordingShortcut: Bool = false
) -> Bool {
  recordingShortcut || targetPID == currentPID
}

public enum HotKeyError: Error, CustomStringConvertible, Equatable {
  case invalidAccelerator(String)
  case eventTapUnavailable
  case registrationFailed(keyCode: CGKeyCode?, status: Int32)

  public var description: String {
    switch self {
    case .invalidAccelerator(let value): "invalid accelerator: \(value)"
    case .eventTapUnavailable: "global input event tap unavailable"
    case .registrationFailed(let keyCode, let status):
      "global hotkey registration failed\(keyCode.map { " for key code \($0)" } ?? ""): OSStatus \(status)"
    }
  }
}

public struct HotKeyInvocation: Equatable, Sendable {
  public let command: String
  public let timestamp: TimeInterval
  public let sourceProcessID: Int32?

  public init(command: String, timestamp: TimeInterval, sourceProcessID: Int32? = nil) {
    self.command = command
    self.timestamp = timestamp
    self.sourceProcessID = sourceProcessID
  }
}

public enum OverviewKeyAction: Equatable, Sendable {
  case left
  case right
  case up
  case down
  case firstColumn
  case lastColumn
  case workspaceUp
  case workspaceDown
  case workspace(WorkspaceTarget)
  case monitor(Direction)
  case moveToMonitor(Direction)
  case moveUp
  case moveDown
  case select
  case cancel
  /// Escape: clears the type-to-filter query first, then closes like `cancel`.
  case escape
  case layout(Command)
  /// Command-Q: asks the selected card's app to quit.
  case quitApp
  case filter(OverviewFilterKey)
}

public enum OverviewFilterKey: Equatable, Sendable {
  case text(String)
  case set(String)
  case deleteBackward
  case deleteWord
  case next
  case previous
}

/// A key typed into the Overview filter: printable text, Delete, or Tab, without Command or
/// Control. Callers check bindings and `overviewKeyAction` first, so bound keys keep their action.
func overviewFilterKey(keyCode: CGKeyCode, modifierBits: UInt64, characters: String) -> OverviewFilterKey? {
  guard modifierBits & (CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue) == 0 else {
    return nil
  }
  let option = modifierBits & CGEventFlags.maskAlternate.rawValue != 0
  let shift = modifierBits & CGEventFlags.maskShift.rawValue != 0
  switch keyCode {
  case 51: return option ? .deleteWord : .deleteBackward
  case 48: return shift ? .previous : .next
  default: break
  }
  // Function and navigation keys print private-use characters (U+F700...U+F8FF).
  let printable = characters.unicodeScalars.allSatisfy {
    $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value)
  }
  return !characters.isEmpty && printable ? .text(characters) : nil
}

/// Overview actions from a configured binding, Command-W, or Command-Q, rather than unmodified keys that an
/// active IME must see first during composition.
func overviewBoundKeyAction(
  keyCode: CGKeyCode,
  modifierBits: UInt64,
  configuredCommand: String?,
  closeWindowKeyCodes: CloseWindowKeyCodes = CloseWindowKeyCodes()
) -> OverviewKeyAction? {
  guard configuredCommand != nil
    || (closeWindowKeyCodes.contains(keyCode) && modifierBits == hotKeyModifierBits(.maskCommand))
  else { return nil }
  return overviewKeyAction(
    keyCode: keyCode,
    modifierBits: modifierBits,
    configuredCommand: configuredCommand,
    closeWindowKeyCodes: closeWindowKeyCodes
  )
}

func overviewKeyAction(
  keyCode: CGKeyCode,
  modifierBits: UInt64,
  configuredCommand: String? = nil,
  closeWindowKeyCodes: CloseWindowKeyCodes = CloseWindowKeyCodes()
) -> OverviewKeyAction? {
  let command = configuredCommand.flatMap { try? parseCommand($0) }
  if let command {
    switch command {
    case .switchWorkspace(let id): return .workspace(.named(id.rawValue))
    case .focusWorkspace(let target):
      switch target {
      case .relative(.up): return .workspaceUp
      case .relative(.down): return .workspaceDown
      default: return .workspace(target)
      }
    case .moveWindow(.down): return .moveDown
    case .moveWindow(.up): return .moveUp
    // Letter aliases such as mod-h navigate like the arrows.
    case .focusColumn(.left), .focusColumnOrMonitor(.left): return .left
    case .focusColumn(.right), .focusColumnOrMonitor(.right): return .right
    case .focusColumn(.first): return .firstColumn
    case .focusColumn(.last): return .lastColumn
    case .focusWindow(.up), .focusWindowOrWorkspace(.up): return .up
    case .focusWindow(.down), .focusWindowOrWorkspace(.down): return .down
    case .focusMonitor(let direction): return .monitor(direction)
    case .activateWindow: return .select
    case .closeWindow(nil): return .layout(command)
    // shortcut: the overview moves the selected window alone, even for move-column-to-monitor;
    // move whole columns once overview drops can carry a column.
    case .moveColumnToMonitor(let direction), .moveWindowToMonitor(let direction):
      return .moveToMonitor(direction)
    // shortcut: the overview keeps the move inside the strip; crossing monitors there
    // needs overview drops that carry a column.
    case .moveColumnOrToMonitor(let direction): return .layout(.moveColumn(direction))
    // shortcut: the overview keeps the move inside the stack, like move-window.
    case .moveWindowOrToWorkspace(.up): return .moveUp
    case .moveWindowOrToWorkspace(.down): return .moveDown
    default:
      if command.editsSelectedLayout { return .layout(command) }
    }
  }
  let navigatesOverview: Bool
  if modifierBits == 0 {
    navigatesOverview = true
  } else {
    switch command {
    case .focusColumn, .focusColumnOrMonitor, .focusWindow, .focusWindowOrWorkspace:
      navigatesOverview = true
    default:
      navigatesOverview = false
    }
  }
  return switch keyCode {
  case 123 where navigatesOverview: .left
  case 124 where navigatesOverview: .right
  case 125 where navigatesOverview: .down
  case 126 where navigatesOverview: .up
  case 36 where modifierBits == 0: .select
  case 76 where modifierBits == 0: .select
  case 53 where modifierBits == 0: .escape
  case _ where command == .toggleOverview: .cancel
  // Both act on the selected card, not the frontmost app.
  case closeWindowKeyCodes.close where modifierBits == hotKeyModifierBits(.maskCommand): .layout(.closeWindow(nil))
  case closeWindowKeyCodes.quit where modifierBits == hotKeyModifierBits(.maskCommand): .quitApp
  default: nil
  }
}

@objc private protocol WindowServerHitTest {
  @objc(windowNumberAtPoint:belowWindowWithWindowNumber:)
  static func windowNumber(at point: CGPoint, below window: Int) -> Int
}

/// A session tap's mouse events name no window yet. AppKit isolates this query to the main actor,
/// but it only asks the WindowServer, and the tap thread cannot wait for the main one.
func modDraggableWindow(at location: CGPoint) -> WindowID? {
  let hitTest = unsafeBitCast(NSWindow.self as AnyClass, to: WindowServerHitTest.Type.self)
  let point = CGPoint(x: location.x, y: CGDisplayBounds(CGMainDisplayID()).height - location.y)
  guard let id = mouseFocusIntentWindowID(rawWindowID: Int64(hitTest.windowNumber(at: point, below: 0))),
    modDraggableWindowIDs.withLock({ $0.contains(id) }) else { return nil }
  return id
}

/// A left press Defi took from the app because the modifier was held.
public enum ModDragEvent: Equatable, Sendable {
  case pressed(WindowID, at: CGPoint, timestamp: TimeInterval)
  /// The pointer travelled past a click's jitter.
  case began
  case ended(at: CGPoint)
  case cancelled
}

public struct PointerMotionInvocation: Equatable, Sendable {
  public let windowID: WindowID?
  public let location: CGPoint
  public let timestamp: TimeInterval

  public init(
    windowID: WindowID?,
    location: CGPoint = .zero,
    timestamp: TimeInterval
  ) {
    self.windowID = windowID
    self.location = location
    self.timestamp = timestamp
  }
}

private let hotKeyModifierMask: CGEventFlags = [
  .maskCommand,
  .maskAlternate,
  .maskControl,
  .maskShift,
]

func hotKeyModifierBits(_ flags: CGEventFlags) -> UInt64 {
  flags.rawValue & hotKeyModifierMask.rawValue
}

/// Device bits of the left and right keys, which macOS reports beside the modifier itself (IOLLEvent.h).
private let modifierSideBits: [(base: String, flag: CGEventFlags, left: UInt64, right: UInt64)] = [
  ("ctrl", .maskControl, 0x1, 0x2000), ("alt", .maskAlternate, 0x20, 0x40),
  ("shift", .maskShift, 0x2, 0x4), ("cmd", .maskCommand, 0x8, 0x10),
]
private let modifierSideMask = modifierSideBits.reduce(UInt64(0)) { $0 | $1.left | $1.right }

let shiftModifierBits = CGEventFlags.maskShift.rawValue | 0x2 | 0x4

/// Modifiers with the side of each key held, unlike `hotKeyModifierBits`.
package func sidedModifierBits(_ flags: CGEventFlags) -> UInt64 {
  flags.rawValue & (hotKeyModifierMask.rawValue | modifierSideMask)
}

/// Whether exactly the wanted modifiers are held, on the side they name if any.
package func modifiersMatch(held: UInt64, wanted: UInt64) -> Bool {
  hotKeyModifierBits(CGEventFlags(rawValue: held)) == hotKeyModifierBits(CGEventFlags(rawValue: wanted))
    && held & wanted == wanted
}

/// A modifier's flags from its config name, with the device bit of the side it names.
package func modifierFlags(named name: String) -> CGEventFlags? {
  guard let (base, side) = modifierParts(name), let bits = modifierSideBits.first(where: { $0.base == base }) else { return nil }
  guard let side else { return bits.flag }
  return bits.flag.union(CGEventFlags(rawValue: side == "l" ? bits.left : bits.right))
}

/// The config names of held modifiers, each with its side when `sided` holds its base name.
package func modifierNames(_ flags: CGEventFlags, sided: Set<String>) -> [String] {
  modifierSideBits.filter { flags.contains($0.flag) }.flatMap { modifier in
    let sides = [("l", modifier.left), ("r", modifier.right)].filter { flags.rawValue & $0.1 != 0 }.map { $0.0 + modifier.base }
    return sided.contains(modifier.base) && !sides.isEmpty ? sides : [modifier.base]
  }
}

/// Finds the binding a press reaches: one that names a side wins over one for either side.
struct ModifierSides: Sendable {
  private let combinations: [UInt64]

  init(_ modifierBits: some Sequence<UInt64>) {
    combinations = Set(modifierBits.map { $0 & modifierSideMask }).subtracting([0])
      .sorted { ($1.nonzeroBitCount, $0) < ($0.nonzeroBitCount, $1) }
  }

  func boundBits(_ flags: CGEventFlags, isBound: (UInt64) -> Bool) -> UInt64 {
    let bits = hotKeyModifierBits(flags)
    return combinations.first { flags.rawValue & $0 == $0 && isBound(bits | $0) }.map { bits | $0 } ?? bits
  }
}

struct CapturedHotKeyModifierReleaseState: Equatable, Sendable {
  private(set) var heldModifierBits: UInt64 = 0

  mutating func capture(modifierBits: UInt64) {
    heldModifierBits = hotKeyModifierBits(CGEventFlags(rawValue: modifierBits))
  }

  mutating func shouldRecord(flagsChangedTo currentModifierBits: UInt64) -> Bool {
    guard heldModifierBits != 0 else { return true }
    let newlyPressed = currentModifierBits & ~heldModifierBits
    let released = heldModifierBits & ~currentModifierBits
    guard newlyPressed == 0, released != 0 else {
      heldModifierBits = 0
      return true
    }
    heldModifierBits = currentModifierBits
    return false
  }

  mutating func reset() {
    heldModifierBits = 0
  }
}

package struct Key: Hashable, Sendable {
  package let code: CGKeyCode
  package let modifierBits: UInt64

  package init(code: CGKeyCode, flags: UInt64) {
    self.code = code
    modifierBits = sidedModifierBits(CGEventFlags(rawValue: flags))
  }

  /// Carbon cannot reserve such a chord.
  var namesSide: Bool { modifierBits & modifierSideMask != 0 }

  /// This chord names a side of the same keys as `other`, which Carbon cannot tell apart.
  func namesSide(of other: Key) -> Bool {
    namesSide && code == other.code && hotKeyModifierBits(CGEventFlags(rawValue: modifierBits)) == other.modifierBits
  }

  package init(
    accelerator: String,
    aliases: [String: String]
  ) throws(HotKeyError) {
    let (modifiers, name) = try parseAccelerator(accelerator, aliases: aliases)
    guard let code = acceleratorKeyCodes[name] else {
      throw HotKeyError.invalidAccelerator(accelerator)
    }
    self.code = code
    modifierBits = modifiers.rawValue
  }
}

package func parseAccelerator(
  _ accelerator: String, aliases: [String: String]
) throws(HotKeyError) -> (modifiers: CGEventFlags, name: String) {
  guard let normalized = normalizedAccelerator(accelerator, aliases: aliases) else {
    throw HotKeyError.invalidAccelerator(accelerator)
  }
  var parts = normalized.split(separator: "-").map(String.init)
  guard let name = parts.popLast() else { throw HotKeyError.invalidAccelerator(accelerator) }
  var modifiers: CGEventFlags = []
  for part in parts {
    guard let flags = modifierFlags(named: part) else { throw HotKeyError.invalidAccelerator(accelerator) }
    modifiers.formUnion(flags)
  }
  return (modifiers, name)
}

/// Modifiers that change which character a key prints. Command is chosen by the binding, never added.
package struct KeyboardLayer: OptionSet, Hashable, Sendable {
  package let rawValue: Int
  package init(rawValue: Int) { self.rawValue = rawValue }
  static let shift = KeyboardLayer(rawValue: 1)
  static let option = KeyboardLayer(rawValue: 2)
  static let command = KeyboardLayer(rawValue: 4)
}

/// Main-block typing keys, including the two JIS-only ones. Excludes the keypad, Return, Tab and Space.
let layoutScannedKeyCodes: [UInt16] = Array(0...47).filter { $0 != 36 } + [50, 93, 94]

/// What each key prints on one layout, lowercased and without dead keys. A key that prints
/// nothing printable has no entry.
package struct KeyboardLayout: Equatable, Sendable {
  package let characters: [KeyboardLayer: [UInt16: String]]

  /// Base, Shift, Option, then Option-Shift; the lowest scanned key code within a layer.
  package func position(of character: String, command: Bool) -> (code: UInt16, layer: KeyboardLayer)? {
    for layer: KeyboardLayer in [[], .shift, .option, [.shift, .option]] {
      let layer = command ? layer.union(.command) : layer
      if let code = layoutScannedKeyCodes.first(where: { characters[layer]?[$0] == character }) {
        return (code, layer)
      }
    }
    return nil
  }

  package func baseCharacter(code: UInt16, command: Bool) -> String? {
    characters[command ? .command : []]?[code]
  }
}

package enum HotKeyInactivity: Equatable, Sendable {
  case absentFromLayout
  case held(by: String)
  /// Registered elsewhere, so Carbon refused the chord.
  case heldByAnotherApp
}

package enum PasswordFieldPause: Equatable, Sendable {
  /// Only an event tap tells left from right.
  case namesSide
  case typesText
}

private let textCharacters = CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols)

package struct HotKeyResolution {
  package var keys: [Key: (accelerator: String, command: String)] = [:]
  /// Bindings that hold no chord, by accelerator as configured.
  package var inactive: [String: HotKeyInactivity] = [:]
  package var closeWindowKeyCodes = CloseWindowKeyCodes()
  package var recentWindowsScopeKeys: [CGKeyCode: RecentWindowsAction] = [:]
}

/// Q and W as Command sees them on this layout; they close a window.
package struct CloseWindowKeyCodes: Equatable, Sendable {
  package var quit: CGKeyCode = 12
  package var close: CGKeyCode = 13

  func contains(_ code: CGKeyCode) -> Bool { code == quit || code == close }
}

/// Names that move together: when either cannot sit on its character without added modifiers,
/// both take their physical keys, so the pair never splits across the keyboard.
private let acceleratorPairs = [["leftbracket", "rightbracket"]]

func closeWindowKeyCodes(layout: KeyboardLayout?) -> CloseWindowKeyCodes {
  func code(_ character: String, physical: CGKeyCode) -> CGKeyCode {
    layout?.position(of: character, command: true).flatMap { $0.layer == .command ? $0.code : nil } ?? physical
  }
  return CloseWindowKeyCodes(quit: code("q", physical: 12), close: code("w", physical: 13))
}

/// Niri's keys for the scope of an open recent windows switcher, where this layout prints them.
func recentWindowsScopeKeys(layout: KeyboardLayout?) -> [CGKeyCode: RecentWindowsAction] {
  let keys: [(String, RecentWindowsAction)] = [
    ("a", .scopeAll), ("o", .scopeMonitor), ("w", .scopeWorkspace), ("s", .scopeNext),
  ]
  return Dictionary(keys.map { name, action in
    let printed = layout?.position(of: name, command: false).flatMap { $0.layer == [] ? $0.code : nil }
    return (printed ?? acceleratorKeyCodes[name]!, action)
  }, uniquingKeysWith: { first, _ in first })
}

/// Each binding offers chords in rank order; sorted by rank, then accelerator, the first free one wins.
/// 0 digits and arrows, always physical. 1 the character on the base layer. 2 the physical key of a
/// bracket pair that cannot sit on its characters. 3 the character on Shift or Option, with that
/// modifier added. 4 the physical key. 5 the free key that is not a letter or digit on the layout, then
/// a letter, then a digit, so a table name always holds a chord. `grave` only has its
/// physical key (6) and then a free one (7), so it moves no other default. Literal names (`é`) use ranks 1 and 3
/// only. A nil layout is physical. A character or digit claim of a binding the user wrote
/// (`userWritten`) sorts ahead of every generated claim; fallbacks never do. A written-Shift symbol
/// first tries its unshifted sibling's key, once the sibling is placed.
package func resolveHotKeys(
  _ bindings: [String: String], aliases: [String: String], layout: KeyboardLayout?,
  userWritten: Set<String> = []
) throws(HotKeyError) -> HotKeyResolution {
  struct Claim {
    let rank: Int
    let accelerator: String
    let command: String
    let modifiers: CGEventFlags
    let code: UInt16?
    var added = false
    var follows: String?
    var userFirst = false
    var order: (Int, Int, String) { (userFirst ? 0 : 1, rank, accelerator) }
  }
  let keyboardBindings = bindings.filter { normalizedMouseAccelerator($0.key, aliases: aliases) == nil }
  var parsed: [(accelerator: String, command: String, modifiers: CGEventFlags, name: String)] = []
  for (accelerator, command) in keyboardBindings {
    let (modifiers, name) = try parseAccelerator(accelerator, aliases: aliases)
    parsed.append((accelerator, command, modifiers, name))
  }
  func position(_ name: String, _ modifiers: CGEventFlags) -> (code: UInt16, layer: KeyboardLayer)? {
    layout?.position(of: acceleratorSymbolCharacters[name] ?? name, command: modifiers.contains(.maskCommand))
  }
  func sitsPlain(_ binding: (accelerator: String, command: String, modifiers: CGEventFlags, name: String)) -> Bool {
    position(binding.name, binding.modifiers).map { $0.layer.isDisjoint(with: [.shift, .option]) } ?? false
  }
  func shape(_ name: String, _ modifiers: CGEventFlags) -> String { "\(name)-\(modifiers.rawValue)" }
  var physicalPairs = Set<String>()
  for pair in acceleratorPairs {
    let members = parsed.filter { pair.contains($0.name) }
    for group in Dictionary(grouping: members, by: { $0.modifiers.rawValue }).values
    where Set(group.map(\.name)) == Set(pair) && !group.allSatisfy(sitsPlain) {
      physicalPairs.formUnion(group.map(\.accelerator))
    }
  }
  let siblings = Dictionary(parsed.map { (shape($0.name, $0.modifiers), $0.accelerator) }, uniquingKeysWith: { first, _ in first })
  var claims: [Claim] = []
  for binding in parsed {
    let (accelerator, command, modifiers, name) = binding
    let written = userWritten.contains(accelerator)
    let sibling = acceleratorSymbolCharacters[name] == nil || !modifiers.contains(.maskShift)
      ? nil : siblings[shape(name, modifiers.subtracting(.maskShift))]
    // A written chord competes for its own key instead of waiting for its sibling, unless a bracket pair moved it.
    let follows = written && !physicalPairs.contains(sibling ?? "") ? nil : sibling
    func claim(_ rank: Int, _ modifiers: CGEventFlags, _ code: UInt16?, added: Bool = false) {
      claims.append(Claim(
        rank: rank, accelerator: accelerator, command: command, modifiers: modifiers, code: code,
        added: added, follows: follows, userFirst: written && [0, 1, 3].contains(rank)))
    }
    let physical = acceleratorKeyCodes[name]
    // Digits, Tab, Space, and navigation keys never follow the layout.
    if let physical, layout == nil || Int(name) != nil || acceleratorKeyKeepsName(physical) {
      claim(0, modifiers, physical)
      continue
    }
    guard let layout else { continue }
    // A physical key, as macOS uses for its own app window shortcut, where the keyboard has it. It
    // gives way to every other shortcut.
    if name == "grave", let physical {
      if layout.baseCharacter(code: physical, command: modifiers.contains(.maskCommand)) != nil {
        claim(6, modifiers, physical)
      }
      claim(7, modifiers, nil)
      continue
    }
    let isLetter = physical != nil && acceleratorSymbolCharacters[name] == nil
    let paired = physicalPairs.contains(accelerator)
    if paired { claim(2, modifiers, physical) }
    if let hit = position(name, modifiers) {
      var added: CGEventFlags = []
      if hit.layer.contains(.shift) { added.insert(.maskShift) }
      if hit.layer.contains(.option) { added.insert(.maskAlternate) }
      if added.isEmpty {
        claim(paired ? 3 : 1, modifiers, hit.code)
      } else if !isLetter {
        claim(3, modifiers.union(added), hit.code, added: true)
      }
    }
    if let physical {
      claim(4, modifiers, physical)
      claim(5, modifiers, nil)
    }
  }
  var scanOrders: [Bool: [UInt16]] = [:]
  func scanOrder(command: Bool) -> [UInt16] {
    if let order = scanOrders[command] { return order }
    let printed = layout?.characters[command ? .command : []] ?? [:]
    func group(_ code: UInt16) -> Int {
      guard let first = printed[code]?.first else { return 3 }
      return first.isLetter ? 1 : ("0"..."9").contains(first) ? 2 : 0
    }
    let order = layoutScannedKeyCodes.sorted { (group($0), $0) < (group($1), $1) }
    scanOrders[command] = order
    return order
  }
  var result = HotKeyResolution()
  var placed: [String: (code: UInt16, added: Bool)] = [:]
  var blockers: [String: String] = [:]
  func place(_ list: [Claim]) {
    for claim in list.sorted(by: { $0.order < $1.order }) where placed[claim.accelerator] == nil {
      func key(_ code: UInt16) -> Key { Key(code: code, flags: claim.modifiers.rawValue) }
      let free = { scanOrder(command: claim.modifiers.contains(.maskCommand)).first(where: { result.keys[key($0)] == nil }) }
      guard let code = claim.code ?? free() else { continue }
      if let holder = result.keys[key(code)] {
        blockers[claim.accelerator] = holder.accelerator
      } else {
        result.keys[key(code)] = (claim.accelerator, claim.command)
        placed[claim.accelerator] = (code, claim.added)
      }
    }
  }
  place(claims.filter { $0.follows == nil && $0.rank < 6 })
  let followers = claims.filter { $0.follows != nil }
  var follows: [Claim] = []
  for claim in followers where !follows.contains(where: { $0.accelerator == claim.accelerator }) {
    guard let sibling = claim.follows.flatMap({ placed[$0] }), !sibling.added,
      let binding = parsed.first(where: { $0.accelerator == claim.accelerator })
    else { continue }
    follows.append(Claim(
      rank: 0, accelerator: claim.accelerator, command: claim.command, modifiers: binding.modifiers,
      code: sibling.code, userFirst: userWritten.contains(claim.accelerator)))
  }
  place(followers + follows)
  place(claims.filter { $0.rank >= 6 })
  for accelerator in keyboardBindings.keys where placed[accelerator] == nil {
    result.inactive[accelerator] = blockers[accelerator].map { .held(by: $0) } ?? .absentFromLayout
  }
  result.closeWindowKeyCodes = closeWindowKeyCodes(layout: layout)
  result.recentWindowsScopeKeys = recentWindowsScopeKeys(layout: layout)
  return result
}

func configuredHotKeys(
  _ config: Config, layout: KeyboardLayout? = nil
) throws(HotKeyError) -> [Key: (accelerator: String, command: String)] {
  try resolveHotKeys(
    config.keys, aliases: config.modifierAliases, layout: layout, userWritten: Set(config.keyOverrides.keys)
  ).keys
}

extension Key {
  package var modifierNames: Set<String> {
    Set(DefiMacOS.modifierNames(CGEventFlags(rawValue: modifierBits), sided: ["ctrl", "alt", "shift", "cmd"]))
  }
}

/// What labels and conflict checks need: the chord each accelerator holds on one layout, or why it holds none.
package struct ShortcutResolution {
  package let layout: KeyboardLayout?
  package let aliases: [String: String]
  package let resolution: HotKeyResolution
  private let chords: [String: Key]
  private let reasons: [String: HotKeyInactivity]

  package init(
    bindings: [String: String], aliases: [String: String], layout: KeyboardLayout?,
    userWritten: Set<String> = [], heldByAnotherApp: Set<String> = []
  ) {
    self.layout = layout
    self.aliases = aliases
    var resolution = (try? resolveHotKeys(bindings, aliases: aliases, layout: layout, userWritten: userWritten))
      ?? HotKeyResolution()
    for (key, binding) in resolution.keys where heldByAnotherApp.contains(binding.accelerator) {
      resolution.keys[key] = nil
      resolution.inactive[binding.accelerator] = .heldByAnotherApp
    }
    self.resolution = resolution
    chords = Dictionary(
      resolution.keys.compactMap { key, binding in
        normalizedAccelerator(binding.accelerator, aliases: aliases).map { ($0, key) }
      }, uniquingKeysWith: { first, _ in first })
    reasons = Dictionary(
      resolution.inactive.compactMap { accelerator, reason in
        normalizedAccelerator(accelerator, aliases: aliases).map { ($0, reason) }
      }, uniquingKeysWith: { first, _ in first })
  }

  package init(config: Config, layout: KeyboardLayout?, heldByAnotherApp: Set<String> = []) {
    self.init(
      bindings: config.keys, aliases: config.modifierAliases, layout: layout,
      userWritten: Set(config.keyOverrides.keys), heldByAnotherApp: heldByAnotherApp)
  }

  package func key(for normalizedAccelerator: String) -> Key? { chords[normalizedAccelerator] }
  package func inactivity(for normalizedAccelerator: String) -> HotKeyInactivity? { reasons[normalizedAccelerator] }

  /// Why the chord does nothing while Secure Event Input is on, as in a password field; nil when it still runs.
  /// Event taps are blind then, and macOS holds back a Carbon hot key that types text without Control or Command.
  package func passwordFieldPause(for normalizedAccelerator: String) -> PasswordFieldPause? {
    guard let key = chords[normalizedAccelerator] else { return nil }
    if key.namesSide || resolution.keys.keys.contains(where: { $0.namesSide(of: key) }) { return .namesSide }
    let flags = CGEventFlags(rawValue: key.modifierBits)
    guard flags.isDisjoint(with: [.maskControl, .maskCommand]) else { return nil }
    let typesText = layout.map { layout in
      layout.characters[flags.contains(.maskShift) ? .shift : []]?[key.code]?.unicodeScalars
        .allSatisfy(textCharacters.contains) ?? false
    } ?? layoutScannedKeyCodes.contains(key.code)
    return typesText ? .typesText : nil
  }

  /// Digits and navigation keys keep their name; any other key is named for the keycap at its resolved code.
  package func keyName(for key: Key, named name: String) -> String {
    guard let layout, Int(name) == nil, !acceleratorKeyKeepsName(acceleratorKeyCodes[name] ?? 0),
      let character = layout.baseCharacter(code: key.code, command: key.modifierBits & CGEventFlags.maskCommand.rawValue != 0)
    else { return name }
    return canonicalKeyName(character)
  }
}
