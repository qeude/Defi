import ApplicationServices
import Carbon.HIToolbox
import DefiConfig
import DefiModel
import Darwin
import Foundation

/// NSEventType.gesture: trackpad touches, which CGEventType does not name.
let gestureEventType: UInt32 = 29
let hotKeyEventTapPlacement = CGEventTapPlacement.tailAppendEventTap
let inputMonitorTapOptions = CGEventTapOptions.listenOnly

// Private, read-only and optional: capturing apps silence Carbon hotkeys through this mode, but not the tap.
let keyboardCapturedByAnotherApp: @Sendable () -> Bool = {
  typealias GetMode = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
  guard let connection = SkyLight.mainConnectionID,
    let getMode: GetMode = SkyLight.symbol("SLSGetGlobalHotKeyOperatingMode", "CGSGetGlobalHotKeyOperatingMode")
  else { return { false } }
  let connectionID = connection()
  return {
    var mode: Int32 = 0
    return getMode(connectionID, &mode) == 0 && mode != 0
  }
}()

@NavigationActor
public final class HotKeyManager {
  public typealias Handler = @NavigationActor @Sendable (HotKeyInvocation) -> Void
  public typealias PointerMotionHandler =
    @NavigationActor @Sendable (PointerMotionInvocation) -> Void
  public typealias TapReenabledHandler =
    @NavigationActor @Sendable (TimeInterval) -> Void
  public typealias CloseIntentHandler =
    @NavigationActor @Sendable (TimeInterval, pid_t?) -> Void
  public typealias ScrollGestureHandler =
    @NavigationActor @Sendable (ScrollGestureAction) -> Void
  public typealias ModDragHandler = @NavigationActor @Sendable (ModDragEvent) -> Void

  private let bindings: [Key: (accelerator: String, command: String)]
  private let mouseBindings: [MouseButtonKey: String]
  private let handler: Handler
  public let tracksPointerMotion: Bool
  private let mouseFollowsFocus: Bool
  public private(set) var bindingError: HotKeyError?
  /// Shortcuts whose chord another app reserves, as configured. The others keep working.
  public private(set) var heldByAnotherApp: [String] = []
  private let configurationError: HotKeyError?
  private let pointerMotionHandler: PointerMotionHandler?
  private let tapReenabledHandler: TapReenabledHandler
  private let closeIntentHandler: CloseIntentHandler
  private let overviewHandler: @Sendable (OverviewKeyAction) -> Void
  private let overviewSwipeHandler: @Sendable (OverviewSwipeEvent) -> Void
  private let cheatsheetHandler: @NavigationActor @Sendable (CheatsheetInput) -> Void
  private let cheatsheetModifierBits: UInt64?
  private let scrollGestureHandler: ScrollGestureHandler?
  private let modDragHandler: ModDragHandler?
  private let scrollGestureModifierBits: UInt64
  private let scrollGestureFingers: Int
  private let scrollGestureSpeed: Double
  private let scrollGestureWheelNotches: Int
  private let wheelGlide: Double?
  private let overviewGestureFingers: Int?
  private let overviewPinch: Bool
  private let userInputTracker: UserInputTracker
  private let displayPointerRouter: DisplayPointerRouter?
  private let pointerMotionTracker: PointerMotionTracker
  private var context: InputMonitor?
  private var thread: Thread?
  private var registration: HotKeyRegistration?
  private(set) var shortcutsSuspended = false
  private let registrationHandler: @NavigationActor @Sendable (Bool, HotKeyError?, [String]) -> Void

  private let resolveBindings: (@MainActor () -> HotKeyResolution?)?

  public var bindingCount: Int { context?.bindingCount ?? bindings.count }

  public var isHotKeyCaptureEnabled: Bool {
    bindingError == nil && bindingCount > 0 && isEnabled && context?.hasRegisteredHotKeys == true
  }

  public var isEnabled: Bool {
    context?.isEnabled ?? false
  }

  public var capturedKeyCount: Int {
    context?.capturedKeyCount ?? 0
  }

  public var tapReenableCount: Int {
    context?.tapReenableCount ?? 0
  }

  public var pointerTransitionCount: Int {
    context?.pointerTransitionCount ?? 0
  }

  /// With `followsKeyboardLayout` the shortcuts move to the keys the layout prints, and again whenever
  /// the layout changes. Tests keep the default so they do not depend on the developer's layout.
  public init(
    config: Config,
    followsKeyboardLayout: Bool = false,
    userInputTracker: UserInputTracker = UserInputTracker(),
    pointerMotionTracker: PointerMotionTracker = PointerMotionTracker(),
    pointerMotionHandler: PointerMotionHandler? = nil,
    displayPointerRouter: DisplayPointerRouter? = nil,
    tapReenabledHandler: @escaping TapReenabledHandler = { _ in },
    closeIntentHandler: @escaping CloseIntentHandler = { _, _ in },
    overviewHandler: @escaping @Sendable (OverviewKeyAction) -> Void = { _ in },
    overviewSwipeHandler: @escaping @Sendable (OverviewSwipeEvent) -> Void = { _ in },
    cheatsheetHandler: @escaping @NavigationActor @Sendable (CheatsheetInput) -> Void = { _ in },
    scrollGestureHandler: ScrollGestureHandler? = nil,
    modDragHandler: ModDragHandler? = nil,
    registrationHandler: @escaping @NavigationActor @Sendable (Bool, HotKeyError?, [String]) -> Void = { _, _, _ in },
    handler: @escaping Handler
  ) {
    self.handler = handler
    self.registrationHandler = registrationHandler
    tracksPointerMotion =
      displayPointerRouter != nil || config.input.focusFollowsMouse || config.input.mouseFollowsFocus
    mouseFollowsFocus = config.input.mouseFollowsFocus
    self.pointerMotionHandler = config.input.focusFollowsMouse
      ? pointerMotionHandler
      : nil
    self.tapReenabledHandler = tapReenabledHandler
    self.closeIntentHandler = closeIntentHandler
    self.overviewHandler = overviewHandler
    self.overviewSwipeHandler = overviewSwipeHandler
    self.cheatsheetHandler = cheatsheetHandler
    cheatsheetModifierBits = try? Key(
      accelerator: "mod-a",
      aliases: config.modifierAliases
    ).modifierBits
    self.modDragHandler = config.input.modDragMovesWindows ? modDragHandler : nil
    scrollGestureFingers = config.input.scrollGestureFingers
    scrollGestureSpeed = config.input.scrollGestureSpeed
    scrollGestureWheelNotches = config.input.scrollGestureWheelNotches
    // The daemon applies the swipe speed to every pan; the wheel has its own.
    wheelGlide = config.input.scrollGestureWheelSmooth
      ? config.input.scrollGestureWheelSpeed / config.input.scrollGestureSpeed : nil
    overviewGestureFingers = config.input.overviewGesture ? config.input.overviewGestureFingers : nil
    overviewPinch = config.overview.pinchZoom
    let gestureModifierBits = config.scrollGestureModifier == "none" ? 0 : try? Key(
      accelerator: "\(config.scrollGestureModifier)-a",
      aliases: config.modifierAliases
    ).modifierBits
    scrollGestureModifierBits = gestureModifierBits ?? 0
    // Two-finger swipes without a modifier would take every app's scrolling.
    self.scrollGestureHandler = config.input.scrollGestures && gestureModifierBits != nil
      && (scrollGestureModifierBits != 0 || scrollGestureFingers >= 3) ? scrollGestureHandler : nil
    self.userInputTracker = userInputTracker
    self.pointerMotionTracker = pointerMotionTracker
    self.displayPointerRouter = displayPointerRouter
    var bindings: [Key: (accelerator: String, command: String)] = [:]
    mouseBindings = Dictionary(uniqueKeysWithValues: config.mouseBindings.compactMap { accelerator, command in
      MouseButtonKey(accelerator: accelerator, aliases: config.modifierAliases).map { ($0, command) }
    })
    var bindingError: HotKeyError?
    do {
      bindings = try configuredHotKeys(config)
    } catch let error {
      bindings.removeAll(keepingCapacity: false)
      bindingError = error
    }
    self.bindings = bindings
    self.bindingError = bindingError
    configurationError = bindingError
    let (keys, aliases, written) = (config.keys, config.modifierAliases, Set(config.keyOverrides.keys))
    resolveBindings = followsKeyboardLayout
      ? { @MainActor () -> HotKeyResolution? in
        try? resolveHotKeys(keys, aliases: aliases, layout: currentKeyboardLayout(), userWritten: written)
      } : nil
  }

  public func start() throws {
    guard context == nil else { return }
    // Read here, on the main thread, so the tap thread never synchronizes preferences.
    _ = SystemTrackpadSettings.shared
    bindingError = configurationError
    let mouseMask = CGEventMask((1 << CGEventType.otherMouseDown.rawValue) | (1 << CGEventType.otherMouseUp.rawValue))
    var mask = CGEventMask(
      (1 << CGEventType.keyDown.rawValue)
        | (1 << CGEventType.leftMouseDown.rawValue)
        | (1 << CGEventType.rightMouseDown.rawValue)
        | (1 << CGEventType.scrollWheel.rawValue)
    ) | mouseMask
    mask |= CGEventMask(1 << CGEventType.flagsChanged.rawValue)
    // Swipes with three or four fingers arrive only as gesture events, with their touches;
    // the passive tap reads them, so no touch on the trackpad waits for Defi.
    if scrollGestureHandler != nil && scrollGestureFingers >= 3 || overviewGestureFingers != nil || overviewPinch {
      mask |= CGEventMask(1 << gestureEventType)
    }
    let pointerMask = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
      .reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
    // Display routing has its own tap, enabled only while a staircase is up.
    if pointerMotionHandler != nil || mouseFollowsFocus { mask |= pointerMask }
    let callback: CGEventTapCallBack = { _, type, event, userInfo in
      guard let userInfo else {
        return Unmanaged.passUnretained(event)
      }
      let context = Unmanaged<InputMonitor>
        .fromOpaque(userInfo)
        .takeUnretainedValue()
      return context.handle(type: type, event: event)
    }
    let handler = self.handler
    let pointerMotionHandler = self.pointerMotionHandler
    let tapReenabledHandler = self.tapReenabledHandler
    let closeIntentHandler = self.closeIntentHandler
    let overviewHandler = self.overviewHandler
    let cheatsheetHandler = self.cheatsheetHandler
    let scrollGestureHandler = self.scrollGestureHandler
    let modDragHandler = self.modDragHandler
    let context = InputMonitor(
      bindings: bindings.mapValues(\.command),
      mouseBindings: mouseBindings,
      userInputTracker: userInputTracker,
      pointerMotionTracker: pointerMotionTracker,
      displayPointerRouter: displayPointerRouter,
      tracksPointerWindowTransitions: pointerMotionHandler != nil,
      cheatsheetModifierBits: bindingError == nil ? cheatsheetModifierBits : nil,
      deliverCheatsheet: { input in
        NavigationActor.enqueue {
          cheatsheetHandler(input)
        }
      },
      scrollGestureModifierBits: scrollGestureHandler == nil ? nil : scrollGestureModifierBits,
      scrollGestureFingers: scrollGestureFingers,
      scrollGestureSpeed: scrollGestureSpeed,
      scrollGestureWheelNotches: scrollGestureWheelNotches,
      wheelGlide: wheelGlide,
      // Past every pan of the monitor this one replaces: the overlay tells pans apart by their id alone.
      lastPanID: UInt64(ProcessInfo.processInfo.systemUptime * 1_000),
      overviewGestureFingers: overviewGestureFingers,
      overviewPinch: overviewPinch,
      // Off the navigation queue: the Overview follows the fingers while layout work waits.
      deliverOverviewSwipe: overviewSwipeHandler,
      deliverScrollGesture: { action in
        NavigationActor.enqueue { scrollGestureHandler?(action) }
      },
      modDragModifierBits: modDragHandler == nil ? nil : cheatsheetModifierBits,
      deliverModDrag: { event in
        NavigationActor.enqueue { modDragHandler?(event) }
      }
    ) { invocation in
      NavigationActor.enqueue {
        handler(invocation)
      }
    } deliverOverview: { action in
      // Off the navigation queue, so Overview keys never wait for AX work and keep their order.
      overviewHandler(action)
    } deliverPointerMotion: { invocation in
      // Flushed on the navigation queue already.
      NavigationActor.assumeIsolated { pointerMotionHandler?(invocation) }
    } tapReenabled: { timestamp in
      NavigationActor.enqueue {
        tapReenabledHandler(timestamp)
      }
    } closeIntent: { timestamp, processID in
      NavigationActor.enqueue {
        closeIntentHandler(timestamp, processID)
      }
    } keyboardCaptured: {
      keyboardCapturedByAnotherApp()
    }
    // Install interception first so passive observation sees routed pointer events.
    context.setMouseButtonsEnabled(!shortcutsSuspended)
    // Ordinary shortcuts always pass through the filtering callback unchanged.
    // Scrolling crosses the active tap only when gestures may consume it.
    let scrollIntercepted = scrollGestureHandler != nil || overviewGestureFingers != nil
    let passive: CGEventMask = (1 << CGEventMask(CGEventType.flagsChanged.rawValue))
      | (1 << CGEventMask(CGEventType.leftMouseDown.rawValue))
      | (1 << CGEventMask(CGEventType.rightMouseDown.rawValue))
      | (1 << CGEventMask(gestureEventType))
      | (scrollIntercepted ? 0 : 1 << CGEventMask(CGEventType.scrollWheel.rawValue))
      | (mouseBindings.isEmpty ? mouseMask : 0)
    let interceptorMask = mask & ~passive & ~pointerMask
    let interceptorCallback: CGEventTapCallBack = { _, type, event, userInfo in
      guard let userInfo else { return Unmanaged.passUnretained(event) }
      return Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        .intercept(type: type, event: event)
    }
    try context.installTap(options: .defaultTap, mask: interceptorMask, callback: interceptorCallback)
    do {
      if let displayPointerRouter {
        try context.installTap(options: .defaultTap, mask: pointerMask, callback: interceptorCallback,
          role: .pointerRouting)
        displayPointerRouter.onRoutingChange { [weak context] in context?.setPointerRouting($0) }
      }
      // Installed with the option off too: a reload may have to keep a held press's release from the app.
      let buttonMask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        .reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
      try context.installTap(options: .defaultTap, mask: buttonMask, callback: { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        return Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
          .interceptModDrag(type: type, event: event)
      }, role: .modDrag)
      try context.installTap(options: inputMonitorTapOptions, mask: mask, callback: callback)
      if pointerMotionHandler == nil {
        _ = try? context.installTap(options: .listenOnly, mask: 1 << CGEventMask(CGEventType.mouseMoved.rawValue),
          callback: { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let context = Unmanaged<InputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            guard type == .mouseMoved else { return context.handle(type: type, event: event) }
            context.notePointer(at: event.location, timestamp: Double(event.timestamp) / 1_000_000_000)
            return Unmanaged.passUnretained(event)
          })
      }
    } catch {
      context.stop()
      throw error
    }
    let thread = Thread { context.run() }
    thread.name = "com.qeude.defi.input-monitor"
    thread.qualityOfService = .userInteractive
    self.context = context
    self.thread = thread
    thread.start()
    guard context.waitUntilReady() else {
      context.stop()
      self.context = nil
      self.thread = nil
      throw HotKeyError.eventTapUnavailable
    }
    if !shortcutsSuspended {
      registerHotKeys(in: context)
    }
  }

  private func registerHotKeys(in context: InputMonitor) {
    guard bindingError == nil else {
      return
    }
    let registration = HotKeyRegistration(
      bindings: bindings, monitor: context, resolve: resolveBindings
    ) { [weak self] error, held in
      NavigationActor.enqueue {
        guard let self, self.context === context else { return }
        self.bindingError = error
        self.heldByAnotherApp = held
        self.registrationHandler(self.isHotKeyCaptureEnabled, error, held)
      }
    }
    self.registration = registration
    registration.start()
  }

  public func resetPointerWindowTransition() {
    context?.resetPointerWindowTransition()
  }

  /// Synchronous on purpose: the event tap reads the mode on its own thread, so routing an
  /// Overview key must not wait for a navigation turn.
  public var overviewModeSetter: @Sendable (Bool) -> Void {
    let context = context
    return { context?.setOverviewModeEnabled($0) }
  }

  public func setCheatsheetVisible(_ visible: Bool) {
    context?.setCheatsheetVisible(visible)
  }

  public func setRecentWindowsOpen(_ open: Bool) {
    context?.setRecentWindowsOpen(open)
  }

  /// A press taken from the app is still down.
  public var holdsModDrag: Bool { context?.holdsModDrag ?? false }

  /// A new manager replaces one holding a press: the app never saw that press, so not its release either.
  public func swallowHeldPress() { context?.swallowHeldPress() }

  /// Modifiers released while the session was away must not count as held.
  public func forgetHeldModifiers() { context?.forgetHeldModifiers() }

  public func setShortcutsSuspended(_ suspended: Bool) {
    guard shortcutsSuspended != suspended else { return }
    shortcutsSuspended = suspended
    guard let context else { return }
    context.setMouseButtonsEnabled(!suspended)
    if suspended {
      registration?.stop()
      registration = nil
    } else if registration == nil {
      registerHotKeys(in: context)
    }
  }

  public func stop() {
    registration?.stop()
    registration = nil
    context?.stop()
    context = nil
    thread = nil
  }

  // Not `isolated`: macOS 15's runtime aborts when an isolated deinit runs with a task-local bound.
  deinit {
    registration?.stop()
    context?.stop()
  }
}

final class InputMonitor: @unchecked Sendable {
  private static let commandTabKeyCode = CGKeyCode(48)
  /// N on most layouts; elsewhere the opening waits for its pictures.
  private static let newWindowKeyCode = CGKeyCode(45)

  private var bindings: [Key: String] {
    didSet { keySides = ModifierSides(bindings.keys.map(\.modifierBits)) }
  }
  private var keySides: ModifierSides
  private let mouseBindings: [MouseButtonKey: String]
  private let mouseSides: ModifierSides
  private var mouseButtonsEnabled = true
  private var capturedMouseButtons = Set<Int>()
  private var closeWindowKeyCodes = CloseWindowKeyCodes()
  private var scopeKeys = recentWindowsScopeKeys(layout: nil)
  private let userInputTracker: UserInputTracker
  private let displayPointerRouter: DisplayPointerRouter?
  private let pointerMotionTracker: PointerMotionTracker
  private let tracksPointerWindowTransitions: Bool
  private let deliver: @Sendable (HotKeyInvocation) -> Void
  private let deliverOverview: @Sendable (OverviewKeyAction) -> Void
  private let deliverPointerMotion: @Sendable (PointerMotionInvocation) -> Void
  private let tapReenabled: @Sendable (TimeInterval) -> Void
  private let closeIntent: @Sendable (TimeInterval, pid_t?) -> Void
  private let lock = NSLock()
  private let ready = DispatchSemaphore(value: 0)
  private struct Tap: @unchecked Sendable {
    let port: CFMachPort
    let source: CFRunLoopSource
    let context: Unmanaged<InputMonitor>
  }
  private var taps: [Tap] = []
  enum TapRole { case always, pointerRouting, modDrag }
  private var pointerTap: Tap?
  /// On only while the modifier or a press it took is held: other clicks never wait for Defi.
  private var modDragTap: Tap?
  private let modDragModifierBits: UInt64?
  private let deliverModDrag: @Sendable (ModDragEvent) -> Void
  private let modDragWindow: @Sendable (CGPoint) -> WindowID?
  /// The press taken from the app, until its release: its drags and release stay Defi's
  /// even once `cancelled`.
  private var modDrag: (start: CGPoint, moving: Bool, cancelled: Bool)? {
    didSet { modDragHoldsLeftButton.store(modDrag?.cancelled == false, ordering: .relaxed) }
  }
  private var routesPointer = false
  private var registeredHotKeys = false
  private var keyboardType: Int64 = 0
  private var keyboardTypeChanged: (@Sendable (UInt32) -> Void)?
  private var runLoop: CFRunLoop?
  private var captured = 0
  private var reenables = 0
  private var pointerTransitions = 0
  private var pointerTransitionState = PointerWindowTransitionState()
  private var pendingPointerMotion: PointerMotionInvocation?
  private var pointerDeliveryScheduled = false
  private var pointerDeliveryGeneration: UInt64 = 0
  private var lastPointerDeliveryTimestamp: TimeInterval?
  private var capturedModifierReleaseState = CapturedHotKeyModifierReleaseState()
  /// The modifiers held as a wheel's pan ended, until the event that ended it, which both taps see, is recorded.
  private var releasedWheelBits: UInt64?
  private var overviewModeEnabled = false
  private var cheatsheetVisible = false
  /// Escape cancels the recent windows switcher while it is open.
  private var recentWindowsOpen = false
  /// Modifiers that keep a switcher opened by a shortcut open; tap thread only.
  private var recentWindowsHoldBits: UInt64?
  /// Tap thread only.
  private var appSwitcherOpen = false
  private var recentWindowsMouseButton: Int?
  private let cheatsheetModifierBits: UInt64?
  private let deliverCheatsheet: @Sendable (CheatsheetInput) -> Void
  /// Nil when scroll gestures are off; the recognizer lives on the tap thread.
  private let scrollGestureModifierBits: UInt64?
  private let deliverScrollGesture: @Sendable (ScrollGestureAction) -> Void
  private var scrollGestures: ScrollGestureRecognizer
  private let stripGlides: @Sendable () -> Bool
  /// The overlay could not draw the wheel's pan: it moves by columns until the modifier goes up.
  private var wheelSteps = false
  /// Two for scroll events; three or four for swipes read from the touches.
  private let scrollGestureFingers: Int
  private var fingerSwipe: FingerSwipe
  private var overviewStripSwipe = OverviewStripSwipe()
  private let scrollGestureSpeed: Double
  private var overviewSwipe: OverviewSwipe?
  private var restingTouches = RestingTouches()
  /// The modifiers held as the latest finger landed: they decide for a swipe that begins over from there.
  private var landed: (flags: CGEventFlags, announced: UInt64) = ([], 0)
  /// Counts the swipes' steps, so a watch on a slip ends only that one.
  private var swipeStep: UInt64 = 0
  /// The latest swipe event's, for a lift that comes without one; the time in the hotkeys' convention.
  private var swipeLocation = CGPoint.zero, swipeTimestamp: TimeInterval = 0
  /// When the trackpad last reported a finger, by its own event and by this thread's clock.
  private var touchedAt: TimeInterval = 0, heardAt: TimeInterval = 0
  private var scrollEndedAt: TimeInterval = 0
  private var watchesSilence = false
  private let systemSwipes: @Sendable (_ fingers: Int) -> (horizontal: Bool, vertical: Bool)
  private let overviewPinch: Bool
  private let deliverOverviewSwipe: @Sendable (OverviewSwipeEvent) -> Void
  private var stripSwipeHeld = false
  /// Main-thread state for filtering single- and two-finger touches before waking this thread.
  private var multiFingerGestureActive = false
  private var cachedTrackpadAspect: (device: UInt64, value: Double) = (0, 1)
  /// Modifiers the latest flags event announced. A Hyper key remapped in software
  /// announces them only there: the trackpad's scroll events never carry them.
  private var announcedModifierBits: UInt64 = 0
  private let textInputFocused: @Sendable () -> Bool
  private let overviewTextInputFocused: @Sendable () -> Bool
  private let keyboardCaptured: @Sendable () -> Bool
  private let secureInputEnabled: @Sendable () -> Bool
  private let uptime: @Sendable () -> TimeInterval
  private let afterPendingTouches: (_ delay: TimeInterval, _ body: @escaping () -> Void) -> Void

  init(
    bindings: [Key: String],
    mouseBindings: [MouseButtonKey: String] = [:],
    userInputTracker: UserInputTracker,
    pointerMotionTracker: PointerMotionTracker,
    displayPointerRouter: DisplayPointerRouter? = nil,
    tracksPointerWindowTransitions: Bool,
    cheatsheetModifierBits: UInt64? = nil,
    deliverCheatsheet: @escaping @Sendable (CheatsheetInput) -> Void = { _ in },
    scrollGestureModifierBits: UInt64? = nil,
    scrollGestureFingers: Int = 2,
    systemSwipes: @escaping @Sendable (_ fingers: Int) -> (horizontal: Bool, vertical: Bool)
      = { SystemTrackpadSettings.shared.swipes(fingers: $0) },
    scrollGestureSpeed: Double = 1,
    scrollGestureWheelNotches: Int = 1,
    wheelGlide: Double? = nil,
    lastPanID: UInt64 = 0,
    stripGlides: @escaping @Sendable () -> Bool = {
      RibbonProxyPointerTrack.shared.isEnabled && RibbonProxyStore.shared.isAuthorized
    },
    overviewGestureFingers: Int? = nil,
    overviewPinch: Bool = false,
    deliverOverviewSwipe: @escaping @Sendable (OverviewSwipeEvent) -> Void = { _ in },
    deliverScrollGesture: @escaping @Sendable (ScrollGestureAction) -> Void = { _ in },
    modDragModifierBits: UInt64? = nil,
    deliverModDrag: @escaping @Sendable (ModDragEvent) -> Void = { _ in },
    modDragWindow: @escaping @Sendable (CGPoint) -> WindowID? = modDraggableWindow,
    deliver: @escaping @Sendable (HotKeyInvocation) -> Void,
    deliverOverview: @escaping @Sendable (OverviewKeyAction) -> Void,
    deliverPointerMotion: @escaping @Sendable (PointerMotionInvocation) -> Void,
    tapReenabled: @escaping @Sendable (TimeInterval) -> Void,
    closeIntent: @escaping @Sendable (TimeInterval, pid_t?) -> Void = { _, _ in },
    textInputFocused: @escaping @Sendable () -> Bool = { settingsTextInputFocused.withLock { $0 } },
    overviewTextInputFocused: @escaping @Sendable () -> Bool = { DefiMacOS.overviewTextInputFocused.withLock { $0 } },
    keyboardCaptured: @escaping @Sendable () -> Bool = { false },
    motionSign: @escaping @Sendable (_ maximumAge: TimeInterval?) -> Void = { WindowCaptureCache.motionMayFollow(maximumAge: $0) },
    pointerSigned: @escaping @Sendable (WindowID) -> Void = { WindowCaptureCache.motionMayFollow(pointerOver: $0) },
    windowAt: @escaping @Sendable (CGPoint) -> WindowID? = { point in
      RibbonProxyStore.shared.onScreen.first { window in
        window.layer == 0 && window.processID != getpid()
          && CGRect(x: window.frame.x, y: window.frame.y, width: window.frame.width, height: window.frame.height).contains(point)
      }?.id
    },
    secureInputEnabled: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
    uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    afterPendingTouches: @escaping (_ delay: TimeInterval, _ body: @escaping () -> Void) -> Void = InputMonitor.afterPendingTouches
  ) {
    self.afterPendingTouches = afterPendingTouches
    self.motionSign = motionSign
    self.pointerSigned = pointerSigned
    self.windowAt = windowAt
    self.bindings = bindings
    keySides = ModifierSides(bindings.keys.map(\.modifierBits))
    mouseSides = ModifierSides(mouseBindings.keys.map(\.modifierBits))
    self.secureInputEnabled = secureInputEnabled
    self.uptime = uptime
    self.textInputFocused = textInputFocused
    self.mouseBindings = mouseBindings
    self.overviewTextInputFocused = overviewTextInputFocused
    self.keyboardCaptured = keyboardCaptured
    self.cheatsheetModifierBits = cheatsheetModifierBits
    self.deliverCheatsheet = deliverCheatsheet
    self.scrollGestureModifierBits = scrollGestureModifierBits
    self.deliverScrollGesture = deliverScrollGesture
    self.modDragModifierBits = modDragModifierBits
    self.deliverModDrag = deliverModDrag
    self.modDragWindow = modDragWindow
    self.scrollGestureFingers = scrollGestureFingers
    self.systemSwipes = systemSwipes
    self.scrollGestureSpeed = scrollGestureSpeed
    fingerSwipe = FingerSwipe(fingers: scrollGestureFingers)
    overviewSwipe = overviewGestureFingers.map(OverviewSwipe.init(fingers:))
    self.overviewPinch = overviewPinch
    self.deliverOverviewSwipe = deliverOverviewSwipe
    scrollGestures = ScrollGestureRecognizer(
      modifierIncludesShift: (scrollGestureModifierBits ?? 0) & CGEventFlags.maskShift.rawValue != 0,
      notchesPerColumn: scrollGestureWheelNotches, wheelGlide: wheelGlide, lastID: lastPanID)
    self.stripGlides = stripGlides
    self.userInputTracker = userInputTracker
    self.pointerMotionTracker = pointerMotionTracker
    self.displayPointerRouter = displayPointerRouter
    self.tracksPointerWindowTransitions = tracksPointerWindowTransitions
    self.deliver = deliver
    self.deliverOverview = deliverOverview
    self.deliverPointerMotion = deliverPointerMotion
    self.tapReenabled = tapReenabled
    self.closeIntent = closeIntent
  }

  @discardableResult
  func installTap(
    options: CGEventTapOptions, mask: CGEventMask, callback: CGEventTapCallBack, role: TapRole = .always
  ) throws -> CFMachPort {
    let reference = Unmanaged.passRetained(self)
    guard let port = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: hotKeyEventTapPlacement, options: options,
      eventsOfInterest: mask, callback: callback, userInfo: reference.toOpaque()
    ) else {
      reference.release()
      throw HotKeyError.eventTapUnavailable
    }
    guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
      CFMachPortInvalidate(port)
      reference.release()
      throw HotKeyError.eventTapUnavailable
    }
    let tap = Tap(port: port, source: source, context: reference)
    if role != .always { CGEvent.tapEnable(tap: port, enable: false) }
    lock.withLock {
      switch role {
      case .always: taps.append(tap)
      case .pointerRouting: pointerTap = tap
      case .modDrag: modDragTap = tap
      }
    }
    return port
  }

  func setPointerRouting(_ routes: Bool) {
    let tap = lock.withLock {
      routesPointer = routes
      return pointerTap
    }
    if let tap { CGEvent.tapEnable(tap: tap.port, enable: routes) }
  }

  func run() {
    let runLoop = CFRunLoopGetCurrent()!
    let (taps, pointerTap, routesPointer, modDragTap) = lock.withLock {
      self.runLoop = runLoop
      return (self.taps, self.pointerTap, self.routesPointer, self.modDragTap)
    }
    guard !taps.isEmpty else { ready.signal(); return }
    for tap in taps {
      CFRunLoopAddSource(runLoop, tap.source, .commonModes)
      CGEvent.tapEnable(tap: tap.port, enable: true)
    }
    if let pointerTap {
      CFRunLoopAddSource(runLoop, pointerTap.source, .commonModes)
      CGEvent.tapEnable(tap: pointerTap.port, enable: routesPointer)
    }
    if let modDragTap { CFRunLoopAddSource(runLoop, modDragTap.source, .commonModes) }
    ready.signal()
    CFRunLoopRun()
  }

  var hasRegisteredHotKeys: Bool { lock.withLock { registeredHotKeys } }

  var bindingCount: Int { lock.withLock { bindings.count } }

  func setBindings(
    _ bindings: [Key: String], closeWindowKeyCodes: CloseWindowKeyCodes = CloseWindowKeyCodes(),
    recentWindowsScopeKeys scopeKeys: [CGKeyCode: RecentWindowsAction] = recentWindowsScopeKeys(layout: nil)
  ) {
    lock.withLock {
      self.scopeKeys = scopeKeys
      self.bindings = bindings
      self.closeWindowKeyCodes = closeWindowKeyCodes
    }
  }

  func onKeyboardTypeChange(_ handler: @escaping @Sendable (UInt32) -> Void) {
    lock.withLock { keyboardTypeChanged = handler }
  }

  /// Keys from another physical keyboard may print differently. Synthetic events report type 0.
  private func noteKeyboardType(of event: CGEvent) {
    let type = event.getIntegerValueField(.keyboardEventKeyboardType)
    let handler = lock.withLock { () -> (@Sendable (UInt32) -> Void)? in
      guard type != 0, type != keyboardType else { return nil }
      keyboardType = type
      return keyboardTypeChanged
    }
    handler?(UInt32(truncatingIfNeeded: type))
  }

  func setHotKeysRegistered(_ registered: Bool) {
    let dismiss = lock.withLock {
      let dismiss = registeredHotKeys && !registered
      registeredHotKeys = registered
      return dismiss
    }
    if dismiss { deliverCheatsheet(.dismiss) }
  }

  func setMouseButtonsEnabled(_ enabled: Bool) {
    lock.withLock {
      mouseButtonsEnabled = enabled
      if !enabled { recentWindowsMouseButton = nil }
    }
  }

  func waitUntilReady() -> Bool {
    ready.wait(timeout: .now() + 1) == .success && isEnabled
  }

  func handle(
    type: CGEventType,
    event: CGEvent
  ) -> Unmanaged<CGEvent>? {
    let swipeBits = scrollGestureFingers >= 3 ? scrollGestureModifierBits : nil
    let swipes = swipeBits != nil || overviewSwipe != nil
    // Only an open Overview takes a pinch: a closed one wakes the main thread for no touch.
    if type.rawValue == gestureEventType,
      case let pinches = overviewPinch && lock.withLock({ self.overviewModeEnabled }), swipes || pinches {
      let announced = lock.withLock { announcedModifierBits }
      let minFingers = min(
        swipeBits != nil ? scrollGestureFingers : Int.max,
        overviewSwipe?.fingers ?? Int.max
      )
      // Touches are read on the main thread, the only one AppKit gives them on; the swipe stays on this one.
      if let event = event.copy() {
        let runLoop = CFRunLoopGetCurrent()!, main = CFRunLoopGetMain()!
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
          if pinches, let magnification = overviewPinchMagnification(event) {
            self.deliverOverviewSwipe(.magnified(magnification))
            return
          }
          guard swipes, let (touches, aspect) = trackpadTouches(
            event,
            minFingers: minFingers,
            active: &self.multiFingerGestureActive,
            cachedAspect: &self.cachedTrackpadAspect
          ) else { return }
          CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
            self.follow(event, touches: touches, aspect: aspect, modifierBits: swipeBits,
              announcedModifierBits: announced)
          }
          CFRunLoopWakeUp(runLoop)
        }
        CFRunLoopWakeUp(main)
      }
      return Unmanaged.passUnretained(event)
    }
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      let timestamp = Double(event.timestamp) / 1_000_000_000
      let taps = lock.withLock { () -> [Tap] in
        // The other taps are off on purpose while nothing needs them.
        let disabled = (self.taps + [routesPointer ? pointerTap : nil, modDragTapWanted ? modDragTap : nil].compactMap { $0 })
          .filter { !CGEvent.tapIsEnabled(tap: $0.port) }
        guard !disabled.isEmpty else { return [] }
        reenables += 1
        // A release missed while the tap was off must not keep gestures armed.
        announcedModifierBits = 0
        pointerTransitionState.reset()
        pendingPointerMotion = nil
        pointerDeliveryGeneration &+= 1
        pointerDeliveryScheduled = false
        lastPointerDeliveryTimestamp = nil
        capturedModifierReleaseState.reset()
        capturedMouseButtons.removeAll()
        return disabled
      }
      guard !taps.isEmpty else { return Unmanaged.passUnretained(event) }
      userInputTracker.invalidate(at: timestamp)
      pointerMotionTracker.invalidate(at: timestamp)
      for tap in taps { CGEvent.tapEnable(tap: tap.port, enable: true) }
      // Its release may have been missed.
      cancelModDrag()
      updateModDragTap()
      deliverCheatsheet(.dismiss)
      // The release that would confirm may have been missed: nothing changes.
      if recentWindowsHoldBits != nil || lock.withLock({ recentWindowsMouseButton != nil }) {
        recentWindowsHoldBits = nil
        lock.withLock { recentWindowsMouseButton = nil }
        deliver(HotKeyInvocation(command: "recent-windows cancel", timestamp: timestamp))
      }
      releaseWheel(at: timestamp)
      swipeStep &+= 1
      if let ended = overviewSwipe?.cancelIfActive(
        at: timestamp, overviewOpen: lock.withLock { self.overviewModeEnabled })
      {
        deliverOverviewSwipe(ended)
      }
      tapReenabled(timestamp)
      return Unmanaged.passUnretained(event)
    }
    // The first binding can be recorded while mouse events are still observed passively.
    if type == .otherMouseDown, mouseBindings.isEmpty,
      let record = MouseButtonCapture.captureHandler.withLock({ $0 }) {
      record(Int(event.getIntegerValueField(.mouseEventButtonNumber)), event.flags.rawValue)
      return Unmanaged.passUnretained(event)
    }
    let timestamp = Double(event.timestamp) / 1_000_000_000
    if eventTracksPhysicalPointerMotion(type) {
      pointerMotionTracker.record(timestamp: timestamp)
      if type == .mouseMoved, tracksPointerWindowTransitions {
        // Hit-test the destination immediately; the event's window ID still
        // describes the source screen before the warp.
        let rawWindowID = event.getIntegerValueField(
          .mouseEventWindowUnderMousePointer
        )
        notePointer(at: event.location, timestamp: timestamp)
        enqueuePointerMotionIfNeeded(
          PointerMotionInvocation(
            windowID: mouseFocusIntentWindowID(rawWindowID: rawWindowID),
            location: event.location,
            timestamp: timestamp
          ),
          rawWindowID: rawWindowID
        )
      }
      return Unmanaged.passUnretained(event)
    }
    let isKeyDown = type == .keyDown
    if isKeyDown { noteKeyboardType(of: event) }
    if isKeyDown || type == .flagsChanged {
      let bits = sidedModifierBits(event.flags)
      // No release follows a shortcut another app posts: a key only shows modifiers that are up.
      lock.withLock { announcedModifierBits = isKeyDown ? announcedModifierBits & bits : bits }
      updateModDragTap()
      if !isKeyDown, let held = scrollGestureModifierBits, bits & held != held { wheelSteps = false }
      if scrollGestures.wheelPan != nil, let held = scrollGestureModifierBits, isKeyDown || bits & held != held {
        releaseWheel(at: timestamp, flags: event.flags)
      }
      noteAppSwitcher(isKeyDown: isKeyDown, event)
      // Like Command-Tab: releasing the shortcut's modifier confirms the selection.
      if type == .flagsChanged, let held = recentWindowsHoldBits, bits & held != held {
        recentWindowsHoldBits = nil
        deliver(HotKeyInvocation(command: "recent-windows confirm", timestamp: timestamp))
      }
    }
    let eventTargetPID = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID))
    let isDefiTextInput = hotKeyTargetIsCurrentApplication(
      eventTargetPID, currentPID: getpid(),
      recordingShortcut: ShortcutCapture.capturesKeyboard
    ) && (ShortcutCapture.capturesKeyboard || textInputFocused())
    let tracksGeneralUserInput: Bool
    if type == .flagsChanged {
      // The keys still held go up one by one: they are no input newer than the focus the released strip asks for.
      captureReleasedWheel()
      tracksGeneralUserInput = capturedModifierReleaseState.shouldRecord(
        flagsChangedTo: hotKeyModifierBits(event.flags)
      )
    } else {
      tracksGeneralUserInput = eventTracksGeneralUserInput(
        type,
        scrollMomentumPhase: type == .scrollWheel
          ? event.getIntegerValueField(.scrollWheelEventMomentumPhase)
          : nil
      ) && !(type == .scrollWheel && swipeLeftScroll(event))
      if tracksGeneralUserInput {
        capturedModifierReleaseState.reset()
        if isKeyDown { captureReleasedWheel() }
      }
    }
    // Record once the shortcut is resolved: a captured command must be visible before its
    // press cancels in-flight focus, or the cancellation reads as typing and rolls back (#210).
    defer {
      if tracksGeneralUserInput {
        let suppressCloseIntent = isDefiTextInput
          || (lock.withLock { self.overviewModeEnabled } && overviewTextInputFocused())
        recordGeneralUserInput(type: type, event: event, isDefiTextInput: suppressCloseIntent)
      }
    }
    if isDefiTextInput && (isKeyDown || type == .flagsChanged) {
      return Unmanaged.passUnretained(event)
    }
    noteMotionSign(type, event)
    if type == .flagsChanged {
      let bits = sidedModifierBits(event.flags)
      // Shift added to the modifier is a shortcut too.
      let modifierHeld = hasRegisteredHotKeys && hotKeyModifierBits(event.flags) != 0
        && cheatsheetModifierBits.map { bits & $0 == $0 } == true && !keyboardCaptured()
      NavigationActor.enqueue { RibbonProxyPresenter.expectMotion(modifierHeld: modifierHeld) }
      deliverCheatsheet(.modifiersChanged(
        matches: modifierHeld && cheatsheetModifierBits.map { modifiersMatch(held: bits, wanted: $0) } == true,
        released: hotKeyModifierBits(event.flags) == 0
      ))
    } else if type == .keyDown || eventIsMouseButtonDown(type) {
      // Without a modifier held or the sheet shown, a key or a click changes nothing in its
      // state (flag changes already cleared it): plain typing and clicks stay on this thread.
      let modifiersHeld = hotKeyModifierBits(event.flags) != 0
      if modifiersHeld || lock.withLock({ self.cheatsheetVisible }) {
        deliverCheatsheet(type == .keyDown ? .keyDown(modifiersHeld: modifiersHeld) : .dismiss)
      }
    }
    guard isKeyDown else {
      return Unmanaged.passUnretained(event)
    }
    let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    let key = boundKey(code, event.flags)
    let (overviewModeEnabled, cheatsheetVisible, bindings, closeWindowKeyCode) = lock.withLock {
      (self.overviewModeEnabled, self.cheatsheetVisible, self.bindings, closeWindowKeyCodes.close)
    }
    if cheatsheetVisible && code == 53 { return Unmanaged.passUnretained(event) }
    if overviewModeEnabled,
      event.flags.contains(.maskCommand), code == Self.commandTabKeyCode {
      deliverOverview(.cancel)
      return Unmanaged.passUnretained(event)
    }
    if overviewModeEnabled,
      overviewKeyAction(keyCode: code, modifierBits: key.modifierBits,
                        configuredCommand: bindings[key], closeWindowKeyCode: closeWindowKeyCode) != nil {
      return Unmanaged.passUnretained(event)
    }
    guard hasRegisteredHotKeys else { return Unmanaged.passUnretained(event) }
    guard let command = bindings[key], !keyboardCaptured() else {
      return Unmanaged.passUnretained(event)
    }
    if command == "toggle-cheatsheet",
      event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    {
      return Unmanaged.passUnretained(event)
    }
    // Under Secure Event Input the Carbon hot key delivers instead, since the tap may never see the key.
    guard !secureInputEnabled() else { return Unmanaged.passUnretained(event) }
    dispatch(command, modifierBits: key.modifierBits, timestamp: timestamp,
      sourceProcessID: Int32(exactly: event.getIntegerValueField(.eventSourceUnixProcessID))
        .flatMap { $0 == 0 ? nil : $0 })
    return Unmanaged.passUnretained(event)
  }

  /// Tap thread. What brings another window forward, opens or closes one: a click outside the window worked in, Command-Tab,
  /// Command-N, Command-W, or a launcher's shortcut, which holds two modifiers, or a shortcut that did before.
  /// Typing, copying, accents and clicks in it do not.
  private func noteMotionSign(_ type: CGEventType, _ event: CGEvent) {
    if eventIsMouseButtonDown(type) {
      let window = windowAt(event.location)?.rawValue
      if window == nil || window != RibbonProxyPresenter.focusedWindow.load(ordering: .relaxed) { motionSign(nil) }
      return
    }
    guard type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
    let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)), command = event.flags.contains(.maskCommand)
    let held = [CGEventFlags.maskCommand, .maskControl, .maskAlternate].count { event.flags.contains($0) }
    guard held > 0 else { return }
    let announces = held >= 2 || command && (code == Self.commandTabKeyCode || code == Self.newWindowKeyCode || lock.withLock({ closeWindowKeyCodes }).contains(code))
    let learned = motionShortcuts.withLock { $0.pressed(Key(code: code, flags: event.flags.rawValue), at: ProcessInfo.processInfo.systemUptime) }
    if announces || learned { motionSign(nil) }
  }
  private var pointerSign: (window: WindowID?, movedAt: TimeInterval) = (nil, 0)

  /// Tap thread, for each move. A click follows the pointer onto another window: its press leaves no time to capture.
  /// Where focus follows the pointer, reaching the window is too late: starting to move announces it.
  func notePointer(at point: CGPoint, timestamp: TimeInterval) {
    let window = windowAt(point), settled = timestamp - pointerSign.movedAt > 1
    defer { pointerSign = (window, timestamp) }
    guard let window, window != pointerSign.window || settled, settled && tracksPointerWindowTransitions
      || window.rawValue != RibbonProxyPresenter.focusedWindow.load(ordering: .relaxed) else { return }
    pointerSigned(window)
  }
  /// From the last list of windows: events another app posts do not say which one they are over.
  private let windowAt: @Sendable (CGPoint) -> WindowID?
  private let pointerSigned: @Sendable (WindowID) -> Void
  private let motionSign: @Sendable (_ maximumAge: TimeInterval?) -> Void

  private func boundKey(_ code: CGKeyCode, _ flags: CGEventFlags) -> Key {
    let (bindings, sides) = lock.withLock { (self.bindings, keySides) }
    return Key(code: code, flags: sides.boundBits(flags) { bindings[Key(code: code, flags: $0)] != nil })
  }

  /// Main thread: Carbon reports every registered chord, which the tap thread runs only under Secure Event Input.
  func carbonHotKeyPressed(_ key: Key) {
    guard let runLoop = lock.withLock({ self.runLoop }) else { return }
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { self.handleCarbonHotKey(key) }
    CFRunLoopWakeUp(runLoop)
  }

  /// Tap thread. Secure Event Input withholds key-downs from event taps, never Carbon hot keys or flag changes.
  func handleCarbonHotKey(_ key: Key) {
    guard secureInputEnabled() else { return }
    // Newer than any input or app activation already recorded, as a press seen by the tap would be.
    let timestamp = max(userInputTracker.latestEventTimestamp, pointerMotionTracker.latestTimestamp, uptime()).nextUp
    let (overviewModeEnabled, bindings, closeWindowKeyCode) = lock.withLock {
      (self.overviewModeEnabled, self.bindings, closeWindowKeyCodes.close)
    }
    let typing = key.modifierBits & CGEventFlags.maskCommand.rawValue == 0
    // As the tap's intercept path takes an open switcher's keys, ahead of their bindings.
    if let action = recentWindowsAction(keyCode: key.code) {
      capturedModifierReleaseState.reset()
      userInputTracker.record(timestamp: timestamp, typing: typing, press: true)
      deliver(HotKeyInvocation(command: "recent-windows \(action.rawValue)", timestamp: timestamp))
      return
    }
    deliverCheatsheet(.keyDown(modifiersHeld: true))
    // As the tap's intercept path does for an Overview key.
    if overviewModeEnabled,
      let action = overviewKeyAction(keyCode: key.code, modifierBits: key.modifierBits,
                                     configuredCommand: bindings[key], closeWindowKeyCode: closeWindowKeyCode) {
      capturedModifierReleaseState.reset()
      userInputTracker.record(timestamp: timestamp, typing: typing, press: true)
      userInputTracker.recordCapturedCommand(at: timestamp)
      lock.withLock { captured += 1 }
      capturedModifierReleaseState.capture(modifierBits: key.modifierBits)
      deliverOverview(action)
      return
    }
    // Carbon does not say which side is held, so the press may belong to a chord that names one.
    let mayNameSide = bindings.keys.contains { $0.namesSide(of: key) }
    guard hasRegisteredHotKeys, let command = bindings[key], !mayNameSide, !keyboardCaptured() else { return }
    dispatch(command, modifierBits: key.modifierBits, timestamp: timestamp, sourceProcessID: nil)
    // As the tap records a key-down once its shortcut is resolved.
    userInputTracker.record(timestamp: timestamp, typing: typing, press: true)
  }

  /// Tap thread. What a key does in an open switcher. Letters count only while a shortcut
  /// or a mouse button holds it open: one opened from the CLI must not take what the user types.
  private func recentWindowsAction(keyCode: CGKeyCode) -> RecentWindowsAction? {
    let (open, mouseHeld, scopeKeys) = lock.withLock {
      (recentWindowsOpen, recentWindowsMouseButton != nil, self.scopeKeys)
    }
    guard open else { return nil }
    return switch keyCode {
    case 53: .cancel
    case 123: .previous
    case 124: .next
    default: recentWindowsHoldBits != nil || mouseHeld ? scopeKeys[keyCode] : nil
    }
  }

  private func dispatch(_ command: String, modifierBits: UInt64, timestamp: TimeInterval,
    sourceProcessID: Int32?, mouseButton: Int? = nil) {
    lock.withLock { captured += 1 }
    capturedModifierReleaseState.capture(modifierBits: modifierBits)
    if case .recentWindows(let action) = try? parseCommand(command) {
      if action == .confirm || action == .cancel {
        recentWindowsHoldBits = nil
        lock.withLock { recentWindowsMouseButton = nil }
      } else if action.isStep, recentWindowsHoldBits == nil, lock.withLock({ recentWindowsMouseButton == nil }) {
        recentWindowsHoldBits = recentWindowsHoldModifiers(modifierBits)
        if recentWindowsHoldBits == nil { lock.withLock { recentWindowsMouseButton = mouseButton } }
      }
    }
    userInputTracker.recordCapturedCommand(at: timestamp)
    if mouseButton != nil { userInputTracker.record(timestamp: timestamp, press: true) }
    deliver(HotKeyInvocation(command: command, timestamp: timestamp, sourceProcessID: sourceProcessID))
  }

  private func recordGeneralUserInput(
    type: CGEventType, event: CGEvent, isDefiTextInput: Bool
  ) {
    let timestamp = Double(event.timestamp) / 1_000_000_000
    let isKeyDown = type == .keyDown
    let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    let commandPressed = event.flags.contains(.maskCommand)
    let focusIntent: UserInputTracker.FocusIntentSource?
    if eventIsMouseButtonDown(type) {
      let rawWindowID = event.getIntegerValueField(
        .mouseEventWindowUnderMousePointerThatCanHandleThisEvent
      )
      focusIntent = mouseFocusIntent(
        eventType: type,
        rawWindowID: rawWindowID
      )
    } else if commandPressed && code == Self.commandTabKeyCode {
      focusIntent = .keyboard
    } else {
      focusIntent = nil
    }
    let closeIntent = isKeyDown && commandPressed
      && lock.withLock({ closeWindowKeyCodes }).contains(code)
      && !isDefiTextInput
    userInputTracker.record(
      timestamp: timestamp,
      focusIntent: focusIntent,
      closeIntent: closeIntent,
      // Caps Lock can switch input sources, which shows the input mode marker.
      typing: (isKeyDown && !commandPressed) || (type == .flagsChanged && code == 57),
      // Modifier presses also count so switchers that consume the chord key still record human input.
      press: isKeyDown || eventIsMouseButtonDown(type)
        || (type == .flagsChanged && hotKeyModifierBits(event.flags) != 0),
      scrollOrShift: type == .scrollWheel || (type == .flagsChanged
        && event.flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl]))
    )
    if closeIntent {
      capturedModifierReleaseState.capture(
        modifierBits: hotKeyModifierBits(event.flags)
      )
      let rawProcessID = event.getIntegerValueField(
        .eventTargetUnixProcessID
      )
      let processID = pid_t(exactly: rawProcessID)
        .flatMap { $0 > 0 ? $0 : nil }
      self.closeIntent(timestamp, processID)
    }
  }

  /// Releasing Command after Command-Tab brings an app forward a few frames later.
  private func noteAppSwitcher(isKeyDown: Bool, _ event: CGEvent) {
    let command = event.flags.contains(.maskCommand)
    if isKeyDown {
      if command, event.getIntegerValueField(.keyboardEventKeycode) == 48 { appSwitcherOpen = true }
    } else if appSwitcherOpen, !command {
      appSwitcherOpen = false
      guard ParkingCoverManager.coversNow.load(ordering: .relaxed) else { return }
      DispatchQueue.main.async { MainActor.assumeIsolated { ParkingCoverManager.shared.expectBuried() } }
    }
  }

  func intercept(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      return handle(type: type, event: event)
    }
    if type == .otherMouseDown || type == .otherMouseUp {
      return interceptMouseButton(type: type, event: event)
    }
    if eventTracksPhysicalPointerMotion(type) {
      if displayPointerRouter?.route(event) == true {
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 0)
      }
      return Unmanaged.passUnretained(event)
    }
    if type == .scrollWheel, swipeTakesScroll(event) { return nil }
    if type == .scrollWheel, let bits = scrollGestureModifierBits, bits != 0 {
      return interceptScroll(event, modifierBits: bits)
    }
    guard type == .keyDown else { return Unmanaged.passUnretained(event) }
    // Before the shortcut: it acts from the column the strip shows.
    releaseWheel(at: Double(event.timestamp) / 1_000_000_000, flags: event.flags)
    if let record = ShortcutCapture.captureHandler.withLock({ $0 }) {
      capturedModifierReleaseState.reset()
      recordGeneralUserInput(type: type, event: event, isDefiTextInput: true)
      record(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
             event.flags.rawValue, event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
      return nil
    }
    let targetPID = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID))
    if targetPID == getpid(), textInputFocused() { return Unmanaged.passUnretained(event) }
    let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    if code == 53, lock.withLock({ modDrag?.moving == true && modDrag?.cancelled == false }) {
      capturedModifierReleaseState.reset()
      recordGeneralUserInput(type: type, event: event, isDefiTextInput: false)
      cancelModDrag()
      return nil
    }
    let key = boundKey(code, event.flags)
    let (overview, cheatsheet, bindings, closeWindowKeyCode) = lock.withLock {
      (overviewModeEnabled, cheatsheetVisible, self.bindings, closeWindowKeyCodes.close)
    }
    // Taken before the passive tap, so a held mod with one of these keys never reaches its binding.
    if let action = recentWindowsAction(keyCode: code) {
      if action == .cancel {
        recentWindowsHoldBits = nil
        lock.withLock { recentWindowsMouseButton = nil }
      }
      capturedModifierReleaseState.reset()
      // Swallowed, so Command-W here closes no window.
      recordGeneralUserInput(type: type, event: event, isDefiTextInput: true)
      deliver(HotKeyInvocation(command: "recent-windows \(action.rawValue)", timestamp: Double(event.timestamp) / 1_000_000_000))
      return nil
    }
    if cheatsheet && code == 53 {
      capturedModifierReleaseState.reset()
      recordGeneralUserInput(type: type, event: event, isDefiTextInput: false)
      deliverCheatsheet(.dismiss)
      return nil
    }
    if overview {
      let boundAction = overviewBoundKeyAction(
        keyCode: code, modifierBits: key.modifierBits, configuredCommand: bindings[key],
        closeWindowKeyCode: closeWindowKeyCode
      )
      // When an Overview panel is key, pass unbound keys through so macOS IME can compose them.
      if boundAction == nil, bindings[key] == nil, overviewTextInputFocused(),
        targetPID == nil || targetPID == 0 || targetPID == getpid()
      {
        return Unmanaged.passUnretained(event)
      }
      if let action = boundAction ?? overviewKeyAction(
        keyCode: code, modifierBits: key.modifierBits, configuredCommand: bindings[key],
        closeWindowKeyCode: closeWindowKeyCode
      ) ?? (bindings[key] != nil ? nil : overviewFilterKey(
        keyCode: code, modifierBits: key.modifierBits, characters: typedCharacters(event)
      ).map(OverviewKeyAction.filter)) {
        capturedModifierReleaseState.reset()
        recordGeneralUserInput(type: type, event: event, isDefiTextInput: false)
        let timestamp = Double(event.timestamp) / 1_000_000_000
        userInputTracker.recordCapturedCommand(at: timestamp)
        lock.withLock {
          captured += 1
          capturedModifierReleaseState.capture(modifierBits: key.modifierBits)
        }
        deliverOverview(action)
        return nil
      }
    }
    // Nothing reserves this chord, so the app must not get it. The passive tap no longer sees it either:
    // it is handled here.
    if key.namesSide, hasRegisteredHotKeys, !keyboardCaptured(), !secureInputEnabled() {
      _ = handle(type: type, event: event)
      return nil
    }
    return Unmanaged.passUnretained(event)
  }

  private func interceptMouseButton(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
    if type == .otherMouseUp {
      let (captured, confirm) = lock.withLock {
        let captured = capturedMouseButtons.remove(button) != nil
        let confirm = captured && recentWindowsMouseButton == button
        if confirm { recentWindowsMouseButton = nil }
        return (captured, confirm)
      }
      if confirm {
        deliver(HotKeyInvocation(command: "recent-windows confirm", timestamp: Double(event.timestamp) / 1_000_000_000))
      }
      return captured ? nil : Unmanaged.passUnretained(event)
    }
    if lock.withLock({ capturedMouseButtons.contains(button) }) { return nil }
    guard (2...31).contains(button) else { return Unmanaged.passUnretained(event) }
    if let record = MouseButtonCapture.captureHandler.withLock({ $0 }) {
      _ = lock.withLock { capturedMouseButtons.insert(button) }
      record(button, event.flags.rawValue)
      return nil
    }
    let modifierBits = mouseSides.boundBits(event.flags) {
      mouseBindings[MouseButtonKey(buttonNumber: button, flags: $0)] != nil
    }
    guard lock.withLock({ mouseButtonsEnabled }), !keyboardCaptured(), !ShortcutCapture.capturesKeyboard,
      let command = mouseBindings[MouseButtonKey(buttonNumber: button, flags: modifierBits)]
    else { return Unmanaged.passUnretained(event) }
    _ = lock.withLock { capturedMouseButtons.insert(button) }
    let timestamp = Double(event.timestamp) / 1_000_000_000
    motionSign(nil)
    if modifierBits != 0 || lock.withLock({ cheatsheetVisible }) {
      deliverCheatsheet(.keyDown(modifiersHeld: modifierBits != 0))
    }
    if lock.withLock({ overviewModeEnabled }) {
      userInputTracker.recordCapturedCommand(at: timestamp)
      userInputTracker.record(timestamp: timestamp, press: true)
      capturedModifierReleaseState.capture(modifierBits: modifierBits)
      lock.withLock { captured += 1 }
      if let action = overviewBoundKeyAction(keyCode: .max, modifierBits: 0, configuredCommand: command) {
        deliverOverview(action)
      }
    } else {
      dispatch(command, modifierBits: modifierBits, timestamp: timestamp,
        sourceProcessID: Int32(exactly: event.getIntegerValueField(.eventSourceUnixProcessID))
          .flatMap { $0 == 0 ? nil : $0 }, mouseButton: button)
    }
    return nil
  }

  /// Tap thread, only while the modifier or a press it took is held.
  func interceptModDrag(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    let timestamp = Double(event.timestamp) / 1_000_000_000
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      return handle(type: type, event: event)
    case .leftMouseDown:
      lock.withLock { modDrag = nil }
      modDragPointer.withLock { $0 = nil }
      guard let windowID = modDragWindowID(event) else { break }
      holdPointer(at: event.location, pressed: true)
      lock.withLock { modDrag = (event.location, false, false) }
      // The passive tap and the mouse monitor never see this press: what they record happens here.
      motionSign(nil)
      capturedModifierReleaseState.reset()
      event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID.rawValue))
      recordGeneralUserInput(type: type, event: event, isDefiTextInput: false)
      deliverCheatsheet(.dismiss)
      // NSEvent's `.touch` subtype.
      leftDragFromTrackpad.store(event.getIntegerValueField(.mouseEventSubtype) == 3, ordering: .relaxed)
      deliverModDrag(.pressed(windowID, at: event.location, timestamp: timestamp))
      return nil
    case .leftMouseDragged:
      guard let drag = lock.withLock({ modDrag }) else { break }
      holdPointer(at: event.location, pressed: !drag.cancelled)
      pointerMotionTracker.record(timestamp: timestamp)
      if !drag.moving, !drag.cancelled,
        hypot(event.location.x - drag.start.x, event.location.y - drag.start.y) > leftPressDragThreshold
      {
        lock.withLock { modDrag?.moving = true }
        deliverModDrag(.began)
      }
      return nil
    case .leftMouseUp:
      guard let drag = lock.withLock({
        defer { modDrag = nil }
        return modDrag
      }) else { break }
      holdPointer(at: event.location, pressed: false)
      updateModDragTap()
      if !drag.cancelled { deliverModDrag(.ended(at: event.location)) }
      return nil
    default: break
    }
    return Unmanaged.passUnretained(event)
  }

  private func modDragWindowID(_ event: CGEvent) -> WindowID? {
    let (announced, overview) = lock.withLock { (announcedModifierBits, overviewModeEnabled) }
    guard let modDragModifierBits, modifiersMatch(held: sidedModifierBits(event.flags) | announced, wanted: modDragModifierBits),
      !overview, hasRegisteredHotKeys, !keyboardCaptured()
    else { return nil }
    return modDragWindow(event.location)
  }

  private func cancelModDrag() {
    let running = lock.withLock {
      defer { modDrag?.cancelled = true }
      return modDrag?.cancelled == false
    }
    guard running else { return }
    // Its release may never come: the tap can be off by then.
    if let location = modDragPointer.withLock({ $0?.location }) { holdPointer(at: location, pressed: false) }
    deliverModDrag(.cancelled)
  }

  private func holdPointer(at location: CGPoint, pressed: Bool) {
    let frozen = pressed ? nil : CGEvent(source: nil)?.location
    modDragPointer.withLock { $0 = pressed || frozen != nil ? ModDragPointer(location: location, frozen: frozen) : nil }
  }

  /// Call with `lock` held.
  private var modDragTapWanted: Bool {
    modDrag != nil || modDragModifierBits.map { $0 != 0 && modifiersMatch(held: announcedModifierBits, wanted: $0) } == true
  }

  private func updateModDragTap() {
    let (tap, wanted) = lock.withLock { (modDragTap, modDragTapWanted) }
    guard let tap, CGEvent.tapIsEnabled(tap: tap.port) != wanted else { return }
    CGEvent.tapEnable(tap: tap.port, enable: wanted)
  }

  var holdsModDrag: Bool { lock.withLock { modDrag != nil } }

  func swallowHeldPress() {
    lock.withLock { modDrag = (.zero, false, true) }
    updateModDragTap()
  }

  func forgetHeldModifiers() {
    lock.withLock { announcedModifierBits = 0 }
    cancelModDrag()
    updateModDragTap()
  }

  private func swipeTakesScroll(_ event: CGEvent) -> Bool {
    let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
    let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
    if scrollPhase == 4 { scrollEnded() }
    if overviewSwipe?.takesScroll(
      scrollPhase: scrollPhase, momentumPhase: momentumPhase, time: eventSeconds(event.timestamp)) == true { return true }
    guard scrollGestureFingers >= 3, let bits = scrollGestureModifierBits else { return false }
    // The modifier counts where the scroll begins, so its momentum stays with the swipe after a release.
    if bits != 0, [1, 128].contains(scrollPhase) {
      let announced = lock.withLock { announcedModifierBits }
      stripSwipeHeld = ScrollGestureInput(event, modifierBits: bits, announcedModifierBits: announced).modifierHeld
    }
    let overview = lock.withLock { overviewModeEnabled }
    return (bits == 0 || stripSwipeHeld || overview) && fingerSwipe.takesScroll(scrollPhase: scrollPhase, momentumPhase: momentumPhase)
  }

  /// Whether the scroll is what a strip swipe's fingers leave behind as they lift.
  private func swipeLeftScroll(_ event: CGEvent) -> Bool {
    guard scrollGestureFingers >= 3, let bits = scrollGestureModifierBits, bits == 0 || stripSwipeHeld else { return false }
    return fingerSwipe.leftScroll(
      scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
      momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase),
      time: eventSeconds(event.timestamp))
  }

  /// Runs on the tap thread for every scroll: it must stay cheap.
  private func interceptScroll(_ event: CGEvent, modifierBits: UInt64) -> Unmanaged<CGEvent>? {
    let announced = lock.withLock { announcedModifierBits }
    let input = ScrollGestureInput(event, modifierBits: modifierBits, announcedModifierBits: announced)
    // With more fingers, two-finger swipes stay the apps'; the wheel still steps.
    if scrollGestureFingers >= 3, input.phase != 0 || input.momentumPhase != 0 {
      return Unmanaged.passUnretained(event)
    }
    return route(input) ? nil : Unmanaged.passUnretained(event)
  }

  /// One step of the trackpad's fingers, for the strip and the Overview.
  func follow(_ event: CGEvent, touches: [(id: Int, position: CGPoint)], aspect: Double,
    modifierBits: UInt64?, announcedModifierBits: UInt64) {
    swipeStep &+= 1
    let time = eventSeconds(event.timestamp)
    // macOS may have kept the last hand's lift to itself, and its fingers' identities serve again.
    if time - touchedAt >= FingerSwipe.slip { restingTouches = RestingTouches() }
    (touchedAt, heardAt) = (time, uptime())
    (swipeLocation, swipeTimestamp) = (event.location, Double(event.timestamp) / 1_000_000_000)
    let counts = [modifierBits == nil ? nil : scrollGestureFingers, overviewSwipe?.fingers].compactMap { $0 }
    let (touches, began) = restingTouches.swiping(touches, at: event.timestamp, counts: counts)
    if restingTouches.landedAt == event.timestamp {
      landed = (event.flags, announcedModifierBits)
      // Fewer fingers point, click and scroll.
      if touches.count >= max(3, counts.min() ?? .max) { motionSign(0.5) }
    }
    // The swipe was theirs since they landed, unless one was already under way.
    if let began, scrollGestures.pan == nil, !overviewStripSwipe.isPanning, overviewSwipe?.isActive != true,
      let landing = event.copy() {
      landing.timestamp = began.stamp
      landing.flags = landed.flags
      fingerSwipe.restart()
      overviewSwipe?.restart(at: eventSeconds(began.stamp))
      follow(landing, swiping: began.touches, aspect: aspect, modifierBits: modifierBits,
        announcedModifierBits: landed.announced)
    }
    follow(event, swiping: touches, aspect: aspect, modifierBits: modifierBits,
      announcedModifierBits: announcedModifierBits)
    watchLift()
  }

  private func follow(_ event: CGEvent, swiping touches: [(id: Int, position: CGPoint)], aspect: Double,
    modifierBits: UInt64?, announcedModifierBits: UInt64) {
    // The swipe with fewer fingers goes first: it knows whether a finger more ends it or it keeps them all.
    let overviewFirst = overviewSwipe.map { $0.fingers < scrollGestureFingers } ?? false
    if overviewFirst { swipeOverview(event, touches: touches) }
    if let modifierBits {
      swipe(event, touches: touches, aspect: aspect, modifierBits: modifierBits,
        announcedModifierBits: announcedModifierBits)
    }
    if !overviewFirst { swipeOverview(event, touches: touches) }
  }

  private var fingersAreDown: Bool { fingerSwipe.isDown || overviewSwipe?.isDown == true }
  private var fingersSlip: Bool { fingerSwipe.isSlipping || overviewSwipe?.isSlipping == true }

  /// macOS sends no touches for the lift itself. Its own scroll, which runs beside the swipe, ends right then.
  private func scrollEnded() {
    guard scrollGestureFingers >= 3 || overviewSwipe != nil else { return }
    scrollEndedAt = uptime()
    afterPendingTouches(0) { [weak self] in
      guard let self, fingersAreDown else { return }
      // It also ends when a finger joins: fingers still down report again within this delay.
      if fingersSlip { liftFingers() } else { liftFingers(after: Self.liftConfirmation) }
    }
  }

  /// Without that scroll, silence tells: fingers on the trackpad report about every 10 ms, even at rest.
  private func watchLift() {
    if fingersSlip {
      // The last fingers of a hand often report once more after the scroll ended.
      if uptime() - scrollEndedAt < Self.liftConfirmation { return liftFingers() }
      return liftFingers(after: FingerSwipe.slip + 0.02)
    }
    guard fingersAreDown, !watchesSilence else { return }
    let left = Self.silence - (uptime() - heardAt)
    guard left > 0 else { return liftFingers() }
    watchesSilence = true
    afterPendingTouches(left) { [weak self] in
      self?.watchesSilence = false
      self?.watchLift()
    }
  }

  static let liftConfirmation = 0.06, silence = 0.5

  private func liftFingers(after delay: TimeInterval) {
    let step = swipeStep
    afterPendingTouches(delay) { [weak self] in
      if let self, swipeStep == step { liftFingers() }
    }
  }

  /// Runs `body` on this thread, behind the touches the main thread still has to read. The main thread
  /// only passes it on, so nothing it captures is used from two threads.
  private static func afterPendingTouches(delay: TimeInterval, _ body: @escaping () -> Void) {
    nonisolated(unsafe) let body = body, runLoop = CFRunLoopGetCurrent()!, main = CFRunLoopGetMain()!
    let hop = { @Sendable in
      CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, body)
        CFRunLoopWakeUp(runLoop)
      }
      CFRunLoopWakeUp(main)
    }
    if delay == 0 { hop() } else {
      DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay, execute: hop)
    }
  }

  private func liftFingers() {
    restingTouches = RestingTouches()
    if let step = fingerSwipe.isDown ? fingerSwipe.update([], time: touchedAt) : nil {
      var input = ScrollGestureInput(phase: step.phase, location: swipeLocation, timestamp: swipeTimestamp, seconds: touchedAt)
      input.isAnotherGesture = step.phase == 8
      input.leftAt = step.phase == 4 ? fingerSwipe.leftAt : nil
      route(strip: input)
    }
    if let ended = overviewSwipe?.lift(at: touchedAt, overviewOpen: lock.withLock { overviewModeEnabled }) {
      deliverOverviewSwipe(ended)
    }
  }

  func swipe(_ event: CGEvent, touches: [(id: Int, position: CGPoint)], aspect: Double,
    modifierBits: UInt64, announcedModifierBits: UInt64) {
    guard let input = ScrollGestureInput(gesture: event, touches: touches, aspect: aspect, swipe: &fingerSwipe,
      natural: SystemTrackpadSettings.shared.naturalScrolling, modifierBits: modifierBits, announcedModifierBits: announcedModifierBits)
    else { return }
    // The Overview's swipe keeps its fingers until they lift.
    if input.phase == 1, overviewSwipe?.isActive == true { return }
    route(strip: input)
  }

  private func route(strip input: ScrollGestureInput) {
    let sharesVertical = overviewSwipe?.fingers == scrollGestureFingers
    // The Overview scrolls with the strip's swipe, so one hand moves both.
    if lock.withLock({ overviewModeEnabled }) {
      if let travel = overviewStripSwipe.update(input, sharesVertical: sharesVertical,
        system: systemSwipes(scrollGestureFingers)) {
        deliverOverviewSwipe(.scrolled(dx: travel.dx * scrollGestureSpeed, dy: travel.dy * scrollGestureSpeed))
      }
    } else {
      // The Overview closed under it: a swipe left running would keep the next ones from opening it.
      overviewStripSwipe = OverviewStripSwipe()
    }
    // The Trackpad settings may have changed since the last swipe Defi could take.
    if input.phase == 1, input.modifierHeld {
      let system = systemSwipes(scrollGestureFingers)
      scrollGestures.horizontal = !system.horizontal
      scrollGestures.vertical = !system.vertical
      scrollGestures.sharesVertical = sharesVertical
    }
    // Disabled while the Overview is open: it only ends a strip pan the Overview opened over.
    _ = route(input)
  }

  private func swipeOverview(_ event: CGEvent, touches: [(id: Int, position: CGPoint)]) {
    guard let fingers = overviewSwipe?.fingers else { return }
    let time = eventSeconds(event.timestamp)
    let open = lock.withLock { overviewModeEnabled }
    let wasActive = overviewSwipe?.isActive == true
    let swipe = overviewSwipe?.update(touches, time: time, overviewOpen: open)
    // The strip's swipe keeps its fingers until they lift, one that joins them late included.
    if scrollGestureFingers >= 3, scrollGestures.pan != nil || overviewStripSwipe.isPanning, !wasActive {
      overviewSwipe?.ignore()
      return
    }
    guard let swipe else { return }
    // Mission Control already answers this swipe.
    if case .began = swipe, systemSwipes(fingers).vertical {
      overviewSwipe?.ignore()
      return
    }
    if case .began = swipe {
      scrollGestures.yield()
      overviewStripSwipe.yield()
    }
    // The Overview hears of the swipe before it opens, so it opens on the fingers.
    deliverOverviewSwipe(swipe)
    if swipe == .began(opening: true) {
      deliver(HotKeyInvocation(command: "toggle-overview", timestamp: Double(event.timestamp) / 1_000_000_000))
    }
  }

  private func captureReleasedWheel() {
    guard let bits = releasedWheelBits else { return }
    releasedWheelBits = nil
    capturedModifierReleaseState.capture(modifierBits: bits)
  }

  private func releaseWheel(at timestamp: TimeInterval, flags: CGEventFlags = []) {
    guard scrollGestures.wheelPan != nil else { return }
    releasedWheelBits = hotKeyModifierBits(flags) | (scrollGestureModifierBits ?? 0)
    if let travel = scrollGestures.wheelPan.flatMap({ RibbonProxyPointerTrack.shared.wheelTravel($0) }) {
      scrollGestures.limitWheel(to: travel)
    }
    for action in scrollGestures.releaseWheel(at: timestamp) { deliverScrollGesture(action) }
  }

  /// Returns whether the gesture took the input.
  private func route(_ input: ScrollGestureInput) -> Bool {
    let enabled = lock.withLock { !overviewModeEnabled }
    if let wheel = scrollGestures.wheelPan {
      wheelSteps = RibbonProxyPointerTrack.shared.refused(wheel.id)
      if wheelSteps { deliverScrollGesture(.panCancelled(id: wheel.id)) }
      scrollGestures.limitWheel(to: wheelSteps ? nil : RibbonProxyPointerTrack.shared.wheelTravel(wheel))
    }
    if scrollGestures.wheelGlide != nil, scrollGestures.wheelPan == nil, input.phase == 0, input.momentumPhase == 0,
      input.modifierHeld {
      scrollGestures.glides = !wheelSteps && stripGlides()
    }
    let before = scrollGestures.pan
    let (consumed, actions) = scrollGestures.handle(input, enabled: enabled)
    if let wheel = scrollGestures.wheelPan {
      scrollGestures.limitWheel(to: RibbonProxyPointerTrack.shared.wheelTravel(wheel))
    }
    // A held modifier that drives a gesture is not asking for the cheatsheet.
    if consumed, input.momentumPhase == 0, input.phase != 2, input.phase != 4, input.phase != 8 {
      deliverCheatsheet(.dismiss)
    }
    // Kept after the fingers lift: the overlay holds the last travel until the settle.
    if let pan = scrollGestures.pan, pan.id != before?.id || pan.travel != before?.travel {
      let isWheel = scrollGestures.wheelPan != nil
      RibbonProxyPointerTrack.shared.setPanTravel(pan, at: input.clock, isWheel: isWheel)
      ScrollPanDetents.shared.setTravel(pan, taps: !isWheel)
    }
    for action in actions { deliverScrollGesture(action) }
    return consumed
  }

  var isEnabled: Bool {
    let taps = lock.withLock { self.taps }
    return !taps.isEmpty && taps.allSatisfy { CGEvent.tapIsEnabled(tap: $0.port) }
  }

  var capturedKeyCount: Int { lock.withLock { captured } }
  var tapReenableCount: Int { lock.withLock { reenables } }
  var pointerTransitionCount: Int { lock.withLock { pointerTransitions } }

  func resetPointerWindowTransition() {
    lock.withLock {
      pointerTransitionState.reset()
      pendingPointerMotion = nil
      pointerDeliveryGeneration &+= 1
      pointerDeliveryScheduled = false
    }
  }

  func setCheatsheetVisible(_ visible: Bool) { lock.withLock { cheatsheetVisible = visible } }
  func setRecentWindowsOpen(_ open: Bool) { lock.withLock { recentWindowsOpen = open } }
  func setOverviewModeEnabled(_ enabled: Bool) {
    lock.withLock {
      overviewModeEnabled = enabled
      if enabled { recentWindowsMouseButton = nil }
    }
  }

  private func enqueuePointerMotionIfNeeded(_ invocation: PointerMotionInvocation, rawWindowID: Int64) {
    let (schedulesDelivery, deliveryDelay, deliveryGeneration) = lock.withLock {
      let rawWindowChanged = pointerTransitionState.changed(to: rawWindowID)
      let refreshDelay = pointerMotionDeliveryDelay(
        eventTimestamp: invocation.timestamp, lastDeliveryTimestamp: lastPointerDeliveryTimestamp
      )
      let deliveryPlan = pointerMotionDeliveryPlan(
        rawWindowChanged: rawWindowChanged, refreshDelay: refreshDelay,
        deliveryScheduled: pointerDeliveryScheduled
      )
      pendingPointerMotion = invocation
      pointerDeliveryScheduled = true
      return (deliveryPlan.shouldSchedule, deliveryPlan.delay, pointerDeliveryGeneration)
    }
    guard schedulesDelivery else { return }
    NavigationActor.shared.queue.asyncAfter(deadline: .now() + deliveryDelay) { [weak self] in
      self?.flushPointerMotion(generation: deliveryGeneration)
    }
  }

  private func flushPointerMotion(generation: UInt64) {
    let invocation: PointerMotionInvocation? = lock.withLock {
      guard generation == pointerDeliveryGeneration else { return nil }
      let invocation = pendingPointerMotion
      pendingPointerMotion = nil
      pointerDeliveryScheduled = false
      if let invocation {
        lastPointerDeliveryTimestamp = invocation.timestamp
        pointerTransitions += 1
      }
      return invocation
    }
    if let invocation { deliverPointerMotion(invocation) }
  }

  func stop() {
    let (taps, runLoop) = lock.withLock {
      let taps = self.taps + [pointerTap, modDragTap].compactMap { $0 }
      self.taps = []
      pointerTap = nil
      modDragTap = nil
      if modDrag != nil { modDragPointer.withLock { $0 = nil } }
      modDrag = nil
      registeredHotKeys = false
      return (taps, self.runLoop)
    }
    for tap in taps { CGEvent.tapEnable(tap: tap.port, enable: false) }
    let cleanup: () -> Void = {
      for tap in taps {
        if let runLoop { CFRunLoopRemoveSource(runLoop, tap.source, .commonModes) }
        CFMachPortInvalidate(tap.port)
        tap.context.release()
      }
      if let runLoop { CFRunLoopStop(runLoop) }
    }
    if let runLoop {
      CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, cleanup)
      CFRunLoopWakeUp(runLoop)
    } else { cleanup() }
  }
}

/// The modifiers whose release confirms a switcher opened with them: Shift only steps
/// backward. Nil without a modifier: such a switcher stays open until confirmed.
func recentWindowsHoldModifiers(_ modifierBits: UInt64) -> UInt64? {
  let held = modifierBits & ~shiftModifierBits
  if held != 0 { return held }
  return modifierBits == 0 ? nil : modifierBits
}

/// The text the system attached to a key event, from the user's current input source.
func typedCharacters(_ event: CGEvent) -> String {
  var length = 0
  var buffer = [UniChar](repeating: 0, count: 8)
  event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
  // The reported length can exceed the buffer when the event carries more text.
  return String(utf16CodeUnits: buffer, count: min(length, buffer.count))
}
