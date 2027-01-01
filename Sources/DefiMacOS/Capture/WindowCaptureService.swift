import CoreGraphics
import DefiModel
import Foundation

struct WindowCaptureImage: @unchecked Sendable {
  let image: CGImage
  let frame: Rect
  let mode: WindowCaptureMode
  let backdropRequired: Bool?

  func withBackdropRequired(_ required: Bool?) -> WindowCaptureImage {
    WindowCaptureImage(image: image, frame: frame, mode: mode, backdropRequired: required)
  }
}

enum WindowCaptureResult: @unchecked Sendable {
  case image(WindowCaptureImage)
  case preserved
  case failed
}

func windowCaptureFramesMatch(_ first: Rect, _ second: Rect) -> Bool {
  abs(first.x - second.x) <= 0.5 && abs(first.y - second.y) <= 0.5
    && abs(first.width - second.width) <= 0.5 && abs(first.height - second.height) <= 0.5
}

/// Crops the compositor at the window's live frame. AX applies size and position
/// separately, so the frame is read again after the capture and discarded if it moved.
func stableCompositeCapture(
  number: CGWindowID,
  composite: (CGWindowID, CGRect) -> CGImage?,
  frame: () -> Rect?,
  accepts: (Rect) -> Bool = { _ in true }
) -> (image: CGImage, frame: Rect)? {
  for _ in 0..<2 {
    guard let before = frame(), accepts(before),
      let image = composite(
        number, CGRect(x: before.x, y: before.y, width: before.width, height: before.height)),
      let after = frame(), accepts(after), windowCaptureFramesMatch(before, after),
      ribbonProxyCapturedPoints(image, native: before) != nil
    else { continue }
    return (image, before)
  }
  return nil
}

/// Captures one window by its own pixels, or through the compositor when the app needs
/// the backdrop behind it. The previous picture carries that classification, so another
/// capture source only has to provide the frame and image suppliers.
struct WindowCaptureService: Sendable {
  let direct: WindowCaptureDirect?
  let composite: WindowCaptureComposite?
  /// Nil while the window is off screen: a composite would capture what lies behind it.
  let nativeFrame: @Sendable (WindowID) -> Rect?
  let isFullyOnScreen: @Sendable (Rect) -> Bool
  let store: WindowCaptureStore

  var canCapture: Bool { direct != nil || composite != nil }
  var canCaptureDirect: Bool { direct != nil }

  /// `taken` is a direct capture the caller just made of the window at `fallbackFrame`, used instead of making another.
  func capture(
    number: CGWindowID,
    id: WindowID,
    processID: Int32,
    fallbackFrame: Rect,
    taken: CGImage? = nil
  ) -> WindowCaptureResult {
    let taken = taken.map {
      WindowCaptureImage(image: $0, frame: fallbackFrame, mode: .windowServer,
        backdropRequired: nil)
    }
    let previous = store.picture(id).flatMap { $0.processID == processID ? $0 : nil }
    if previous?.backdropRequired == true {
      if let image = compositeImage(number: number, id: id) {
        return .image(image.withBackdropRequired(true))
      }
      return .preserved
    }
    if previous?.backdropRequired == false {
      if let image = taken ?? directImage(number: number, id: id, fallbackFrame: fallbackFrame) {
        return .image(image.withBackdropRequired(false))
      }
      if let image = compositeImage(number: number, id: id) {
        return .image(image.withBackdropRequired(false))
      }
      return .preserved
    }
    if let direct = taken ?? directImage(number: number, id: id, fallbackFrame: fallbackFrame) {
      if !ribbonProxyImageHasOpaqueInterior(direct.image) {
        return .image(direct.withBackdropRequired(false))
      }
      if let composite = compositeImage(number: number, id: id),
        composite.image.width == direct.image.width, composite.image.height == direct.image.height,
        let again = directImage(number: number, id: id, fallbackFrame: fallbackFrame),
        again.image.width == direct.image.width, again.image.height == direct.image.height
      {
        // Content that changed between the two direct captures would read as a backdrop.
        let required = !ribbonProxyImageNeedsBackdrop(direct.image, again.image)
          && ribbonProxyImageNeedsBackdrop(direct.image, composite.image)
        return .image((required ? composite : direct).withBackdropRequired(required))
      }
      return .image(direct)
    }
    if let composite = compositeImage(number: number, id: id) {
      return .image(composite)
    }
    return previous == nil ? .failed : .preserved
  }

  /// A capture a motion may overtake. The compositor shows the overlay or nothing where a moving window was: read then,
  /// an opaque window passed for one that needs its backdrop, and its picture was empty.
  func captureNearMotion(number: CGWindowID, id: WindowID, processID: Int32, fallbackFrame: Rect,
    isMoving: () -> Bool) -> WindowCaptureResult {
    guard let previous = store.picture(id), previous.processID == processID, previous.backdropRequired == true else {
      return WindowCaptureService(direct: direct, composite: nil, nativeFrame: nativeFrame,
        isFullyOnScreen: isFullyOnScreen, store: store)
        .capture(number: number, id: id, processID: processID, fallbackFrame: fallbackFrame)
    }
    guard !isMoving() else { return .preserved }
    let result = capture(number: number, id: id, processID: processID, fallbackFrame: fallbackFrame)
    return isMoving() ? .preserved : result
  }

  private func directImage(number: CGWindowID, id: WindowID, fallbackFrame: Rect) -> WindowCaptureImage? {
    guard let direct, let images = direct([number]), images.count == 1 else { return nil }
    return WindowCaptureImage(image: images[0], frame: nativeFrame(id) ?? fallbackFrame,
      mode: .windowServer, backdropRequired: nil)
  }

  private func compositeImage(number: CGWindowID, id: WindowID) -> WindowCaptureImage? {
    guard let composite,
      let captured = stableCompositeCapture(
        number: number,
        composite: composite,
        frame: { nativeFrame(id) },
        accepts: isFullyOnScreen)
    else { return nil }
    return WindowCaptureImage(image: captured.image, frame: captured.frame,
      mode: .composited, backdropRequired: nil)
  }
}

private func windowCaptureFrameFullyOnScreen(_ frame: Rect) -> Bool {
  RibbonProxyStore.shared.screen(containing: frame).map { screen in
    frame.x >= screen.frame.x - 0.5
      && frame.x + frame.width <= screen.frame.x + screen.frame.width + 0.5
      && frame.y >= screen.frame.y - 0.5
      && frame.y + frame.height <= screen.frame.y + screen.frame.height + 0.5
  } ?? false
}

private func windowCaptureShownFrame(_ id: WindowID) -> Rect? {
  RibbonProxyStore.shared.readUnlessOverviewOpens {
    CGWindowID(exactly: id.rawValue)
      .flatMap { ribbonProxyWindowDescriptions([$0]).first { $0.cgWindowIsOnscreen }?.cgWindowRect }
  }
}

let windowCaptureService = WindowCaptureService(
  direct: windowCaptureDirect,
  composite: windowCaptureComposite,
  nativeFrame: windowCaptureShownFrame,
  isFullyOnScreen: windowCaptureFrameFullyOnScreen,
  store: .shared)

// Runs on the navigation actor: no composite, whose retries would hold key intake; a
// window that needs its backdrop keeps its previous picture.
let spawnedWindowCaptureService = WindowCaptureService(
  direct: windowCaptureDirectSpawned,
  composite: nil,
  nativeFrame: windowCaptureShownFrame,
  isFullyOnScreen: windowCaptureFrameFullyOnScreen,
  store: .shared)
