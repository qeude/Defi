import CDefi
import DefiModel
import Foundation

nonisolated(unsafe) var textOutput = [UInt8](repeating: 0, count: 1 << 22)

@MainActor func blood(_ fields: String...) -> String { blood(fields) }

@MainActor func blood(_ fields: [String]) -> String {
  let input = Array(fields.joined(separator: "\u{1f}").utf8)
  let count = Int(defi_text(input, input.count, &textOutput, textOutput.count))
  if count == 0, blood_last_trap_code() != 0 { trapped(fields.joined(separator: "\n~~~\n")) }
  return String(decoding: textOutput[..<count], as: UTF8.self)
}

@MainActor func expect(_ fields: [String], _ got: String, _ expected: String) {
  guard got == expected else {
    let lines = zip(got.components(separatedBy: "\n") + [""], expected.components(separatedBy: "\n") + [""])
    let first = lines.first { $0 != $1 } ?? ("", "")
    fail("\(fields.joined(separator: "\n~~~\n"))\n~~~ first difference\nswift: \(first.1)\nblood: \(first.0)")
  }
}

/// The form Blood's derived `Show` gives a verb.
private func shown(_ d: Direction) -> String { "Direction.\(d.rawValue.capitalized)" }
private func shown(_ w: ColumnWidth) -> String {
  switch w {
  case .fraction(let v): "ColumnWidth.Fraction { 0: \(v) }"
  case .pixels(let v): "ColumnWidth.Pixels { 0: \(v) }"
  }
}
private func shown(_ t: WorkspaceTarget) -> String {
  switch t {
  case .relative(let d): "WorkspaceTarget.Relative { 0: \(shown(d)) }"
  case .position(let p): "WorkspaceTarget.Position { 0: \(p) }"
  case .named(let n): "WorkspaceTarget.Named { 0: \(n) }"
  case .lastActive: "WorkspaceTarget.LastActive"
  }
}
private func shown(_ id: WindowID?) -> String { id.map { "Option.Some { value: \($0.rawValue) }" } ?? "Option.None" }

func shown(_ c: Command) -> String {
  func one(_ name: String, _ v: String) -> String { "Command.\(name) { 0: \(v) }" }
  switch c {
  case .focusColumn(let d): return one("FocusColumn", shown(d))
  case .focusColumnOrMonitor(let d): return one("FocusColumnOrMonitor", shown(d))
  case .focusFloating(let d): return one("FocusFloating", shown(d))
  case .moveColumn(let d): return one("MoveColumn", shown(d))
  case .moveWindow(let d): return one("MoveWindow", shown(d))
  case .moveColumnToMonitor(let d): return one("MoveColumnToMonitor", shown(d))
  case .moveColumnOrToMonitor(let d): return one("MoveColumnOrToMonitor", shown(d))
  case .moveWindowToMonitor(let d): return one("MoveWindowToMonitor", shown(d))
  case .focusWindow(let d): return one("FocusWindow", shown(d))
  case .focusWindowOrWorkspace(let d): return one("FocusWindowOrWorkspace", shown(d))
  case .moveWindowOrToWorkspace(let d): return one("MoveWindowOrToWorkspace", shown(d))
  case .focusWindowPrevious: return "Command.FocusWindowPrevious"
  case .focusWindowID(let id): return one("FocusWindowId", "\(id.rawValue)")
  case .closeWindow(let id): return one("CloseWindow", shown(id))
  case .recentWindows(let a):
    let name = switch a {
    case .next: "Next"
    case .previous: "Previous"
    case .nextInApp: "NextInApp"
    case .previousInApp: "PreviousInApp"
    case .scopeAll: "ShowAll"
    case .scopeMonitor: "ShowMonitor"
    case .scopeWorkspace: "ShowWorkspace"
    case .scopeNext: "ShowNext"
    case .confirm: "Confirm"
    case .cancel: "Cancel"
    }
    return one("RecentWindows", "RecentAction.\(name)")
  case .moveWindowToWorkspace(let id): return one("MoveWindowToWorkspace", id.rawValue)
  case .sendWindowToWorkspace(let id): return one("SendWindowToWorkspace", id.rawValue)
  case .switchWorkspace(let id): return one("SwitchWorkspace", id.rawValue)
  case .focusWorkspace(let t): return one("FocusWorkspace", shown(t))
  case .moveColumnToWorkspace(let t, let f): return "Command.MoveColumnToWorkspace { target: \(shown(t)), follow: \(f) }"
  case .moveWindowToWorkspaceTarget(let t, let f): return "Command.MoveWindowToTarget { target: \(shown(t)), follow: \(f) }"
  case .reorderWorkspace(let d): return one("ReorderWorkspace", shown(d))
  case .moveWorkspaceToMonitor(let d): return one("MoveWorkspaceToMonitor", shown(d))
  case .focusMonitor(let d): return one("FocusMonitor", shown(d))
  case .cycleWidth(let d): return one("CycleWidth", shown(d))
  case .maximizeColumn: return "Command.MaximizeColumn"
  case .setColumnWidth(.set(let w)): return one("SetColumnWidth", "WidthChange.Set { 0: \(shown(w)) }")
  case .setColumnWidth(.adjust(let w)): return one("SetColumnWidth", "WidthChange.Adjust { 0: \(shown(w)) }")
  case .expandColumnToAvailableWidth: return "Command.ExpandColumn"
  case .setWindowHeight(.share(let v)): return one("SetWindowHeight", "HeightChange.Share { 0: \(v) }")
  case .setWindowHeight(.adjust(let v)): return one("SetWindowHeight", "HeightChange.Adjust { 0: \(v) }")
  case .setWindowHeight(.points(let v)): return one("SetWindowHeight", "HeightChange.Points { 0: \(v) }")
  case .resetWindowHeight: return "Command.ResetWindowHeight"
  case .switchPresetWindowHeight: return "Command.SwitchPresetHeight"
  case .centerColumn: return "Command.CenterColumn"
  case .centerVisibleColumns: return "Command.CenterVisibleColumns"
  case .pinColumn(let e): return one("PinColumn", e == .left ? "Edge.Left" : "Edge.Right")
  case .toggleColumnTabbedDisplay: return "Command.ToggleTabbed"
  case .toggleFloating: return "Command.ToggleFloating"
  case .toggleScratchpadWindow: return "Command.ToggleScratchpadWindow"
  case .toggleScratchpad: return "Command.ToggleScratchpad"
  case .activateFloating: return "Command.ActivateFloating"
  case .activateWindow: return "Command.ActivateWindow"
  case .joinWindow(let d): return one("JoinWindow", shown(d))
  case .unjoinWindows: return "Command.UnjoinWindows"
  case .consumeOrExpelWindow(let d): return one("ConsumeOrExpel", shown(d))
  case .swapWindow(let d): return one("SwapWindow", shown(d))
  case .toggleCheatsheet: return "Command.ToggleCheatsheet"
  case .toggleOverview: return "Command.ToggleOverview"
  case .openSettings: return "Command.OpenSettings"
  case .spawnShell(let s): return one("Spawn", s)
  }
}

private func shown(_ v: DaemonVerb) -> String {
  switch v {
  case .listWorkspaces(let json): return "DaemonVerb.ListWorkspaces { json: \(json) }"
  case .listWindows(let json): return "DaemonVerb.ListWindows { json: \(json) }"
  case .status(let json): return "DaemonVerb.Status { json: \(json) }"
  case .version: return "DaemonVerb.Version"
  case .waitIdle(let s): return "DaemonVerb.WaitIdle { 0: \(s) }"
  case .onWindow(let id, let command): return "DaemonVerb.OnWindow { window: \(id.rawValue), command: \(command) }"
  case .placeWindow(let id, let place):
    let p = switch place {
    case .column(let w, let i): "Column { workspace: \(w), index: \(i) }"
    case .stack(let w, let c, let r): "Stack { workspace: \(w), column: \(c), row: \(r) }"
    case .floating(let w, let f): "Floating { workspace: \(w), frame: Rect { x: \(f.x), y: \(f.y), width: \(f.width), height: \(f.height) } }"
    case .newWorkspace(let d, let p): "NewWorkspace { display: \(d), position: \(p) }"
    }
    return "DaemonVerb.PlaceWindow { window: \(shown(id)), place: WindowPlace.\(p) }"
  case .checkForUpdates: return "DaemonVerb.CheckForUpdates"
  case .installUpdate: return "DaemonVerb.InstallUpdate"
  case .quitConflictingWindowManagers: return "DaemonVerb.QuitConflicting"
  case .trace: return "DaemonVerb.Trace"
  case .borderAudit: return "DaemonVerb.BorderAudit"
  case .restore: return "DaemonVerb.Restore"
  case .stop(let h): return "DaemonVerb.Stop { hands_off: \(h) }"
  case .setReservedArea(let e, let p): return "DaemonVerb.SetReservedArea { edge: ReservedEdge.\(e == .top ? "Top" : "Bottom"), points: \(p) }"
  case .clearReservedArea: return "DaemonVerb.ClearReservedArea"
  case .diagnosticMark: return "DaemonVerb.DiagnosticMark"
  }
}

@MainActor func checkSpecs() {
  let expected = verbSpecs.map { s in
    let offered = s.argument.suggestions(workspaces: ["dev", "web"]).joined(separator: ",")
    let named = s.argument.workspaceNameArgument(in: "x dev") ?? "-"
    return "\(s.name)|\(s.usage)|\(s.summary)|\(s.isConfigurable)|\(s.isClientVerb)|\(s.isDaemonVerb)|\(s.acceptsJSON)|\(offered)|\(named)"
  }.joined(separator: "\n")
  expect(["specs"], blood("specs"), expected)
}

private let words = [
  "left", "right", "up", "down", "next", "previous", "prev", "first", "last", "app", "scope", "all", "monitor", "confirm", "cancel",
  "dev", "3", "0", "-1", "+4", "12", "60%", "+10%", "-10%", "-", "+", "%", "1.5", ".5", "5.", "150%", "0%", "960", "1e3", "abc", "é", "5%%",
  "+-5", "focused", "column", "stack", "floating", "new-workspace", "top", "bottom", "--json", "512", "513", "61", "nan", "inf",
  "18446744073709551615", "18446744073709551616", "99999999999999999999",
]

@MainActor func checkVerbs(_ random: inout Random) {
  let spec = random.pick(verbSpecs)
  var arguments = (0..<random.pick([0, 1, 1, 1, 1, 2, 2, 3])).map { _ in random.pick(words) }
  if random.chance(0.6), let offered = spec.argument.suggestions(workspaces: ["dev"]).randomElement(using: &random) { arguments = [offered] }
  if spec.name == "place-window", random.chance(0.8) {
    let number = { (r: inout Random) in r.pick(["1", "2", "0", "7", "x"]) }
    arguments = [random.pick(["focused", "42", "z"])]
    switch random.int(0...3) {
    case 0: arguments += ["column", "dev", number(&random)]
    case 1: arguments += ["stack", "current", number(&random), number(&random)]
    case 2: arguments += ["floating", "dev", "1.5", "-2", random.pick(["300", "0", "x"]), "4e2"]
    default: arguments += ["new-workspace", number(&random), number(&random)]
    }
  }
  if spec.name == "on-window", random.chance(0.8) { arguments = ["7", random.pick(verbSpecs).name] + arguments }
  let gap = { (r: inout Random) in r.pick([" ", " ", " ", "  ", "\t"]) }
  var line = random.chance(0.1) ? gap(&random) : ""
  line += random.chance(0.03) ? random.pick(["", "nope", "Focus-column"]) : spec.name
  for a in arguments { line += gap(&random) + a }
  if random.chance(0.1) { line += gap(&random) }

  let verb: String
  do {
    switch try parseVerb(line) {
    case .layout(let c): verb = "Verb.Layout { 0: \(shown(c)) }"
    case .daemon(let v): verb = "Verb.Daemon { 0: \(shown(v)) }"
    }
  } catch { let e = error as! CommandParseError; verb = "\(e.code): \(e)" }
  let effects: String
  do {
    let c = try parseCommand(line)
    let flags = [
      c.editsSelectedLayout, c.animatesManagedLayout, c.activatesWorkspace, c.movesWindowBetweenWorkspaces, c.explicitlyFocusesFloating,
      c.movesWindowsAcrossMonitors, c.followsWindowMove, c.movesFloatingWindow, c.resizesFloatingWindow,
    ]
    effects = flags.map(String.init).joined(separator: " ")
  } catch { effects = "\(error)" }
  // `resizes` alone is not public in Swift: its union with `edits` is.
  var got = blood("verb", line).components(separatedBy: "\n")
  if var last = got.last?.split(separator: " ").map(String.init), last.count == 9, last.allSatisfy({ $0 == "true" || $0 == "false" }) {
    if last[0] == "true" { last[1] = "true" }
    got[got.count - 1] = last.joined(separator: " ")
  }
  let expected = "\(verb)\n\(verbCacheKey(line) ?? "-")\n\(verbIsAllowedOverIPC(line))\n\(effects)"
    .replacingOccurrences(of: "e+", with: "e")
  expect(["verb", line], got.joined(separator: "\n"), expected)
  cover("verb parsed", verb.hasPrefix("Verb"))
  cover("verb refused", !verb.hasPrefix("Verb"))

  var typo = Array(random.pick(verbSpecs).name)
  for _ in 0..<random.int(0...3) where !typo.isEmpty {
    let at = random.int(0...typo.count - 1)
    if random.chance(0.5) { typo.remove(at: at) } else { typo[at] = random.pick(["a", "-", "é"]) }
  }
  if random.chance(0.2) { typo = Array(typo.prefix(random.int(0...8))) }
  expect(["suggest", String(typo)], blood("suggest", String(typo)), verbSuggestions(for: String(typo)).joined(separator: " "))
}
