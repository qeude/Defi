import AppKit
import CDefi
import DefiConfig
import DefiMacOS
import DefiModel
@testable import DefiUI

@MainActor private func asked(_ fields: String...) -> [String] {
  let input = Array(fields.joined(separator: "\u{1f}").utf8)
  let count = Int(defi_chrome(input, input.count, &textOutput, textOutput.count))
  if count == 0 { trapped(fields.joined(separator: "\n~~~\n")) }
  return String(decoding: textOutput[..<count], as: UTF8.self).components(separatedBy: "\n")
}

private func same(_ got: String, _ expected: [CGFloat]) -> Bool {
  let numbers = got.split(separator: " ").compactMap { Double($0) }
  return numbers.count == expected.count && zip(numbers, expected).allSatisfy { abs($0 - $1) < 1e-9 }
}

private func options(_ c: MenuBarConfig, update: Bool, contrast: Bool) -> String {
  let style = [WorkspaceLabelStyle.name, .icon, .iconAndName, .number, .none].firstIndex(of: c.workspaceStyle)!
  let indicator = [MenuBarIndicator.dot, .pill, .box, .circle].firstIndex(of: c.indicator)!
  let show = [MenuBarDisplays.all, .current, .active].firstIndex(of: c.show)!
  let flags = [c.columns, c.columnsStyle == .icons, c.columnsAppColors].map { $0 ? "1" : "0" }
  return ["\(style)", "\(indicator)", c.inactiveStyle == .outlined ? "1" : "0", c.equalWidth ? "1" : "0", "\(show)", flags[0], flags[1], flags[2],
    "\(c.columnsWidth)", "1", update ? "1" : "0", contrast ? "1" : "0"].joined(separator: ",")
}

private func numbers(_ r: CGRect) -> [CGFloat] { [r.minX, r.minY, r.width, r.height] }

@MainActor func checkChrome(_ random: inout Random) {
  checkMarks(&random)
  checkBars(&random)
  checkSheet(&random)
}

@MainActor private func checkMarks(_ random: inout Random) {
  let names = ["dev", "web", "mail", "déjà", "4"], icons = ["terminal", "globe", "not.a.real.defi.symbol"]
  func display(_ id: UInt64, focused: Bool) -> MenuMonitor {
    let ids = names.shuffled(using: &random).prefix(random.int(1...4))
    let workspaces = ids.enumerated().map { index, name in
      MenuWorkspace(id: "\(id)\(name)", label: random.chance(0.2) ? "x\(name)" : name, icon: random.chance(0.5) ? random.pick(icons) : nil,
        position: index + 1, isEmpty: random.chance(0.4))
    }
    return MenuMonitor(id: id, isFocused: focused, activeWorkspace: random.pick(workspaces).id, workspaces: workspaces)
  }
  func side() -> [MenuMonitor] {
    let focused = random.int(1...2)
    return (1...random.int(1...2)).map { display(UInt64($0), focused: $0 == focused) }
  }
  let sides = [side(), side()]
  let config = MenuBarConfig(workspaceStyle: random.pick([.name, .icon, .iconAndName, .number, .none]), indicator: random.pick([.dot, .pill, .box, .circle]),
    inactiveStyle: random.pick([.filled, .outlined]), equalWidth: random.chance(0.5), show: random.pick([.all, .current, .active]))
  let update = random.chance(0.3), contrast = random.chance(0.3), progress = random.pick([0, 0.1, 0.5, 0.9, 1, Double.random(in: 0..<1, using: &random)])
  let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
  let labels = Set(sides.joined().flatMap(\.workspaces).flatMap { [$0.label, "\($0.position)"] })
  let glyphs = labels.map { "label=\($0)=\(($0 as NSString).size(withAttributes: [.font: font]).width)" }
    + icons.map { "icon=\($0)=\(menuBarSymbol($0)!.size.width)" }
  let layouts = sides.map { side -> MenuBarLayout in
    let state = MenuBarState(accessibilityState: { .granted }, detectConflictingWindowManagers: { [] })
    state.update(monitors: side, config: config)
    return menuBarLayout(state.displayedMonitors, config: config, updateAvailable: update, increaseContrast: contrast)
  }
  let shown = MenuBarMorph(from: layouts[0], to: layouts[1], mix: interpolate).layout(progress: progress)
  let texts = sides.map { side in
    side.map { m in
      (["\(m.id):\(m.isFocused ? 1 : 0):\(m.activeWorkspace)"]
        + m.workspaces.map { "\($0.id):\($0.label):\($0.icon ?? ""):\($0.position):\($0.isEmpty ? 1 : 0)" }).joined(separator: ";")
    }.joined(separator: "|")
  }
  let clicks = (0..<6).map { _ in Double.random(in: -10...(shown.size.width + 20), using: &random) }
  let got = asked("marks", options(config, update: update, contrast: contrast), glyphs.joined(separator: ";"), texts[0], texts[1], "\(progress)",
    clicks.map { "\($0)" }.joined(separator: ","))
  var words: [String] = []
  func word(_ text: String?) -> CGFloat {
    guard let text else { return -1 }
    if !words.contains(text) { words.append(text) }
    return CGFloat(words.firstIndex(of: text)!)
  }
  var expected = [shown.size.width, CGFloat(shown.dividers.count), CGFloat(shown.marks.count)] + shown.dividers
  for mark in shown.marks {
    expected += numbers(mark.rect) + [mark.radius, mark.fill, mark.stroke]
    let old = mark.outgoing
    expected += [word(old?.label), word(old?.icon), old?.alpha ?? 0, old?.knockout == true ? 1 : 0]
    expected += [word(mark.label), word(mark.icon), mark.contentAlpha, mark.knockout ? 1 : 0]
  }
  let hits = clicks.map { shown.workspace(atX: $0) ?? "-" }.joined(separator: ",")
  guard same(got[0], expected), got[1] == words.joined(separator: ","), got[2] == hits
  else { fail("marks \(config) \(texts) at \(progress)\nswift: \(expected) \(words) \(hits)\nblood: \(got)") }
  cover("mark crossfaded", shown.marks.contains { $0.outgoing != nil })
  cover("mark clicked", hits.contains { $0 != "-" && $0 != "," })
}

@MainActor private func checkBars(_ random: inout Random) {
  let config = MenuBarConfig(columns: true, columnsStyle: random.pick([.bars, .icons]), columnsAppColors: random.chance(0.5), columnsWidth: random.pick([20, 60, 80, 160]))
  let contrast = random.chance(0.3), progress = random.pick([0, 0.2, 0.7, 1, Double.random(in: 0..<1, using: &random)])
  func side() -> MenuMonitor? {
    guard random.chance(0.95) else { return nil }
    var x = random.points(-3_000...0), id = UInt64(random.int(1...6))
    let columns = (0..<random.int(1...7)).map { _ -> MenuColumn in
      let width = random.points(80...1_800), tabbed = random.chance(0.2)
      let windows = (0..<(tabbed ? 1 : random.pick([1, 1, 2, 3, 5]))).map { _ in id += 1; return MenuWindow(id: id, processID: random.chance(0.8) ? Int32(id % 5 + 1) : nil) }
      defer { x += width + random.pick([0, 8]) }
      return MenuColumn(x: x, width: width, windows: windows, focusedWindow: random.int(0...(windows.count - 1)), tabbed: tabbed)
    }
    return MenuMonitor(id: 1, isFocused: true, activeWorkspace: "1", workspaces: [], columns: columns,
      focusedColumn: random.chance(0.9) ? random.int(0...(columns.count - 1)) : nil, screenWidth: random.points(800...2_560))
  }
  let sides = [side(), side()]
  let layouts = sides.map { menuBarColumnsLayout($0, maxWidth: config.columnsWidth, style: config.columnsStyle, appColors: config.columnsAppColors, increaseContrast: contrast) }
  let shown = MenuBarMorph(from: layouts[0], to: layouts[1], mix: interpolate).layout(progress: progress)
  let texts = sides.map { side -> String in
    guard let side else { return "" }
    return (["\(side.screenWidth):\(side.focusedColumn.map(String.init) ?? "")"] + side.columns.map { c in
      "\(c.x):\(c.width):\(c.focusedWindow):\(c.tabbed ? 1 : 0):" + c.windows.map { "\($0.id)/\($0.processID.map(String.init) ?? "")" }.joined(separator: "+")
    }).joined(separator: ";")
  }
  let clicks = (0..<6).map { _ in Double.random(in: -10...(shown.size.width + 10), using: &random) }
  let got = asked("bars", options(config, update: false, contrast: contrast), texts[0], texts[1], "\(progress)", clicks.map { "\($0)" }.joined(separator: ","))
  let flags = [shown.style == .icons, shown.appColors, shown.increaseContrast, shown.isMoving].map { $0 ? CGFloat(1) : 0 }
  var expected = [shown.size.width, CGFloat(shown.rails.count), CGFloat(shown.cells.count)] + numbers(shown.frame) + [shown.leftRadius, shown.rightRadius] + flags
  for rail in shown.rails { expected += numbers(rail.rect) + [rail.alpha] }
  for c in shown.cells {
    expected += numbers(c.rect) + [c.topRadius, c.bottomRadius, c.alpha, c.focus, c.iconSize, c.iconAlpha, CGFloat(c.processID ?? -1), CGFloat(c.column)]
    expected += [CGFloat(c.replaced?.processID ?? -1), c.replaced?.iconAlpha ?? 0, c.replaced?.progress ?? -1]
  }
  let hits = clicks.map { x in shown.windowID(atX: x).map(String.init) ?? "-" }.joined(separator: ",")
  guard same(got[0], expected), got[1] == hits else { fail("bars \(config) \(contrast) \(texts) at \(progress)\nswift: \(expected) \(hits)\nblood: \(got)") }
  cover("cell replaced", shown.cells.contains { $0.replaced != nil })
  cover("rail drawn", !shown.rails.isEmpty)
}

@MainActor private func checkSheet(_ random: inout Random) {
  let modifiers = ["mod", "mod-shift", "mod-cmd", "mod-cmd-shift", "ctrl-alt", "lalt", "ctrl", "ralt-shift", "cmd"]
  let keys = ["h", "left", "right", "1", "9", "tab", "home", "pagedown", "return", "space", "f3", "mousemiddle", "mouse7"]
  let commands = ["focus-column left", "focus-column first", "move-column right", "workspace web", "close-window", "recent-windows next", "focus-window down", "toggle-floating",
    "set-column-width +10%", "set-window-height -5%", "move-column-to-workspace web", "move-window-to-workspace-position 3", "focus-workspace-position 2", "focus-workspace up",
    "focus-monitor right", "toggle-overview", "spawn-sh open -a Safari", "pin-column left", "cycle-width next", "move-workspace-to-monitor left", "center-column",
    "send-window-to-workspace-name web", "join-window left", "toggle-scratchpad", "switch-preset-window-height", "focus-window-previous"]
  var source = "mod = \"\(random.pick(["ctrl+alt", "cmd", "lctrl+lalt", "ctrl+alt+cmd+shift"]))\"\n"
  if random.chance(0.4) { source += "[input]\nmod_drag_moves_windows = false\n" }
  source += "[keys]\n"
  var used = Set<String>()
  for _ in 0..<random.int(0...12) {
    let chord = "\(random.pick(modifiers))-\(random.pick(keys))"
    if used.insert(chord).inserted { source += "\"\(chord)\" = \"\(random.pick(commands))\"\n" }
  }
  let symbol = random.chance(0.5)
  let got = asked("sheet", source, symbol ? "1" : "0").joined(separator: "\n")
  guard let config = try? Config.decode(Data(source.utf8)) else {
    guard got.hasPrefix("refused") else { fail("sheet accepted\n\(source)") }
    return
  }
  let groups = shortcutGroups(config: config, layout: nil, displayMod: symbol)
  var rows = [(1...min(4, groups.count)).map { count in
    var next = 0
    return CheatsheetContent.columns(groups, count: count).map { column in defer { next += column.count }; return "\(next)" }.joined(separator: ",")
  }.joined(separator: "\u{1f}")]
  for group in groups {
    rows.append(group.title)
    rows += group.rows.map { row in "\(row.modifiers)|\(row.key)|\(row.action)" + (row.shifted.map { "|\($0.modifiers)|\($0.action)" } ?? "") }
  }
  // Blood keeps a label's argument apart for the translation.
  func filled(_ text: String, _ argument: String) -> String { argument.isEmpty ? text : "\(text) \(argument)" }
  let mine = got.components(separatedBy: "\u{1e}").enumerated().map { index, row -> String in
    let f = row.components(separatedBy: "\u{1f}")
    guard index > 0, f.count > 1 else { return row }
    return "\(f[0])|\(f[1])|\(filled(f[2], f[3]))" + (f.count > 4 ? "|\(f[4])|\(filled(f[5], f[6]))" : "")
  }
  guard mine == rows else { fail("sheet\n\(source)\nswift:\n\(rows.joined(separator: "\n"))\nblood:\n\(mine.joined(separator: "\n"))") }
  cover("sheet row joined", groups.contains { $0.rows.contains { $0.shifted != nil } })

  let sizes = (0..<random.int(1...4)).map { _ in CGSize(width: random.points(200...2_400), height: random.points(200...2_400)) }
  let room = CGSize(width: random.points(600...2_500), height: random.points(500...1_400))
  let layout = CheatsheetLayout(contentSizes: sizes, available: room)
  let flat = sizes.flatMap { [Double($0.width), Double($0.height)] }
  let columns = defi_sheet_columns(flat, flat.count, room.width, room.height)
  let scale = defi_sheet_scale(flat, flat.count, columns, room.width, room.height)
  guard columns == layout.columns, abs(scale - layout.scale) < 1e-12 else { fail("sheet fit \(sizes) in \(room): swift \(layout.columns) \(layout.scale), blood \(columns) \(scale)") }
}
