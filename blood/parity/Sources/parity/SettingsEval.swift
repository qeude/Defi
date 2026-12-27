import AppKit
import DefiConfig
import DefiModel
import Foundation
@testable import DefiMacOS
@testable import DefiUI

private let us = Array("asdfhgzxcv§bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `")
private let french = Array("qsdfhgwxcv<bazeryt&é\"'§(-çè_à)oui^p\rljùkm`;:,n=\t @".prefix(51))
private let usShift = Array("ASDFHGZXCV±BQWERYT!@#$^%+(&_*)}OU{IP\rLJ\"K:|<?NM>\t ~")

/// A US or French keyboard with some keys exchanged or missing.
@MainActor private func keyboard(_ random: inout Random) -> [[String]] {
  func layer(_ keys: [Character], _ random: inout Random) -> [String] {
    var out = (0..<95).map { $0 < keys.count && $0 != 36 ? String(keys[$0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : "" }
    for _ in 0..<random.pick([0, 0, 3, 12]) { out.swapAt(random.int(0...50), random.int(0...50)) }
    if random.chance(0.3) { out[random.int(0...50)] = "" }
    if random.chance(0.2) { out[random.pick([93, 94])] = random.pick(["¥", "_", "é"]) }
    return out
  }
  let plain = layer(random.chance(0.5) ? us : french, &random), shifted = layer(usShift, &random)
  let option = random.chance(0.5) ? layer(Array("åß∂ƒ˙©≈ç√§∫œ∑´®¥†¡™£¢§ˆ≠ª¶–•º‘ø¨“ˆπ\r¬∆æ˚…«≤÷˜µ≥\t[{".prefix(51)), &random) : Array(repeating: "", count: 95)
  let command = random.chance(0.7) ? plain : layer(us, &random)
  let none = Array(repeating: "", count: 95)
  return [plain, shifted, option, none, command, shifted, option, none]
}

@MainActor private func edit(_ random: inout Random, _ m: DefiSettingsModel) -> [String] {
  let names = m.config.workspaces.names, name = random.pick(names + ["nope"]), other = random.pick(names + ["-"])
  let fresh = random.pick(["mail", " notes ", "a b", "dev", "Été", "__defi_dynamic_2", ""])
  let index = random.int(0...60)
  func some(_ s: String) -> String? { s == "-" ? nil : s }
  switch random.int(0...22) {
  case 0:
    let (table, key, value) = random.pick([
      ("", "mod", "\"ralt\""), ("", "mod", "-"), ("", "mod", "\"cmd+shift\""), ("overview", "zoom", "0.5"), ("overview", "zoom", "3"), ("menu_bar", "indicator", "-"),
      ("decorations.borders", "color", "\"#FF102030\""), ("workspaces", "default", "\"web\""), ("input", "scroll_gesture_modifier", "\"alt\""),
    ])
    m.set(table: table, key: key, value: some(value))
    return ["set", table, key, value]
  case 1: let v = random.pick([0.0, 8, 12.5, 300]); m.setWindowGap(v); return ["gap", "\(v)", ""]
  case 2:
    let which = random.pick(["ends", "sides", "one"]), v: Double? = random.pick([nil, 4, 20])
    m.setScreenMargin(v, edges: which == "ends" ? [.top, .bottom] : which == "sides" ? [.right, .left] : [.left])
    return ["margin", which, v.map { "\($0)" } ?? "-"]
  case 3:
    let display = random.pick(["lg", "STUDIO DISPLAY", "New \"One\"", "écran"]), key = random.pick(["default_column_width", "outer_top_gap", "preset_column_widths"])
    let value = random.pick([key == "preset_column_widths" ? "[0.3, 0.6]" : "0.7", "-"])
    m.setMonitorLayout(display, key: key, value: some(value))
    return ["display", display, key, value]
  case 4: let on = random.chance(0.5); m.setScrollGesturesEnabled(on); return ["scroll", "\(on)", ""]
  case 5: let n = random.int(2...4); m.setScrollGestureFingers(n); return ["fingers", "\(n)", ""]
  case 6: let n: Int? = random.pick([nil, 3, 4]); m.setOverviewGestureFingers(n); return ["overview", n.map { "\($0)" } ?? "-", ""]
  case 7: m.addWorkspace(fresh); return ["add", fresh, ""]
  case 8: m.renameWorkspace(name, to: fresh); return ["rename", name, fresh]
  case 9: m.removeWorkspace(name, clearingRuleAssignments: true); return ["remove", name, ""]
  case 10: m.reorderWorkspaces([name], before: some(other)); return ["move", name, other]
  case 11 where names.contains(name): let s = random.pick(["hammer", "globe", "-"]); m.setWorkspaceIcon(name, symbol: some(s)); return ["icon", name, s]
  case 12 where names.contains(name):
    let id = random.pick(["AB-1", "CD-2", "EF-3"])
    let what = random.pick(["add", "remove", "position", "later"])
    switch what {
    case "add": m.addWorkspaceDisplay(name, identifier: id)
    case "remove": m.removeWorkspaceDisplay(name, identifier: id)
    case "later":
      if let i = m.workspaceMonitorIDs(name).firstIndex(of: id) { m.moveWorkspaceDisplays(name, fromOffsets: [i], toOffset: i + 2) }
    default:
      let p = random.pick(["", "2", "3"])
      if p.isEmpty ? m.workspaceMonitorPosition(name) != nil : Int(p) != m.workspaceMonitorPosition(name) { m.setWorkspaceMonitorPosition(name, position: Int(p)) }
      return ["monitors", name, p, "position"]
    }
    return ["monitors", name, id, what]
  case 13, 14, 15:
    let rows = m.shortcutRows, row = random.chance(0.7) && !rows.isEmpty ? rows[index % rows.count] : nil
    let keys = random.pick(["mod-h", "ctrl-alt-j", "Alt-Ctrl-X", "ralt-k", "mod-é", "mod-[", "ctrl-shift-1", "cmd-;", "mod-grave", "mod-zz", "f5", row == nil ? "mod-9" : "-"])
    let command = row != nil && random.chance(0.6) ? "-" : random.pick(["focus-column left", "workspace web", "spawn-sh ls", "workspace nope", " center-column ", "", "nonsense"])
    m.saveShortcut(row, accelerator: some(keys) ?? row?.accelerator ?? "", command: some(command) ?? row?.command ?? "")
    cover("shortcut saved", m.message == nil)
    cover("shortcut refused", m.message != nil)
    return ["shortcut", row == nil ? "-" : "\(index)", keys, command]
  case 16: if !m.shortcutRows.isEmpty { m.removeShortcut(m.shortcutRows[index % m.shortcutRows.count]) }; return ["unbind", "\(index)", ""]
  case 17:
    let rows = m.shortcutRows.filter(\.canRestore)
    if !rows.isEmpty { m.restoreShortcut(rows[index % rows.count]) }
    return ["restore", "\(index)", ""]
  case 18:
    let old = random.pick(["-", m.config.mouseBindings.keys.sorted().first ?? "-"])
    let keys = random.pick(["mousemiddle", "mod-mouse7", "alt-mouseback", "h"]), command = random.pick(["toggle-overview", "workspace web"])
    let normal = normalizedMouseAccelerator(keys, aliases: m.config.modifierAliases) ?? keys
    m.saveMouseBinding(some(old), accelerator: normal, command: command)
    return ["mouse", old, keys, command]
  case 19: m.removeRules(at: [index % 6]); return ["unrule", "\(index % 6)", ""]
  case 20:
    let groups = settingsRuleGroups(m.ruleRows), later = random.chance(0.5)
    if !groups.isEmpty {
      let i = index % groups.count, j = later ? i + 1 : i - 1
      if groups.indices.contains(j) { m.reorderRules(groups[max(i, j)].rows.map(\.id), before: groups[min(i, j)].id) }
    }
    return ["shift", "\(index)", "\(later)"]
  default:
    let groups = settingsRuleGroups(m.ruleRows)
    var d = SettingsRuleDraft(rules: groups.isEmpty ? [Rule(appID: "com.example.new")] : groups[index % groups.count].rules)
    let what = random.pick(["width", "app", "drop", "clear", "display", "follow", "first", "workspace"])
    var value = "", added: [String] = []
    switch what {
    case "width": value = random.pick(["0.5", "0.25"]); d.normal.rule.initialColumnWidth = Double(value)
    case "app": value = random.pick(["com.apple.Notes", "-", "org.example.\"q\""]); d.matcher.appID = some(value)
    case "drop": if let first = d.displays.first { d.removeDisplay(first.id) }
    case "clear":
      d.normal.rule = Rule()
      for i in d.displays.indices { d.displays[i].rule = Rule(monitor: d.displays[i].rule.monitor) }
    case "display":
      value = random.pick(["LG", "Écran", "Projector"])
      if !d.displays.contains(where: { sameDisplay($0.rule.monitor, value) }) {
        var rule = Rule(monitor: value)
        (rule.pin, rule.openFocused) = (.left, false)
        d.displays.append(.init(rule: rule))
      }
    case "follow": d.normal.rule.followFocus.toggle()
    case "first":
      d = SettingsRuleDraft(rules: [Rule(appID: d.matcher.appID)])
      d.normal.rule.window = .forceFloating
    default: value = random.pick(["web", "fresh"]); added = [value]; d.normal.rule.workspace = value
    }
    m.saveRules(d.edits, addingWorkspaces: added)
    cover("rule saved", m.message == nil)
    return ["rule", "\(index)", what, value]
  }
}

/// The Settings model put through a few edits of one file, then what its pages list.
@MainActor func checkSettings(_ random: inout Random) {
  // Swift orders a decomposed name as its composed form, Blood by its bytes; only a list order depends on it.
  let source = randomDocument(&random, faults: 0, unknown: random.chance(0.2)).precomposedStringWithCanonicalMapping
  guard (try? Config.decode(Data(source.utf8))) != nil else { return }
  let file = FileManager.default.temporaryDirectory.appending(path: "defi-parity-\(getpid()).toml")
  try! Data(source.utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let held = random.pick([[], [], ["ctrl-alt-h", "mod-1"]])
  DefiSettingsRuntimeStatus.shared.updateHeldShortcuts(held)
  let m = DefiSettingsModel(configURL: file, onSave: { _ in })
  var layers: [[String]] = []
  if random.chance(0.8) {
    layers = keyboard(&random)
    var characters: [KeyboardLayer: [UInt16: String]] = [:]
    for (i, layer) in layers.enumerated() {
      characters[KeyboardLayer(rawValue: i)] = Dictionary(uniqueKeysWithValues: layer.enumerated().filter { !$0.element.isEmpty }.map { (UInt16($0.offset), $0.element) })
    }
    m.followKeyboardLayout { KeyboardLayout(characters: characters) }
  }
  var rows: [[String]] = [], expected: [String] = []
  for _ in 0..<random.int(0...6) {
    m.dismissMessage()
    let row = edit(&random, m)
    rows.append(row)
    expected.append("# \(row[0]): \(m.message ?? "-")")
    expected.append((try? String(contentsOf: file, encoding: .utf8)) ?? "gone")
  }
  let query = random.pick(["", "col", "focus-left", " WINDOW  up", "web", "é"]), aliases = m.config.modifierAliases
  for r in m.shortcutRows {
    func label(_ mod: Bool) -> String { shortcutKeyLabel(r.accelerator, aliases: aliases, displayMod: mod, resolved: m.shortcutResolution) }
    let pause = switch passwordFieldPause(r.accelerator, aliases: aliases, resolved: m.shortcutResolution) {
    case nil: "-"
    case .namesSide?: "side"
    case .typesText?: "types"
    }
    cover("shortcut pauses", pause != "-")
    let picked = SettingsShortcutActions.picked(r.command, workspaces: m.config.workspaces.names) ?? ("-", "-")
    expected.append("key \(r.accelerator) \(r.command) \(r.defaultAccelerator ?? "-") \(r.canRestore) \(r.isEnabled) | \(label(false)) | \(label(true)) | \(pause) | \(picked.action) \(picked.argument) | \(SettingsShortcutFilter.query(query).includes(r.command))")
  }
  for n in m.config.workspaces.names { expected.append("workspace \(n) \(m.workspaceDisplaySummary(n))") }
  for g in settingsRuleGroups(m.ruleRows) {
    let d = SettingsRuleDraft(rules: g.rules)
    expected.append("rules \(g.rules.count) \(d.usesAdvanced) \(d.activePartID(connected: ["lg", "None"]) != d.normal.id) \(([d.normal] + d.displays).map { ruleActions($0.rule) }.joined(separator: "; "))")
  }
  let others = ["mod-é", "ctrl-alt-shift-;", "mousemiddle", "mod-mouse7", "ralt-return", "zz", "cmd-shift-["]
  for k in others { expected.append(shortcutKeyLabel(k, aliases: aliases, resolved: m.shortcutResolution)) }
  func pack(_ rows: [[String]]) -> String { rows.map { $0.joined(separator: "\u{1d}") }.joined(separator: "\u{1e}") }
  let fields = ["settings", source, pack(layers), held.joined(separator: "\u{1e}"), pack(rows), query, others.joined(separator: "\u{1e}")]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}
