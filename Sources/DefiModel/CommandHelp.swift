import Foundation

extension CommandSpec {
  /// One line for `defi help` and `defi commands`.
  public var summary: String { commandSummaries[name]?.summary ?? "" }

  /// The arguments after the name, such as `<left|right>` or `[--json]`.
  public var usage: String {
    if let usage = commandSummaries[name]?.usage { return usage }
    switch argument {
    case .none: return ""
    case .keywords(let values): return "<\(values.joined(separator: "|"))>"
    case .workspaceName: return "<workspace>"
    case .workspaceOrRelative: return "<up|down|workspace>"
    case .workspacePosition: return "<position>"
    case .text: return "<value>"
    }
  }

  /// Takes `--json` for machine-readable output.
  public var acceptsJSON: Bool { usage.contains("--json") }

  /// A daemon verb, as opposed to a layout command a shortcut can bind.
  public var isDaemonVerb: Bool { daemonVerbSpecs.contains { $0.name == name } }
}

/// Verb names within a small edit distance of `name`, closest first.
public func verbSuggestions(for name: String, among names: [String] = verbSpecs.map(\.name)) -> [String] {
  let limit = max(2, name.count / 3)
  var scored: [(name: String, distance: Int)] = []
  for candidate in names {
    let distance = editDistance(name, candidate)
    if distance <= limit || (name.count >= 3 && candidate.hasPrefix(name)) {
      scored.append((candidate, distance))
    }
  }
  scored.sort { $0.distance == $1.distance ? $0.name < $1.name : $0.distance < $1.distance }
  return scored.prefix(3).map(\.name)
}

func editDistance(_ lhs: String, _ rhs: String) -> Int {
  let a = Array(lhs), b = Array(rhs)
  guard !a.isEmpty else { return b.count }
  guard !b.isEmpty else { return a.count }
  var previous = Array(0...b.count)
  for i in 1...a.count {
    var current = [i] + Array(repeating: 0, count: b.count)
    for j in 1...b.count {
      current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
    }
    previous = current
  }
  return previous[b.count]
}

extension CommandParseError: CustomStringConvertible {
  public var description: String {
    switch self {
    case .empty: "empty command"
    case .unknownCommand(let name): "unknown command '\(name)'"
    case .missingArgument(let label): "expected \(label)"
    case .invalidDirection(let value): "invalid direction '\(value)'"
    case .invalidPosition(let value): "invalid position '\(value)': expected a number from 1"
    case .invalidWidth(let value): "invalid width '\(value)': expected 60%, +10%, -10% or points"
    case .invalidWindowID(let value): "invalid window ID '\(value)': see defi list-windows"
    case .invalidHeight(let value): "invalid height '\(value)': expected 50%, +10%, -10% or points"
    case .invalidValue(let value): "invalid value '\(value)'"
    }
  }

  /// A stable name scripts can match, as `defi --json` reports it.
  public var code: String {
    switch self {
    case .unknownCommand: "unknown-command"
    case .empty, .missingArgument: "usage"
    default: "invalid-argument"
    }
  }
}

private let commandSummaries: [String: (summary: String, usage: String?)] = [
  "focus-column": ("Focus the column or floating window to the left or right, or the first or last one.", nil),
  "focus-column-or-monitor": ("Focus the next column or floating window, or the next display past the last one.", nil),
  "focus-floating": ("Focus another floating window on the workspace.", nil),
  "move-column": ("Move the focused column left, right, first, or last, or the floating window 50 points.", nil),
  "move-column-or-to-monitor": ("Move the column, or onto the next display past the strip's edge, or the floating window 50 points.", nil),
  "move-window": ("Move the focused window up or down within its column, or the floating window 50 points.", nil),
  "move-column-to-monitor": ("Move the focused column to another display.", nil),
  "move-window-to-monitor": ("Move the focused window to another display.", nil),
  "focus-window": ("Focus another window in the focused column, or the next floating window.", nil),
  "focus-window-or-workspace": ("Focus the window above or below, or the next workspace past the last one.", nil),
  "move-window-or-to-workspace": ("Move the window up or down, or to the next workspace past the column's edge, or the floating window 50 points.", nil),
  "focus-window-previous": ("Focus the previously focused window.", nil),
  "recent-windows": ("Step through recently focused windows, or only those of the current app.", "<next|previous> [app]"),
  "move-window-to-workspace": ("Move the focused window to a workspace and follow it.", nil),
  "send-window-to-workspace": ("Send the focused window to a workspace and stay here.", nil),
  "move-column-to-workspace": ("Move the focused column to a workspace and follow it.", nil),
  "move-column-to-workspace-name": ("Move the focused column to a named workspace and follow it.", nil),
  "send-column-to-workspace": ("Send the focused column to a workspace and stay here.", nil),
  "send-column-to-workspace-name": ("Send the focused column to a named workspace and stay here.", nil),
  "move-column-to-workspace-position": ("Move the focused column to the workspace at this position.", nil),
  "move-window-to-workspace-position": ("Move the focused window to the workspace at this position.", nil),
  "send-window-to-workspace-position": ("Send the focused window to the workspace at this position.", nil),
  "move-window-to-workspace-name": ("Move the focused window to a named workspace and follow it.", nil),
  "send-window-to-workspace-name": ("Send the focused window to a named workspace and stay here.", nil),
  "workspace": ("Switch to a workspace by name or ID.", nil),
  "focus-workspace": ("Switch to the workspace above or below.", nil),
  "focus-workspace-position": ("Switch to the workspace at this position.", nil),
  "focus-workspace-name": ("Switch to a named workspace.", nil),
  "focus-workspace-previous": ("Switch back to the previously active workspace.", nil),
  "reorder-workspace": ("Move the active workspace up or down in the stack.", nil),
  "move-workspace-to-monitor": ("Move the active workspace to another display.", nil),
  "focus-monitor": ("Focus another display.", nil),
  "cycle-width": ("Cycle the focused column or floating window through the preset widths.", nil),
  "maximize-column": ("Toggle the focused column between full width and its width.", nil),
  "set-column-width": ("Set or change the width of the focused column or floating window.", "<60%|+10%|-10%|points>"),
  "expand-column-to-available-width": ("Widen the focused column to fill the space left on screen.", nil),
  "set-window-height": ("Set or change the focused window's share of its column.", "<50%|+10%|-10%|points>"),
  "switch-preset-window-height": ("Cycle the focused window through the preset heights.", nil),
  "reset-window-height": ("Split the focused column evenly again.", nil),
  "center-column": ("Center the focused column or floating window.", nil),
  "center-visible-columns": ("Scroll the strip to center the columns on screen.", nil),
  "pin-column": ("Pin the focused column to the left or right edge, or unpin it.", nil),
  "pin-column-to-workspace": ("Pin the focused column to an edge on this workspace only, or unpin it.", nil),
  "toggle-column-tabbed-display": ("Show the focused column's windows as tabs, or stacked again.", nil),
  "toggle-floating": ("Float the focused window, or tile it again.", nil),
  "toggle-scratchpad": ("Show or hide the scratchpad.", nil),
  "toggle-scratchpad-window": ("Put the focused window in the scratchpad, or take it out.", nil),
  "activate-floating": ("Go to the floating windows, or back to the column you left.", nil),
  "activate-window": ("Activate the selected window, or switch to its fullscreen Space.", nil),
  "join-window": ("Stack the focused window into the column to the left or right.", nil),
  "unjoin-windows": ("Split the focused column into one column per window.", nil),
  "consume-or-expel-window": ("Pull the next column's window in, or push the focused window out.", nil),
  "swap-window": ("Swap the focused window with the one in the next column.", nil),
  "toggle-cheatsheet": ("Show or hide the shortcut cheatsheet.", nil),
  "toggle-overview": ("Open or close the Overview.", nil),
  "open-settings": ("Open Defi's Settings.", nil),
  "focus-window-id": ("Focus a window by its list-windows ID, switching to its workspace.", "<window-id>"),
  "close-window": ("Close the focused window, or a window by ID, as its close button does.", "[<window-id>]"),
  "spawn-sh": ("Run a shell command; only from a shortcut in config.toml.", "<command>"),
  "list-workspaces": ("List workspaces per display, with layout and geometry in JSON.", "[--json]"),
  "list-windows": ("List managed windows, with frames and visibility in JSON.", "[--json]"),
  "status": ("Print Defi's state and counters.", "[--json]"),
  "version": ("Print the daemon's version, build, commit, and protocol.", ""),
  "wait-idle": ("Wait until windows stop moving and no write or sync is pending.", "[<seconds>]"),
  "on-window": ("Run a layout edit on another window without moving focus.", "<window-id> <command>"),
  "place-window": (
    "Put a window in an exact column, stack, floating frame, or new workspace.",
    "<window-id|focused> column <workspace> <index> | stack <workspace> <column> <row> | floating <workspace> <x> <y> <width> <height> | new-workspace <display> <position>"
  ),
  "check-for-updates": ("Check GitHub for a new Defi release, as the menu does.", ""),
  "install-update": ("Install the release a check found, then restart Defi.", ""),
  "quit-conflicting-window-managers": ("Quit other running window managers that fight Defi.", ""),
  "trace": ("Print the recent frame coordinator trace.", ""),
  "border-audit": ("Compare border overlays with window geometry.", ""),
  "restore": ("Move every managed window back on screen.", ""),
  "quit": ("Stop Defi and restore the windows.", ""),
  "handoff": ("Stop Defi and leave the windows for the next daemon.", ""),
  "set-reserved-area": ("Reserve space at the top or bottom of every display, or one with --monitor.", "<top|bottom> <0...512>"),
  "clear-reserved-area": ("Restore the configured reserved edges.", ""),
  "diagnostic-mark": ("Record status and trace in the diagnostics log now.", ""),
]
