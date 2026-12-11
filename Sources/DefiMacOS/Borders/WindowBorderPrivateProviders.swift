import AppKit
import CoreFoundation
import Darwin
import DefiCore
import DefiModel
import Synchronization

func normalizedWindowBorderFrame(_ bounds: CGRect) -> Rect? {
  guard bounds.origin.x.isFinite,
    bounds.origin.y.isFinite,
    bounds.size.width.isFinite,
    bounds.size.height.isFinite,
    bounds.size.width > 0,
    bounds.size.height > 0
  else {
    return nil
  }
  return Rect(
    x: Double(bounds.origin.x),
    y: Double(bounds.origin.y),
    width: Double(bounds.size.width),
    height: Double(bounds.size.height)
  )
}

struct WindowSizeConstraints: Equatable, Sendable {
  let minimumWidth: Double?
  let maximumWidth: Double?
  let maximumHeight: Double?
  let minimumHeight: Double?
}

func normalizedWindowSizeConstraints(
  minimum: CGSize,
  maximum: CGSize
) -> WindowSizeConstraints {
  func dimension(minimum: CGFloat, maximum: CGFloat) -> (Double?, Double?) {
    let minimum = minimum.isFinite && minimum > 0 ? Double(minimum) : nil
    let maximum = maximum.isFinite && maximum > 0 && maximum < 100_000
      ? max(Double(maximum), minimum ?? 0)
      : nil
    return (minimum, maximum)
  }
  let width = dimension(minimum: minimum.width, maximum: maximum.width)
  let height = dimension(minimum: minimum.height, maximum: maximum.height)
  return WindowSizeConstraints(
    minimumWidth: width.0, maximumWidth: width.1, maximumHeight: height.1,
    minimumHeight: height.0
  )
}

func windowBorderFrameSnapshot(
  windowIDs: Set<WindowID>,
  frameProvider: (WindowID) -> Rect?
) -> [WindowID: Rect] {
  Dictionary(
    uniqueKeysWithValues: windowIDs.compactMap { windowID in
      frameProvider(windowID).map { (windowID, $0) }
    }
  )
}

// Bounds reads share a locked state across frame lanes and presentation.
// Constraint reads share another; library handles/symbols are immutable.
final class WindowServerBoundsProvider: @unchecked Sendable {
  private typealias MainConnectionIDFunc = @convention(c) () -> Int32
  private typealias GetWindowBoundsFunc =
    @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
  private typealias WindowQueryFunc =
    @convention(c) (Int32, UnsafeRawPointer?, UInt32) -> UnsafeMutableRawPointer?
  private typealias QueryCopyWindowsFunc =
    @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
  private typealias IteratorCountFunc = @convention(c) (UnsafeRawPointer?) -> Int32
  private typealias IteratorAdvanceFunc = @convention(c) (UnsafeRawPointer?) -> Bool
  private typealias IteratorWindowIDFunc = @convention(c) (UnsafeRawPointer?) -> UInt32
  private typealias IteratorConstraintsFunc =
    @convention(c) (
      UnsafeRawPointer?,
      UnsafeMutablePointer<CGSize>,
      UnsafeMutablePointer<CGSize>,
      UnsafeMutablePointer<CGSize>
    ) -> Void

  private let libraryHandle: UnsafeMutableRawPointer?
  private let mainConnectionID: MainConnectionIDFunc?
  private let getWindowBounds: GetWindowBoundsFunc?
  private let windowQuery: WindowQueryFunc?
  private let queryCopyWindows: QueryCopyWindowsFunc?
  private let iteratorCount: IteratorCountFunc?
  private let iteratorAdvance: IteratorAdvanceFunc?
  private let iteratorWindowID: IteratorWindowIDFunc?
  private let iteratorConstraints: IteratorConstraintsFunc?
  private struct BoundsState {
    var successfulLookupCount = 0
    var failureCount = 0
    var disabled = false
    var probeSucceeded = false
  }
  private let boundsState = Mutex(BoundsState())
  private let boundsReader: (@Sendable (UInt32) -> CGRect?)?
  private let windowExists: @Sendable (UInt32) -> Bool
  var successfulLookupCount: Int { boundsState.withLock { $0.successfulLookupCount } }
  var failureCount: Int { boundsState.withLock { $0.failureCount } }
  private struct ConstraintState {
    var successfulLookupCount = 0
    var fallbackCount = 0
    var probeSucceeded = false
    var disabled = false
  }
  // Snapshot passes read constraints per window off the main thread.
  private let constraintState = Mutex(ConstraintState())
  var successfulConstraintLookupCount: Int { constraintState.withLock { $0.successfulLookupCount } }
  var constraintFallbackCount: Int { constraintState.withLock { $0.fallbackCount } }
  var constraintProbeSettled: Bool { constraintState.withLock { $0.probeSucceeded || $0.disabled } }

  @MainActor
  func probe(ownedWindowID: WindowID) {
    guard let rawWindowID = UInt32(exactly: ownedWindowID.rawValue) else {
      boundsState.withLock { $0.disabled = true; $0.failureCount += 1 }
      constraintState.withLock { $0.disabled = true; $0.fallbackCount += 1 }
      return
    }
    boundsState.withLock { state in
      guard !state.probeSucceeded, !state.disabled else { return }
      let bounds = readBounds(rawWindowID)
      // AppKit allocates IDs before committing an owned panel's geometry.
      // An empty surface is not evidence that the optional API is unavailable.
      if let bounds, bounds.width == 0 || bounds.height == 0 { return }
      if let bounds,
        normalizedWindowBorderFrame(bounds) != nil
      {
        state.probeSucceeded = true
      } else {
        state.disabled = true
        state.failureCount += 1
      }
    }
    guard !constraintProbeSettled else { return }
    let probed = rawConstraints(for: rawWindowID) != nil
    constraintState.withLock { state in
      guard !state.probeSucceeded, !state.disabled else { return }
      if probed {
        state.probeSucceeded = true
      } else {
        state.disabled = true
        state.fallbackCount += 1
      }
    }
  }

  init(
    boundsReader: (@Sendable (UInt32) -> CGRect?)? = nil,
    windowExists: @escaping @Sendable (UInt32) -> Bool = publicWindowExists
  ) {
    self.boundsReader = boundsReader
    self.windowExists = windowExists
    let handle = dlopen(
      "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
      RTLD_LAZY | RTLD_LOCAL
    )
    libraryHandle = handle

    func resolve<T>(_ symbol: String, as _: T.Type) -> T? {
      guard let handle, let pointer = dlsym(handle, symbol) else { return nil }
      return unsafeBitCast(pointer, to: T.self)
    }

    mainConnectionID = resolve("SLSMainConnectionID", as: MainConnectionIDFunc.self)
    getWindowBounds = resolve("SLSGetWindowBounds", as: GetWindowBoundsFunc.self)
    windowQuery = resolve("SLSWindowQueryWindows", as: WindowQueryFunc.self)
    queryCopyWindows = resolve(
      "SLSWindowQueryResultCopyWindows",
      as: QueryCopyWindowsFunc.self
    )
    iteratorCount = resolve("SLSWindowIteratorGetCount", as: IteratorCountFunc.self)
    iteratorAdvance = resolve(
      "SLSWindowIteratorAdvance",
      as: IteratorAdvanceFunc.self
    )
    iteratorWindowID = resolve(
      "SLSWindowIteratorGetWindowID",
      as: IteratorWindowIDFunc.self
    )
    iteratorConstraints = resolve(
      "SLSWindowIteratorGetConstraints",
      as: IteratorConstraintsFunc.self
    )
  }

  deinit {
    if let libraryHandle {
      dlclose(libraryHandle)
    }
  }

  func frame(for windowID: WindowID) -> Rect? {
    boundsState.withLock { state in
      guard !state.disabled, state.probeSucceeded else { return nil }
      guard let rawWindowID = UInt32(exactly: windowID.rawValue) else { return nil }
      guard let bounds = readBounds(rawWindowID),
        let frame = normalizedWindowBorderFrame(bounds)
      else {
        // A window that closed between its event and this read is not a backend failure.
        guard windowExists(rawWindowID) else { return nil }
        state.disabled = true
        state.failureCount += 1
        return nil
      }
      state.successfulLookupCount += 1
      return frame
    }
  }

  private func readBounds(_ windowID: UInt32) -> CGRect? {
    if let boundsReader { return boundsReader(windowID) }
    guard let mainConnectionID, let getWindowBounds else { return nil }
    var bounds = CGRect.zero
    return getWindowBounds(mainConnectionID(), windowID, &bounds) == 0 ? bounds : nil
  }

  func sizeConstraints(for windowID: WindowID) -> WindowSizeConstraints? {
    guard constraintsAreAvailable else {
      constraintState.withLock { $0.fallbackCount += 1 }
      return nil
    }
    guard let rawWindowID = UInt32(exactly: windowID.rawValue),
      let (minimum, maximum, _) = rawConstraints(for: rawWindowID)
    else {
      // A window that closed between its event and this read is not a backend failure.
      let disables = UInt32(exactly: windowID.rawValue).map(windowExists) ?? false
      constraintState.withLock { state in
        if disables { state.disabled = true }
        state.fallbackCount += 1
      }
      return nil
    }
    let constraints = normalizedWindowSizeConstraints(
      minimum: minimum,
      maximum: maximum
    )
    constraintState.withLock { $0.successfulLookupCount += 1 }
    return constraints
  }

  private func rawConstraints(
    for rawWindowID: UInt32
  ) -> (CGSize, CGSize, CGSize)? {
    guard let mainConnectionID,
      let windowQuery,
      let queryCopyWindows,
      let iteratorCount,
      let iteratorAdvance,
      let iteratorWindowID,
      let iteratorConstraints
    else { return nil }
    let windowIDs = NSArray(object: NSNumber(value: rawWindowID))
    let query = windowQuery(
      mainConnectionID(),
      Unmanaged.passUnretained(windowIDs).toOpaque(),
      0
    )
    guard let query else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(query).release() }
    guard let iterator = queryCopyWindows(query) else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(iterator).release() }
    guard iteratorCount(iterator) > 0,
      iteratorAdvance(iterator),
      iteratorWindowID(iterator) == rawWindowID
    else { return nil }
    var minimum = CGSize.zero
    var maximum = CGSize.zero
    var current = CGSize.zero
    iteratorConstraints(iterator, &minimum, &maximum, &current)
    return (minimum, maximum, current)
  }

  var isAvailable: Bool {
    boundsState.withLock { !$0.disabled && $0.probeSucceeded }
  }

  var constraintsAreAvailable: Bool {
    constraintState.withLock { !$0.disabled && $0.probeSucceeded }
  }
}

final class WindowCornerRadiusProvider {
  private typealias MainConnectionIDFunc = @convention(c) () -> Int32
  private typealias WindowQueryFunc =
    @convention(c) (Int32, UnsafeRawPointer?, UInt32) -> UnsafeMutableRawPointer?
  private typealias QueryCopyWindowsFunc =
    @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
  private typealias IteratorCountFunc = @convention(c) (UnsafeRawPointer?) -> Int32
  private typealias IteratorAdvanceFunc = @convention(c) (UnsafeRawPointer?) -> Bool
  private typealias IteratorCornerRadiiFunc =
    @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?

  private let libraryHandle: UnsafeMutableRawPointer?
  private let mainConnectionID: MainConnectionIDFunc?
  private let windowQuery: WindowQueryFunc?
  private let queryCopyWindows: QueryCopyWindowsFunc?
  private let iteratorCount: IteratorCountFunc?
  private let iteratorAdvance: IteratorAdvanceFunc?
  private let iteratorCornerRadii: IteratorCornerRadiiFunc?
  private var cache: [WindowID: (radius: Double, retainedAt: TimeInterval)] = [:]

  init() {
    let handle = dlopen(
      "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
      RTLD_LAZY | RTLD_LOCAL
    )
    libraryHandle = handle

    func resolve<T>(_ symbol: String, as _: T.Type) -> T? {
      guard let handle, let pointer = dlsym(handle, symbol) else { return nil }
      return unsafeBitCast(pointer, to: T.self)
    }

    mainConnectionID = resolve("SLSMainConnectionID", as: MainConnectionIDFunc.self)
    windowQuery = resolve("SLSWindowQueryWindows", as: WindowQueryFunc.self)
    queryCopyWindows = resolve(
      "SLSWindowQueryResultCopyWindows",
      as: QueryCopyWindowsFunc.self
    )
    iteratorCount = resolve("SLSWindowIteratorGetCount", as: IteratorCountFunc.self)
    iteratorAdvance = resolve(
      "SLSWindowIteratorAdvance",
      as: IteratorAdvanceFunc.self
    )
    iteratorCornerRadii = resolve(
      "SLSWindowIteratorGetCornerRadii",
      as: IteratorCornerRadiiFunc.self
    )
  }

  deinit {
    if let libraryHandle {
      dlclose(libraryHandle)
    }
  }

  /// Windows of another workspace come back: their radius outlives tracking for a while.
  func retain(windowIDs: Set<WindowID>) {
    let now = ProcessInfo.processInfo.systemUptime
    cache = cache.filter { windowIDs.contains($0.key) || now - $0.value.retainedAt < 120 }
    for windowID in windowIDs { cache[windowID]?.retainedAt = now }
  }

  func radius(for windowID: WindowID) -> Double {
    if let cached = cache[windowID] { return cached.radius }
    let radius = resolvedWindowBorderRadius(
      nativeRadius: readRadius(for: windowID)
    )
    cache[windowID] = (radius, ProcessInfo.processInfo.systemUptime)
    return radius
  }

  private func readRadius(for windowID: WindowID) -> Double? {
    guard let rawWindowID = UInt32(exactly: windowID.rawValue),
      let mainConnectionID,
      let windowQuery,
      let queryCopyWindows,
      let iteratorCount,
      let iteratorAdvance,
      let iteratorCornerRadii
    else {
      return nil
    }
    let windowIDs = NSArray(object: NSNumber(value: rawWindowID))
    let windowIDsPointer = Unmanaged.passUnretained(windowIDs).toOpaque()
    guard let query = windowQuery(mainConnectionID(), windowIDsPointer, 0) else {
      return nil
    }
    defer { Unmanaged<AnyObject>.fromOpaque(query).release() }
    guard let iterator = queryCopyWindows(query) else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(iterator).release() }
    guard iteratorCount(iterator) > 0, iteratorAdvance(iterator) else { return nil }
    guard let radii = iteratorCornerRadii(iterator) else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(radii).release() }
    let values = Unmanaged<CFArray>.fromOpaque(radii).takeUnretainedValue()
    guard CFArrayGetCount(values) > 0,
      let rawValue = CFArrayGetValueAtIndex(values, 0)
    else {
      return nil
    }
    let value = Unmanaged<NSNumber>.fromOpaque(
      UnsafeMutableRawPointer(mutating: rawValue)
    ).takeUnretainedValue().doubleValue
    return value > 0 && value.isFinite ? value : nil
  }
}

@Sendable
func publicWindowExists(_ windowID: UInt32) -> Bool {
  !ribbonProxyWindowDescriptions([windowID]).isEmpty
}
