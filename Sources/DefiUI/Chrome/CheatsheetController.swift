import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
public final class CheatsheetController {
  private let config: Config
  private var panel: NSPanel?
  private var closingPanel: NSPanel?
  private var closingEnd: Task<Void, Never>?
  /// Fitting sizes per column count: measuring builds a hosting view each, at every opening.
  private var measured: (groups: [ShortcutGroup], sizes: [CGSize])?
  private var grouped: (layout: KeyboardLayout?, displayMod: Bool, groups: [ShortcutGroup])?
  private var shown: (groups: [ShortcutGroup], frame: CGRect)?
  /// A closed panel kept briefly for the next opening: building and first drawing the SwiftUI
  /// panel cost each opening ~40 ms. Released 30 s after closing, so idle memory stays as it was.
  private var idle: (panel: NSPanel, groups: [ShortcutGroup], frame: CGRect)?
  private var idleRelease: Task<Void, Never>?

  public init(config: Config) {
    self.config = config
  }

  public func show(on monitorID: MonitorID?) {
    guard let screen = screenForMonitor(monitorID) ?? NSScreen.main else { return }
    panel?.close()
    panel = nil
    let bounds = screen.visibleFrame
    let (groups, sizes) = measure()
    let layout = CheatsheetLayout(
      contentSizes: sizes,
      available: CGSize(width: bounds.width - 48, height: bounds.height - 48)
    )
    let size = layout.panelSize
    let frame = CGRect(
      x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
      width: size.width, height: size.height
    )
    // Reopened during its closing fade: the same panel fades back from where it is.
    if let closing = closingPanel, shown?.groups == groups, shown?.frame == frame,
      let content = closing.contentView {
      closingPanel = nil
      closingEnd?.cancel()
      panel = closing
      if animates { Self.fade(content, to: 1, duration: 0.15, timing: .easeOut) } else { content.layer?.opacity = 1 }
      return
    }
    finishClosing()
    shown = (groups, frame)
    if let reused = idle, reused.groups == groups, reused.frame == frame,
      let content = reused.panel.contentView {
      idle = nil
      idleRelease?.cancel()
      panel = reused.panel
      if animates { Self.fade(content, from: 0, to: 1, duration: 0.15, timing: .easeOut) } else { content.layer?.opacity = 1 }
      reused.panel.orderFrontRegardless()
      return
    }
    idle?.panel.close()
    idle = nil
    let panel = ChromeHUDPanel(
      contentRect: frame,
      title: "Defi keyboard shortcuts",
      accessibilityLabel: "Defi keyboard shortcuts"
    )
    self.panel = panel
    // Building the SwiftUI panel is the opening's main cost; the probe names it.
    let hosting = MotionSignpost.cause("chrome") {
      let hosting = NSHostingView(rootView: CheatsheetView(
        columns: CheatsheetContent.columns(groups, count: layout.columns), layout: layout))
      hosting.sizingOptions = []
      panel.contentView = hosting
      hosting.wantsLayer = true
      return hosting
    }
    if animates {
      panel.displayIfNeeded()
      Self.fade(hosting, from: 0, to: 1, duration: 0.15, timing: .easeOut)
    }
    panel.orderFrontRegardless()
  }

  /// Groups and measures the shortcuts ahead of a show, while a held modifier waits for the sheet.
  public func prepare() {
    // Once: every modifier press of a navigation starts a hold, and the show checks the layout again.
    guard measured == nil else { return }
    _ = measure()
  }

  private func measure() -> (groups: [ShortcutGroup], sizes: [CGSize]) {
    let keyboardLayout = currentKeyboardLayout()
    let displayMod = UserDefaults.standard.object(forKey: displayModDefaultsKey) as? Bool ?? false
    let groups = grouped.flatMap { $0.layout == keyboardLayout && $0.displayMod == displayMod ? $0.groups : nil }
      ?? shortcutGroups(config: config, layout: keyboardLayout, displayMod: displayMod)
    grouped = (keyboardLayout, displayMod, groups)
    if let measured, measured.groups == groups { return measured }
    // One hosting view measures every column count.
    let measuring = NSHostingView(rootView: CheatsheetContent(columns: [groups]))
    let sizes = (1...max(1, min(4, groups.count))).map { count in
      measuring.rootView = CheatsheetContent(columns: CheatsheetContent.columns(groups, count: count))
      return measuring.fittingSize
    }
    measured = (groups, sizes)
    return (groups, sizes)
  }

  /// The render server runs the fade: AppKit's window-alpha animation stepped from the main
  /// thread, which SwiftUI's first layout keeps busy right when the panel opens.
  private static func fade(_ view: NSView, from start: Float? = nil, to opacity: Float,
    duration: TimeInterval, timing: CAMediaTimingFunctionName, lead: CFTimeInterval = 0) {
    guard let layer = view.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = start ?? (layer.presentation() ?? layer).opacity
    fade.toValue = opacity
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(name: timing)
    fade.preferredFrameRateRange = displayFrameRateRange(view.window?.screen)
    if lead > 0 {
      fade.beginTime = layer.convertTime(CACurrentMediaTime() + lead, from: nil)
      fade.fillMode = .backwards
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = opacity
    layer.add(fade, forKey: "fade")
    CATransaction.commit()
    MotionSignpost.span("cheatsheet", duration, after: lead)
  }

  public func close() {
    guard let panel else { return }
    self.panel = nil
    guard animates else { return panel.close() }
    finishClosing()
    closingPanel = panel
    // Two frames: started at once, the closing fade skipped its second and third frames. The
    // opening gains nothing from it: its first frames wait for the panel to reach the screen.
    let lead = 2 / Double(max(panel.screen?.maximumFramesPerSecond ?? 60, 1))
    if let content = panel.contentView { Self.fade(content, to: 0, duration: 0.12, timing: .easeIn, lead: lead) }
    // A reopened panel is the same NSPanel: an earlier close's end must not cut this fade.
    closingEnd?.cancel()
    closingEnd = Task { [weak self] in
      try? await Task.sleep(for: .seconds(0.12 + lead))
      guard !Task.isCancelled, self?.closingPanel === panel else { return }
      self?.finishClosing()
    }
  }

  public func dismantle() {
    closingEnd?.cancel()
    idleRelease?.cancel()
    for panel in [panel, closingPanel, idle?.panel] { panel?.close() }
    (panel, closingPanel, idle) = (nil, nil, nil)
  }

  private func finishClosing() {
    guard let closingPanel else { return }
    self.closingPanel = nil
    closingPanel.orderOut(nil)
    idle?.panel.close()
    idle = shown.map { (closingPanel, $0.groups, $0.frame) }
    idleRelease?.cancel()
    idleRelease = Task { [weak self] in
      try? await Task.sleep(for: .seconds(30))
      guard !Task.isCancelled, let self, let idle else { return }
      idle.panel.close()
      self.idle = nil
    }
  }

  private var animates: Bool {
    config.animation.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
}

struct ShortcutGroup: Equatable {
  let title: String
  let rows: [ShortcutRow]
}

struct ShortcutRow: Hashable {
  let modifiers: String
  let key: String
  let action: String
  /// The same key with Shift added, shown on the same row.
  let shifted: ShiftedShortcut?
}

struct ShiftedShortcut: Hashable {
  let modifiers: String
  let action: String
}

/// Shared with Settings, which groups its shortcut list the same way.
func shortcutSectionTitle(for category: CommandCategory?) -> LocalizedStringResource {
  switch category {
  case .column: "Columns"
  case .window: "Windows in a column"
  case .workspace: "Workspaces"
  case .monitor: "Displays"
  case .size: "Size"
  case .floating: "Floating"
  case .other, nil: "Other"
  }
}

private let shortcutSections = CommandCategory.allCases.map { String(localized: shortcutSectionTitle(for: $0)) }

// Order defines row order inside a section. Entries without an argument label the
// whole command family, which also names merged rows such as 1–9 or arrows.
let shortcutLabels: [(command: String, label: String)] = [
  ("focus-column left", String(localized: "Column left")),
  ("focus-column right", String(localized: "Column right")),
  ("focus-column first", String(localized: "First column")),
  ("focus-column last", String(localized: "Last column")),
  ("center-column", String(localized: "Center column")),
  ("center-visible-columns", String(localized: "Center visible columns")),
  ("focus-window up", String(localized: "Window up")),
  ("focus-window down", String(localized: "Window down")),
  ("consume-or-expel-window left", String(localized: "Join or leave stack left")),
  ("consume-or-expel-window right", String(localized: "Join or leave stack right")),
  ("unjoin-windows", String(localized: "Unjoin")),
  ("join-window left", String(localized: "Join left column")),
  ("join-window right", String(localized: "Join right column")),
  ("swap-window left", String(localized: "Swap window left")),
  ("swap-window right", String(localized: "Swap window right")),
  ("focus-workspace up", String(localized: "Workspace up")),
  ("focus-workspace down", String(localized: "Workspace down")),
  ("focus-window-or-workspace up", String(localized: "Window or workspace up")),
  ("focus-window-or-workspace down", String(localized: "Window or workspace down")),
  ("move-window-or-to-workspace up", String(localized: "Move window or to workspace up")),
  ("move-window-or-to-workspace down", String(localized: "Move window or to workspace down")),
  ("focus-workspace-previous", String(localized: "Previous workspace")),
  ("focus-window-previous", String(localized: "Previous window")),
  ("recent-windows next", String(localized: "Recent windows")),
  ("recent-windows previous", String(localized: "Recent windows, backward")),
  ("recent-windows next app", String(localized: "Recent windows of this app")),
  ("recent-windows previous app", String(localized: "Recent windows of this app, backward")),
  ("focus-workspace-name", String(localized: "Workspace")), ("workspace", String(localized: "Workspace")),
  ("focus-workspace-position", String(localized: "Workspace")),
  ("toggle-overview", String(localized: "Overview")),
  ("focus-column-or-monitor left", String(localized: "Column or display left")),
  ("focus-column-or-monitor right", String(localized: "Column or display right")),
  ("reorder-workspace up", String(localized: "Reorder workspace up")),
  ("reorder-workspace down", String(localized: "Reorder workspace down")),
  ("focus-monitor", String(localized: "Focus display")),
  ("move-workspace-to-monitor", String(localized: "Move workspace to display")),
  ("cycle-width previous", String(localized: "Narrower")), ("cycle-width next", String(localized: "Wider")),
  ("maximize-column", String(localized: "Maximize column")),
  ("set-column-width", String(localized: "Set width")),
  ("expand-column-to-available-width", String(localized: "Fill free width")),
  ("pin-column left", String(localized: "Pin column left")),
  ("pin-column right", String(localized: "Pin column right")),
  ("pin-column-to-workspace left", String(localized: "Pin left on this workspace")),
  ("pin-column-to-workspace right", String(localized: "Pin right on this workspace")),
  ("toggle-column-tabbed-display", String(localized: "Tabs or stack")),
  ("set-window-height", String(localized: "Window height")),
  ("switch-preset-window-height", String(localized: "Next window height")),
  ("reset-window-height", String(localized: "Even window heights")),
  ("toggle-floating", String(localized: "Float or tile window")),
  ("toggle-scratchpad", String(localized: "Show or hide scratchpad")),
  ("toggle-scratchpad-window", String(localized: "Add to or take out of scratchpad")),
  ("close-window", String(localized: "Close window")),
  ("focus-floating previous", String(localized: "Previous floating")),
  ("focus-floating next", String(localized: "Next floating")),
  ("focus-floating first", String(localized: "First floating")),
  ("focus-floating last", String(localized: "Last floating")),
  ("focus-window previous", String(localized: "Previous window in stack")),
  ("focus-window next", String(localized: "Next window in stack")),
  ("focus-window first", String(localized: "First window in stack")),
  ("focus-window last", String(localized: "Last window in stack")),
  ("focus-monitor left", String(localized: "Focus display left")),
  ("move-column-to-monitor left", String(localized: "Move column to display left")),
  ("move-window-to-monitor left", String(localized: "Move window to display left")),
  ("move-workspace-to-monitor left", String(localized: "Move workspace to display left")),
  ("focus-monitor right", String(localized: "Focus display right")),
  ("move-column-to-monitor right", String(localized: "Move column to display right")),
  ("move-window-to-monitor right", String(localized: "Move window to display right")),
  ("move-workspace-to-monitor right", String(localized: "Move workspace to display right")),
  ("focus-monitor up", String(localized: "Focus display up")),
  ("move-column-to-monitor up", String(localized: "Move column to display up")),
  ("move-window-to-monitor up", String(localized: "Move window to display up")),
  ("move-workspace-to-monitor up", String(localized: "Move workspace to display up")),
  ("focus-monitor down", String(localized: "Focus display down")),
  ("move-column-to-monitor down", String(localized: "Move column to display down")),
  ("move-window-to-monitor down", String(localized: "Move window to display down")),
  ("move-workspace-to-monitor down", String(localized: "Move workspace to display down")),
  ("focus-monitor next", String(localized: "Focus display next")),
  ("move-column-to-monitor next", String(localized: "Move column to display next")),
  ("move-window-to-monitor next", String(localized: "Move window to display next")),
  ("move-workspace-to-monitor next", String(localized: "Move workspace to display next")),
  ("focus-monitor previous", String(localized: "Focus display previous")),
  ("move-column-to-monitor previous", String(localized: "Move column to display previous")),
  ("move-window-to-monitor previous", String(localized: "Move window to display previous")),
  ("move-workspace-to-monitor previous", String(localized: "Move workspace to display previous")),
  ("toggle-cheatsheet", String(localized: "Shortcuts")), ("open-settings", String(localized: "Settings")),
  ("diagnostic-mark", String(localized: "Record diagnostics")),
  ("spawn-sh", String(localized: "Run")),
  ("move-column left", String(localized: "Move column left")),
  ("move-column right", String(localized: "Move column right")),
  ("move-column first", String(localized: "Move column to first")),
  ("move-column last", String(localized: "Move column to last")),
  ("move-window up", String(localized: "Move window up")),
  ("move-window down", String(localized: "Move window down")),
  ("move-column-to-workspace up", String(localized: "Move column to workspace up")),
  ("move-column-to-workspace down", String(localized: "Move column to workspace down")),
  ("move-column-to-workspace", String(localized: "Move column to workspace")),
  ("move-column-to-workspace-name", String(localized: "Move column to workspace")),
  ("move-column-to-workspace-position", String(localized: "Move column to workspace")),
  ("move-column-or-to-monitor left", String(localized: "Move column or to display left")),
  ("move-column-or-to-monitor right", String(localized: "Move column or to display right")),
  ("move-column-to-monitor", String(localized: "Move column to display")),
  ("send-column-to-workspace", String(localized: "Send column to workspace")),
  ("send-column-to-workspace-name", String(localized: "Send column to workspace")),
  ("move-window-to-workspace", String(localized: "Move window to workspace")),
  ("move-window-to-workspace-name", String(localized: "Move window to workspace")),
  ("move-window-to-workspace-position", String(localized: "Move window to workspace")),
  ("send-window-to-workspace", String(localized: "Send window to workspace")),
  ("send-window-to-workspace-name", String(localized: "Send window to workspace")),
  ("send-window-to-workspace-position", String(localized: "Send window to workspace")),
  ("move-window-to-monitor", String(localized: "Move window to display")),
  ("activate-floating", String(localized: "Floating windows or columns")),
  ("activate-window", String(localized: "Activate window")),
]

/// The cheatsheet label of a command, such as "Column left" for `focus-column left`.
func shortcutActionTitle(_ command: String) -> String {
  ShortcutBinding(modifiers: [], key: "", command: command).label
}

private struct ShortcutBinding {
  let modifiers: Set<String>
  let key: String
  let command: String

  var verb: String { command.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init) ?? command }
  var argument: String? {
    let words = command.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    return words.count > 1 ? String(words[1]) : nil
  }
  var section: String { String(localized: shortcutSectionTitle(for: commandSpec(named: verb)?.category)) }
  var rank: Int {
    shortcutLabels.firstIndex { $0.command == command }
      ?? shortcutLabels.firstIndex { $0.command == verb } ?? shortcutLabels.count
  }
  var label: String {
    if let exact = shortcutLabels.first(where: { $0.command == command }) { return exact.label }
    guard let argument else { return familyLabel }
    return String(
      localized: "\(familyLabel) \(argument)", comment: "A shortcut action and its argument or keys, such as Workspace 3")
  }
  var familyLabel: String {
    let verb = verb  // Split once, not for each label compared.
    if let family = shortcutLabels.first(where: { $0.command == verb }) { return family.label }
    let name = verb.replacingOccurrences(of: "-", with: " ")
    return name.prefix(1).uppercased() + name.dropFirst()
  }
  func chord(_ modifiers: Set<String>) -> String { "\(section)|\(modifiers.sorted())|\(key)" }
}

func shortcutGroups(
  config: Config, layout: KeyboardLayout? = nil, displayMod: Bool = false
) -> [ShortcutGroup] {
  func label(_ modifiers: Set<String>) -> String {
    modifierLabel(modifiers, displayMod: displayMod, aliases: config.modifierAliases)
  }
  let resolution = ShortcutResolution(config: config, layout: layout)
  var bindings = resolution.resolution.keys.compactMap { key, binding in
    normalizedAccelerator(binding.accelerator, aliases: config.modifierAliases)?
      .split(separator: "-").last.map {
        ShortcutBinding(
          modifiers: key.modifierNames, key: resolution.keyName(for: key, named: String($0)),
          command: binding.command)
      }
  }
  bindings += config.mouseBindings.compactMap { accelerator, command in
    guard let normalized = normalizedMouseAccelerator(accelerator, aliases: config.modifierAliases) else { return nil }
    var parts = normalized.split(separator: "-").map(String.init)
    let key = parts.removeLast()
    return ShortcutBinding(modifiers: Set(parts), key: key, command: command)
  }
  // A chord with Shift or Command added joins the row of the same chord without it in the
  // same section; Command, the move layer, wins when both exist.
  let chords = Set(bindings.map { $0.chord($0.modifiers) })
  var shifted: [String: ShortcutBinding] = [:]
  for added in ["shift", "cmd"] {
    for binding in bindings where binding.modifiers.contains(added) {
      let base = binding.chord(binding.modifiers.subtracting([added]))
      if chords.contains(base) { shifted[base] = binding }
    }
  }
  // A chord with its own companion keeps its row instead of joining another.
  shifted = shifted.filter { shifted[$0.value.chord($0.value.modifiers)] == nil }
  let paired = Set(shifted.values.map { $0.chord($0.modifiers) })
  // Alternative keys for the same commands, such as H beside ←, show once: arrows first,
  // Home, End and the page keys last.
  func preference(_ binding: ShortcutBinding) -> (Int, String) {
    let rank = ["left", "right", "up", "down"].contains(binding.key) ? 0
      : ["home", "end", "pageup", "pagedown"].contains(binding.key) ? 2 : 1
    return (rank, binding.key)
  }
  var shown = Set<String>()
  let entries = bindings.filter { !paired.contains($0.chord($0.modifiers)) }
    .sorted { preference($0) < preference($1) }
    .map { (binding: $0, shifted: shifted[$0.chord($0.modifiers)]) }
    .filter {
      let mouse = mouseButtonNumber($0.binding.key) != nil ? $0.binding.key : ""
      return shown.insert("\(mouse)|\($0.binding.modifiers.sorted())|\($0.binding.command)|\($0.shifted?.command ?? "")")
        .inserted
    }

  let otherSection = String(localized: shortcutSectionTitle(for: .other))
  let dragRow = config.input.modDragMovesWindows
    ? normalizedAccelerator("mod-a", aliases: config.modifierAliases).map {
      ShortcutRow(modifiers: label(Set($0.split(separator: "-").dropLast().map(String.init))),
        key: String(localized: "Drag", comment: "The key cap for dragging a window with the mouse"),
        action: String(localized: "Move window"), shifted: nil)
    } : nil
  let groups = shortcutSections.compactMap { title -> ShortcutGroup? in
    let section = entries.filter { $0.binding.section == title }
    let drag = title == otherSection ? [dragRow].compactMap { $0 } : []
    guard !section.isEmpty || !drag.isEmpty else { return nil }
    var rows: [(rank: Int, order: String, row: ShortcutRow)] = []
    let families = Dictionary(grouping: section) {
      "\($0.binding.modifiers.sorted())|\($0.binding.verb)|\($0.shifted?.verb ?? "")"
    }
    for family in families.values {
      var remaining = family
      let prefix = label(family[0].binding.modifiers)
      // Merge 1–9 and the four arrows only when each argument is its own key.
      let ownKey = remaining.filter {
        $0.binding.argument == $0.binding.key && ($0.shifted.map { $0.argument == $0.key } ?? true)
      }
      let digits = ownKey.compactMap { Int($0.binding.key) }.sorted()
      let arrows = Set(ownKey.map(\.binding.key)).intersection(["left", "right", "up", "down"])
      var mergedKey: String?
      var merged: Set<String> = []
      if digits.count > 1, digits.last! - digits.first! == digits.count - 1 {
        mergedKey = "\(digits.first!)–\(digits.last!)"
        merged = Set(digits.map(String.init))
      } else if arrows.count == 4 {
        mergedKey = "←↑↓→"
        merged = arrows
      }
      let mergedEntries = ownKey.filter { merged.contains($0.binding.key) }
      if let mergedKey, let first = mergedEntries.first {
        func action(_ family: String) -> String {
          guard digits.count > 1 else { return family }
          return String(
            localized: "\(family) \(mergedKey)", comment: "A shortcut action and its argument or keys, such as Workspace 3")
        }
        rows.append((first.binding.rank, mergedKey, ShortcutRow(
          modifiers: prefix, key: mergedKey, action: action(first.binding.familyLabel),
          shifted: first.shifted.map {
            ShiftedShortcut(modifiers: label($0.modifiers), action: action($0.familyLabel))
          })))
        let mergedChords = Set(mergedEntries.map { $0.binding.chord($0.binding.modifiers) })
        remaining.removeAll { mergedChords.contains($0.binding.chord($0.binding.modifiers)) }
      }
      for entry in remaining {
        rows.append((entry.binding.rank, entry.binding.key, ShortcutRow(
          modifiers: prefix, key: keySymbol(entry.binding.key), action: entry.binding.label,
          shifted: entry.shifted.map {
            ShiftedShortcut(modifiers: label($0.modifiers), action: $0.label)
          })))
      }
    }
    return ShortcutGroup(title: title, rows: rows.sorted {
      ($0.rank, $0.row.modifiers, $0.order) < ($1.rank, $1.row.modifiers, $1.order)
    }.map(\.row) + drag)
  }
  return groups
}

/// With `resolved`, the label names the key actually pressed, including modifiers the layout adds,
/// or says why the shortcut is inactive. An accelerator the resolution does not know is resolved alone.
func shortcutKeyLabel(
  _ accelerator: String, aliases: [String: String],
  displayMod: Bool = false, resolved: ShortcutResolution? = nil
) -> String {
  guard let normalized = normalizedAccelerator(accelerator, aliases: aliases) else {
    return accelerator
  }
  var parts = normalized.split(separator: "-").map(String.init)
  let key = parts.removeLast()
  func label(_ modifiers: Set<String>, _ key: String) -> String {
    modifierLabel(modifiers, displayMod: displayMod, aliases: aliases) + keySymbol(key)
  }
  guard mouseButtonNumber(key) == nil, var resolved else { return label(Set(parts), key) }
  if resolved.key(for: normalized) == nil, resolved.inactivity(for: normalized) == nil {
    resolved = ShortcutResolution(bindings: [accelerator: ""], aliases: aliases, layout: resolved.layout)
  }
  if let chord = resolved.key(for: normalized) {
    return label(chord.modifierNames, resolved.keyName(for: chord, named: key))
  }
  switch resolved.inactivity(for: normalized) {
  case .held(let holder):
    let holder = shortcutKeyLabel(holder, aliases: aliases, displayMod: displayMod, resolved: resolved)
    return String(localized: "Held by \(holder)")
  case .heldByAnotherApp:
    return String(localized: "Held by another app")
  default:
    return String(localized: "Not on this layout")
  }
}

/// Why a shortcut pauses in password fields, resolved alone when it is not saved yet, as its label is.
func passwordFieldPause(
  _ accelerator: String, aliases: [String: String], resolved: ShortcutResolution
) -> PasswordFieldPause? {
  guard let normalized = normalizedAccelerator(accelerator, aliases: aliases) else { return nil }
  if resolved.key(for: normalized) == nil, resolved.inactivity(for: normalized) == nil {
    return ShortcutResolution(bindings: [accelerator: ""], aliases: aliases, layout: resolved.layout)
      .passwordFieldPause(for: normalized)
  }
  return resolved.passwordFieldPause(for: normalized)
}

extension PasswordFieldPause {
  var explanation: LocalizedStringResource {
    switch self {
    case .namesSide: "Pauses in password fields: there, macOS does not let Defi tell left keys from right keys."
    case .typesText: "Pauses in password fields: macOS blocks shortcuts that could type text. Add Control or Command to keep it working."
    }
  }
}

/// Whether shortcut labels show the `mod` combination as ✧; a display preference only.
let displayModDefaultsKey = "displayModSymbol"

private func modifierLabel(_ modifiers: Set<String>, displayMod: Bool, aliases: [String: String]) -> String {
  var modifiers = modifiers
  let mod = Set(normalizedAccelerator("mod-a", aliases: aliases)?.split(separator: "-").dropLast().map(String.init) ?? [])
  let compact = displayMod && !mod.isEmpty && mod.isSubset(of: modifiers)
  if compact { modifiers.subtract(mod) }
  return (compact ? "✧" : "")
    + modifierSymbols(modifiers)
}

/// Modifiers in macOS display order; `lalt` reads ʟ⌥. The side is a small capital, so it never reads as
/// the L or R key, and a thin space sets it apart from the modifier before it.
func modifierSymbols(_ names: Set<String>) -> String {
  modifierOrder.flatMap { modifier in
    [("", ""), ("l", "\u{2009}ʟ"), ("r", "\u{2009}ʀ")].filter { names.contains($0.0 + modifier.name) }
      .map { $0.1 + modifier.symbol }
  }.joined().trimmingCharacters(in: .whitespaces)
}

/// Draws a shortcut label with its sides as small gray letters.
func keyLabelText(_ label: String, size: CGFloat, weight: Font.Weight, design: Font.Design = .default) -> Text {
  var text = AttributedString()
  for character in label {
    let side = ["ʟ": "L", "ʀ": "R"][character]
    var run = AttributedString(side ?? String(character))
    run.font = .system(size: side == nil ? size : size * 0.72, weight: weight, design: side == nil && character != "\u{2009}" ? design : .default)
    if side != nil { run.foregroundColor = .secondary }
    text += run
  }
  return Text(text)
}

func spokenKeyLabel(_ label: String) -> String {
  label.replacingOccurrences(of: "ʟ", with: String(localized: "Left") + " ")
    .replacingOccurrences(of: "ʀ", with: String(localized: "Right") + " ")
}

private func keySymbol(_ key: String) -> String {
  if mouseButtonNumber(key) != nil { return mouseButtonLabel(key, aliases: [:]) }
  let symbols = ["left": "←", "right": "→", "up": "↑", "down": "↓",
    "tab": "⇥", "space": "␣", "return": "↩", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    "leftbracket": "[", "rightbracket": "]", "backslash": "\\", "slash": "/",
    "semicolon": ";", "quote": "'", "minus": "−", "equal": "=",
    "comma": ",", "period": ".", "grave": "`"]
  return symbols[key] ?? key.uppercased()
}
