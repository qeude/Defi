import CoreGraphics
import DefiModel
import Foundation
import Synchronization
import Testing
@testable import DefiMacOS

struct WindowCaptureQueueTests {
  private let near = WindowID(rawValue: 1), far = WindowID(rawValue: 2), unseen = WindowID(rawValue: 3)

  private func window(_ id: WindowID, distance: Double) -> RibbonProxyRefresh {
    RibbonProxyRefresh(id: id, appID: "app", processID: 42,
      frame: Rect(x: 0, y: 0, width: 100, height: 50), distance: distance)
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
      Set(queue.due(at: now, afterLanding: afterLanding) { pictures[$0] }.map(\.id))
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

  /// Captures may light macOS's recording indicator (issue #778): typing, pointing and scrolling ask for none, and
  /// whatever can start a motion does, before it starts.
  @Test func onlyInputThatMayStartAMotionAsksForPictures() throws {
    let signs = Mutex<[TimeInterval?]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, scrollGestureModifierBits: 0, scrollGestureFingers: 3,
      systemSwipes: { _ in (false, false) }, deliver: { _ in }, deliverOverview: { _ in },
      deliverPointerMotion: { _ in }, tapReenabled: { _ in }, motionSign: { age in signs.withLock { $0.append(age) } },
      secureInputEnabled: { false })
    func signed(_ body: () throws -> Void) rethrows -> [TimeInterval?] {
      signs.withLock { $0 = [] }
      try body()
      return signs.withLock { $0 }
    }
    func key(_ code: CGKeyCode, _ type: CGEventType = .keyDown, _ flags: CGEventFlags = []) throws -> [TimeInterval?] {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      event.type = type
      event.flags = flags
      return signed { _ = monitor.handle(type: type, event: event) }
    }
    #expect(try key(0).isEmpty, "A letter")
    #expect(try key(56, .flagsChanged, .maskShift).isEmpty, "A capital")
    #expect(try key(36).isEmpty, "A new line")
    #expect(try key(55, .flagsChanged, .maskCommand).isEmpty && key(8, .keyDown, .maskCommand).isEmpty, "Copying")
    #expect(try key(14, .keyDown, .maskAlternate).isEmpty, "An accent")
    #expect(try key(48, .keyDown, .maskCommand) == [nil], "Command-Tab")
    #expect(try key(45, .keyDown, .maskCommand) == [nil] && key(45).isEmpty, "Command-N, and the letter")
    #expect(try key(49, .keyDown, [.maskCommand, .maskAlternate]) == [nil], "A launcher's shortcut")

    #expect(try key(38, .keyDown, .maskAlternate).isEmpty, "Another app's shortcut, the first time")
    motionShortcuts.withLock { $0.motionBegan(at: ProcessInfo.processInfo.systemUptime) }
    #expect(try key(38, .keyDown, .maskAlternate) == [nil], "Once a motion followed it")
    #expect(try key(14, .keyDown, .maskAlternate).isEmpty && key(38).isEmpty, "Not the others, nor its letter")
    motionShortcuts.withLock { $0.motionBegan(at: ProcessInfo.processInfo.systemUptime + 1) }
    #expect(try key(38, .keyDown, .maskAlternate) == [nil] && key(14, .keyDown, .maskAlternate).isEmpty, "A motion too late to be its own")
    motionShortcuts.withLock { $0 = MotionShortcuts() }

    let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
    #expect(signed { _ = monitor.handle(type: .leftMouseDown, event: click) } == [nil])

    func land(_ fingers: Int, at seconds: Double) throws -> [TimeInterval?] {
      let event = try #require(CGEvent(source: nil))
      event.timestamp = UInt64(seconds * 1_000_000_000)
      return signed {
        monitor.follow(event, touches: (0..<fingers).map { (id: $0, position: CGPoint(x: 0.3 + Double($0) * 0.1, y: 0.5)) },
          aspect: 1, modifierBits: 0, announcedModifierBits: 0)
      }
    }
    #expect(try land(2, at: 100).isEmpty, "Two fingers scroll")
    #expect(try land(3, at: 200) == [0.5], "Three swipe the strip")
    #expect(try land(3, at: 200.0002).isEmpty, "Once, as they land")
  }

  @Test func thePointerAnnouncesAClickOnlyOverAnotherWindow() {
    let signs = Mutex<[UInt64]>([])
    let monitor = InputMonitor(
      bindings: [:], userInputTracker: UserInputTracker(), pointerMotionTracker: PointerMotionTracker(),
      tracksPointerWindowTransitions: false, deliver: { _ in }, deliverOverview: { _ in }, deliverPointerMotion: { _ in },
      tapReenabled: { _ in }, pointerSigned: { id in signs.withLock { $0.append(id.rawValue) } },
      windowAt: { $0.x == 0 ? nil : WindowID(rawValue: 910_000 + UInt64($0.x)) }, secureInputEnabled: { false })
    let focused = RibbonProxyPresenter.focusedWindow.exchange(910_001, ordering: .relaxed)
    defer { RibbonProxyPresenter.focusedWindow.store(focused, ordering: .relaxed) }
    func moved(over window: Double, at time: TimeInterval) -> [UInt64] {
      signs.withLock { $0 = [] }
      monitor.notePointer(at: CGPoint(x: window, y: 0), timestamp: time)
      return signs.withLock { $0 }
    }
    #expect(moved(over: 1, at: 100).isEmpty, "The window worked in")
    #expect(moved(over: 2, at: 100.1) == [910_002], "Its neighbour")
    #expect(moved(over: 2, at: 100.2).isEmpty, "Still there")
    #expect(moved(over: 2, at: 105) == [910_002], "Moving again after a pause")
    #expect(moved(over: 0, at: 105.1).isEmpty, "The desktop")
  }

  @Test func theWindowWorkedInAgesFasterThanThoseBesideIt() {
    #expect(!windowPictureIsDue(age: 2, isFrontmost: true) && windowPictureIsDue(age: 3, isFrontmost: true))
    #expect(!windowPictureIsDue(age: 3, isFrontmost: false) && windowPictureIsDue(age: 7, isFrontmost: false))
    #expect(windowPictureIsDue(age: 1, isFrontmost: false, maximumAge: 0.5))
  }
}
