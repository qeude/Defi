import CoreGraphics
import Foundation
import IOKit

/// The fingers a gesture event carries, read from the event itself.
///
/// AppKit gives a gesture's touches only for a trackpad in its own list, and waking the Mac can drop the
/// trackpad from it: every swipe is then empty until the process restarts. The event keeps its fingers.
struct TrackpadContacts {
  /// The touching fingers, none once they lifted, positioned as `NSTouch.normalizedPosition`.
  let touching: [(id: Int, position: CGPoint)]
  /// The registry entry of the trackpad.
  let device: UInt64

  private typealias CopyHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
  private typealias Children = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
  private typealias EventType = @convention(c) (CFTypeRef) -> UInt32
  private typealias IntegerValue = @convention(c) (CFTypeRef, UInt32) -> Int
  private typealias FloatValue = @convention(c) (CFTypeRef, UInt32) -> Double
  private struct Symbols {
    let copyHIDEvent: CopyHIDEvent, children: Children, type: EventType, integer: IntegerValue, float: FloatValue
  }
  private static let symbols: Symbols? = {
    guard let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else { return nil }
    func load<T>(_ name: String, as _: T.Type = T.self) -> T? {
      dlsym(ioKit, name).map { unsafeBitCast($0, to: T.self) }
    }
    guard let copyHIDEvent: CopyHIDEvent = SkyLight.symbol("SLEventCopyIOHIDEvent", "CGEventCopyIOHIDEvent"),
      let children: Children = load("IOHIDEventGetChildren"), let type: EventType = load("IOHIDEventGetType"),
      let integer: IntegerValue = load("IOHIDEventGetIntegerValue"),
      let float: FloatValue = load("IOHIDEventGetFloatValue")
    else { return nil }
    return Symbols(copyHIDEvent: copyHIDEvent, children: children, type: type, integer: integer, float: float)
  }()

  // From IOHIDFamily's IOHIDEventTypes.h and IOHIDEventFieldDefs.h.
  private static let digitizer: UInt32 = 11
  private enum Field {
    static let x: UInt32 = digitizer << 16, y = x | 1, index = x | 5, eventMask = x | 7, touch = x | 9, collection = x | 22
  }
  private static let restingMask = 1 << 9
  private static let deviceField = CGEventField(rawValue: 87)!

  /// Nil when macOS no longer lets the event be read, or it is about no finger: AppKit then says.
  init?(_ event: CGEvent) {
    guard let symbols = Self.symbols, let root = symbols.copyHIDEvent(event)?.takeRetainedValue(),
      symbols.type(root) == Self.digitizer,
      let children = symbols.children(root)?.takeUnretainedValue() as? [CFTypeRef]
    else { return nil }
    let fingers = children.filter {
      symbols.type($0) == Self.digitizer && symbols.integer($0, Field.collection) == 0
    }
    guard !fingers.isEmpty else { return nil }
    let device = UInt64(bitPattern: event.getIntegerValueField(Self.deviceField))
    self.device = device
    // Like AppKit, leave out a thumb or palm macOS already marks as resting.
    touching = fingers.filter {
      symbols.integer($0, Field.touch) != 0 && symbols.integer($0, Field.eventMask) & Self.restingMask == 0
    }.map {
      (Int(truncatingIfNeeded: device << 8) | symbols.integer($0, Field.index),
        CGPoint(x: symbols.float($0, Field.x), y: 1 - symbols.float($0, Field.y)))
    }
  }

  /// A trackpad's height over its width, in the whole millimeters `NSTouch.deviceSize` counts.
  static func aspect(ofDevice registryID: UInt64) -> Double? {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    func millimeters(_ key: String) -> Int? {
      (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int)
        .map { $0 / 100 }
    }
    guard let width = millimeters("Sensor Surface Width"), let height = millimeters("Sensor Surface Height"),
      width > 0, height > 0 else { return nil }
    return Double(height) / Double(width)
  }
}
