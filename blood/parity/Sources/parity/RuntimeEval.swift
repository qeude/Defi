@testable import DefiConfig
@testable import DefiCore
@testable import DefiModel
@testable import DefiRuntime
import Foundation

// The state as text, in the form `eval_runtime.blood` writes it.

func t(_ x: Double?) -> String { x.map { "\($0)" } ?? "-" }
func t(_ id: WindowID?) -> String { id.map { "\($0.rawValue)" } ?? "-" }
func t(_ id: MonitorID?) -> String { id.map { "\($0.rawValue)" } ?? "-" }
func t(_ id: WorkspaceID?) -> String { id?.rawValue ?? "-" }
func t(_ ids: [WindowID]) -> String { "[" + ids.map { "\($0.rawValue)" }.joined(separator: ",") + "]" }
func t(_ ids: Set<WindowID>) -> String { t(ids.sorted { $0.rawValue < $1.rawValue }) }
func t(_ r: Rect) -> String { "\(r.x),\(r.y),\(r.width),\(r.height)" }
func t(_ r: Rect?) -> String { r.map { t($0) } ?? "-" }
func t(_ e: ColumnPin?) -> String { e?.rawValue ?? "-" }
func t(_ w: ColumnWidth?) -> String {
  switch w {
  case .fraction(let f): "f\(f)"
  case .pixels(let p): "p\(p)"
  case nil: "-"
  }
}
func t(_ c: Column?) -> String {
  guard let c else { return "-" }
  // Swift keeps the shares of windows that left; the Blood rows only hold those present.
  let rows = c.windows.map { "\($0.rawValue):\(t(c.windowHeights?[$0]))" }.joined(separator: " ")
  return "\(c.focusedWindow) \(t(c.width)) \(t(c.preMaximizedWidth)) \(t(c.pin)) \(c.isTabbed) \(rows)"
}
func t(_ p: SuspendedTiledPlacement) -> String {
  "\(p.monitorID.rawValue) \(p.workspaceID.rawValue) \(p.columnIndex) \(p.windowIndex) \(t(p.scrollOffset)) \(t(p.column))"
}
func t(_ p: DisplayRuleMemory.Placement?) -> String { p.map { "(\($0.workspaceID.rawValue) \(t($0.pin)) \(t($0.width)))" } ?? "-" }
func t(_ w: Window) -> String {
  let accepted = w.tiledSizeAcceptance.map { "\(t($0.requested))>\(t($0.accepted))" } ?? "-"
  let request = w.floatingWidthRequest.map { "\($0.requested)@\($0.centerX)>\(t($0.accepted))" } ?? "-"
  let who = "\(w.id.rawValue) \(w.appID) '\(w.title)' \(w.role ?? "-") \(w.subrole ?? "-") \(w.processID.map(String.init) ?? "-") \(t(w.transientOwnerID)) \(w.isModal) \(t(w.monitorID))"
  return "\(who) \(t(w.frame)) \(w.floating) \(w.floatingOrigin?.rawValue ?? "-") \(w.forceTiling) \(w.intrinsicSize) \(t(w.minimumTiledWidth)) \(t(w.declaredMinimumTiledWidth)) \(t(w.maximumTiledWidth)) \(t(w.minimumTiledHeight)) \(t(w.maximumTiledHeight)) \(accepted) \(request)"
}
func t(_ d: RuleDecision) -> String {
  "\(d.workspace?.rawValue ?? "-") \(d.monitor ?? "-") \(d.display ?? "-") \(d.followFocus) \(d.openFocused.map(String.init) ?? "-") \(d.floating) \(d.forceTiling) \(d.intrinsicSize) \(t(d.initialColumnWidth)) \(d.includeInitialWidthInCycle) \(t(d.pin))"
}

func byID<V>(_ d: [WindowID: V]) -> [(UInt64, V)] { d.map { ($0.key.rawValue, $0.value) }.sorted { $0.0 < $1.0 } }
func byID<V>(_ d: [MonitorID: V]) -> [(UInt64, V)] { d.map { ($0.key.rawValue, $0.value) }.sorted { $0.0 < $1.0 } }

private func described(_ s: RuntimeState) -> String {
  var out: [String] = []
  for m in s.monitors {
    out.append("monitor \(m.id.rawValue) \(m.activeWorkspace.rawValue) \(t(m.previousWorkspace))")
    for w in m.workspaces {
      let focus = w.scrollFocus.map { "(\($0.windowID.rawValue) \($0.centered) \($0.pinned == true) \($0.free == true) \(t($0.heldOffset)))" } ?? "-"
      let back = w.focusReturn.map { "(\($0.opened.rawValue) \($0.previous.rawValue))" } ?? "-"
      out.append(
        "  workspace \(w.id.rawValue) \(w.kind.rawValue) \(w.name ?? "-") \(t(w.affinity)) \(w.affinityPosition) \(w.focusedLayer.rawValue) \(w.focusedColumn) \(w.focusedFloatingWindow) \(t(w.floatingWindows)) \(t(w.scratchpadWindows ?? [])) \(w.scrollOffset) \(w.targetScrollOffset) \(focus) \(back)")
      out += w.columns.map { "    column \(t($0))" }
    }
  }
  out += byID(s.windows).map { "window \(t($0.1))" }
  out += byID(s.monitorNames).map { "name \($0.0) \($0.1)" }
  out += byID(s.monitorStableIDs).map { "stable \($0.0) \($0.1)" }
  out += byID(s.disconnectedMonitors).map { "gone \($0.0) \($0.1.activeWorkspace.rawValue)" }
  out.append("next \(s.nextOrdinaryWorkspaceNumber) latest \(t(s.latestWindowID)) recent \(t(s.recentWindowIDs)) scratchpad \(t(s.scratchpadWindowIDs)) strip \(t(s.scratchpadStripWindowIDs))")
  out.append("full \(t(s.nativeFullscreenWindowIDs)) \(t(s.nativeFullscreenFloatingWindowIDs)) \(t(s.pendingNativeFullscreenWidthResetWindowIDs))")
  out += byID(s.nativeFullscreenTiledPlacements).map { "rejoin \($0.0) \(t($0.1))" }
  out += byID(s.suspendedTiledPlacements).map { "suspended \($0.0) \(t($0.1))" }
  out += byID(s.lastFloatingFrames).map { "floated \($0.0) \(t($0.1))" }
  for h in s.hiddenWindows {
    let order = h.columnOrder.map { t($0) }.joined()
    out.append(
      "hidden \(h.monitorID.rawValue) \(t(h.viewport)) \(h.workspaceID.rawValue) [\(h.workspaceOrder.map(\.rawValue).joined(separator: ","))] \(order) \(h.inScratchpad) \(h.parkedInScratchpad) \(t(h.column)) | \(t(h.window))")
  }
  for (id, c) in byID(s.lateTitleRuleCandidates) {
    let p = c.placement
    let place = "\(p.workspaceID.rawValue) \(p.floating) \(p.columnIndex.map(String.init) ?? "-") \(t(p.floatingFrame)) \(t(p.column))"
    out.append("late \(id) '\(c.title)' \(c.expiresAt) \(t(c.decision)) | \(place)")
  }
  for (id, m) in byID(s.displayRuleMemories) {
    out.append("memory \(id) \(m.display ?? "-") \(t(m.ruled)) \(t(m.ruledWorkspaceID)) \(t(m.before))")
    for (display, h) in m.manual.sorted(by: { $0.key < $1.key }) {
      out.append("  hand \(display) \(h.moved) \(h.changedPin) \(t(h.pin)) \(t(h.width)) \(t(h.workspaceID))")
    }
  }
  out.append("pending \(t(s.pendingDisplayRuleWindowIDs))")
  return out.joined(separator: "\n")
}

struct Display {
  var id: MonitorID
  var name: String?
  var frame: Rect
  var viewport: Rect { Rect(x: frame.x, y: frame.y + 30, width: frame.width, height: frame.height - 30) }
}

let layoutSpecs = verbSpecs.filter { !$0.isDaemonVerb && !$0.isClientVerb }
/// Commands whose interesting cases need more than one chance in a hundred.
let frequent = [
  "toggle-scratchpad-window", "toggle-scratchpad-window", "toggle-scratchpad", "toggle-scratchpad", "toggle-scratchpad", "toggle-floating", "set-column-width +10%", "set-column-width -200",
  "set-column-width 100%", "cycle-width next", "join-window left", "join-window left", "set-window-height +10%", "focus-window-or-floating down",
  "activate-floating", "move-column-to-monitor right", "pin-column left",
]

private let apps = ["app.editor", "app.mail", "app.term", "app.web"]
private let titles = ["", "Doc", "Inbox", "Settings", "doc 2"]

private func configuration(_ random: inout Random) -> String {
  var lines: [String] = ["[layout]"]
  if random.chance(0.5) { lines.append("gaps = \(random.pick(["0", "8", "13"]))") }
  if random.chance(0.4) { lines.append("default_column_width = \(random.pick(["0.33", "0.5", "1"]))") }
  if random.chance(0.4) { lines.append("center_focused_column = \"\(random.pick(["always", "on-overflow"]))\"") }
  if random.chance(0.2) { lines.append("always_center_single_column = true") }
  if random.chance(0.2) { lines.append("default_column_display = \"tabbed\"") }
  if random.chance(0.4) {
    lines += ["[layout.monitors.\"\(random.pick(["lg", "Studio Display"]))\"]", "default_column_width = \(random.pick(["0.25", "0.66"]))", "outer_top_gap = 20"]
  }
  if random.chance(0.3) { lines += ["[decorations.borders]", "enabled = true", "width = 3", "placement = \"\(random.pick(["inside", "outside"]))\""] }
  lines += ["[workspaces]", "names = \(random.pick(["[\"dev\", \"web\"]", "[\"web\", \"dev\", \"chat\"]", "[\"dev\", \"web\"]", "[]"]))"]
  let named = !lines.last!.hasSuffix("[]")
  if named {
    if random.chance(0.3) { lines.append("default = \"web\"") }
    if random.chance(0.4) {
      lines.append("monitors = { dev = \(random.int(1...3)) }")
    }
    if random.chance(0.4) { lines.append("monitor_ids = { web = [\"S2\", \"S3\"] }") }
  }
  for _ in 0..<random.int(0...4) {
    lines.append("[[rules]]")
    if random.chance(0.7) { lines.append("app_id = \"\(random.pick(apps))\"") } else { lines.append("title = \"\(random.pick(["doc", "Inbox"]))\"") }
    if random.chance(0.4) { lines.append("monitor = \"\(random.pick(["LG", "studio display"]))\"") }
    if named, random.chance(0.5) { lines.append("workspace = \"\(random.pick(["dev", "web"]))\"") }
    if random.chance(0.2) { lines.append("follow_focus = true") }
    if random.chance(0.2) { lines.append("open_focused = \(random.chance(0.5))") }
    if random.chance(0.3) { lines.append("window = \"\(random.pick(["force-floating", "force-tiled"]))\"") }
    if random.chance(0.1) { lines.append("intrinsic_size = true") }
    if random.chance(0.3) { lines.append("initial_column_width = \(random.pick(["0.4", "0.75"]))") }
    if random.chance(0.2) { lines.append("pin = \"\(random.pick(["left", "right"]))\"") }
  }
  return lines.joined(separator: "\n") + "\n"
}

/// The Mac as Defi sees it: displays, windows, and what its users do.
@MainActor struct Scenario {
  var state: RuntimeState
  var configs: [String]
  var config: Config
  var script: [String] = []
  var expected: [String] = []
  var displays: [Display] = []
  var windows: [Window] = []
  var hidden: Set<WindowID> = []
  var fullscreen: Set<WindowID> = []
  var closed: Set<WindowID> = []
  var replaced: [WindowID: WindowID] = [:]
  var next: UInt64 = 1
  var clock = 0.0
  var extras = Extras()

  init(_ random: inout Random) throws {
    let count = random.int(1...2)
    configs = (0..<count).map { _ in configuration(&random) }
    config = try Config.decode(Data(configs[0].utf8))
    state = RuntimeState(config: config)
  }

  var frames: [MonitorID: Rect] { Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.frame) }) }
  var viewports: [MonitorID: Rect] { Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0.viewport) }) }
  var active: MonitorID? { displays.first?.id }

  /// Swift places a window twice when it moves a dialog to the workspace its owner is already on; Blood does not.
  func isBroken(_ s: RuntimeState) -> Bool {
    let placed = s.monitors.flatMap(\.workspaces).flatMap { $0.columns.flatMap(\.windows) + $0.floatingWindows + ($0.scratchpadWindows ?? []) }
    return Set(placed).count != placed.count
  }

  /// Swift leaves the shares of a dragged window in the stack it left, and drops those of a renumbered window
  /// in a full-screen placement. Blood keeps a share with its window.
  mutating func forgetStaleShares() {
    for m in state.monitors.indices {
      for w in state.monitors[m].workspaces.indices {
        for c in state.monitors[m].workspaces[w].columns.indices {
          let windows = state.monitors[m].workspaces[w].columns[c].windows
          state.monitors[m].workspaces[w].columns[c].windowHeights = state.monitors[m].workspaces[w].columns[c].windowHeights?.filter { windows.contains($0.key) || state.nativeFullscreenTiledPlacements[$0.key] != nil }
        }
      }
    }
  }

  mutating func step(_ line: [String], _ answer: String) {
    forgetStaleShares()
    script.append(line.joined(separator: "\t"))
    expected.append("> \(answer)\n\(described(state))")
  }

  func text(_ frames: [MonitorID: Rect]) -> String {
    byID(frames).map { "\($0.0):\(t($0.1))" }.joined(separator: ";")
  }

  mutating func connect(_ random: inout Random) {
    let before = viewports
    let known: [(UInt64, String?)] = [(1, "Built-in"), (2, "LG"), (3, "Studio Display")]
    var chosen = known.filter { _ in random.chance(0.6) }
    if chosen.isEmpty { chosen = [random.pick(known)] }
    if random.chance(0.4) { chosen.shuffle(using: &random) }
    var x = 0.0
    displays = chosen.map { id, name in
      let width = random.pick([1440.0, 1920, 2560]), height = random.pick([900.0, 1080, 1440])
      defer { x += width }
      return Display(id: MonitorID(rawValue: id), name: random.chance(0.95) ? name : nil, frame: Rect(x: x, y: random.pick([0, 0, 200]), width: width, height: height))
    }
    let ids = displays.map(\.id)
    let stable = Dictionary(uniqueKeysWithValues: ids.map { ($0, "S\($0.rawValue)") })
    let names = Dictionary(uniqueKeysWithValues: displays.compactMap { d in d.name.map { (d.id, $0) } })
    script.append(["desk", text(frames), text(viewports), text(frames)].joined(separator: "\t"))
    let keyboard = random.chance(0.6) ? selected : nil
    let gone = state.monitors.contains { !ids.contains($0.id) }
    cover("display left", gone)
    cover("display returned", ids.contains { state.disconnectedMonitors[$0] != nil })
    state.retainMonitors(ids, previousViewports: before, nextViewports: viewports, stableIDs: stable, names: names, keyboardWindowID: keyboard)
    step([
      "displays", ids.map { "\($0.rawValue)" }.joined(separator: ","), text(before), text(viewports),
      byID(stable).map { "\($0.0):\($0.1)" }.joined(separator: ";"), byID(names).map { "\($0.0):\($0.1)" }.joined(separator: ";"), t(keyboard),
    ], "-")
  }

  var selected: WindowID? { active.flatMap { state.selectedWindowID(on: $0) } }

  mutating func change(_ random: inout Random) {
    for _ in 0..<random.pick([0, 1, 1, 2]) {
      switch random.int(0...11) {
      case 0...4:
        let app = random.int(0...3)
        let floats = random.chance(0.2)
        let owner = random.chance(floats ? 0.5 : 0.05) ? windows.randomElement(using: &random)?.id : nil
        var w = Window(
          id: WindowID(rawValue: next), appID: apps[app], title: random.pick(titles),
          frame: random.rect(0...2_000, 0...800, 200...1_600, 100...1_200), role: random.chance(0.9) ? "AXWindow" : nil,
          subrole: random.pick(["AXStandardWindow", "AXStandardWindow", "AXDialog", "AXFloatingWindow"]),
          processID: random.chance(0.9) ? Int32(100 + app) : nil, transientOwnerID: owner, isModal: floats && random.chance(0.4),
          monitorID: random.chance(0.9) ? displays.randomElement(using: &random)?.id : MonitorID(rawValue: 9),
          floating: floats, floatingOrigin: floats ? .automatic : nil,
          minimumTiledWidth: random.chance(0.2) ? random.points(100...900) : nil,
          maximumTiledWidth: random.chance(0.1) ? random.points(300...1_200) : nil)
        if random.chance(0.2) { w.minimumTiledHeight = random.points(60...700) }
        if random.chance(0.05) { w.maximumTiledHeight = random.points(200...900) }
        next += random.pick([1, 1, 3])
        windows.insert(w, at: random.int(0...windows.count))
      case 5, 6:
        guard !windows.isEmpty else { continue }
        let gone = windows.remove(at: random.int(0...windows.count - 1)).id
        if random.chance(0.4) { closed.insert(gone) }
        hidden.remove(gone); fullscreen.remove(gone)
      case 7:
        guard let id = windows.randomElement(using: &random)?.id else { continue }
        if hidden.remove(id) == nil { hidden.insert(id); fullscreen.remove(id) }
      case 8:
        guard let id = windows.randomElement(using: &random)?.id, !hidden.contains(id) else { continue }
        if fullscreen.remove(id) == nil { fullscreen.insert(id) }
      case 9:
        guard let index = windows.indices.randomElement(using: &random) else { continue }
        windows[index].title = random.pick(titles)
      case 10:
        guard let index = windows.indices.randomElement(using: &random), random.chance(0.5) else { continue }
        let floats = !windows[index].floating
        windows[index].floating = floats
        windows[index].floatingOrigin = floats ? .automatic : nil
      default:
        guard let index = windows.indices.randomElement(using: &random) else { continue }
        let old = windows[index]
        var new = Window(
          id: WindowID(rawValue: next), appID: old.appID, title: old.title, frame: old.frame, role: old.role, subrole: old.subrole,
          processID: old.processID, transientOwnerID: old.transientOwnerID, isModal: old.isModal, monitorID: old.monitorID,
          floating: old.floating, floatingOrigin: old.floatingOrigin, minimumTiledWidth: old.minimumTiledWidth,
          maximumTiledWidth: old.maximumTiledWidth, maximumTiledHeight: old.maximumTiledHeight, minimumTiledHeight: old.minimumTiledHeight)
        new.declaredMinimumTiledWidth = old.declaredMinimumTiledWidth
        next += 1
        windows[index] = new
        replaced[old.id] = new.id
        if hidden.remove(old.id) != nil { hidden.insert(new.id) }
        if fullscreen.remove(old.id) != nil { fullscreen.insert(new.id) }
        cover("window renumbered", true)
      }
    }
  }

  mutating func see(_ random: inout Random, opening: Bool) {
    clock += random.pick([0.1, 0.4, 2])
    var shown = windows.filter { !hidden.contains($0.id) }
    var moved: Set<WindowID> = [], pending: Set<WindowID> = [], cached: Set<WindowID> = []
    for index in shown.indices {
      if let managed = state.windows[shown[index].id] { shown[index].frame = managed.frame }
      if random.chance(0.15) {
        shown[index].frame = random.rect(0...3_000, 0...800, 200...1_600, 100...1_200)
        if random.chance(0.5) { shown[index].monitorID = displays.randomElement(using: &random)?.id }
        if random.chance(0.7) { moved.insert(shown[index].id) }
      }
      if random.chance(0.1) { cached.insert(shown[index].id) }
    }
    if random.chance(0.1), let index = shown.indices.randomElement(using: &random) { pending.insert(shown.remove(at: index).id) }
    let focused = random.chance(0.6) ? selected : shown.randomElement(using: &random)?.id
    let front = random.chance(0.8) ? focused.flatMap { id in shown.first { $0.id == id }?.processID } ?? 101 : nil
    let named = displays.map { (id: $0.id, name: $0.name) }
    for w in shown {
      script.append([
        "window", t(w.id), w.appID, w.title, w.role ?? "-", w.subrole ?? "-", w.processID.map(String.init) ?? "-", t(w.transientOwnerID),
        "\(w.isModal)", t(w.monitorID), t(w.frame), "\(w.floating)", t(w.minimumTiledWidth), t(w.maximumTiledWidth), t(w.minimumTiledHeight), t(w.maximumTiledHeight),
      ].joined(separator: "\t"))
    }
    func ids(_ s: Set<WindowID>) -> String { s.map(\.rawValue).sorted().map(String.init).joined(separator: ",") }
    let line = [
      "see", replaced.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue),\($0.value.rawValue)" }.joined(separator: ","),
      ids(moved), ids(fullscreen), ids(closed), ids(pending), ids(hidden), ids(cached), t(focused), front.map(String.init) ?? "-", t(active),
      displays.map { "\($0.id.rawValue):\($0.name ?? "-")" }.joined(separator: ";"), "\(opening)", "\(clock)",
    ]
    for (old, new) in replaced {
      for id in state.nativeFullscreenTiledPlacements.keys {
        guard let placement = state.nativeFullscreenTiledPlacements[id], let share = placement.column.windowHeights?[old] else { continue }
        var column = placement.column
        column.windowHeights?[new] = share
        state.nativeFullscreenTiledPlacements[id] = placement.relocated(column: column)
      }
    }
    let before = state
    let relocated = reconcileWindows(
      shown, config: config, windowIDReplacements: replaced, externallyChangedWindowIDs: moved, nativeFullscreenWindowIDs: fullscreen,
      explicitlyRemovedWindowIDs: closed, pendingWindowIDs: pending, hiddenWindowIDs: hidden, cachedWindowIDs: cached, viewports: viewports,
      nativeFocusedWindowID: focused, frontmostProcessID: front, displays: named, appliesOpenFocus: opening, activeMonitorID: active, now: clock,
      state: &state)
    replaced = [:]
    closed = []
    cover("relocated", !relocated.isEmpty)
    cover("hid", state.hiddenWindows.count > before.hiddenWindows.count)
    cover("came back", state.hiddenWindows.count < before.hiddenWindows.count)
    cover("full screen", !state.nativeFullscreenWindowIDs.isEmpty)
    cover("left full screen", state.nativeFullscreenTiledPlacements.count < before.nativeFullscreenTiledPlacements.count)
    cover("rule memory", !state.displayRuleMemories.isEmpty)
    step(line, t(relocated))
  }

  mutating func run(_ random: inout Random) {
    let spec = random.pick(layoutSpecs)
    var line = spec.name
    if let argument = spec.argument.suggestions(workspaces: ["dev", "web", "1"]).randomElement(using: &random), random.chance(0.95) { line += " \(argument)" }
    if random.chance(0.25) { line = random.pick(frequent) }
    if line.hasPrefix("focus-window-id") { line = "focus-window-id \(random.int(1...Int(next)))" }
    run(line, on: random.chance(0.9) ? displays.randomElement(using: &random)?.id : nil)
  }

  mutating func run(_ line: String, on monitor: MonitorID?) {
    guard let command = try? parseCommand(line) else { return }
    let bound = resolvedCommand(command, on: monitor, state: state, monitorFrames: frames)
    let refusal = resizeRefusal(command, on: monitor, state: state, viewports: viewports)?.rawValue ?? "-"
    var answer = "\(shown(bound)) | \(refusal)"
    var next = state
    do {
      try reduce(command, on: monitor, state: &next, monitorFrames: frames, viewports: viewports, displays: frames)
      if isBroken(next) {
        guard line.hasPrefix("move-") || line.hasPrefix("send-") else { fail("\(line) places a window twice\n\(described(state))") }
        return
      }
      cover("command changed the state", next != state)
      cover("floating resized", next.windows.contains { $0.value.floatingWidthRequest != state.windows[$0.key]?.floatingWidthRequest })
      cover("scratchpad shown", state.monitors.contains { $0.workspaces.contains { $0.scratchpadWindows?.isEmpty == false } } && !next.monitors.contains { $0.workspaces.contains { $0.scratchpadWindows?.isEmpty == false } })
      extras.retry = widthRetry(after: command, on: monitor, from: state, to: next, viewports: viewports)
      cover("width retried", extras.retry != nil)
      answer += " | \(shown(extras.retry))"
      state = next
    } catch {
      answer += " | \(error)"
      cover("command failed", true)
    }
    cover("resize refused", refusal != "-")
    step(["run", t(monitor), line], answer)
  }

  mutating func aim() {
    synchronizeScrollOffsets(state: &state, viewports: viewports)
    step(["aim"], "-")
  }

  func target(of id: WindowID) -> Rect? {
    guard let location = state.location(containing: id), let viewport = viewports[location.monitorID],
      let workspace = state.monitors.first(where: { $0.id == location.monitorID })?.workspaces.first(where: { $0.id == location.workspaceID })
    else { return nil }
    return computeLayout(
      workspace: workspace, viewport: viewport, windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
      settings: state.layout(on: location.monitorID)
    ).first { $0.windowID == id }?.frame
  }

  mutating func measure(_ random: inout Random) {
    let stacked = state.monitors.flatMap { m in m.workspaces.filter { $0.id == m.activeWorkspace }.flatMap(\.columns) }.filter { $0.windows.count > 1 && !$0.isTabbed }.flatMap(\.windows)
    let any = state.windows.keys.sorted { $0.rawValue < $1.rawValue }
    let ofStack = !stacked.isEmpty && random.chance(0.6)
    guard let id = (ofStack ? stacked : any).randomElement(using: &random), let window = state.windows[id] else { return }
    let asked = target(of: id) ?? window.frame
    var actual = asked
    if random.chance(0.7) { actual.width += random.pick([-200, -40, -6, 6, 40, 200]) }
    if random.chance(0.7) { actual.height += random.pick([-200, -40, -6, 6, 40, 200]) }
    switch ofStack && random.chance(0.6) ? 2 : random.int(0...4) {
    case 0:
      let learned = learnTiledWindowWidth(id, actualFrame: actual, state: &state, viewports: viewports)
      cover("width learned", learned)
      step(["width", t(id), t(actual)], "\(learned)")
    case 1:
      let learned = learnTiledWindowWidthConstraint(id, actualFrame: actual, state: &state, viewports: viewports)
      cover("bound learned", learned)
      step(["bound", t(id), t(actual)], "\(learned)")
    case 2:
      // The app keeps one horizontal edge in place, as a refused height does.
      if random.chance(0.5) { actual.y -= actual.height - asked.height }
      let learned = learnStackedWindowHeight(id, actualFrame: actual, state: &state, viewports: viewports)
      cover("height learned", learned)
      step(["height", t(id), t(actual)], "\(learned)")
    case 3:
      let width = window.floatingWidthRequest.map { random.chance(0.5) ? $0.requested : $0.requested + 30 } ?? 400, user = random.chance(0.2)
      state.settleFloatingWidth(of: id, at: width, userResized: user)
      step(["settle", t(id), "\(width)", "\(user)"], "-")
    default:
      let settled = random.chance(0.7)
      state.acceptTiledWindowFrame(actual, requested: asked, for: id, settled: settled)
      step(["accept", t(id), t(actual), t(asked), "\(settled)"], "-")
    }
  }

  mutating func focus(_ random: inout Random) {
    let id = WindowID(rawValue: UInt64(random.int(1...Int(next))))
    switch random.int(0...3) {
    case 0:
      step(["select", t(id)], "\(focusWindow(id, state: &state))")
    case 1:
      let id = state.windows[id] == nil ? selected ?? id : id
      let app = state.windows[id]?.appID ?? apps[0]
      state.recordCommittedFocus(id)
      let lists = [
        state.recentWindowCandidates(scope: .all, on: nil, appID: nil), state.recentWindowCandidates(scope: .monitor, on: active, appID: nil),
        state.recentWindowCandidates(scope: .workspace, on: active, appID: app),
      ]
      step(["commit", t(id), t(active), app], ([t(state.previousFocusedWindowTarget)] + lists.map { t($0) }).joined(separator: " "))
    default:
      let maximum = random.pick([nil, 0, 0.5]), again = random.chance(0.2)
      let flags = "\(modalAllowsPointerFocus(id, state: state)) \(nativeFocusChangesSelection(id, activeMonitorID: active, state: state))"
      let line = ["point", t(id), t(active), t(maximum), "\(again)"]
      let monitor = focusWindowFromPointer(id, activeMonitorID: active, state: &state, viewports: viewports, maximumScrollAmount: maximum, acceptsAlreadySelectedWindow: again)
      cover("pointer focused", monitor != nil)
      cover("pointer refused by a dialog", flags.hasPrefix("false"))
      step(line, "\(flags) \(t(monitor))")
    }
  }

  mutating func scroll(_ random: inout Random) {
    guard let monitor = state.monitors.randomElement(using: &random), let workspace = monitor.workspaces.randomElement(using: &random) else { return }
    let offset = random.pick([0, 0.5, 1.25, -0.2, .infinity])
    if random.chance(0.5) {
      let changed = applyOverviewScrollOffsets([monitor.id: [workspace.id: offset]], state: &state)
      step(["offset", t(monitor.id), workspace.id.rawValue, "\(offset)"], "[" + changed.map { "\($0.rawValue)" }.joined() + "]")
    } else {
      let column = random.int(0...2)
      let id = workspace.columns.first?.windows.first
      let settled = settleScrollGesture(
        monitorID: monitor.id, workspaceID: workspace.id, column: column, offset: offset,
        focus: id.map { ScrollFocus(windowID: $0, centered: false, free: true) }, state: &state)
      cover("gesture settled", settled)
      step(["gesture", t(monitor.id), workspace.id.rawValue, "\(column)", "\(offset)", t(id)], "\(settled)")
    }
  }

  /// A restart: Blood reads what Swift wrote, under any of the configurations.
  mutating func restore(_ random: inout Random) throws {
    let index = random.int(0...configs.count - 1)
    config = try Config.decode(Data(configs[index].utf8))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(Stored(version: 1, sessionID: "boot:1", topology: state.topology))
    state = RuntimeState(config: config, topology: try JSONDecoder().decode(Stored.self, from: data).topology)
    cover("restarted", !state.windows.isEmpty)
    step(["restore", "\(index)", String(decoding: data, as: UTF8.self)], "restored")
  }

  mutating func play(_ random: inout Random, steps: Int) throws {
    connect(&random)
    for _ in 0..<random.int(1...6) { change(&random) }
    see(&random, opening: false)
    aim()
    for _ in 0..<steps {
      switch random.int(0...35) {
      case 20...: try gesture(&random)
      case 0: connect(&random)
      case 1 where random.chance(0.5):
        try restore(&random)
      case 1:
        let index = random.int(0...configs.count - 1)
        config = try Config.decode(Data(configs[index].utf8))
        step(["config", "\(index)"], "\(state.applyConfiguration(config))")
      case 2...6:
        change(&random)
        see(&random, opening: true)
      case 7...12: run(&random)
      case 13, 14: measure(&random)
      case 15, 16: focus(&random)
      case 17: scroll(&random)
      case 18:
        let process = Int32(100 + random.int(0...3))
        let monitor = state.showReturningWorkspace(of: process)
        cover("returning app shown", monitor != nil)
        step(["return", "\(process)"], t(monitor))
      default: aim()
      }
      if random.chance(0.5) { aim() }
    }
  }
}

/// Swift writes the exponents 1e+16 and 1e-05 where Blood writes 1e16 and 1e-5.
private func plain(_ s: String) -> String { s.replacing("e+", with: "e").replacing("e-0", with: "e-") }

/// One form for equal topologies: `normal` says no more than an absent display, nor an empty list than none.
private func written(_ t: WorkspaceTopology) -> WorkspaceTopology {
  var t = t
  for m in t.monitors.indices {
    for w in t.monitors[m].workspaces.indices {
      if t.monitors[m].workspaces[w].scratchpadWindows?.isEmpty == true { t.monitors[m].workspaces[w].scratchpadWindows = nil }
      for c in t.monitors[m].workspaces[w].columns.indices { t.monitors[m].workspaces[w].columns[c] = plain(t.monitors[m].workspaces[w].columns[c]) }
    }
  }
  t.suspendedTiledPlacements = t.suspendedTiledPlacements.mapValues { $0.relocated(column: plain($0.column)) }
  t.nativeFullscreenTiledPlacements = t.nativeFullscreenTiledPlacements.mapValues { $0.relocated(column: plain($0.column)) }
  t.hiddenWindows = t.hiddenWindows?.map { h in
    var h = h
    h.column = h.column.map(plain)
    return h
  }
  t.workspaceMonitorIDs = (t.workspaceMonitorIDs ?? [:]).filter { !$0.value.isEmpty }
  return t
}
private func plain(_ c: Column) -> Column {
  var c = c
  c.windowHeights = c.windowHeights?.filter { c.windows.contains($0.key) }
  if c.windowHeights?.isEmpty == true { c.windowHeights = nil }
  if c.display == .normal { c.display = nil }
  return c
}

/// The topology file, as `WorkspaceTopologyStore` lays it out.
private struct Stored: Codable { var version: Int, sessionID: String, topology: WorkspaceTopology }

@MainActor func checkRuntime(_ random: inout Random) {
  do {
    var scenario = try Scenario(&random)
    try scenario.play(&random, steps: 40)
    let expected = scenario.expected.joined(separator: "\n") + "\n"
    let script = scenario.script.joined(separator: "\n")
    let answer = blood((["runtime", script + "\nsave"] + scenario.configs))
    guard let saved = answer.range(of: "\n> {\"sessionID\"", options: .backwards), let end = answer[saved.upperBound...].firstIndex(of: "\n") else { fail("nothing saved: \(answer.suffix(300))") }
    let got = (String(answer[..<saved.lowerBound]) + "\n").replacing("e+", with: "e")
    if got != plain(expected) { explain(scenario, got) }
    var wanted = scenario.state.topology
    wanted.floatingWindowFrames = wanted.lastFloatingFrames
    wanted.keyedNativeFullscreenWindowID = wanted.recentWindowIDs?.first
    wanted.activeMonitorID = wanted.monitors.first?.id
    let stored = try JSONDecoder().decode(Stored.self, from: Data(String(answer[answer.index(saved.lowerBound, offsetBy: 3)..<end]).utf8))
    let (a, b) = (written(wanted), written(stored.topology))
    if a != b { fail("Swift reads another session\nswift: \(a)\nblood: \(b)") }
  } catch { fail("cannot play: \(error)") }
}

/// Names the first step that differs, with its state before and the lines that differ after.
@MainActor private func explain(_ scenario: Scenario, _ got: String) -> Never {
  let answers = got.components(separatedBy: "\n> ").enumerated().map { $0.offset == 0 ? $0.element : "> " + $0.element }
  let steps = scenario.script.enumerated().filter { !$0.element.hasPrefix("window\t") && !$0.element.hasPrefix("desk\t") }
  for (index, wanted) in scenario.expected.enumerated() {
    let wanted = plain(wanted)
    let answer = (index < answers.count ? answers[index] : "nothing").trimmingCharacters(in: .newlines)
    guard answer != wanted else { continue }
    let at = steps[index].offset
    let from = index == 0 ? 0 : steps[index - 1].offset + 1
    let (a, b) = (wanted.components(separatedBy: "\n"), answer.components(separatedBy: "\n"))
    var out = ["configs:"] + scenario.configs + ["before:", index == 0 ? "" : scenario.expected[index - 1], "step \(index):"]
    out += scenario.script[from...at]
    out += ["swift:"] + a.filter { !b.contains($0) } + ["blood:"] + b.filter { !a.contains($0) }
    if Set(a) == Set(b) { out.append("(order differs)\n\(wanted)\n---\n\(answer)") }
    fail(out.joined(separator: "\n"))
  }
  fail("the script's tail differs")
}
