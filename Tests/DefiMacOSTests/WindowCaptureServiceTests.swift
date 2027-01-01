import CoreGraphics
import DefiModel
import Synchronization
import Testing
@testable import DefiMacOS

struct WindowCaptureServiceTests {
  @Test func compositeCaptureUsesTheLiveFrameAndRetriesWhenTheWindowMoves() throws {
    let image = try makeImage(red: 0.2, green: 0.4, blue: 0.6)
    let old = Rect(x: 0, y: 40, width: 100, height: 50)
    let moved = Rect(x: 24, y: 40, width: 100, height: 50)
    var frames = [old, moved, moved, moved]
    var rects: [CGRect] = []
    let accepted = stableCompositeCapture(number: 7, composite: { _, rect in
      rects.append(rect)
      return image
    }, frame: { frames.removeFirst() })
    #expect(accepted?.frame == moved)
    #expect(rects.map(\.minX) == [0, 24])

    frames = [old, moved, moved, old]
    let rejected = stableCompositeCapture(number: 7, composite: { _, _ in image },
      frame: { frames.removeFirst() })
    #expect(rejected?.frame == nil)
  }

  @Test func captureServiceCarriesBackdropClassificationInTheStoredPicture() throws {
    let direct = try makeImage(red: 0.2, green: 0.2, blue: 0.2)
    let composite = try makeImage(red: 0.9, green: 0.9, blue: 0.9)
    let frame = Rect(x: 0, y: 0, width: 100, height: 50)
    let id = WindowID(rawValue: 7)
    let calls = Mutex((direct: 0, composite: 0))
    let compositeFails = Mutex(false)
    let store = WindowCaptureStore()
    let service = WindowCaptureService(
      direct: { _ in
        calls.withLock { $0.direct += 1 }
        return [direct]
      },
      composite: { _, _ in
        calls.withLock { $0.composite += 1 }
        return compositeFails.withLock { $0 } ? nil : composite
      },
      nativeFrame: { _ in frame },
      isFullyOnScreen: { _ in true },
      store: store)

    guard case .image(let first) = service.capture(number: 7, id: id, processID: 42,
      fallbackFrame: frame)
    else {
      Issue.record("Expected a captured image")
      return
    }
    #expect(first.mode == .composited)
    #expect(first.backdropRequired == true)
    let picture = try #require(windowPicture(first))
    #expect(picture.needsCornerClip)
    store.setPicture(picture, for: RibbonProxyRefresh(
      id: id, appID: "com.example.glass", processID: 42, frame: frame, distance: 0))

    guard case .image(let second) = service.capture(number: 7, id: id, processID: 42,
      fallbackFrame: frame)
    else {
      Issue.record("Expected a second captured image")
      return
    }
    #expect(second.mode == .composited)
    #expect(second.backdropRequired == true)
    #expect(calls.withLock { $0 } == (direct: 2, composite: 2))

    let beforeFailure = calls.withLock { $0 }
    compositeFails.withLock { $0 = true }
    guard case .preserved = service.capture(number: 7, id: id, processID: 42,
      fallbackFrame: frame)
    else {
      Issue.record("Expected the existing composited picture to be preserved")
      return
    }
    #expect(calls.withLock { $0 } == (direct: beforeFailure.direct, composite: beforeFailure.composite + 2))
  }

  @Test func aCaptureTheCallerJustMadeIsNotMadeAgain() throws {
    let image = try makeImage(red: 0.2, green: 0.2, blue: 0.2)
    let frame = Rect(x: 0, y: 0, width: 100, height: 50), id = WindowID(rawValue: 7)
    let calls = Mutex(0)
    let store = WindowCaptureStore()
    let service = WindowCaptureService(
      direct: { _ in
        calls.withLock { $0 += 1 }
        return [image]
      },
      composite: { _, _ in image }, nativeFrame: { _ in frame }, isFullyOnScreen: { _ in true }, store: store)
    // The first capture of a window reads its backdrop, which needs a second direct one.
    guard case .image(let first) = service.capture(number: 7, id: id, processID: 42, fallbackFrame: frame,
      taken: image)
    else {
      Issue.record("Expected a captured image")
      return
    }
    #expect(first.backdropRequired == false && calls.withLock { $0 } == 1)
    store.setPicture(try #require(windowPicture(first)), for: RibbonProxyRefresh(
      id: id, appID: "com.example.opaque", processID: 42, frame: frame, distance: 0))
    guard case .image(let second) = service.capture(number: 7, id: id, processID: 42, fallbackFrame: frame,
      taken: image)
    else {
      Issue.record("Expected a captured image")
      return
    }
    #expect(second.frame == frame && calls.withLock { $0 } == 1)
  }

  @Test func aWindowOffScreenKeepsItsPictureInsteadOfTheDesktopBehindIt() throws {
    let own = try makeImage(red: 0.2, green: 0.2, blue: 0.2)
    let desktop = try makeImage(red: 0.9, green: 0.9, blue: 0.9)
    let frame = Rect(x: 0, y: 0, width: 100, height: 50)
    let id = WindowID(rawValue: 7)
    let hidden = Mutex(false)
    let store = WindowCaptureStore()
    let service = WindowCaptureService(
      direct: { _ in hidden.withLock { $0 } ? nil : [own] },
      composite: { _, _ in hidden.withLock { $0 } ? desktop : own },
      nativeFrame: { _ in hidden.withLock { $0 } ? nil : frame },
      isFullyOnScreen: { _ in true },
      store: store)
    func capture() -> WindowCaptureResult {
      service.capture(number: 7, id: id, processID: 42, fallbackFrame: frame)
    }

    guard case .image(let shot) = capture() else {
      Issue.record("Expected a captured image")
      return
    }
    store.setPicture(try #require(windowPicture(shot)), for: RibbonProxyRefresh(
      id: id, appID: "com.example.hidden", processID: 42, frame: frame, distance: 0))

    hidden.withLock { $0 = true }
    guard case .preserved = capture() else {
      Issue.record("Expected the picture taken before the window left")
      return
    }
  }

  @Test func aCaptureOvertakenByAMotionNeverReadsTheCompositor() throws {
    let own = try makeImage(red: 0.2, green: 0.2, blue: 0.2), overlay = try makeImage(red: 0.9, green: 0.9, blue: 0.9)
    let frame = Rect(x: 0, y: 0, width: 100, height: 50), id = WindowID(rawValue: 7)
    let store = WindowCaptureStore()
    let service = WindowCaptureService(direct: { _ in [own] }, composite: { _, _ in overlay },
      nativeFrame: { _ in frame }, isFullyOnScreen: { _ in true }, store: store)
    let request = RibbonProxyRefresh(id: id, appID: "com.example.moving", processID: 42, frame: frame, distance: 0)
    func capture(moving: Bool) -> WindowCaptureResult {
      service.captureNearMotion(number: 7, id: id, processID: 42, fallbackFrame: frame, isMoving: { moving })
    }

    guard case .image(let undecided) = capture(moving: true) else {
      Issue.record("Expected the window's own pixels")
      return
    }
    #expect(undecided.mode == .windowServer && undecided.backdropRequired == nil)

    store.setPicture(try #require(windowPicture(undecided.withBackdropRequired(true))), for: request)
    guard case .preserved = capture(moving: true) else {
      Issue.record("Expected the picture taken before the motion")
      return
    }
    guard case .image(let still) = capture(moving: false) else {
      Issue.record("Expected a composited image")
      return
    }
    #expect(still.mode == .composited && still.backdropRequired == true)
  }

  @Test func contentThatChangesDuringTheProbeIsNotABackdrop() throws {
    let frames = [try makeImage(red: 0.2, green: 0.2, blue: 0.2), try makeImage(red: 0.9, green: 0.9, blue: 0.9)]
    let frame = Rect(x: 0, y: 0, width: 100, height: 50)
    let directCalls = Mutex(0)
    let service = WindowCaptureService(
      direct: { _ in directCalls.withLock { count in defer { count += 1 }; return [frames[count % 2]] } },
      composite: { _, _ in frames[1] },
      nativeFrame: { _ in frame },
      isFullyOnScreen: { _ in true },
      store: WindowCaptureStore())

    guard case .image(let shot) = service.capture(number: 7, id: WindowID(rawValue: 7),
      processID: 42, fallbackFrame: frame)
    else {
      Issue.record("Expected a captured image")
      return
    }
    #expect(shot.mode == .windowServer)
    #expect(shot.backdropRequired == false)
  }


  @Test func aWindowWithItsOwnAlphaKeepsItsDirectCapture() throws {
    let direct = try makeImage(red: 0.2, green: 0.2, blue: 0.2, alpha: 0.85)
    let composite = try makeImage(red: 0.9, green: 0.9, blue: 0.9)
    let frame = Rect(x: 0, y: 0, width: 100, height: 50)
    let service = WindowCaptureService(
      direct: { _ in [direct] },
      composite: { _, _ in composite },
      nativeFrame: { _ in frame },
      isFullyOnScreen: { _ in true },
      store: WindowCaptureStore())

    guard case .image(let shot) = service.capture(number: 7, id: WindowID(rawValue: 7),
      processID: 42, fallbackFrame: frame)
    else {
      Issue.record("Expected a captured image")
      return
    }
    #expect(shot.mode == .windowServer)
    #expect(shot.backdropRequired == false)
  }
}

private func makeImage(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) throws -> CGImage {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))
  context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
  return try #require(context.makeImage())
}
