import DefiConfig
import DefiModel
import Foundation

private struct Field {
  var key: String
  var good: [String]
  var bad: [String]
}

private let flags = ["true", "false"]
private let notFlags = ["1", "\"yes\""]
private let widths = ["0.5", "1", "0.05", "[0.3]"]
private let gapValues = ["0", "12", "8.5", "256", "1_0"]
private let badGaps = ["-1", "257", "nan", "\"8\"", "inf"]
private let colors = ["\"#FF00FF00\"", "\"0x80abcdef\"", "'0XFFFFFFFF'"]
private let badColors = ["\"#FFF\"", "\"red\"", "\"#GG00FF00\"", "3"]

private func fields(_ table: String) -> [Field] {
  func flag(_ key: String) -> Field { Field(key: key, good: flags, bad: notFlags) }
  func number(_ key: String, _ good: [String], _ bad: [String]) -> Field { Field(key: key, good: good, bad: bad) }
  let outer = ["outer_top_gap", "outer_right_gap", "outer_bottom_gap", "outer_left_gap"].map { number($0, gapValues, badGaps) }
  let display = [
    number("default_column_width", ["0.5", "1", "0.05"], ["0", "1.1", "true"]),
    number("preset_column_widths", ["[0.3, 0.5]", "[1]", "[\n  0.25, # quarter\n  0.75,\n]"], ["[]", "[0.5, 2]", "0.5"]),
  ] + outer
  switch table {
  case "":
    return [
      Field(key: "mod", good: ["\"alt\"", "\"cmd+shift\"", "\"ctrl + alt\"", "\"rcmd\"", "\"shift\"", "\"ctrl+alt+cmd+shift\"", "\"LALT+alt\""], bad: ["\"\"", "\"hyper\"", "4"]),
      flag("show_cheatsheet_on_modifier_hold"),
      Field(
        key: "disabled_keys", good: ["[\"mod-h\", \"mod-u\"]", "[]", "[\"ctrl-alt-f\"]", "['mod-[']"], bad: ["[\"h\"]", "[\"mod-h\", \"MOD-H\"]", "\"mod-h\"", "[\"mod--a\"]"]),
    ]
  case "input":
    return [
      flag("focus_follows_mouse"), number("focus_follows_mouse_max_scroll_amount", ["0", "0.33", "1"], ["1.5", "-1"]),
      number("focus_follows_mouse_delay_ms", ["0", "1000", "70"], ["1001", "-1", "1.5"]), flag("mouse_follows_focus"),
      flag("mod_drag_moves_windows"), flag("scroll_gestures"),
      Field(key: "scroll_gesture_modifier", good: ["\"alt\"", "\"mod\"", "\"mod-shift\""], bad: ["\"none\"", "\"x\"", "false"]),
      number("scroll_gesture_fingers", ["2", "3", "4"], ["1", "5", "3.0"]), number("scroll_gesture_speed", ["0.25", "2", "4"], ["0.2", "5"]),
      flag("scroll_gesture_snap"), flag("haptics"), flag("overview_gesture"), number("overview_gesture_fingers", ["3", "4"], ["2", "5"]),
      flag("overview_gesture_focuses_hovered"),
    ]
  case "layout":
    return display + [
      number("preset_window_heights", ["[0.5]", "[0.95, 0.05]"], ["[]", "[1]"]),
      Field(key: "center_focused_column", good: ["\"never\"", "\"always\"", "\"on-overflow\""], bad: ["\"sometimes\"", "true"]),
      flag("always_center_single_column"), Field(key: "default_column_display", good: ["\"normal\"", "\"tabbed\""], bad: ["\"tabs\"", "1"]),
      number("gaps", gapValues, badGaps), number("reserved_top", ["0", "32"], ["-1", "513"]), number("reserved_bottom", ["0", "32"], ["-1", "513"]),
      flag("hide_parked_edges"),
    ]
  case "layout.monitors.\"Studio Display\"", "layout.monitors.Écran", "layout.monitors.LG": return display
  case "animation": return [flag("enabled"), number("stiffness", ["100", "2000"], ["99", "2001"]), number("damping_ratio", ["0.5", "1"], ["0.4", "1.1"])]
  case "overview":
    return [
      number("zoom", ["0", "0.75"], ["0.8"]), flag("window_previews"), number("window_corner_radius", ["0", "64"], ["65"]), flag("search_bar"),
      flag("free_scroll"), flag("pinch_zoom"),
    ]
  case "decorations.borders":
    return [
      flag("enabled"), number("width", ["0", "6"], ["65", "-2"]), Field(key: "color", good: colors, bad: badColors),
      Field(key: "floating_color", good: colors, bad: badColors), flag("inactive_enabled"), Field(key: "inactive_color", good: colors, bad: badColors),
      number("inactive_dim", ["0", "0.9"], ["1"]), flag("capture_enabled"), Field(key: "placement", good: ["\"inside\"", "\"outside\""], bad: ["\"center\""]),
    ]
  case "menu_bar":
    return [
      flag("enabled"), Field(key: "workspace_style", good: ["\"name\"", "\"icon\"", "\"icon_and_name\"", "\"number\"", "\"none\""], bad: ["\"names\""]),
      Field(key: "indicator", good: ["\"dot\"", "\"pill\"", "\"box\"", "\"circle\""], bad: ["\"star\""]),
      Field(key: "inactive_style", good: ["\"filled\"", "\"outlined\""], bad: ["1"]), flag("equal_width"),
      Field(key: "show", good: ["\"all\"", "\"current\"", "\"active\""], bad: ["\"none\""]), flag("columns"),
      Field(key: "columns_style", good: ["\"bars\"", "\"icons\""], bad: ["\"icon\""]), flag("columns_app_colors"),
      number("columns_width", ["30", "300"], ["29", "301"]),
    ]
  case "workspaces":
    return [
      Field(key: "icons", good: ["{ dev = \"hammer\" }", "{ \"dev\" = \"a\", web = 'b' }"], bad: ["{ dev = \"\" }", "{ nope = \"x\" }", "{ dev = 1 }"]),
      Field(key: "default", good: ["\"web\"", "\"dev\""], bad: ["\"nope\""]), flag("show_name_on_switch"),
      Field(key: "monitors", good: ["{ dev = 2 }", "{ dev = 1, chat = 3 }"], bad: ["{ dev = 0 }", "{ nope = 1 }", "{ web = 1 }"]),
      Field(key: "monitor_ids", good: ["{ web = \"AB-1\" }", "{ web = [\"AB-1\", \"CD-2\"] }"], bad: ["{ web = [] }", "{ web = [\"A\", \"A\"] }", "{ nope = \"A\" }", "{ web = \"\" }"]),
    ]
  case "rules":
    return [
      Field(key: "app_id", good: ["\"com.apple.Safari\"", "\"safari\"", "\"org.example.café\""], bad: ["1"]),
      Field(key: "title", good: ["\"PRÉFÉRENCES\"", "\"doc\"", "\"\""], bad: ["[]"]), Field(key: "title_regex", good: ["'^doc.*\\d$'", "\"é+\""], bad: ["\"(\""]),
      Field(key: "role", good: ["\"AXWindow\""], bad: ["2"]), Field(key: "subrole", good: ["\"AXDialog\"", "\"AXStandardWindow\""], bad: ["2"]),
      Field(key: "workspace", good: ["\"dev\"", "\"web\""], bad: ["\"nope\""]), Field(key: "monitor", good: ["\"LG\"", "\"studio display\"", "\"ÉCRAN\""], bad: ["\"\"", "2"]),
      flag("follow_focus"), flag("open_focused"), Field(key: "window", good: ["\"force-floating\"", "\"force-tiled\""], bad: ["\"floating\""]),
      flag("intrinsic_size"), number("initial_column_width", ["0.5", "1"], ["0", "2"]), flag("include_initial_width_in_cycle"),
      Field(key: "pin", good: ["\"left\"", "\"right\""], bad: ["\"up\""]), Field(key: "floating", good: [], bad: flags),
    ]
  default: return []
  }
}

private let goodKeys = [
  ("mod-h", "\"focus-column left\""), ("mod-return", "\"workspace web\""), ("ctrl-shift-x", "'spawn-sh echo hi'"), ("option-command-1", "\"workspace dev\""),
  ("mousemiddle", "\"toggle-overview\""), ("mod-mouse7", "\"maximize-column\""), ("mod-é", "\"center-column\""), ("mod-n\u{303}", "\"center-column\""),
  ("ralt-alt-j", "\"focus-window down\""), ("mod-[", "\"toggle-floating\""), ("cmd-o", "\"open-settings\""), ("mod-t", "\"move-column-to-workspace dev\""),
  ("mod-y", "\"send-window-to-workspace  up\""), ("mod-g", "\"move-column-to-workspace-name web\""), ("alt-mouseback", "\"move-window-to-workspace dev\""),
]
private let badKeys = [
  ("h", "\"focus-column left\""), ("mod-mouse4", "\"focus-column left\""), ("mod-zz", "\"focus-column left\""), ("mod-b", "\"nope\""), ("mod-b", "\"\""),
  ("mod-b", "\"workspace nope\""), ("mod-b", "\"status\""), ("mod-b", "3"), ("mouse33", "\"toggle-overview\""),
]

private func spelled(_ key: String) -> String {
  key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? key : "\"\(key)\""
}

/// A configuration with `faults` faulty lines at most, in the spellings people use.
func randomDocument(_ random: inout Random, faults: Int, unknown: Bool) -> String {
  var left = faults
  var lines: [String] = []
  let tables = [
    "", "input", "layout", "layout.monitors.\"Studio Display\"", "layout.monitors.Écran", "layout.monitors.LG", "animation", "overview",
    "decorations.borders", "menu_bar", "workspaces", "keys",
  ] + Array(repeating: "rules", count: random.int(0...6))
  func decorate(_ line: String, _ random: inout Random) -> [String] {
    let comment = random.chance(0.15) ? random.pick([" # why", "\t# a = \"b\"", "#x"]) : ""
    return (random.chance(0.1) ? ["# \(random.pick(["about", "[layout]", "gaps = 3"]))"] : []) + [line + comment] + (random.chance(0.1) ? [""] : [])
  }
  for table in tables where table.isEmpty || table == "workspaces" || random.chance(0.45) {
    if !table.isEmpty {
      if random.chance(0.7) { lines.append("") }
      if random.chance(0.2) { lines.append("# \(table)") }
      if random.chance(0.05) { lines.append("") }
      let header = table == "rules" ? "[[rules]]" : random.chance(0.1) ? "[ \(table) ]" : "[\(table)]"
      lines += decorate(header, &random).filter { !$0.isEmpty }
    }
    if table == "keys" {
      var pool = goodKeys
      pool.shuffle(using: &random)
      for (key, command) in pool.prefix(random.int(0...6)) { lines += decorate("\(spelled(key)) = \(command)", &random) }
      if left > 0, random.chance(0.5) {
        let (key, command) = random.pick(badKeys)
        lines.append("\(spelled(key)) = \(command)")
        left -= 1
      }
      continue
    }
    if table == "workspaces" {
      if left > 0, random.chance(0.2) {
        lines.append("names = " + random.pick(["[\"dev\", \"dev\", \"web\", \"chat\"]", "[\"a b\", \"dev\", \"web\", \"chat\"]", "[\"__defi_dynamic_1\", \"dev\", \"web\", \"chat\"]", "\"dev\""]))
        left -= 1
      } else {
        lines += decorate("names = " + random.pick(["[\"dev\", \"web\", \"chat\"]", "[\n  \"chat\", # talk\n  'dev',\n  \"web\"\n]", "[ \"web\", \"dev\", \"chat\", \"été\" ]"]), &random)
      }
    }
    var pool = fields(table)
    pool.shuffle(using: &random)
    for field in pool.prefix(random.int(0...min(5, pool.count))) {
      let bad = left > 0 && random.chance(0.3)
      guard let value = (bad ? field.bad : field.good).randomElement(using: &random) else { continue }
      if bad { left -= 1 }
      let equals = random.pick([" = ", " = ", "=", "   =  "])
      lines += decorate("\(random.chance(0.05) ? "\"\(field.key)\"" : field.key)\(equals)\(value)", &random)
    }
    if unknown, random.chance(0.3) { lines.append(random.pick(["duration_ms = 3", "\"un known\" = {a = 1}", "nope.x = 2"])) }
  }
  return lines.joined(separator: "\n") + (random.chance(0.9) ? "\n" : "")
}

private func text(_ x: Double?) -> String { x.map { "\($0)" } ?? "-" }
private func text(_ x: [Double]) -> String { x.map { "\($0)" }.joined(separator: ",") }

private func described(_ c: Config) -> String {
  let i = c.input, l = c.layout, b = c.decorations.borders, o = c.overview, m = c.menuBar
  func name<T: RawRepresentable<String>>(_ type: String, _ value: T) -> String {
    "\(type)." + (value.rawValue == "none" ? "Nothing" : value.rawValue.split(separator: "_").map(\.capitalized).joined())
  }
  let outer = [l.outerTopGap, l.outerRightGap, l.outerBottomGap, l.outerLeftGap].map(text).joined(separator: " ")
  var out = [
    "input \(i.focusFollowsMouse) \(text(i.focusFollowsMouseMaxScrollAmount)) \(i.focusFollowsMouseDelayMS) \(i.mouseFollowsFocus) \(i.modDragMovesWindows)",
    "scroll \(i.scrollGestures) \(c.scrollGestureModifier) \(i.scrollGestureFingers) \(i.scrollGestureSpeed) \(i.scrollGestureSnap) \(i.haptics)",
    "gesture \(i.overviewGesture) \(i.overviewGestureFingers) \(i.overviewGestureFocusesHovered) \(i.overviewSwipesMoveStrip) \(i.overviewGestureActive)",
    "widths \(l.defaultColumnWidth) \(text(l.presetColumnWidths)) \(text(l.presetWindowHeights))",
    "strip \(l.centerFocusedColumn.rawValue) \(l.alwaysCenterSingleColumn) \(l.defaultColumnDisplay == .tabbed) \(l.gaps) \(outer) \(l.reservedTop) \(l.reservedBottom) \(l.hideParkedEdges)",
    "animation \(c.animation.enabled) \(c.animation.stiffness) \(c.animation.dampingRatio)",
    "overview \(o.zoom) \(o.windowPreviews) \(o.windowCornerRadius) \(o.searchBar) \(o.freeScroll) \(o.pinchZoom)",
    "borders \(b.enabled) \(b.width) \(b.color) \(b.floatingColor ?? "-") \(b.inactiveEnabled) \(b.inactiveColor) \(b.inactiveDim) \(b.captureEnabled) \(b.placement)",
    "menu \(m.enabled) \(name("LabelStyle", m.workspaceStyle)) \(name("Indicator", m.indicator)) \(name("InactiveStyle", m.inactiveStyle)) \(m.equalWidth) \(name("MenuDisplays", m.show)) \(m.columns) \(name("ColumnsStyle", m.columnsStyle)) \(m.columnsAppColors) \(m.columnsWidth)",
    "workspaces \(c.workspaces.defaultName ?? "-") \(c.workspaces.showNameOnSwitch)",
    "keys \(c.mod) \(c.showCheatsheetOnModifierHold) \(c.disabledKeys.joined(separator: ","))",
  ]
  for (name, d) in l.monitors.sorted(by: { $0.key < $1.key }) {
    let outer = [d.outerTopGap, d.outerRightGap, d.outerBottomGap, d.outerLeftGap].map(text).joined(separator: " ")
    out.append("display \(name) \(text(d.defaultColumnWidth)) \(d.presetColumnWidths.map(text) ?? "-") \(outer)")
  }
  for name in c.workspaces.names {
    out.append("workspace \(name) \(c.workspaces.icons[name] ?? "-") \(c.workspaces.monitors[name] ?? 0) \((c.workspaces.monitorIDs[name] ?? []).joined(separator: ","))")
  }
  let mouse = c.mouseBindings
  for (keys, command) in c.keys.sorted(by: { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }) { out.append("key \(keys) = \(command) \(mouse[keys] != nil)") }
  return out.joined(separator: "\n")
}

/// Which of two conflicting shortcuts comes first depends on Swift's dictionary order.
private func ordered(_ message: String) -> String {
  let prefix = "refused conflicting key bindings: "
  guard message.hasPrefix(prefix) else { return message }
  return prefix + message.dropFirst(prefix.count).components(separatedBy: " and ").sorted().joined(separator: " and ")
}

@MainActor func checkConfig(_ random: inout Random) {
  let faults = random.pick([0, 0, 1, 1, 3])
  let source = randomDocument(&random, faults: faults, unknown: random.chance(0.3))
  let answer = ordered(blood("config", source))
  var config: Config?
  do {
    config = try Config.decode(Data(source.utf8))
    expect(["config", source], answer, described(config!))
  } catch let error as ConfigError {
    if faults > 1 {
      guard answer.hasPrefix("refused") else { fail("blood accepts, swift says \(error)\n\(source)") }
    } else {
      expect(["config", source], answer, ordered("refused \(error)"))
      cover("config refused", true)
    }
  } catch {
    guard answer.hasPrefix("refused") else { fail("blood accepts, swift says \(error)\n\(source)") }
  }
  expect(["unknown", source], blood("unknown", source), Config.unknownKeys(in: Data(source.utf8)).joined(separator: "\n"))
  guard let config else { return }
  cover("config read", true)

  for _ in 0..<8 { checkDecision(&random, source, config) }
  checkDocument(&random, source, config)
}

@MainActor private func checkDecision(_ random: inout Random, _ source: String, _ config: Config) {
  let app = random.pick(["com.apple.Safari", "SAFARI", "org.example.CAFÉ", "Safari"])
  let title = random.pick(["Doc 12", "mes préférences", "ÉÉ", "e\u{301}", ""])
  let role = random.pick(["AXWindow", "AXWindow", "-"]), subrole = random.pick(["-", "AXDialog", "AXStandardWindow"])
  let displays = random.pick([["LG"], ["Studio Display", "lg"], ["écran", "Built-in"], ["None"]])
  let d = config.decision(appID: app, title: title, role: role == "-" ? nil : role, subrole: subrole == "-" ? nil : subrole, displays: displays)
  let expected = "\(d.workspace?.rawValue ?? "-") \(d.monitor ?? "-") \(d.display ?? "-") \(d.followFocus) \(d.openFocused.map(String.init) ?? "-") \(d.floating) \(d.forceTiling) \(d.intrinsicSize) \(text(d.initialColumnWidth)) \(d.includeInitialWidthInCycle) \(d.pin?.rawValue ?? "-")"
  expect(["decide", source, app, title], blood("decide", source, app, title, role, subrole, displays.joined(separator: ",")), expected)
  cover("rule matched", d != RuleDecision())
}

@MainActor private func checkDocument(_ random: inout Random, _ source: String, _ config: Config) {
  var document = LosslessTOMLDocument(source)
  var log: [String] = [], edits: [String] = []
  func refusal(_ error: WorkspaceEditError) -> String {
    switch error {
    case .unknown(let n): "unknown \(n)"
    case .exists(let n): "exists \(n)"
    case .invalid(let n): "invalid \(n)"
    case .referencedByRules(let r): "rules \(r.map(String.init).joined(separator: ","))"
    case .referencedByShortcuts(let s): "shortcuts \(s.joined(separator: ","))"
    }
  }
  let tables = ["", "input", "layout", "layout.monitors.\"Studio Display\"", "layout.monitors.'New One'", "keys", "workspaces", "animation", "rules"]
  for _ in 0..<random.int(1...6) {
    var table = random.pick(tables)
    var key = fields(table).randomElement(using: &random)?.key ?? random.pick(["mod-h", "mod-é", "mod-["])
    if random.chance(0.1) { key = "a \"b\\" }
    let index = random.int(0...3)
    switch random.int(0...11) {
    case 0...3:
      let value = random.chance(0.25) ? nil : random.pick(["1", "\"x # y\"", "[1, 2]", "true"])
      edits.append("set\t\(table)\t\(key)\t\(value ?? "-")\t\(table == "rules" ? index : 0)")
      document.set(table: table, key: key, value: value, occurrence: table == "rules" ? index : 0)
    case 4:
      edits.append("value\t\(table)\t\(key)\t0")
      log.append(document.value(table: table, key: key) ?? "-")
    case 5:
      if table == "rules" { table = "layout" }
      edits.append("defines\t\(table)\t\(key)")
      log.append("\(document.defines(table: table, key: key))")
    case 6:
      var values: [String: String] = [:]
      for name in ["dev", "web", "un nom"] where random.chance(0.5) { values[name] = random.pick(["1", "\"b\""]) }
      let (parent, name) = random.pick([("workspaces", "icons"), ("workspaces", "monitors"), ("decorations", "borders")])
      edits.append((["map", parent, name] + values.flatMap { [$0.key, $0.value] }).joined(separator: "\t"))
      document.setMap(table: parent, key: name, values: values)
    case 7:
      edits.append("append\trules\t\"new\"")
      document.appendArrayTable("rules", values: [("app_id", "\"new\"")])
    case 8:
      if table == "rules" || table.isEmpty { table = "animation" }
      edits.append("drop\t\(table)")
      document.removeTable(table)
    case 9:
      edits.append("remove\trules\t\(index)")
      document.removeArrayTable("rules", occurrence: index)
    case 10:
      let to = random.int(0...3)
      edits.append("move\trules\t\(index)\t\(to)")
      document.moveArrayTable("rules", from: index, to: to)
    default:
      let old = random.pick(["dev", "web", "chat", "nope"]), new = random.pick([" new ", "up", "dev", "a b", "", "__defi_dynamic_9"])
      switch random.int(0...2) {
      case 0:
        edits.append("add\t\(new)")
        do { log.append(try document.addWorkspace(new, in: config)) } catch { log.append(refusal(error)) }
      case 1:
        edits.append("rename\t\(old)\t\(new)")
        do { log.append(try document.renameWorkspace(old, to: new, in: config)) } catch { log.append(refusal(error)) }
      default:
        let clears = random.chance(0.6)
        edits.append("delete\t\(old)\t\(clears)")
        do {
          try document.removeWorkspace(old, in: config, clearingRules: clears)
          log.append("ok")
          cover("workspace removed", true)
        } catch { log.append(refusal(error)) }
      }
    }
    log.append("\(document.arrayTableCount("rules"))")
  }
  let script = edits.joined(separator: "\n")
  expect(["edit", source, script], blood("edit", source, script), log.joined(separator: "\n") + "\n" + document.render())
}
