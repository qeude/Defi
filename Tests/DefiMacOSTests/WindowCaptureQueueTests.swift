import DefiModel
import Foundation
import Testing
@testable import DefiMacOS

struct WindowCaptureQueueTests {
  private let near = WindowID(rawValue: 1), far = WindowID(rawValue: 2), unseen = WindowID(rawValue: 3)

  private func window(_ id: WindowID, distance: Double, width: Double = 100) -> RibbonProxyRefresh {
    RibbonProxyRefresh(id: id, appID: "app", processID: 42,
      frame: Rect(x: 0, y: 0, width: width, height: 50), distance: distance)
  }

  private func picture(at time: TimeInterval) -> WindowPicture {
    WindowPicture(contents: NSObject(), size: CGSize(width: 100, height: 50), capturedAt: time)
  }

  /// The strip notes its windows, at their real distances, while the opening zoom holds the capture pass back.
  @Test(arguments: [true, false])
  func overviewCardsBeyondTheScreenEdgeAreRefreshedOncePerOpening(canCaptureDirect: Bool) {
    var queue = WindowCaptureQueue(canCaptureDirect: canCaptureDirect)
    let strip = [window(near, distance: 0), window(far, distance: 2_000), window(unseen, distance: 100_000)]
    queue.note(strip)
    queue.requestOverview([window(near, distance: 0), window(far, distance: 0)], landing: true)
    queue.note(strip)

    var pictures = [near: picture(at: 90), far: picture(at: 90), unseen: picture(at: 90)]
    func due(at now: TimeInterval, afterLanding: Bool = true) -> Set<WindowID> {
      Set(queue.due(at: now, afterLanding: afterLanding, warm: []) { pictures[$0] }.map(\.id))
    }
    #expect(due(at: 100) == [near, far], "Both cards in view are ten seconds old; the third is not shown")

    for id in [near, far] { queue.attempted(id) }
    pictures[near] = picture(at: 100)
    #expect(due(at: 101).isEmpty, "One attempt per opening, even when the far window kept its old picture")

    guard canCaptureDirect else { return }
    queue.requestOverview([window(near, distance: 0)], landing: true)
    #expect(due(at: 101).isEmpty, "A card one second old is fresh enough")
    #expect(due(at: 110, afterLanding: false).isEmpty, "And nothing is left to capture once it ages")
  }

  /// With animations off, only the Overview's idle warming notes the windows.
  @Test func aResizedWindowIsNotCapturedAtEveryWarming() {
    var queue = WindowCaptureQueue(canCaptureDirect: true)
    queue.requestOverview([window(near, distance: 1, width: 40)], landing: false)
    queue.requestOverview([window(near, distance: 5)], landing: false)
    #expect(queue.due(at: 101, afterLanding: false, warm: []) { _ in picture(at: 100) }.isEmpty)
    #expect(queue.windows.map(\.distance) == [1], "The strip decides the distance")
  }
}
