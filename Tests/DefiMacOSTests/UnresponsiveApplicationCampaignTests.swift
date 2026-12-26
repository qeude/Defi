import ApplicationServices
import DefiConfig
import DefiModel
import Synchronization
import Testing
@testable import DefiMacOS

/// Five apps that hang, answer slowly, refuse, recover, open and close windows, and quit in a fixed random order.
/// One app at a time waits, so its reads cost the same virtual time on whichever thread they run.
final class UnresponsiveApplicationCampaignTests: Sendable {
  enum Mode: CaseIterable { case healthy, slow, refusing, hung, hangingAfterItsList }

  struct App {
    var mode = Mode.healthy
    var windows: [WindowID] = []
    var quit = false
    var lists = 0, attributes = 0, timeouts = 0
  }

  struct World {
    var time = 0.0
    var spent: [UInt: Double] = [:]
    var apps: [pid_t: App] = [:]
    var windows: [WindowID: Window] = [:]
    var ownersByHash: [UInt: WindowID] = [:]

    /// One read by the current thread; false when the app gave no answer.
    mutating func read(_ pid: pid_t, list: Bool = false) -> Bool {
      let mode = apps[pid]!.mode
      let waits = mode == .hung || mode == .hangingAfterItsList && !list
      if waits { apps[pid]!.timeouts += 1 }
      spent[UnresponsiveApplicationCampaignTests.currentThread, default: 0] += waits ? 0.05 : mode == .slow ? 0.02 : 0
      return !waits && mode != .refusing
    }
  }

  private let world = Mutex(World())
  fileprivate static var currentThread: UInt { UInt(bitPattern: pthread_self()) }

  private static func element(_ id: WindowID) -> AXUIElement {
    AXUIElementCreateApplication(-60_000 - pid_t(id.rawValue))
  }

  private func open(_ pid: pid_t, _ index: Int) {
    let id = WindowID(rawValue: 4_100 + UInt64(index))
    let window = Window(
      id: id, appID: "measurement", title: "window-\(index)",
      frame: Rect(x: Double(index * 7), y: 40, width: 400 + Double(index), height: 300),
      role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: pid)
    let hash = CFHash(Self.element(id))
    world.withLock {
      $0.windows[id] = window
      $0.ownersByHash[hash] = id
      $0.apps[pid, default: App()].windows.append(id)
    }
  }

  private func access() -> DiscoveryMeasurementAccess {
    var access = DiscoveryMeasurementAccess(
      now: { [self] in world.withLock { $0.time + $0.spent[Self.currentThread, default: 0] } },
      applicationWindows: { [self] _, pid in
        let ids: [WindowID]? = world.withLock {
          $0.apps[pid]!.lists += 1
          return $0.read(pid, list: true) ? $0.apps[pid]!.windows : nil
        }
        return ids?.map(Self.element)
      },
      windowAttributes: { [self] element, pid in
        let hash = CFHash(element)
        return world.withLock { world in
          world.apps[pid]!.attributes += 1
          guard world.read(pid), let window = world.ownersByHash[hash].flatMap({ world.windows[$0] }) else {
            return AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil)
          }
          return AXWindowAttributes(
            minimized: false, frame: window.frame, title: window.title, role: window.role,
            subrole: window.subrole, modal: false)
        }
      },
      relationships: { _ in (nil, []) })
    access.cachedWindowState = { [self] element in
      let hash = CFHash(element)
      return world.withLock {
        let id = $0.ownersByHash[hash]!, pid = $0.windows[id]!.processID!
        guard $0.read(pid) else { return (.cannotComplete, nil) }
        return $0.apps[pid]!.windows.contains(id) ? (.success, false) : (.invalidUIElement, nil)
      }
    }
    access.snapshotCGWindows = { [self] in
      world.withLock { world in
        world.apps.sorted { $0.key < $1.key }.flatMap(\.value.windows).map {
          let window = world.windows[$0]!
          return .test(
            id: CGWindowID($0.rawValue), processID: window.processID!, title: window.title, frame: window.frame)
        }
      }
    }
    access.nativeFocus = { _ in nil }
    access.leftMouseButtonDown = { false }
    return access
  }

  /// Seed 12 reaches every mode, both recoveries, opens, closes and quits in 40 steps.
  @MainActor @Test(arguments: [12] as [UInt64])
  func windowsSurviveAnyMixOfHangsAndRecoveries(seed: UInt64) {
    var rng = CampaignRandom(state: seed)
    let platform = makeTestPlatform()
    defer { withExtendedLifetime(platform) {} }
    let engine = platform.snapshotEngine
    let config = Config(rules: [Rule(appID: "measurement", window: .forceTiled)])
    let pids: [pid_t] = [41, 42, 43, 44, 45]
    var opened = 0
    for pid in pids {
      for _ in 0..<3 {
        open(pid, opened)
        opened += 1
      }
    }
    engine.discoveryMeasurementAccess = access()
    engine.readApplicationFacts = { [self] pid, _ in
      RunningApplicationFacts(
        terminated: world.withLock { $0.apps[pid]?.quit ?? true }, regular: true,
        bundleIdentifier: "measurement", localizedName: nil)
    }
    let start = world.withLock { $0 }
    engine.primeCachedWindows(
      processIDs: Set(pids), appID: { _ in "measurement" },
      windows: start.windows.values.sorted { $0.id.rawValue < $1.id.rawValue },
      elementsByID: Dictionary(uniqueKeysWithValues: start.windows.keys.map { ($0, Self.element($0)) }),
      applicationWindows: start.apps.mapValues { $0.windows.map(Self.element) })
    engine.overviewPresentationActive = true

    var known = Set(start.windows.keys)
    var closedAt: [WindowID: Double] = [:]
    var settlesBy: [pid_t: Double] = [:]
    var reported = Set<pid_t>()
    var history: [String] = []

    func report(_ pid: pid_t, _ kind: PlatformEventKind = .windows) {
      reported.insert(pid)
      engine.recordObservation(kind, processID: pid)
    }

    func check(_ now: Double) {
      let apps = world.withLock { $0.apps }
      for id in known {
        if let closed = closedAt[id] { #expect(now - closed <= 0.75, "\(id) outlived its close: \(history)") }
      }
      for (pid, app) in apps where !app.quit && app.mode == .healthy && now >= settlesBy[pid, default: 0] {
        let mine = known.filter { id in world.withLock { $0.windows[id]!.processID == pid } }
        #expect(mine == Set(app.windows), "\(pid) did not settle: \(history)")
      }
    }

    func pass() {
      let before = world.withLock { $0 }
      let due = onNavigationActor { platform.dueWindowDiscoveryRetryProcessIDs(now: before.time) }
      let windows = Set(engine.snapshot(config: config, forceFullWindowRefresh: false).windows.map(\.id))
      let after = world.withLock {
        $0.time += $0.spent.values.reduce(0, +)
        $0.spent = [:]
        return $0
      }
      for (pid, app) in after.apps where !app.quit {
        let previous = before.apps[pid]!
        #expect(Set(app.windows).intersection(known).isSubset(of: windows), "\(pid) lost a window: \(history)")
        #expect(
          app.timeouts - previous.timeouts <= (reported.union(due).contains(pid) ? 1 : 0),
          "\(pid) held up a pass: \(history)")
        if app.mode == .healthy, before.time >= settlesBy[pid, default: 0] {
          let isRead = reported.contains(pid)
          #expect(app.lists - previous.lists == (isRead ? 1 : 0), "\(pid): \(history)")
          #expect(app.attributes - previous.attributes == (isRead ? app.windows.count : 0), "\(pid): \(history)")
        }
      }
      known = windows
      reported = []
      check(before.time)
    }

    func advance(to end: Double) {
      var passes = 0
      while let due = onNavigationActor({ platform.nextWindowDiscoveryRetryAt }), due <= max(end, world.withLock { $0.time }) {
        world.withLock { $0.time = max($0.time, due) }
        pass()
        passes += 1
        guard passes < 40 else {
          Issue.record("the retries never let go: \(history)")
          break
        }
      }
      world.withLock { $0.time = max($0.time, end) }
      check(world.withLock { $0.time })
    }

    for _ in 0..<40 {
      let apps = world.withLock { $0.apps }
      let pid = pids.filter { !apps[$0]!.quit }.randomElement(using: &rng)!
      let app = apps[pid]!
      let now = world.withLock { $0.time }
      let anotherWaits = apps.contains { $0.key != pid && ![.healthy, .refusing].contains($0.value.mode) }
      switch Int.random(in: 0..<100, using: &rng) {
      case ..<40 where app.mode == .healthy:
        let mode = anotherWaits ? .refusing : Mode.allCases.dropFirst().randomElement(using: &rng)!
        history.append("\(now) \(pid) \(mode)")
        world.withLock { $0.apps[pid]!.mode = mode }
        report(pid)
      case ..<40:
        // Only an event brings back an app without a retained window, or a new window whose three retries ran out.
        let silent = Bool.random(using: &rng) && app.windows.contains(where: known.contains) && known.isSuperset(of: app.windows)
        history.append("\(now) \(pid) recovers \(silent ? "silently" : "with an event")")
        world.withLock { $0.apps[pid]!.mode = .healthy }
        settlesBy[pid] = silent ? now + 0.55 : now
        if !silent { report(pid) }
      case ..<65 where app.windows.count < 6:
        history.append("\(now) \(pid) opens \(4_100 + opened)")
        open(pid, opened)
        opened += 1
        if app.mode == .healthy || app.mode == .slow {
          settlesBy[pid] = now
          report(pid)
        }
      case ..<90 where app.windows.count > 1:
        let id = app.windows.randomElement(using: &rng)!
        history.append("\(now) \(pid) closes \(id.rawValue)")
        world.withLock { $0.apps[pid]!.windows.removeAll { $0 == id } }
        closedAt[id] = now
        if app.mode == .healthy || app.mode == .slow {
          settlesBy[pid] = now
          report(pid)
        }
      case 94... where apps.values.count(where: { !$0.quit }) > 3:
        history.append("\(now) \(pid) quits")
        app.windows.forEach { closedAt[$0] = now }
        world.withLock {
          $0.apps[pid]!.windows = []
          $0.apps[pid]!.quit = true
          $0.apps[pid]!.mode = .healthy
        }
        report(pid, .applicationTerminated)
      default:
        history.append("\(now) \(pid) reports its windows")
        report(pid)
      }
      pass()
      advance(to: world.withLock { $0.time } + Double.random(in: 0.01...0.4, using: &rng))
    }

    // Every app comes back without an event, unless it has a window nobody has read yet.
    let apps = world.withLock { $0.apps }, now = world.withLock { $0.time }
    for (pid, app) in apps where !app.quit && app.mode != .healthy {
      world.withLock { $0.apps[pid]!.mode = .healthy }
      settlesBy[pid] = now + 0.55
      if !known.isSuperset(of: app.windows) { report(pid) }
    }
    pass()
    advance(to: now + 1)
    #expect(known == Set(apps.values.flatMap(\.windows)))
    #expect(engine.retainedWindowIDs.isEmpty)
    #expect(engine.unresponsiveRetries.isEmpty)
  }
}

private struct CampaignRandom: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
