import ApplicationServices
import DefiModel

final class AXFrameAccessibilityWriter {
  private let positionWriter: ((AsyncPositionWrite, CGPoint) -> Bool)?
  private let sizeWriter: ((AsyncPositionWrite, CGSize) -> Bool)?
  private let sizeReader: ((AXUIElement) -> CGSize?)?
  private let frameReader: (@Sendable (AXUIElement) -> Rect?)?
  private let positionReader: ((AXUIElement) -> CGPoint?)?
  private let enhancedUIWriter: ((AXUIElement, Bool) -> Bool)?

  let independentBorderObservationAvailable: () -> Bool

  init(
    positionWriter: ((AsyncPositionWrite, CGPoint) -> Bool)? = nil,
    sizeWriter: ((AsyncPositionWrite, CGSize) -> Bool)? = nil,
    sizeReader: ((AXUIElement) -> CGSize?)? = nil,
    positionReader: ((AXUIElement) -> CGPoint?)? = nil,
    frameReader: (@Sendable (AXUIElement) -> Rect?)? = nil,
    enhancedUIWriter: ((AXUIElement, Bool) -> Bool)? = nil,
    independentBorderObservationAvailable: @escaping () -> Bool = { false }
  ) {
    self.positionWriter = positionWriter
    self.sizeWriter = sizeWriter
    self.sizeReader = sizeReader
    self.positionReader = positionReader
    self.frameReader = frameReader
    self.enhancedUIWriter = enhancedUIWriter
    self.independentBorderObservationAvailable = independentBorderObservationAvailable
  }

  func applySize(
    _ write: AsyncPositionWrite,
    size: CGSize,
    enhancedUIManagedByBatch: Bool = false,
    shouldApply: () -> Bool = { true }
  ) -> Bool {
    guard shouldApply() else { return false }
    let initialResult = applySizeValue(write, size: size)
    if initialResult == .success {
      return true
    }
    guard initialResult != .cannotComplete,
      write.enhancedUIWasEnabled
    else {
      return false
    }
    if enhancedUIManagedByBatch {
      return shouldApply() && applySizeValue(write, size: size) == .success
    }
    guard shouldApply() else { return false }
    setEnhancedUserInterface(false, application: write.application)
    defer {
      setEnhancedUserInterface(true, application: write.application)
    }
    return shouldApply() && applySizeValue(write, size: size) == .success
  }

  func applyPosition(
    _ write: AsyncPositionWrite,
    point: CGPoint,
    forceOffscreenAccess: Bool = false,
    verifyParkedPosition: Bool = true,
    enhancedUIManagedByBatch: Bool = false,
    shouldApply: () -> Bool = { true }
  ) -> Bool {
    applyPositionReadingBack(
      write, point: point, forceOffscreenAccess: forceOffscreenAccess,
      verifyParkedPosition: verifyParkedPosition, enhancedUIManagedByBatch: enhancedUIManagedByBatch,
      shouldApply: shouldApply
    ).applied
  }

  /// Also returns the position a verified parked write read back, so callers need not read it again.
  func applyPositionReadingBack(
    _ write: AsyncPositionWrite,
    point: CGPoint,
    forceOffscreenAccess: Bool = false,
    verifyParkedPosition: Bool = true,
    enhancedUIManagedByBatch: Bool = false,
    shouldApply: () -> Bool = { true }
  ) -> (applied: Bool, verifiedPosition: CGPoint?) {
    guard shouldApply() else { return (false, nil) }
    if (write.isParked && verifyParkedPosition) || forceOffscreenAccess {
      // Only an app that had it on needs its own animation turned off.
      let togglesEnhancedUI = !enhancedUIManagedByBatch && write.enhancedUIWasEnabled
      if togglesEnhancedUI {
        setEnhancedUserInterface(false, application: write.application)
      }
      defer {
        if togglesEnhancedUI {
          setEnhancedUserInterface(true, application: write.application)
        }
      }
      for _ in 0..<2 {
        guard shouldApply() else { return (false, nil) }
        let result = apply(write, point: point)
        // Another try would wait out a second timeout; the delayed parking check covers a lost write.
        if result == .cannotComplete { return (false, nil) }
        guard result == .success else { continue }
        guard let actual = readPosition(write.element) else { return (true, nil) }
        if parkedPositionHolds(actual, target: point) {
          return (true, actual)
        }
      }
      return (false, nil)
    }
    let initialResult = apply(write, point: point)
    if initialResult == .success {
      return (true, nil)
    }
    guard initialResult != .cannotComplete,
      write.enhancedUIWasEnabled
    else {
      return (false, nil)
    }
    if enhancedUIManagedByBatch {
      return (shouldApply() && apply(write, point: point) == .success, nil)
    }
    guard shouldApply() else { return (false, nil) }
    setEnhancedUserInterface(false, application: write.application)
    defer {
      setEnhancedUserInterface(true, application: write.application)
    }
    return (shouldApply() && apply(write, point: point) == .success, nil)
  }

  func readPosition(_ element: AXUIElement) -> CGPoint? {
    if let positionReader { return positionReader(element) }
    var rawValue: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        element,
        kAXPositionAttribute as CFString,
        &rawValue
      ) == .success,
      let rawValue,
      CFGetTypeID(rawValue) == AXValueGetTypeID()
    else {
      return nil
    }
    var point = CGPoint.zero
    guard AXValueGetValue(rawValue as! AXValue, .cgPoint, &point) else {
      return nil
    }
    return point
  }

  func readFrame(_ element: AXUIElement) -> Rect? {
    if let frameReader { return frameReader(element) }
    if positionReader != nil {
      guard let point = readPosition(element), let size = readSize(element) else { return nil }
      return validatedWindowFrame(Rect(x: point.x, y: point.y, width: size.width, height: size.height))
    }
    return copyWindowFrame(element)
  }

  func readSize(_ element: AXUIElement) -> CGSize? {
    if let sizeReader { return sizeReader(element) }
    var rawValue: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        element,
        kAXSizeAttribute as CFString,
        &rawValue
      ) == .success,
      let rawValue,
      CFGetTypeID(rawValue) == AXValueGetTypeID()
    else {
      return nil
    }
    var size = CGSize.zero
    guard AXValueGetValue(rawValue as! AXValue, .cgSize, &size) else {
      return nil
    }
    return size
  }

  func pointDistance(_ lhs: CGPoint, _ rhs: CGPoint) -> Double {
    abs(lhs.x - rhs.x) + abs(lhs.y - rhs.y)
  }

  private func apply(
    _ write: AsyncPositionWrite,
    point: CGPoint
  ) -> AXError {
    if let positionWriter { return positionWriter(write, point) ? .success : .cannotComplete }
    var point = point
    guard let value = AXValueCreate(.cgPoint, &point) else {
      return .failure
    }
    return MotionSignpost.cause("ax-position") {
      performAccessibilityWrite(on: write.element) {
        AXUIElementSetAttributeValue(write.element, kAXPositionAttribute as CFString, value)
      }
    }
  }

  private func applySizeValue(
    _ write: AsyncPositionWrite,
    size: CGSize
  ) -> AXError {
    if let sizeWriter { return sizeWriter(write, size) ? .success : .cannotComplete }
    var size = size
    guard let value = AXValueCreate(.cgSize, &size) else { return .failure }
    return MotionSignpost.cause("ax-size") {
      performAccessibilityWrite(on: write.element) {
        AXUIElementSetAttributeValue(write.element, kAXSizeAttribute as CFString, value)
      }
    }
  }

  @discardableResult
  func setEnhancedUserInterface(
    _ enabled: Bool,
    application: AXUIElement
  ) -> Bool {
    if let enhancedUIWriter { return enhancedUIWriter(application, enabled) }
    return AXUIElementSetAttributeValue(
      application,
      "AXEnhancedUserInterface" as CFString,
      enabled ? kCFBooleanTrue : kCFBooleanFalse
    ) == .success
  }
}
