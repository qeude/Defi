import CoreGraphics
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
    queue.requestOverview([window(near, distance: 1, width: 40)], landing: false, followsSizes: true)
    queue.requestOverview([window(near, distance: 1)], landing: false, followsSizes: true)
    #expect(queue.due(at: 101, afterLanding: false, warm: []) { _ in picture(at: 100) }.isEmpty)
  }

  /// Captures may light macOS's recording indicator (issue #778): none while someone only types, once the picture shows all but the text.
  @Test func typingSparesPicturesUntilItEnds() {
    var spell = TypingSpell()
    func ended(at now: TimeInterval) -> Bool { spell.noteOther(at: now) }
    #expect(!ended(at: 100), "Nothing was typed")
    #expect(!spell.spares(pictureAt: 102), "Nobody types")
    spell.noteKey()
    #expect(!spell.spares(pictureAt: 100.5), "It may show the title bar of before")
    #expect(spell.spares(pictureAt: 102))
    #expect(ended(at: 120), "The text is captured before a motion")
    #expect(!ended(at: 120.1), "Once")
    spell.noteKey()
    #expect(!ended(at: 121), "A letter between two moves: the picture is recent")
  }

  @Test func onlyPlainKeysAreTyping() throws {
    func ends(_ type: CGEventType, _ flags: CGEventFlags) throws -> Bool {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
      event.flags = flags
      return !isTyping(type, event)
    }
    #expect(try !ends(.keyDown, []) && !ends(.keyDown, .maskShift) && !ends(.flagsChanged, .maskShift) && !ends(.keyUp, .maskCommand))
    #expect(try ends(.keyDown, .maskCommand) && ends(.flagsChanged, .maskControl) && ends(.mouseMoved, []) && ends(.scrollWheel, []))
  }
}
