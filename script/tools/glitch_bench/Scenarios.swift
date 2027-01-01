import CoreGraphics
import Foundation

// MARK: - scenarios

typealias Scenario = @Sendable (Bench, inout SeededRandom, Int) throws -> Void

/// A system alert takes the clicks meant for the window under it, and answering it is the user's call.
func refuseAlerts() throws {
  let count = try run(["osascript", "-e", "tell application \"System Events\" to count windows of "
    + "(processes whose name is \"UserNotificationCenter\")"]).output
  if count.contains(where: { $0.isNumber && $0 != "0" }) { throw Abort("a system alert is on screen: answer it, then rerun") }
}

func activate(_ pid: Int) throws {
  try run(["osascript", "-e", "tell application \"System Events\" to set frontmost of "
    + "(first process whose unix id is \(pid)) to true"])
}

/// Switches workspace and checks that the switch took: a lost switch is a defect.
func switchTo(_ bench: Bench, _ workspace: String, _ action: String = "workspace") throws {
  try bench.command("workspace", workspace)
  let deadline = now() + 3
  while try now() < deadline && bench.activeID() != workspace { nap(0.05) }
  let active = try bench.activeID()
  bench.check("lost_command", active == workspace, ["action": JSON(action), "target": JSON(workspace), "active": JSON(active)])
  if active != workspace {
    try bench.command("workspace", workspace)
    nap(1)
  }
}

func workspaceOfWindow(_ layout: JSON) -> [Int: String] {
  var place: [Int: String] = [:]
  for monitor in layout["monitors"].array {
    for workspace in monitor["workspaces"].array {
      for window in workspace["windows"].array { if let id = window["id"].int { place[id] = workspace["id"].string } }
    }
  }
  return place
}

func populate(_ bench: Bench, _ fixture: String, _ names: [String], _ workspace: String) throws -> [Int] {
  var numbers: [Int] = []
  for name in names {
    let number = try bench.create(fixture, name)
    numbers.append(number)
    let deadline = now() + 3
    while try now() < deadline && !bench.windowIDs().contains(number) { nap(0.02) }
  }
  nap(0.25)  // status reads settled until the daemon starts on the window
  _ = try bench.waitSettled(15)
  let place = workspaceOfWindow(try bench.layout())
  for number in numbers {
    bench.check("wrong_workspace", place[number] == workspace,
                ["action": "open", "window": JSON(number), "expected": JSON(workspace), "actual": JSON(place[number])])
    if place[number] != workspace {
      try bench.command("focus-window-id", String(number))
      nap(0.5)
      try bench.command("move-window-to-workspace", workspace)
      nap(1)
    }
  }
  return numbers
}

func setup(_ bench: Bench) throws {
  let empty = try must(try bench.monitor()["workspaces"].array.first { $0["windowCount"] == 0 })
  try switchTo(bench, empty["id"].string ?? "", "setup-switch")
  bench.homeWorkspace = empty["id"].string ?? ""
  bench.main = try populate(bench, "a", (0..<4).map { "a\($0)" }, bench.homeWorkspace)
  bench.main += try populate(bench, "b", ["b0", "b1"], bench.homeWorkspace)
  // A second occupied workspace, for vertical motion and parking.
  let below = try must(try bench.monitor()["workspaces"].array.first { $0["windowCount"] == 0 })
  try switchTo(bench, below["id"].string ?? "", "setup-switch")
  bench.otherWorkspace = below["id"].string ?? ""
  bench.other = try populate(bench, "c", ["c0", "c1"], bench.otherWorkspace)
  try switchTo(bench, bench.homeWorkspace, "setup-switch")
  try bench.command("focus-column", "first")
  _ = try bench.waitSettled(15)
  bench.logEvent("setup-done", ["layout": try bench.layout()])
}

func columns(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for _ in 0..<rounds {
    for _ in 0..<10 {
      let direction = rng.choice(["left", "right"])
      try bench.act("column", ["focus-column", direction], expect: bench.neighbour(direction), direction: direction,
                    pause: rng.uniform(0.1, 0.5))
    }
    for direction in ["right", "left", "right", "left"] {
      // A burst: five presses 60 ms apart, judged once at the end.
      let start = now(), pids = try bench.daemons()
      bench.logEvent("column-burst", ["direction": JSON(direction)])
      for press in 0..<5 {
        if press == 0 { _ = try bench.neighbour(direction) }  // a layout read delays the first press, as in older runs
        try bench.command("focus-column", direction)
        bench.logEvent("column-burst-step", ["direction": JSON(direction)])
        nap(0.06)
      }
      let columns = bench.columns(try bench.active())
      bench.logEvent("burst-end", ["direction": JSON(direction)])
      nap(0.25)
      let expected = try must(direction == "right" ? columns.last : columns.first, "IndexError")[0]
      try bench.judge("column-burst", start, expected, pids)
      try bench.writeTrace("burst-\(pythonRepr(pythonRound(start, 1)))-trace.txt")
    }
  }
}

func workspaces(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for _ in 0..<rounds {
    for target in Array(repeating: [bench.otherWorkspace, bench.homeWorkspace], count: 3).joined() {
      try bench.act("workspace", ["workspace", target], direction: "vertical", pause: rng.uniform(0.1, 0.4))
      bench.check("lost_command", try bench.activeID() == target, ["action": "workspace", "target": JSON(target)])
    }
    let start = now(), pids = try bench.daemons()
    bench.logEvent("workspace-burst")
    for target in [bench.otherWorkspace, bench.homeWorkspace, bench.otherWorkspace, bench.homeWorkspace] {
      try bench.command("workspace", target)
      bench.logEvent("workspace-burst-step")
      nap(0.08)
    }
    nap(0.25)
    try bench.judge("workspace-burst", start, nil, pids)
    bench.check("lost_command", try bench.activeID() == bench.homeWorkspace, ["action": "workspace-burst"])
  }
}

/// A column pinned to the screen edge stays put on every workspace while the strip scrolls beside it.
func pinned(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  let number = try must(bench.main.first, "IndexError"), fixture = try bench.fixture("a")

  func frame() throws -> JSON {
    try must(try fixture.windows().first { $0["windowNumber"].int == number })["frame"]
  }

  try bench.command("focus-window-id", String(number))
  _ = try bench.waitSettled()
  try bench.act("pin", ["pin-column", "left"], expect: number)
  let pinnedAt = try frame()

  func still(_ action: String) throws {
    let current = try frame()
    bench.check("pinned_moved", current == pinnedAt, ["action": JSON(action), "frame": try frame(), "expected": pinnedAt])
  }

  for _ in 0..<rounds {
    for _ in 0..<8 {
      let direction = rng.choice(["left", "right"])
      try bench.act("pinned-column", ["focus-column", direction], direction: direction, pause: rng.uniform(0.1, 0.5))
      try still("pinned-column")
    }
    for target in Array(repeating: [bench.otherWorkspace, bench.homeWorkspace], count: 3).joined() {
      try bench.act("pinned-workspace", ["workspace", target], direction: "vertical", pause: rng.uniform(0.1, 0.4))
      bench.check("lost_command", try bench.activeID() == target, ["action": "pinned-workspace", "target": JSON(target)])
      let active = try bench.active()
      bench.check("pinned_left_behind", active["windows"].array.contains { $0["id"].int == number },
                  ["action": "pinned-workspace", "active": try bench.active()["id"]])
      try still("pinned-workspace")
    }
  }
  try bench.command("focus-window-id", String(number))
  _ = try bench.waitSettled()
  try bench.act("unpin", ["pin-column", "left"], expect: number)
}

/// A column pinned to its workspace beside the display's, at each edge: it leaves and returns with its
/// workspace while the display's stays put.
/// `DEFI_PIN_ONLY=display` leaves out the workspace's own pinned column, which a build without it can run.
/// `DEFI_PIN_WIDTH=50%` widens the display's, which puts the workspace's past the middle.
func pinnedBoth(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  let fixture = try bench.fixture("a"), global = try must(bench.main.first, "IndexError"), own = bench.main[1]
  let displayWidth = ProcessInfo.processInfo.environment["DEFI_PIN_WIDTH"] ?? "25%"
  let displayOnly = ProcessInfo.processInfo.environment["DEFI_PIN_ONLY"] == "display"
  let pins = displayOnly ? [(global, "pin-column")] : [(own, "pin-column-to-workspace"), (global, "pin-column")]

  func frame(_ number: Int) throws -> JSON {
    try must(try fixture.windows().first { $0["windowNumber"].int == number })["frame"]
  }

  for edge in ProcessInfo.processInfo.environment["DEFI_PIN_EDGE"].map({ [$0] }) ?? ["left", "right"] {
    for (number, command) in pins {
      try bench.command("focus-window-id", String(number))
      _ = try bench.waitSettled()
      try bench.command("set-column-width", number == global ? displayWidth : "25%")
      _ = try bench.waitSettled()
      try bench.act("pin", [command, edge], expect: number)
      _ = try bench.waitSettled()
    }
    let places = try Dictionary(uniqueKeysWithValues: pins.map { ($0.0, try frame($0.0)) })
    func still(_ action: String, _ numbers: [Int]) throws {
      for number in numbers {
        let current = try frame(number)
        bench.check("pinned_moved", current == places[number], ["action": JSON(action), "frame": current])
      }
    }
    for _ in 0..<rounds {
      for _ in 0..<8 {
        let direction = rng.choice(["left", "right"])
        try bench.act("pinned-column", ["focus-column", direction], direction: direction, pause: rng.uniform(0.1, 0.5))
        try still("pinned-column", pins.map(\.0))
      }
      for target in Array(repeating: [bench.otherWorkspace, bench.homeWorkspace], count: 3).joined() {
        try bench.act("pinned-workspace", ["workspace", target], direction: "vertical", pause: rng.uniform(0.1, 0.4))
        bench.check("lost_command", try bench.activeID() == target, ["action": "pinned-workspace", "target": JSON(target)])
        _ = try bench.waitSettled()
        try still("pinned-workspace", target == bench.homeWorkspace ? pins.map(\.0) : [global])
      }
    }
    for (number, command) in pins {
      try bench.command("focus-window-id", String(number))
      _ = try bench.waitSettled()
      try bench.act("unpin", [command, edge], expect: number)
      _ = try bench.waitSettled()
    }
  }
}

/// Real trackpad swipes over both kinds of pinned column: sideways the pins stay, vertically the workspace's
/// leaves and comes back. Needs DEFI_GLITCH_CONFIG="[input]\nscroll_gestures = true\n".
func pinnedSwipe(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  guard ProcessInfo.processInfo.environment["DEFI_GLITCH_CONFIG"]?.filter({ $0 != " " }).contains("scroll_gestures=true") == true else {
    bench.logEvent("lane-not-run", ["reason": "scroll gestures are off"])
    return
  }
  let fixture = try bench.fixture("a"), global = try must(bench.main.first, "IndexError"), own = bench.main[1]
  let displayOnly = ProcessInfo.processInfo.environment["DEFI_PIN_ONLY"] == "display"
  func frame(_ number: Int) throws -> JSON {
    try must(try fixture.windows().first { $0["windowNumber"].int == number })["frame"]
  }
  func swipe(_ dx: Int, _ dy: Int, until: @escaping () throws -> Bool) throws {
    let start = now(), pids = try bench.daemons()
    bench.logEvent("pinned-swipe", ["t": JSON(start), "args": ["swipe", JSON(dx), JSON(dy)], "direction": JSON(dx == 0 ? "vertical" : dx < 0 ? "right" : "left")])
    let status = try run([bench.tools.appendingPathComponent("GlitchCamera").path, "swipe", "1100", "700", String(dx), String(dy)], capture: false).status
    bench.check("swipe_sent", status == 0, ["action": "pinned-swipe"])
    try bench.judge("pinned-swipe", start, nil, pids, until: until)
    if try !until() {
      bench.check("swipe_landed", false, ["action": "pinned-swipe", "workspace": JSON(try bench.activeID())])
      try bench.trace().write(to: bench.out.appendingPathComponent("swipe-\(pythonRepr(pythonRound(start, 1)))-trace.txt"), atomically: true, encoding: .utf8)
    }
  }
  for edge in ["left", "right"] {
    let pins = [(own, "pin-column-to-workspace"), (global, "pin-column")].filter { !displayOnly || $0.0 == global }
    for (number, command) in pins {
      try bench.command("focus-window-id", String(number))
      _ = try bench.waitSettled()
      try bench.command("set-column-width", "20%")
      _ = try bench.waitSettled()
      try bench.act("pin", [command, edge], expect: number)
    }
    let places = [global: try frame(global), own: try frame(own)]
    func still(_ numbers: [Int]) throws {
      for number in numbers {
        let current = try frame(number)
        bench.check("pinned_moved", current == places[number], ["action": "pinned-swipe", "frame": current])
      }
    }
    for _ in 0..<rounds {
      for dx in [-14, -14, 14, -30, 30] {
        try swipe(dx, 0) { true }
        try still(pins.map(\.0))
      }
      try swipe(0, -24) { try bench.activeID() == bench.otherWorkspace }
      try still([global])
      try swipe(0, 24) { try bench.activeID() == bench.homeWorkspace }
      try still(pins.map(\.0))
    }
    for (number, command) in pins {
      try bench.command("focus-window-id", String(number))
      _ = try bench.waitSettled()
      try bench.act("unpin", [command, edge], expect: number)
    }
  }
}

/// A workspace with a pinned column of its own goes to the other display and comes back.
func pinnedDisplays(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  if try bench.layout()["monitors"].array.count < 2 {
    bench.logEvent("lane-not-run", ["reason": "one display"])
    return
  }
  let fixture = try bench.fixture("a"), global = try must(bench.main.first, "IndexError"), own = bench.main[1]
  func frame(_ number: Int) throws -> JSON {
    try must(try fixture.windows().first { $0["windowNumber"].int == number })["frame"]
  }
  for (number, command) in [(own, "pin-column-to-workspace"), (global, "pin-column")] {
    try bench.command("focus-window-id", String(number))
    _ = try bench.waitSettled()
    try bench.command("set-column-width", "25%")
    _ = try bench.waitSettled()
    try bench.act("pin", [command, "left"], expect: number)
  }
  let home = try frame(global), place = try frame(own)
  for _ in 0..<rounds {
    try bench.command("focus-window-id", String(own))
    _ = try bench.waitSettled()
    try bench.act("pinned-display", ["move-workspace-to-monitor", "next"], expect: own)
    bench.check("pinned_moved", try frame(global) == home, ["action": "pinned-display"])
    bench.check("pinned_left", try frame(own) != place, ["action": "pinned-display", "frame": try frame(own)])
    try bench.act("pinned-display", ["move-workspace-to-monitor", "previous"], expect: own)
    bench.check("pinned_moved", try frame(own) == place && frame(global) == home, ["action": "pinned-display", "frame": try frame(own)])
  }
  for (number, command) in [(own, "pin-column-to-workspace"), (global, "pin-column")] {
    try bench.command("focus-window-id", String(number))
    _ = try bench.waitSettled()
    try bench.act("unpin", [command, "left"], expect: number)
  }
}

/// Leaving a workspace from the display's pinned column, then coming back: the keyboard goes to the
/// workspace's own window, another window of the same app.
func pinnedReturn(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  let global = try must(bench.main.first, "IndexError"), edge = ProcessInfo.processInfo.environment["DEFI_PIN_EDGE"] ?? "right"
  try bench.command("focus-window-id", String(global))
  _ = try bench.waitSettled()
  try bench.command("set-column-width", "25%")
  _ = try bench.waitSettled()
  try bench.act("pin", ["pin-column", edge], expect: global)
  for _ in 0..<rounds {
    try bench.command("focus-window-id", String(global))
    _ = try bench.waitSettled()
    for target in [bench.otherWorkspace, bench.homeWorkspace] {
      try bench.act("pinned-return", ["workspace", target], direction: "vertical", pause: rng.uniform(0.1, 0.4))
      _ = try bench.waitSettled()
    }
  }
  try bench.command("focus-window-id", String(global))
  _ = try bench.waitSettled()
  try bench.act("unpin", ["pin-column", edge], expect: global)
}

func millis() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

/// The live fixture showing this window, and the window's fixture id.
func owner(_ bench: Bench, _ number: Int) throws -> (Fixture, String)? {
  for fixture in bench.live {
    for window in try fixture.windows() where window["windowNumber"].int == number {
      return (fixture, window["id"].string ?? "")
    }
  }
  return nil
}

func windows(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for r in 0..<rounds {
    var added: [Int] = []
    for i in 0..<2 {
      let start = now(), pids = try bench.daemons()
      // A new window comes from the frontmost app, as with Command-N.
      let focused = try bench.focused()
      var ownerName = "a"
      for fixture in bench.live where try fixture.windows().contains(where: { $0["windowNumber"].int == focused }) {
        ownerName = fixture.name
        break
      }
      let number = try bench.create(ownerName, "extra\(r)-\(i)-\(millis())")
      added.append(number)
      bench.logEvent("open", ["window": JSON(number)])
      try bench.judge("open", start, number, pids, until: { try bench.focused() == number })
    }
    for number in added {
      let (fixture, windowID) = try must(try owner(bench, number))
      let start = now(), pids = try bench.daemons()
      bench.logEvent("close", ["window": JSON(number)])
      _ = try fixture.ask("close", ["id": JSON(windowID)])
      try bench.judge("close", start, nil, pids, until: { try !bench.windowIDs().contains(number) })
      try bench.writeTrace("close-\(number)-trace.txt")
    }
  }
}

/// A window the user asked for (a click, then the app opens it, as with Command-N) opens in its
/// slot without first showing where macOS placed it, also while the app's main thread is busy.
func requested(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  try refuseAlerts()
  for r in 0..<rounds {
    for busy: JSON in [0, 0.35] {
      let focused = try bench.focused()
      var fixture = try bench.fixture("a")
      for candidate in bench.live where try candidate.windows().contains(where: { $0["windowNumber"].int == focused }) {
        fixture = candidate
        break
      }
      let windows = try fixture.windows()
      let frame = try must(windows.first { $0["windowNumber"].int == focused } ?? windows.first, "IndexError")["frame"]
      let x = frame[0].double, y = frame[1].double, w = frame[2].double, h = frame[3].double
      try run([bench.tools.appendingPathComponent("GlitchCamera").path, "click", pythonRepr(x + w / 2), pythonRepr(y + h / 2)],
              capture: false)
      if busy.truthy { _ = try fixture.ask("set-busy", ["delay": busy, "period": 0.5]) }
      let start = now(), pids = try bench.daemons()
      let number = try bench.create(fixture.name, "asked\(r)-\(busy.encoded())-\(millis())")
      bench.logEvent("open-requested", ["window": JSON(number), "busy": busy])
      try bench.judge("open-requested", start, number, pids, until: { try bench.focused() == number })
      if busy.truthy { _ = try fixture.ask("set-busy", ["delay": 0, "period": 0.5]) }
      let windowID = try must(try fixture.windows().first { $0["windowNumber"].int == number })["id"]
      let closeStart = now(), closePIDs = try bench.daemons()
      bench.logEvent("close", ["window": JSON(number)])
      _ = try fixture.ask("close", ["id": windowID])
      try bench.judge("close", closeStart, nil, closePIDs, until: { try !bench.windowIDs().contains(number) })
    }
  }
}

func activation(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for _ in 0..<rounds {
    for name in ["b", "a", "b", "a"] {
      let fixture = try bench.fixture(name)
      let start = now(), pids = try bench.daemons()
      let sent = now()
      try activate(fixture.pid)
      // osascript takes ~130 ms to activate: stamped before it, the wait read as a still window.
      bench.logEvent("activate", ["fixture": JSON(name), "sent": JSON(pythonRound(sent, 3))])
      let mine = Set(try fixture.windows().compactMap { $0["windowNumber"].int })
      try bench.judge("activate", start, nil, pids, until: { try bench.focused().map { mine.contains($0) } ?? false })
      try bench.writeTrace("activate-\(pythonRepr(pythonRound(start, 1)))-trace.txt")
    }
  }
}

/// Closing a column off screen to the left must leave the columns in view where they show.
func hiddenClose(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for r in 0..<rounds * 3 {
    let columns = bench.columns(try bench.active())
    if columns.count < 5 {
      bench.check("scenario_error", false, ["error": "fewer than five columns"])
      return
    }
    // Away from the strip's end, where clamping the scroll would hide a shift.
    try bench.act("select", ["focus-column", "last"], expect: columns[columns.count - 1][0])
    for index in [2, 3, 4] {
      try bench.act("select", ["focus-column", "left"], expect: columns[columns.count - index][0])
    }
    try bench.act("select", ["focus-column", "right"], expect: columns[columns.count - 3][0])
    let victim = columns[rng.randrange(columns.count - 4)][0]
    let (fixture, windowID) = try must(try owner(bench, victim), "AttributeError")
    let start = now(), pids = try bench.daemons()
    bench.logEvent("close-hidden", ["window": JSON(victim), "label": JSON(bench.hueOf[victim])])
    _ = try fixture.ask("close", ["id": JSON(windowID)])
    try bench.judge("close-hidden", start, columns[columns.count - 3][0], pids,
                    until: { try !bench.windowIDs().contains(victim) })
    // Reopen one so every round starts with as many columns.
    let openStart = now(), openPIDs = try bench.daemons()
    let number = try bench.create(fixture.name, "reopen\(r)-\(millis())")
    bench.logEvent("open", ["window": JSON(number)])
    try bench.judge("open", openStart, number, openPIDs, until: { try bench.focused() == number })
  }
}

func overview(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for _ in 0..<rounds {
    let start = now(), pids = try bench.daemons()
    try bench.act("overview-open", ["toggle-overview"], settle: false, pause: 1.0)
    try bench.act("overview-nav", ["focus-column", "right"], settle: false, pause: 0.5)
    // An app opening a window behind the Overview must not close it.
    let name = "o\(bench.fixtures.count)"
    try bench.create(name, "w")
    nap(1.0)
    bench.check("overview_kept", try bench.status()["overview"] == "open", ["action": "overview-open-app"])
    try bench.act("overview-nav", ["focus-column", "right"], settle: false, pause: 0.5)
    if try bench.status()["overview"] == "open" {
      try bench.act("overview-close", ["toggle-overview"], settle: false)
    }
    try removeFixture(bench, name).quit()
    try bench.judge("overview", start, nil, pids)
  }
}

func removeFixture(_ bench: Bench, _ name: String) throws -> Fixture {
  let index = try must(bench.fixtures.firstIndex { $0.name == name }, "KeyError")
  return bench.fixtures.remove(at: index)
}

func cmdTabKeyReturn(_ bench: Bench, _ arguments: [String]) throws -> Int32 {
  try run([bench.tools.appendingPathComponent("GlitchCamera").path] + arguments, capture: false).status
}

/// Native fullscreen: its placeholder must exist once, in the window's slot, and never outlive it.
func fullscreen(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  for r in 0..<rounds {
    let name = "f\(r)"
    var start = now()
    let pids = try bench.daemons()
    let window = try bench.create("f", name)
    let fixture = try bench.fixture("f")
    try activate(fixture.pid)  // a launched app comes forward, as from the Dock
    try bench.judge("fs-open", start, window, pids, until: { try bench.focused() == window })
    start = now()
    bench.logEvent("fs-enter", ["window": JSON(window)])
    _ = try fixture.ask("fullscreen", ["id": JSON(name)])
    nap(2.5)
    try bench.judge("fs-enter", start, window, pids)
    // Leave the Space by navigating; cross the placeholder back and forth.
    for direction in ["left", "left", "right", "right", "left"] {
      try bench.act("fs-column", ["focus-column", direction], expect: bench.neighbour(direction), direction: direction, pause: 0.3)
      try bench.writeTrace("fs-column-\(pythonRepr(pythonRound(now(), 1)))-trace.txt")
    }
    // Select the placeholder and press Return in it: the fullscreen Space shows.
    try bench.act("fs-select", ["focus-window-id", String(window)], pause: 0.5)
    start = now()
    bench.logEvent("fs-return", ["window": JSON(window)])
    _ = try cmdTabKeyReturn(bench, ["key", String(try must(try bench.daemons().first, "IndexError")), "36"])
    nap(2.5)
    try bench.judge("fs-return", start, window, pids)
    // The Overview opens over the fullscreen Space instead of switching to the desktop behind it.
    func onFullscreenSpace() throws -> Bool {
      try fixture.windows().first { $0["windowNumber"].int == window }?["onActiveSpace"].truthy == true
    }
    for _ in 0..<8 {
      let shown = try onFullscreenSpace()
      try bench.act("fs-overview-open", ["toggle-overview"], settle: false, pause: 1.0)
      let kept = try !shown || onFullscreenSpace()
      bench.check("overview_space_switch", kept,
        ["action": "fs-overview-open", "shownBefore": JSON(shown)])
      try bench.act("fs-overview-close", ["toggle-overview"], pause: 0.5)
    }
    // Workspaces while it is fullscreen.
    try bench.act("fs-workspace", ["workspace", bench.otherWorkspace], direction: "vertical", pause: 0.3)
    try bench.act("fs-workspace", ["workspace", bench.homeWorkspace], direction: "vertical", pause: 0.3)
    // Command-Tab's path: the app activates itself.
    start = now()
    bench.logEvent("fs-activate", ["window": JSON(window)])
    try activate(fixture.pid)
    nap(2.0)
    try bench.judge("fs-activate", start, nil, pids)
    if r % 3 == 0 {
      // Exit fullscreen: the window returns to its slot.
      start = now()
      bench.logEvent("fs-exit", ["window": JSON(window)])
      _ = try fixture.ask("fullscreen", ["id": JSON(name)])
      nap(2.5)
      try bench.judge("fs-exit", start, window, pids)
      bench.logEvent("close", ["window": JSON(window)])
      _ = try fixture.ask("close", ["id": JSON(name)])
      try bench.judge("fs-close-after-exit", now(), nil, pids, until: { try !bench.windowIDs().contains(window) })
    } else if r % 3 == 1 {
      // Close it while fullscreen.
      start = now()
      bench.logEvent("fs-close", ["window": JSON(window)])
      _ = try fixture.ask("close", ["id": JSON(name)])
      nap(2.5)
      try bench.judge("fs-close", start, nil, pids, until: { try !bench.windowIDs().contains(window) })
    } else {
      // Restart the daemon while fullscreen, then quit the app.
      start = now()
      bench.logEvent("restart", ["window": JSON(window)])
      try bench.restartDaemon()
      nap(3)
      try bench.judge("restart", start, nil, nil)
      start = now()
      let restartedPIDs = try bench.daemons()
      bench.logEvent("fs-quit", ["window": JSON(window)])
      fixture.quit()
      _ = try removeFixture(bench, "f")
      nap(2.5)
      try bench.judge("fs-quit", start, nil, restartedPIDs, until: { try !bench.windowIDs().contains(window) })
    }
    try bench.command("workspace", bench.homeWorkspace)
  }
}

func restart(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  let topology = home.appendingPathComponent("Library/Application Support/Defi/workspace-topology.json")

  func state(_ layout: JSON) -> JSON {
    .array(layout["monitors"].array.map { m in
      [m["id"], m["activeWorkspace"], .array(m["workspaces"].array.filter { $0["windowCount"].truthy }.map { w in
        [w["id"], .array(bench.columns(w).map { JSON($0) }), w["selectedWindowID"]]
      })]
    })
  }

  for attempt in 0..<rounds * 3 {
    let saved = (try? String(contentsOf: topology, encoding: .utf8)) ?? ""
    let before = state(try bench.layout())
    let start = now()
    bench.logEvent("restart")
    try bench.restartDaemon()
    nap(3)
    let after = state(try bench.judge("restart", start, nil, nil))
    bench.check("restart_state", before == after, ["before": before, "after": after])
    if before != after {
      try saved.write(to: bench.out.appendingPathComponent("restart-\(attempt)-topology.json"), atomically: true, encoding: .utf8)
      try bench.writeTrace("restart-\(attempt)-trace.txt")
    }
  }
}

/// One column of three tabs: switching at a human pace, then with an app that answers late, and stacking again.
func tabs(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  // Columns do not open in creation order: three neighbours, read from the layout.
  let tabs = try bench.columns(try bench.active()).dropFirst().prefix(3).map { try must($0.first, "IndexError") }
  _ = try must(tabs.count == 3 ? tabs : nil, "IndexError")
  try bench.command("focus-window-id", String(tabs[1]))
  try bench.act("tab-join", ["join-window", "left"], expect: tabs[1])
  try bench.command("focus-window-id", String(tabs[2]))
  try bench.act("tab-join", ["join-window", "left"], expect: tabs[2])
  try bench.act("tab-display", ["toggle-column-tabbed-display"], expect: tabs[2])
  var shown = 2
  func switchTabs(_ action: String) throws {
    for _ in 0..<6 {
      let direction = shown == 0 ? "down" : shown == 2 ? "up" : rng.choice(["up", "down"])
      shown += direction == "down" ? 1 : -1
      try bench.act(action, ["focus-window", direction], expect: tabs[shown], pause: rng.uniform(0.2, 0.6))
    }
  }
  for _ in 0..<rounds {
    try switchTabs("tab-switch")
    _ = try bench.fixture("a").ask("set-busy", ["delay": 0.12, "period": 0.3])
    try switchTabs("tab-switch-slow")
    _ = try bench.fixture("a").ask("set-busy", ["delay": 0, "period": 1])
    try bench.act("tab-stack", ["toggle-column-tabbed-display"], expect: tabs[shown], pause: 0.3)
    try bench.act("tab-display", ["toggle-column-tabbed-display"], expect: tabs[shown], pause: 0.3)
  }
  try bench.act("tab-stack", ["toggle-column-tabbed-display"], expect: tabs[shown])
  try bench.act("tab-unjoin", ["unjoin-windows"])
}

func slow(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  _ = try bench.fixture("a").ask("set-busy", ["delay": 0.12, "period": 0.3])
  defer { _ = try? bench.fixture("a").ask("set-busy", ["delay": 0, "period": 1]) }
  try columns(bench, &rng, rounds)
  // Activating an app that answers late: Defi must still reveal its window at once.
  try activation(bench, &rng, rounds)
}

/// A window frame on the display Defi does not focus: the bench starts on the main one.
func secondDisplayFrame() throws -> [Int] {
  var ids = [CGDirectDisplayID](repeating: 0, count: 8), count: UInt32 = 0
  guard CGGetActiveDisplayList(8, &ids, &count) == .success else { throw BenchError("no display list") }
  let bounds = CGDisplayBounds(try must(ids[..<Int(count)].first { $0 != CGMainDisplayID() }, "one display"))
  return [Int(bounds.minX) + 100, Int(bounds.minY) + 100, 600, 400]
}

/// A fullscreen window on the second display, while the first one navigates and switches.
func displays(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  let monitors = try bench.layout()["monitors"].array
  if monitors.count < 2 {
    bench.logEvent("lane-not-run", ["reason": "one display"])
    return
  }
  let second = try must(monitors.first { !$0["focused"].truthy })
  let origin = try secondDisplayFrame()
  let home = try must(bench.main.first, "IndexError")
  for r in 0..<rounds {
    let name = "d\(r)"
    var start = now()
    let pids = try bench.daemons()
    let window = try bench.create("d", name, frame: origin)
    let fixture = try bench.fixture("d")
    try activate(fixture.pid)
    try bench.judge("d-open", start, window, pids, until: { try bench.focused() == window })
    var monitorOf: [Int: JSON] = [:]
    for m in try bench.layout()["monitors"].array {
      for ws in m["workspaces"].array { for w in ws["windows"].array { if let id = w["id"].int { monitorOf[id] = m["id"] } } }
    }
    bench.check("wrong_display", monitorOf[window] == second["id"], ["window": JSON(window), "display": monitorOf[window] ?? .null])
    start = now()
    bench.logEvent("d-enter", ["window": JSON(window)])
    _ = try fixture.ask("fullscreen", ["id": JSON(name)])
    nap(2.5)
    try bench.judge("d-enter", start, window, pids)
    // The first display moves on while the second shows the fullscreen Space.
    try bench.act("d-home", ["focus-window-id", String(home)], expect: home, pause: 0.5)
    for direction in ["right", "left"] {
      try bench.act("d-column", ["focus-column", direction], expect: bench.neighbour(direction), direction: direction, pause: 0.3)
    }
    try bench.act("d-workspace", ["workspace", bench.otherWorkspace], direction: "vertical", pause: 0.3)
    try bench.act("d-workspace", ["workspace", bench.homeWorkspace], direction: "vertical", pause: 0.3)
    try bench.act("d-overview-open", ["toggle-overview"], settle: false, pause: 1.0)
    try bench.act("d-overview-close", ["toggle-overview"], pause: 0.3)
    // Back onto the fullscreen window by id, then out of fullscreen and closed.
    start = now()
    bench.logEvent("d-select", ["window": JSON(window)])
    try bench.command("focus-window-id", String(window))
    nap(2.0)
    try bench.judge("d-select", start, nil, pids)
    if r % 2 == 0 {
      start = now()
      bench.logEvent("d-exit", ["window": JSON(window)])
      _ = try fixture.ask("fullscreen", ["id": JSON(name)])
      nap(2.5)
      try bench.judge("d-exit", start, window, pids)
      _ = try fixture.ask("close", ["id": JSON(name)])
      try bench.judge("d-close", now(), nil, pids, until: { try !bench.windowIDs().contains(window) })
    } else {
      start = now()
      bench.logEvent("restart", ["window": JSON(window)])
      try bench.restartDaemon()
      nap(3)
      try bench.judge("restart", start, nil, nil)
      start = now()
      let restartedPIDs = try bench.daemons()
      bench.logEvent("d-quit", ["window": JSON(window)])
      fixture.quit()
      _ = try removeFixture(bench, "d")
      nap(2.5)
      try bench.judge("d-quit", start, nil, restartedPIDs, until: { try !bench.windowIDs().contains(window) })
    }
    try bench.command("focus-window-id", String(home))
    nap(1)
  }
}

/// Focus moving to and from System Settings, where Defi lifts its display staircase.
func settings(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  if try run(["pgrep", "-x", "System Settings"]).status == 0 {
    bench.logEvent("lane-not-run", ["reason": "System Settings is open"])  // it is the user's: never quit it
    return
  }
  try run(["open", "-a", "System Settings"], capture: false)
  nap(3)
  _ = try bench.waitSettled()
  for _ in 0..<rounds {
    for direction in Array(repeating: ["right", "left"], count: 3).joined() {
      let start = now()
      try bench.act("settings-nav", ["focus-column", direction], direction: direction, pause: rng.uniform(0.4, 0.9))
      let resets = try bench.trace().split(separator: "\n").filter { line in
        line.contains("reason=display-change")
          && (Double(line.split(whereSeparator: \.isWhitespace).first ?? "") ?? -.infinity) >= start
      }
      let arrangement = try bench.status()["displayArrangement"]
      // Lifting a native desk changes nothing; a reset there cuts the motion for nothing.
      bench.check("display_reset", resets.isEmpty || arrangement != "native",
                  ["action": "settings-nav", "resets": JSON(resets.count), "arrangement": JSON(arrangement)])
    }
  }
  bench.logEvent("settings-quit")
  try run(["osascript", "-e", "quit app \"System Settings\""])
  nap(1.5)
}

/// Command-Tab to an app whose windows are on another workspace: the workspace slides in.
func appSwitch(_ bench: Bench, _ rng: inout SeededRandom, _ rounds: Int) throws {
  // The two most recent apps: Command-Tab then alternates between them.
  // A command switch tells a build that traces drawn slides from one that predates the trace.
  try switchTo(bench, bench.otherWorkspace, "app-switch-setup")
  let traced = try bench.trace().contains("workspace-slide drawn=")
  for name in ["a", "c"] {
    try activate(try bench.fixture(name).pid)
    nap(0.8)
  }
  var target = ("a", bench.homeWorkspace)
  let slide = try NSRegularExpression(pattern: #"^(\d+\.\d+) workspace-slide drawn=(\w+)"#, options: .anchorsMatchLines)
  for _ in 0..<rounds * 4 {
    let (name, workspace) = target
    let start = now(), pids = try bench.daemons()
    // Not a defect to record: without the key press there is nothing to judge, so the run stops.
    if try cmdTabKeyReturn(bench, ["cmdtab"]) != 0 {
      throw Abort("GlitchCamera refused Command-Tab: a fixture must be frontmost")
    }
    bench.logEvent("app-switch", ["t": JSON(start), "expected": JSON(workspace)])
    try bench.judge("app-switch", start, nil, pids, until: { try bench.activeID() == workspace })
    let trace = try bench.trace()
    try trace.write(to: bench.out.appendingPathComponent("app-switch-\(pythonRepr(pythonRound(start, 1)))-trace.txt"),
                    atomically: true, encoding: .utf8)
    let text = trace as NSString
    let slides = slide.matches(in: trace, range: NSRange(location: 0, length: text.length)).compactMap { match -> String? in
      (Double(text.substring(with: match.range(at: 1))) ?? 0) >= start ? text.substring(with: match.range(at: 2)) : nil
    }
    let front = try bench.keyWindow().front
    let expectedPID = try bench.fixture(name).pid
    bench.check("app_switch_target", front == expectedPID, ["action": "app-switch", "front": JSON(front), "expected": JSON(name)])
    // The overlay drew the slide, unless the run moves windows at once.
    if traced {
      bench.check("app_switch_slide", slides == (bench.instant ? ["false"] : ["true"]), ["action": "app-switch", "slides": JSON(slides)])
    }
    target = name == "a" ? ("c", bench.otherWorkspace) : ("a", bench.homeWorkspace)
  }
}

let scenarios: [(String, Scenario)] = [
  ("columns", columns), ("workspaces", workspaces), ("windows", windows), ("activation", activation),
  ("overview", overview), ("fullscreen", fullscreen), ("restart", restart), ("slow", slow),
  ("displays", displays), ("settings", settings), ("hidden-close", hiddenClose), ("pinned", pinned), ("pinned-both", pinnedBoth),
  ("pinned-return", pinnedReturn), ("pinned-swipe", pinnedSwipe), ("pinned-displays", pinnedDisplays), ("tabs", tabs),
  ("app-switch", appSwitch), ("requested", requested),
]
