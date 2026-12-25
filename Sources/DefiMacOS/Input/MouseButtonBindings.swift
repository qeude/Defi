import ApplicationServices
import DefiConfig

struct MouseButtonKey: Hashable, Sendable {
  let buttonNumber: Int
  let modifierBits: UInt64

  init(buttonNumber: Int, flags: UInt64) {
    self.buttonNumber = buttonNumber
    modifierBits = sidedModifierBits(CGEventFlags(rawValue: flags))
  }

  init?(accelerator: String, aliases: [String: String]) {
    guard let (name, bits) = pointerBinding(accelerator, aliases: aliases), let number = mouseButtonNumber(name)
    else { return nil }
    buttonNumber = number - 1
    modifierBits = bits
  }
}

/// The key and modifiers of a mouse button or swipe binding.
func pointerBinding(_ accelerator: String, aliases: [String: String]) -> (key: String, modifierBits: UInt64)? {
  guard let normalized = normalizedPointerAccelerator(accelerator, aliases: aliases) else { return nil }
  let parts = normalized.split(separator: "-").map(String.init)
  guard parts.count > 1 else { return (normalized, 0) }
  return (try? Key(accelerator: (parts.dropLast() + ["a"]).joined(separator: "-"), aliases: [:]))
    .map { (parts[parts.count - 1], $0.modifierBits) }
}
