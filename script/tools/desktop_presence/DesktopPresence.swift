// Tells whether a person is using this Mac, for script/desktop_lock.sh --idle.
// Usage: script/dev.sh desktop-presence                    prints "SECONDS_SINCE_HUMAN_INPUT free|locked"
//        script/dev.sh desktop-presence watch OWNER TARGET MARKER
//          prints "ready", then on human input creates MARKER, signals TARGET and exits; also exits with OWNER.
// macOS counts the events tests post as activity too. Hardware events carry no source process, so `watch`
// tells them apart, and records when the last person was seen for the runs that follow.
import CoreGraphics
import Foundation

private struct Seen: Codable {
  var human: Double
  /// Input up to here was watched: any later than `human` came from a test.
  var watchedUntil: Double
}

private let stateURL = FileManager.default.homeDirectoryForCurrentUser
  .appendingPathComponent("Library/Caches/Defi/desktop-presence.json")

private func lastHumanInput() -> Double {
  let input = Date().timeIntervalSince1970
    - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
  guard let data = try? Data(contentsOf: stateURL), let seen = try? JSONDecoder().decode(Seen.self, from: data),
    input <= seen.watchedUntil else { return input }
  return seen.human
}

private func locked() -> Bool {
  guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
  return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey as String] as? Bool != true
}

private final class Watch: @unchecked Sendable {
  let owner: pid_t, target: pid_t, marker: String
  var seen: Seen
  var travel: Int64 = 0

  init(owner: pid_t, target: pid_t, marker: String) {
    (self.owner, self.target, self.marker) = (owner, target, marker)
    seen = Seen(human: lastHumanInput(), watchedUntil: 0)
  }

  func save() {
    seen.watchedUntil = Date().timeIntervalSince1970
    try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(seen).write(to: stateURL, options: .atomic)
  }

  func observe(_ type: CGEventType, _ event: CGEvent) {
    guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
    if type == .mouseMoved {
      // A desk bump moves the pointer a few points; a person moves it further.
      travel += abs(event.getIntegerValueField(.mouseEventDeltaX)) + abs(event.getIntegerValueField(.mouseEventDeltaY))
      guard travel > 20 else { return }
    }
    seen.human = Date().timeIntervalSince1970
    save()
    FileManager.default.createFile(atPath: marker, contents: nil)
    kill(target, SIGTERM)
    exit(0)
  }
}

public enum DesktopPresence {
  public static func main(_ arguments: [String]) throws {
    if arguments.isEmpty {
      print(Int(Date().timeIntervalSince1970 - lastHumanInput()), locked() ? "locked" : "free")
      return
    }
    guard arguments.count == 4, arguments[0] == "watch", let owner = pid_t(arguments[1]), let target = pid_t(arguments[2])
    else { throw PresenceError(description: "usage: desktop-presence [watch OWNER TARGET MARKER]") }
    let watch = Watch(owner: owner, target: target, marker: arguments[3])
    let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .mouseMoved]
    guard let tap = CGEvent.tapCreate(
      tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
      eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) },
      callback: { _, type, event, context in
        let watch = Unmanaged<Watch>.fromOpaque(context!).takeUnretainedValue()
        if type != .tapDisabledByTimeout, type != .tapDisabledByUserInput { watch.observe(type, event) }
        return Unmanaged.passUnretained(event)
      }, userInfo: Unmanaged.passUnretained(watch).toOpaque())
    else { throw PresenceError(description: "cannot watch input: grant Accessibility to the app running this command") }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    let tick = Timer(timeInterval: 0.5, repeats: true) { _ in
      if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
      watch.save()
      if kill(watch.owner, 0) != 0 { exit(0) }
    }
    RunLoop.main.add(tick, forMode: .common)
    watch.seen.human = lastHumanInput()  // read again: input before the tap existed never reaches it
    watch.save()
    print("ready")
    fflush(stdout)
    withExtendedLifetime(watch) { CFRunLoopRun() }
  }
}

struct PresenceError: Error, CustomStringConvertible { let description: String }
