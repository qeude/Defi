import ApplicationServices
import DefiConfig

struct MouseButtonKey: Hashable, Sendable {
  let buttonNumber: Int
  let modifierBits: UInt64

  init(buttonNumber: Int, flags: UInt64) {
    self.buttonNumber = buttonNumber
    modifierBits = hotKeyModifierBits(CGEventFlags(rawValue: flags))
  }

  init?(accelerator: String, aliases: [String: String]) {
    guard let normalized = normalizedMouseAccelerator(accelerator, aliases: aliases) else { return nil }
    let parts = normalized.split(separator: "-").map(String.init)
    guard let last = parts.last, let number = mouseButtonNumber(last) else { return nil }
    buttonNumber = number - 1
    if parts.count == 1 {
      modifierBits = 0
    } else {
      guard let key = try? Key(accelerator: (parts.dropLast() + ["a"]).joined(separator: "-"), aliases: [:])
      else { return nil }
      modifierBits = key.modifierBits
    }
  }
}
