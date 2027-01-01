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

enum SkyLight {
  typealias MainConnectionIDFunc = @convention(c) () -> Int32
  private typealias WindowQueryFunc =
    @convention(c) (Int32, UnsafeRawPointer?, UInt32) -> UnsafeMutableRawPointer?
  private typealias QueryCopyWindowsFunc =
    @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
  private typealias IteratorCountFunc = @convention(c) (UnsafeRawPointer?) -> Int32
  private typealias IteratorAdvanceFunc = @convention(c) (UnsafeRawPointer?) -> Bool

  nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? = dlopen(
    "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
    RTLD_LAZY | RTLD_LOCAL
  )

  static func symbol<T>(_ names: String..., as _: T.Type = T.self) -> T? {
    guard let handle, let pointer = names.lazy.compactMap({ dlsym(handle, $0) }).first else { return nil }
    return unsafeBitCast(pointer, to: T.self)
  }

  static let mainConnectionID: MainConnectionIDFunc? = symbol("SLSMainConnectionID", "CGSMainConnectionID")
  private static let windowQuery: WindowQueryFunc? = symbol("SLSWindowQueryWindows")
  private static let queryCopyWindows: QueryCopyWindowsFunc? = symbol("SLSWindowQueryResultCopyWindows")
  private static let iteratorCount: IteratorCountFunc? = symbol("SLSWindowIteratorGetCount")
  private static let iteratorAdvance: IteratorAdvanceFunc? = symbol("SLSWindowIteratorAdvance")

  static func withWindowIterator<T>(for rawWindowID: UInt32, _ body: (UnsafeRawPointer) -> T?) -> T? {
    guard let mainConnectionID, let windowQuery, let queryCopyWindows,
      let iteratorCount, let iteratorAdvance
    else { return nil }
    let windowIDs = NSArray(object: NSNumber(value: rawWindowID))
    guard let query = windowQuery(mainConnectionID(), Unmanaged.passUnretained(windowIDs).toOpaque(), 0)
    else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(query).release() }
    guard let iterator = queryCopyWindows(query) else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(iterator).release() }
    guard iteratorCount(iterator) > 0, iteratorAdvance(iterator) else { return nil }
    return body(iterator)
  }

  private typealias IteratorTagsFunc = @convention(c) (UnsafeRawPointer?) -> UInt64
  private static let iteratorTags: IteratorTagsFunc? = symbol("SLSWindowIteratorGetTags")
  private typealias NotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?) -> Void
  private typealias RegisterNotifyFunc = @convention(c) (NotifyProc, UInt32, UnsafeMutableRawPointer?) -> Int32
  private static let registerNotify: RegisterNotifyFunc? = symbol("SLSRegisterNotifyProc", "CGSRegisterNotifyProc")
  @MainActor private static var minimizeAnimationHandler: (@MainActor () -> Void)?
  @MainActor private static var shownWindowHandler: (@MainActor (CGWindowID) -> Void)?

  /// Accessibility reports a minimized window once its animation ends, 0.5 s late. WindowServer
  /// posts this event as the animation starts.
  @MainActor static func observeMinimizeAnimations(_ handler: @escaping @MainActor () -> Void) {
    let registers = minimizeAnimationHandler == nil
    minimizeAnimationHandler = handler
    guard registers, iteratorTags != nil, let registerNotify else { return }
    let windowAnimationStarted: UInt32 = 1327
    _ = registerNotify({ _, _, _, _ in
      DispatchQueue.main.async { SkyLight.minimizeAnimationHandler?() }
    }, windowAnimationStarted, nil)
  }

  /// WindowServer posts this event as it shows a window on a Space, before its app's
  /// Accessibility notification, which the first window of an app just launched has none of.
  @MainActor static func observeShownWindows(_ handler: @escaping @MainActor (CGWindowID) -> Void) {
    let registers = shownWindowHandler == nil
    shownWindowHandler = handler
    guard registers, let registerNotify else { return }
    let windowAddedToSpace: UInt32 = 1325
    _ = registerNotify({ _, data, length, _ in
      // The Space's ID, then the window's number.
      guard let data, length >= 12 else { return }
      let number = data.loadUnaligned(fromByteOffset: 8, as: CGWindowID.self)
      DispatchQueue.main.async { SkyLight.shownWindowHandler?(number) }
    }, windowAddedToSpace, nil)
  }

  private typealias RequestNotificationsFunc = @convention(c) (Int32, UnsafePointer<UInt32>, Int32) -> Int32
  private static let requestNotifications: RequestNotificationsFunc? = symbol("SLSRequestNotificationsForWindows")
  /// Each caller's windows: a request replaces the one before it for the whole process.
  @MainActor private static var requestedWindowIDs: [EventSubscriber: Set<CGWindowID>] = [:]
  enum EventSubscriber { case parkingCover, borders, motion }
  static var reportsStacking: Bool { requestNotifications != nil && registerNotify != nil }
  @MainActor private static var stackingHandler: (@MainActor (CGWindowID, _ reordered: Bool) -> Void)?

  /// WindowServer tells within milliseconds that a window moved or changed place in the stack, by whatever
  /// app raised it; Accessibility says nothing of the second. Only for the windows last asked for.
  @MainActor static func observeStacking(_ handler: @escaping @MainActor (CGWindowID, _ reordered: Bool) -> Void) {
    let registers = stackingHandler == nil
    stackingHandler = handler
    guard registers, requestNotifications != nil, let registerNotify else { return }
    let windowMoved: UInt32 = 806, windowReordered: UInt32 = 808
    let windowResized: UInt32 = 807
    for event in [windowMoved, windowResized, windowReordered] {
      _ = registerNotify({ event, data, length, _ in
        guard let data, length >= 4 else { return }
        let number = data.loadUnaligned(as: CGWindowID.self)
        // Posted on the main run loop: a hop would cost a frame.
        MainActor.assumeIsolated { SkyLight.stackingHandler?(number, event == 808) }
      }, event, nil)
    }
  }

  @MainActor static func requestEvents(for windowIDs: Set<CGWindowID>, subscriber: EventSubscriber) {
    guard let mainConnectionID, let requestNotifications else { return }
    let before = requestedWindowIDs.values.reduce(into: Set()) { $0.formUnion($1) }
    requestedWindowIDs[subscriber] = windowIDs
    let all = requestedWindowIDs.values.reduce(into: Set()) { $0.formUnion($1) }
    guard all != before, !all.isEmpty else { return }
    _ = requestNotifications(mainConnectionID(), Array(all), Int32(all.count))
  }

  @MainActor private static var visibilityHandler: (@MainActor (CGWindowID, _ shown: Bool) -> Void)?

  /// WindowServer tells at once that a window left the screen; Accessibility tells when the app
  /// does, which one that is quitting does late. Destruction is posted for every window, the rest
  /// only for the windows asked for.
  @MainActor static func observeVisibility(_ handler: @escaping @MainActor (CGWindowID, _ shown: Bool) -> Void) {
    let registers = visibilityHandler == nil
    visibilityHandler = handler
    guard registers, iteratorAttributes != nil, let registerNotify else { return }
    let windowShown: UInt32 = 815, windowHidden: UInt32 = 816, windowRemovedFromSpace: UInt32 = 1326
    for event in [windowShown, windowHidden, windowRemovedFromSpace] {
      _ = registerNotify({ event, data, length, _ in
        // Removed from a Space: the Space's ID, then the window's number.
        let offset = event == 1326 ? 8 : 0
        guard let data, length >= offset + 4 else { return }
        let number = data.loadUnaligned(fromByteOffset: offset, as: CGWindowID.self)
        // Posted on the main run loop: a hop would cost a frame.
        MainActor.assumeIsolated { SkyLight.visibilityHandler?(number, event == 815) }
      }, event, nil)
    }
  }

  private static let iteratorAttributes: IteratorTagsFunc? = symbol("SLSWindowIteratorGetAttributes")

  /// Closed or ordered out. A window on a Space that is not showing is neither.
  static func isOrderedOut(_ windowID: WindowID) -> Bool {
    guard let rawWindowID = UInt32(exactly: windowID.rawValue), let iteratorAttributes else { return false }
    // No answer: the window is destroyed, or the query itself is unavailable.
    return withWindowIterator(for: rawWindowID) { iteratorAttributes($0) & 2 == 0 } ?? !publicWindowExists(rawWindowID)
  }

  static func isMinimized(_ windowID: WindowID) -> Bool {
    guard let rawWindowID = UInt32(exactly: windowID.rawValue), let iteratorTags else { return false }
    return withWindowIterator(for: rawWindowID) { iteratorTags($0) & (1 << 60) != 0 } ?? false
  }

  private typealias IteratorIDFunc = @convention(c) (UnsafeRawPointer?) -> UInt32
  private static let iteratorWindowID: IteratorIDFunc? = symbol("SLSWindowIteratorGetWindowID")
  private static let iteratorParentID: IteratorIDFunc? = symbol("SLSWindowIteratorGetParentID")

  static func windowTraits(_ rawWindowID: UInt32) -> (tags: UInt64, parentID: UInt32)? {
    guard let iteratorTags, let iteratorParentID else { return nil }
    return withWindowIterator(for: rawWindowID) { (iteratorTags($0), iteratorParentID($0)) }
  }

  /// Each window's parent, for those that have one: sheets and child windows, which macOS
  /// moves with their parent. Empty when the symbols are missing.
  static func parentIDs(of rawWindowIDs: [UInt32]) -> [UInt32: UInt32] {
    guard !rawWindowIDs.isEmpty, let mainConnectionID, let windowQuery, let queryCopyWindows,
      let iteratorAdvance, let iteratorWindowID, let iteratorParentID
    else { return [:] }
    let windowIDs = rawWindowIDs.map { NSNumber(value: $0) } as NSArray
    guard let query = windowQuery(mainConnectionID(), Unmanaged.passUnretained(windowIDs).toOpaque(), 0)
    else { return [:] }
    defer { Unmanaged<AnyObject>.fromOpaque(query).release() }
    guard let iterator = queryCopyWindows(query) else { return [:] }
    defer { Unmanaged<AnyObject>.fromOpaque(iterator).release() }
    var parents: [UInt32: UInt32] = [:]
    while iteratorAdvance(iterator) {
      let parent = iteratorParentID(iterator)
      if parent != 0 { parents[iteratorWindowID(iterator)] = parent }
    }
    return parents
  }

  private typealias IteratorIntFunc = @convention(c) (UnsafeRawPointer?) -> Int32
  private static let iteratorLevel: IteratorIntFunc? = symbol("SLSWindowIteratorGetLevel")
  private static let iteratorProcessID: IteratorIntFunc? = symbol("SLSWindowIteratorGetPID")
  private static let iteratorAlpha: (@convention(c) (UnsafeRawPointer?) -> Float)? = symbol("SLSWindowIteratorGetAlpha")
  private static let iteratorBounds: (@convention(c) (UnsafeRawPointer?) -> CGRect)? = symbol("SLSWindowIteratorGetBounds")

  /// These windows in the order given, as the public list describes them, for a third of its processor time:
  /// that one sends every property as a dictionary. The windows of WindowServer itself have no process here.
  static func windows(_ rawWindowIDs: [UInt32]) -> [ScreenWindow]? {
    guard !rawWindowIDs.isEmpty, let mainConnectionID, let windowQuery, let queryCopyWindows, let iteratorAdvance,
      let iteratorWindowID, let iteratorLevel, let iteratorProcessID, let iteratorAlpha, let iteratorBounds
    else { return nil }
    let windowIDs = rawWindowIDs.map { NSNumber(value: $0) } as NSArray
    guard let query = windowQuery(mainConnectionID(), Unmanaged.passUnretained(windowIDs).toOpaque(), 0)
    else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(query).release() }
    guard let iterator = queryCopyWindows(query) else { return nil }
    defer { Unmanaged<AnyObject>.fromOpaque(iterator).release() }
    var windows: [ScreenWindow] = []
    windows.reserveCapacity(rawWindowIDs.count)
    while iteratorAdvance(iterator) {
      windows.append(ScreenWindow(id: iteratorWindowID(iterator), processID: iteratorProcessID(iterator),
        layer: Int(iteratorLevel(iterator)), alpha: Double(iteratorAlpha(iterator)), bounds: iteratorBounds(iterator)))
    }
    return windows
  }
}

// Bounds reads share a locked state across frame lanes and presentation.
// Constraint reads share another; library handles/symbols are immutable.
final class WindowServerBoundsProvider: @unchecked Sendable {
  private typealias GetWindowBoundsFunc =
    @convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32
  private typealias IteratorWindowIDFunc = @convention(c) (UnsafeRawPointer?) -> UInt32
  private typealias IteratorConstraintsFunc =
    @convention(c) (
      UnsafeRawPointer?,
      UnsafeMutablePointer<CGSize>,
      UnsafeMutablePointer<CGSize>,
      UnsafeMutablePointer<CGSize>
    ) -> Void

  private let getWindowBounds: GetWindowBoundsFunc? = SkyLight.symbol("SLSGetWindowBounds")
  private let iteratorWindowID: IteratorWindowIDFunc? = SkyLight.symbol("SLSWindowIteratorGetWindowID")
  private let iteratorConstraints: IteratorConstraintsFunc? = SkyLight.symbol("SLSWindowIteratorGetConstraints")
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
      if let bounds, normalizedWindowBorderFrame(bounds) != nil {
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
    guard let mainConnectionID = SkyLight.mainConnectionID, let getWindowBounds else { return nil }
    var bounds = CGRect.zero
    return getWindowBounds(mainConnectionID(), windowID, &bounds) == 0 ? bounds : nil
  }

  func sizeConstraints(for windowID: WindowID) -> WindowSizeConstraints? {
    guard constraintsAreAvailable else {
      constraintState.withLock { $0.fallbackCount += 1 }
      return nil
    }
    guard let rawWindowID = UInt32(exactly: windowID.rawValue),
      let (minimum, maximum) = rawConstraints(for: rawWindowID)
    else {
      // A window that closed between its event and this read is not a backend failure.
      let disables = UInt32(exactly: windowID.rawValue).map(windowExists) ?? false
      constraintState.withLock { state in
        if disables { state.disabled = true }
        state.fallbackCount += 1
      }
      return nil
    }
    let constraints = normalizedWindowSizeConstraints(minimum: minimum, maximum: maximum)
    constraintState.withLock { $0.successfulLookupCount += 1 }
    return constraints
  }

  private func rawConstraints(for rawWindowID: UInt32) -> (CGSize, CGSize)? {
    guard let iteratorWindowID, let iteratorConstraints else { return nil }
    return SkyLight.withWindowIterator(for: rawWindowID) { iterator in
      guard iteratorWindowID(iterator) == rawWindowID else { return nil }
      var minimum = CGSize.zero
      var maximum = CGSize.zero
      var current = CGSize.zero
      iteratorConstraints(iterator, &minimum, &maximum, &current)
      return (minimum, maximum)
    }
  }

  var isAvailable: Bool {
    boundsState.withLock { !$0.disabled && $0.probeSucceeded }
  }

  var constraintsAreAvailable: Bool {
    constraintState.withLock { !$0.disabled && $0.probeSucceeded }
  }
}

final class WindowCornerRadiusProvider {
  private typealias IteratorCornerRadiiFunc =
    @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?

  private let iteratorCornerRadii: IteratorCornerRadiiFunc? = SkyLight.symbol("SLSWindowIteratorGetCornerRadii")
  private let read: ((WindowID) -> Double?)?
  private let clock: () -> TimeInterval
  private var cache: [WindowID: (radius: Double, retainedAt: TimeInterval)] = [:]
  private var square: [WindowID: (since: TimeInterval, retainedAt: TimeInterval)] = [:]
  private let hasTitleBar: (WindowID) -> Bool
  private let processID: (WindowID) -> pid_t?
  private var radiusByProcess: [pid_t: Double] = [:]
  private var lastRadius: Double?
  /// Windows seen with corners fitted to the display.
  private var fitted: [WindowID: TimeInterval] = [:]

  init(read: ((WindowID) -> Double?)? = nil,
    hasTitleBar: @escaping (WindowID) -> Bool = { _ in false },
    processID: @escaping (WindowID) -> pid_t? = { _ in nil },
    clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.read = read
    self.hasTitleBar = hasTitleBar
    self.processID = processID
    self.clock = clock
  }

  /// Windows of another workspace come back: their radius outlives tracking for a while.
  func retain(windowIDs: Set<WindowID>) {
    let now = clock()
    square = square.filter { windowIDs.contains($0.key) || now - $0.value.retainedAt < 120 }
    cache = cache.filter { windowIDs.contains($0.key) || now - $0.value.retainedAt < 120 }
    fitted = fitted.filter { windowIDs.contains($0.key) || now - $0.value < 120 }
    radiusByProcess = radiusByProcess.filter { processIsRunning($0.key) }
    for windowID in windowIDs {
      if fitted[windowID] != nil { fitted[windowID] = now }
      cache[windowID]?.retainedAt = now
      square[windowID]?.retainedAt = now
    }
  }

  func radius(for windowID: WindowID) -> Double {
    if let cached = cache[windowID] { return cached.radius }
    let native = nativeRadius(for: windowID)
    if let native, native > 0 {
      cache[windowID] = (native, clock())
      lastRadius = native
      if let process = processID(windowID) { radiusByProcess[process] = native }
    }
    guard native == 0 else { return resolvedWindowBorderRadius(nativeRadius: native) }
    // WindowServer reads 0 while macOS fits a window's corners to the display's.
    if hasTitleBar(windowID) {
      return processID(windowID).flatMap { radiusByProcess[$0] } ?? lastRadius ?? defaultWindowCornerRadius
    }
    // Also what a window reads as until its first frame reaches WindowServer: square only once it lasts.
    let now = clock(), since = square[windowID]?.since ?? now
    square[windowID] = (since, now)
    return now - since >= 1 ? 0 : defaultWindowCornerRadius
  }

  func fitsScreen(_ windowID: WindowID) -> Bool { fitted[windowID] != nil }

  /// The corners at `frame`. An app that opts out keeps reading its own radius beside a round corner.
  func corners(for windowID: WindowID, at frame: Rect, screens: [RoundScreen]) -> WindowCorners {
    let radius = radius(for: windowID)
    let corners = windowCorners(radius: radius, frame: frame, screens: screens)
    guard corners != WindowCorners(radius), !fitsScreen(windowID) else { return corners }
    guard hasTitleBar(windowID), nativeRadius(for: windowID) == 0 else { return WindowCorners(radius) }
    fitted[windowID] = clock()
    return corners
  }

  private func nativeRadius(for windowID: WindowID) -> Double? {
    read.map { $0(windowID) } ?? readRadius(for: windowID)
  }

  private func readRadius(for windowID: WindowID) -> Double? {
    guard let rawWindowID = UInt32(exactly: windowID.rawValue), let iteratorCornerRadii else {
      return nil
    }
    return SkyLight.withWindowIterator(for: rawWindowID) { iterator in
      guard let radii = iteratorCornerRadii(iterator) else { return nil }
      defer { Unmanaged<AnyObject>.fromOpaque(radii).release() }
      let values = Unmanaged<CFArray>.fromOpaque(radii).takeUnretainedValue()
      guard CFArrayGetCount(values) > 0, let rawValue = CFArrayGetValueAtIndex(values, 0) else {
        return nil
      }
      let value = Unmanaged<NSNumber>.fromOpaque(
        UnsafeMutableRawPointer(mutating: rawValue)
      ).takeUnretainedValue().doubleValue
      return value >= 0 && value.isFinite ? value : nil
    }
  }
}

@Sendable
func publicWindowExists(_ windowID: UInt32) -> Bool {
  !ribbonProxyWindowDescriptions([windowID]).isEmpty
}
