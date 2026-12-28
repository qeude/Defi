import DefiModel
import Foundation

/// The Dock's own preferences, observed so that the event tap never waits for cfprefsd and a
/// change from System Settings, the Dock's menu, or its shortcut counts at once.
final class DockSettings: NSObject, @unchecked Sendable {
  private static let keys = ["autohide", "orientation"]
  private let defaults: UserDefaults?
  private let lock = NSLock()
  private var edge: Direction?

  init(domain: String = "com.apple.dock") {
    defaults = UserDefaults(suiteName: domain)
    super.init()
    for key in Self.keys { defaults?.addObserver(self, forKeyPath: key, options: .initial, context: nil) }
  }

  deinit {
    for key in Self.keys { defaults?.removeObserver(self, forKeyPath: key) }
  }

  /// The screen edge the Dock slides out of, or nil while it is always visible.
  var hiddenEdge: Direction? { lock.withLock { edge } }

  override func observeValue(
    forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
    context: UnsafeMutableRawPointer?
  ) {
    guard let defaults else { return }
    let side: Direction = switch defaults.string(forKey: "orientation") {
    case "left": .left
    case "right": .right
    default: .down
    }
    let edge = defaults.bool(forKey: "autohide") ? side : nil
    lock.withLock { self.edge = edge }
  }
}
