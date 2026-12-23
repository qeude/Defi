import ApplicationServices
import DefiModel
import Foundation
import Synchronization
import Testing

@testable import DefiMacOS

struct WidthRetryWriteTests {
  private static func frame(_ width: Double) -> Rect { Rect(x: 0, y: 40, width: width, height: 700) }

  @Test(arguments: [
    // Refused: unchanged until patience runs out.
    ([(0, 700), (0.1, 700), (0.25, 700)], 0.25, 700),
    // Accepted once still, also when it took the width and then clamped.
    ([(0, 400), (0.05, 400), (0.1, 400)], 0.1, 400),
    ([(0, 400), (0.05, 500), (0.1, 500), (0.16, 500)], 0.16, 500),
    // Took it and bounced back: refused.
    ([(0, 400), (0.05, 700), (0.25, 700)], 0.25, 700),
    // Late, but before the deadline.
    ([(0, 700), (0.2, 400), (0.25, 400), (0.3, 400)], 0.3, 400),
  ] as [([(Double, Double)], Double, Double)])
  func `An answer is a narrower width that stays, or a refusal at the deadline`(
    reads: [(Double, Double)], answeredAt: Double, width: Double
  ) throws {
    var answer = WidthAnswer(refusedWidth: 700, deadline: 0.25)
    let first = reads.first { answer.observe(Self.frame($0.1), at: $0.0 + 1e-9) }
    #expect(first?.0 == answeredAt && answer.frame?.width == width)
  }

  @Test(arguments: [300.0, 700])
  func `Asking writes one size and reports where the app settled`(enforced: Double) async {
    let width = Mutex(700.0), sizes = Mutex(0)
    let writer = AXFrameAccessibilityWriter(
      positionWriter: { _, _ in
        Issue.record("asking for a width must not move the window")
        return true
      },
      sizeWriter: { _, size in
        sizes.withLock { $0 += 1 }
        width.withLock { $0 = max(Double(size.width), enforced) }
        return true
      },
      sizeReader: { _ in CGSize(width: width.withLock { $0 }, height: 700) },
      positionReader: { _ in CGPoint(x: 0, y: 40) },
      enhancedUIWriter: { _, _ in true })
    let coordinator = AXFrameCoordinator(accessibilityWriter: writer)
    let element = AXUIElementCreateApplication(-1), id = WindowID(rawValue: 1)
    let binding = BorderGeometryReadTarget(
      windowID: id, processID: -1, application: element, element: element, bindingRevision: 0)
    let answer = await withCheckedContinuation { continuation in
      coordinator.askWidth(400, refusedWidth: 700, binding: binding, enhancedUIWasEnabled: false) {
        continuation.resume(returning: $0)
      }
    }
    #expect(answer?.width == max(400, enforced))
    #expect(sizes.withLock { $0 } == 1)
    #expect(coordinator.completedSize(for: id).map { Double($0.width) } == answer?.width)
  }
}
