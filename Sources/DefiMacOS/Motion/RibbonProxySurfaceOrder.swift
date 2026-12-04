import CoreGraphics
import Darwin

/// Orders Defi's own overlay in and out from the navigation thread, which must not wait
/// for the main thread that AppKit ordering needs. Ordered at rest, the overlay made
/// WindowServer route every pointer move to Defi. Without the symbols it stays ordered.
enum RibbonProxySurfaceOrder {
  private typealias MainConnectionIDFunc = @convention(c) () -> Int32
  private typealias OrderWindowFunc = @convention(c) (Int32, UInt32, Int32, UInt32) -> Int32

  private static let functions: (connection: MainConnectionIDFunc, order: OrderWindowFunc)? = {
    guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
      RTLD_LAZY | RTLD_LOCAL),
      let connection = dlsym(handle, "SLSMainConnectionID"),
      let order = dlsym(handle, "SLSOrderWindow")
    else { return nil }
    return (unsafeBitCast(connection, to: MainConnectionIDFunc.self),
      unsafeBitCast(order, to: OrderWindowFunc.self))
  }()

  /// Orders the window above its level's windows, or out; false when it could not.
  static func order(_ windowID: CGWindowID, in shown: Bool) -> Bool {
    guard windowID != 0, let functions else { return false }
    return functions.order(functions.connection(), windowID, shown ? 1 : 0, 0) == 0
  }
}
