import Foundation
import Synchronization

public let acceleratorKeyCodes: [String: UInt16] = [
  "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5,
  "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
  "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
  "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
  "equal": 24, "9": 25, "7": 26, "minus": 27, "8": 28, "0": 29,
  "rightbracket": 30, "o": 31, "u": 32, "leftbracket": 33,
  "i": 34, "p": 35, "l": 37, "j": 38, "quote": 39,
  "k": 40, "semicolon": 41, "backslash": 42, "comma": 43,
  "slash": 44, "n": 45, "m": 46, "period": 47, "grave": 50,
  "return": 36, "tab": 48, "space": 49, "home": 115, "pageup": 116, "end": 119, "pagedown": 121,
  "left": 123, "right": 124, "down": 125, "up": 126,
]

/// Return, Tab, Space and the navigation keys, from Home to the arrows, keep their name on every keyboard layout.
public func acceleratorKeyKeepsName(_ code: UInt16) -> Bool { [36, 48, 49].contains(code) || code >= 115 }

/// Characters behind the punctuation names, so `[` and `leftbracket` are one binding. `grave` names a
/// physical key instead: many layouts print `` ` `` on a key that other defaults use.
public let acceleratorSymbolCharacters: [String: String] = [
  "leftbracket": "[", "rightbracket": "]", "backslash": "\\", "slash": "/", "semicolon": ";",
  "quote": "'", "minus": "-", "equal": "=", "comma": ",", "period": ".",
]

/// The table name of a punctuation character; any other character is its own name.
public func canonicalKeyName(_ character: String) -> String {
  acceleratorSymbolCharacters.first { $0.value == character }?.key ?? character
}

private let modifierNames = [
  "cmd": "cmd", "command": "cmd", "alt": "alt", "option": "alt", "ctrl": "ctrl", "control": "ctrl", "shift": "shift",
]

/// The canonical name of a modifier, and the key of the pair it names: `l` or `r` in front, as in `lalt`, or nil for either.
public func modifierParts(_ name: String) -> (base: String, side: Character?)? {
  if let base = modifierNames[name] { return (base, nil) }
  guard let side = name.first, side == "l" || side == "r", let base = modifierNames[String(name.dropFirst())] else { return nil }
  return (base, side)
}

/// Shared by default merging and native hotkey parsing so aliases collide consistently.
/// The key is a mouse button, a table name or one other character, which the keyboard layout may or may not have.
public func normalizedAccelerator(_ accelerator: String, aliases: [String: String]) -> String? {
  if let known = normalizedAccelerators.withLock({ $0[aliases]?[accelerator] }) { return known }
  let normalized = parseAccelerator(accelerator, aliases: aliases)
  normalizedAccelerators.withLock {
    // Every edited `mod` or alias adds a table, and a search field any text: start over past a few of each.
    if $0.count > 16 || $0[aliases, default: [:]].count > 1_024 { $0.removeAll() }
    $0[aliases, default: [:]][accelerator] = .some(normalized)
  }
  return normalized
}

/// Each configuration normalizes its hundred or so default shortcuts several times, always the same ones.
private let normalizedAccelerators = Mutex<[[String: String]: [String: String?]]>([:])

private func parseAccelerator(_ accelerator: String, aliases: [String: String]) -> String? {
  var parts = accelerator.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
  guard !parts.contains(where: \.isEmpty), var key = parts.popLast() else { return nil }
  key = canonicalKeyName(key.precomposedStringWithCanonicalMapping)
  let mouse = mouseButtonNumber(key) != nil
  guard !parts.isEmpty || mouse else { return nil }
  guard mouse || acceleratorKeyCodes[key] != nil || (key.count == 1 && !key.allSatisfy(\.isWhitespace)) else {
    return nil
  }
  let modifiers = parts.flatMap { part in
    (aliases[part] ?? part).lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
      modifierParts($0.trimmingCharacters(in: .whitespaces))
    }
  }
  guard modifiers.allSatisfy({ $0 != nil }) else { return nil }
  let sided = Set(modifiers.compactMap { $0?.side == nil ? nil : $0?.base })
  let names = modifiers.compactMap { $0 }.filter { $0.side != nil || !sided.contains($0.base) }
    .map { ($0.side.map(String.init) ?? "") + $0.base }
  return (Set(names).sorted() + [key]).joined(separator: "-")
}

public func normalizedMouseAccelerator(_ accelerator: String, aliases: [String: String]) -> String? {
  guard let normalized = normalizedAccelerator(accelerator, aliases: aliases),
    let key = normalized.split(separator: "-").last, mouseButtonNumber(String(key)) != nil
  else { return nil }
  return normalized
}

public func mouseButtonName(_ number: Int) -> String? {
  switch number {
  case 3: "mousemiddle"
  case 4: "mouseback"
  case 5: "mouseforward"
  case 6...32: "mouse\(number)"
  default: nil
  }
}

public func mouseButtonNumber(_ name: String) -> Int? {
  switch name {
  case "mousemiddle": return 3
  case "mouseback": return 4
  case "mouseforward": return 5
  default:
    guard name.hasPrefix("mouse"), let number = Int(name.dropFirst(5)),
      (6...32).contains(number), name == "mouse\(number)"
    else { return nil }
    return number
  }
}

func mergingKeyBindings(
  _ defaults: [String: String], overrides: [String: String], aliases: [String: String]
) -> [String: String] {
  var bindings: [String: (String, String)] = [:]
  for layer in [defaults, overrides] {
    for (accelerator, command) in layer.sorted(by: { $0.key < $1.key }) {
      // Keep malformed entries intact so validation rejects them instead of
      // letting normalization overwrite a valid default.
      bindings[normalizedAccelerator(accelerator, aliases: aliases) ?? accelerator] = (accelerator, command)
    }
  }
  return Dictionary(uniqueKeysWithValues: bindings.values)
}
