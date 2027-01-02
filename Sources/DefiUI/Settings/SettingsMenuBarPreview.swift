import AppKit
import DefiConfig
import SwiftUI
import DefiMacOS

/// A menu bar with Defi's item drawn by the same code as the real one, from the configured
/// workspaces. A change morphs the item the way the menu bar animates it.
struct SettingsMenuBarPreview: View {
  let config: Config
  let displayCount: Int
  @State private var from: MenuBarLayout?
  @State private var progress = 1.0
  @Environment(\.colorSchemeContrast) private var contrast
  /// A Thursday at 9:41, Apple's demo time, in the viewer's language.
  private static let sampleTime = DateComponents(calendar: Calendar(identifier: .gregorian),
    year: 2026, month: 1, day: 8, hour: 9, minute: 41).date ?? .now

  var body: some View {
    let menuBar = config.menuBar
    let target = menuBarLayout(Self.sampleMonitors(config, displays: displayCount), config: menuBar,
      increaseContrast: contrast == .increased)
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        // Like macOS, app menus give way to a wide item.
        ViewThatFits(in: .horizontal) {
          appMenus(["File", "Edit", "View"])
          appMenus([])
          Image(systemName: "applelogo").font(.system(size: 14, weight: .semibold))
        }
        Spacer(minLength: 0)
        MenuBarPreviewItems(
          columns: menuBar.columns
            ? menuBarColumnsImage(menuBarColumnsLayout(Self.sampleMonitors(config, displays: 1).first,
              maxWidth: menuBar.columnsWidth, style: menuBar.columnsStyle, appColors: menuBar.columnsAppColors,
              increaseContrast: contrast == .increased)) : nil,
          showsWorkspaces: menuBar.enabled, from: from ?? target, to: target, progress: progress)
          .layoutPriority(1)
        Group {
          Image(systemName: "wifi")
          Image(systemName: "battery.75percent")
          Text(Self.sampleTime, format: .dateTime.weekday(.abbreviated).hour(.defaultDigits(amPM: .omitted)).minute())
        }
        .fixedSize()
        .layoutPriority(2)
      }
      .font(.system(size: 13))
      .foregroundStyle(.white)
      .padding(.horizontal, 14)
      .frame(height: 30)
      .background(.black.opacity(0.28))
      // Only items appearing or leaving animate here; the workspace item morphs itself, and a layout
      // animation on top of it stretched the image between sizes.
      .animation(.smooth(duration: 0.3), value: menuBar.enabled)
      .animation(.smooth(duration: 0.3), value: menuBar.columns)
      Spacer(minLength: 0)
    }
    .settingsStage(height: 76)
    .onChange(of: target) { old, _ in
      from = from.map { interpolate($0, old, progress) } ?? old
      progress = 0
      withAnimation(.smooth(duration: 0.35)) { progress = 1 }
    }
    .accessibilityElement()
    .accessibilityLabel("Preview of the menu bar")
  }

  private func appMenus(_ titles: [LocalizedStringKey]) -> some View {
    HStack(spacing: 14) {
      Image(systemName: "applelogo").font(.system(size: 14, weight: .semibold))
      Text(verbatim: "Finder").fontWeight(.bold)
      ForEach(titles.indices, id: \.self) { Text(titles[$0]) }
    }
    .fixedSize()
  }

  /// The first apps with a Dock icon, so the preview shows icons the viewer knows.
  private static var sampleApps: [Int32] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.prefix(4).map(\.processIdentifier)
  }

  /// The configured named workspaces, then numbered ones, the first active and the last empty.
  /// Without any, a named example keeps the label styles distinguishable.
  static func sampleMonitors(_ config: Config, displays: Int) -> [MenuMonitor] {
    let configured = config.workspaces.names.prefix(3).map { ($0, config.workspaces.icons[$0]) }
    let named = configured.isEmpty ? [("Code", "terminal")] : configured
    let labels = named + (named.count + 1...max(named.count + 1, 3)).map { (String($0), nil as String?) }
    let workspaces = labels.enumerated().map { index, entry in
      MenuWorkspace(id: entry.0, label: entry.0, icon: entry.1, position: index + 1, isEmpty: index == labels.count - 1)
    }
    let apps = config.menuBar.columnsStyle == .icons ? Self.sampleApps : []
    let windows = (0..<4).map { MenuWindow(id: UInt64($0), processID: apps.indices.contains($0) ? apps[$0] : nil) }
    let columns = [MenuColumn(x: -300, width: 500, windows: [windows[0]]),
      MenuColumn(x: 220, width: 700, windows: Array(windows[1...2])),
      MenuColumn(x: 940, width: 520, windows: [windows[3]])]
    let main = MenuMonitor(id: 1, isFocused: true, activeWorkspace: workspaces[0].id, workspaces: workspaces,
      columns: columns, focusedColumn: 1, screenWidth: 1440)
    guard displays > 1, config.menuBar.show == .all else { return [main] }
    let second = MenuWorkspace(id: "display-2", label: "2", position: 1)
    return [main, MenuMonitor(id: 2, isFocused: false, activeWorkspace: second.id, workspaces: [second])]
  }
}

private struct MenuBarPreviewItems: View, Animatable {
  let columns: NSImage?
  let showsWorkspaces: Bool
  let from: MenuBarLayout
  let to: MenuBarLayout
  var progress: Double

  /// Larger than the real items so they read at a glance; the images redraw at any size.
  private static let maxScale = 1.35
  private static let spacing = 10.0

  nonisolated var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    let workspaces = menuBarImage(interpolate(from, to, progress))
    // A morph's image keeps its widest size; the space it takes follows the marks.
    let workspacesWidth = progress <= 0 || progress >= 1
      ? workspaces.size.width : from.size.width + (to.size.width - from.size.width) * progress
    let width = (columns?.size.width ?? 0) + (showsWorkspaces ? workspacesWidth : 0)
      + (columns != nil && showsWorkspaces ? Self.spacing : 0)
    GeometryReader { proxy in
      let scale = width > 0 ? min(Self.maxScale, proxy.size.width / width) : Self.maxScale
      HStack(spacing: Self.spacing * scale) {
        if let columns {
          Image(nsImage: columns)
            .resizable()
            .renderingMode(columns.isTemplate ? .template : .original)
            .environment(\.colorScheme, .dark)
            .frame(width: columns.size.width * scale, height: columns.size.height * scale)
            .transition(.scale.combined(with: .opacity))
        }
        if showsWorkspaces {
          Image(nsImage: workspaces)
            .resizable()
            .renderingMode(.template)
            .frame(width: workspaces.size.width * scale, height: workspaces.size.height * scale)
            .frame(width: workspacesWidth * scale, alignment: menuBarItemKeepsRightEdge ? .trailing : .leading)
            .transition(.scale.combined(with: .opacity))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
    .frame(maxWidth: width * Self.maxScale)
  }
}
