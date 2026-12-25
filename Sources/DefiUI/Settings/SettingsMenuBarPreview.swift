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
        Image(systemName: "applelogo").font(.system(size: 14, weight: .semibold))
        Text(verbatim: "Finder").fontWeight(.bold)
        Text("File")
        Text("Edit")
        Text("View")
        Spacer(minLength: 12)
        if menuBar.columns {
          let columns = menuBarColumnsImage(menuBarColumnsLayout(Self.sampleMonitors(config, displays: 1).first,
            maxWidth: menuBar.columnsWidth, style: menuBar.columnsStyle, appColors: menuBar.columnsAppColors,
            increaseContrast: contrast == .increased))
          Image(nsImage: columns)
            .resizable()
            .renderingMode(columns.isTemplate ? .template : .original)
            .environment(\.colorScheme, .dark)
            .frame(width: columns.size.width * 1.35, height: columns.size.height * 1.35)
            .transition(.scale.combined(with: .opacity))
        }
        if menuBar.enabled {
          MenuBarPreviewItem(from: from ?? target, to: target, progress: progress)
            .transition(.scale.combined(with: .opacity))
        }
        Image(systemName: "wifi")
        Image(systemName: "battery.75percent")
        Text(Self.sampleTime, format: .dateTime.weekday(.abbreviated).hour(.defaultDigits(amPM: .omitted)).minute())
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
    let columns = [MenuColumn(x: -300, width: 500, windows: 1, windowID: 1, processIDs: Array(apps.prefix(1))),
      MenuColumn(x: 220, width: 700, windows: 2, windowID: 2, processIDs: Array(apps.dropFirst().prefix(2))),
      MenuColumn(x: 940, width: 520, windows: 1, windowID: 3, processIDs: Array(apps.dropFirst(3)))]
    let main = MenuMonitor(id: 1, isFocused: true, activeWorkspace: workspaces[0].id, workspaces: workspaces,
      columns: columns, focusedColumn: 1, screenWidth: 1440)
    guard displays > 1, config.menuBar.show == .all else { return [main] }
    let second = MenuWorkspace(id: "display-2", label: "2", position: 1)
    return [main, MenuMonitor(id: 2, isFocused: false, activeWorkspace: second.id, workspaces: [second])]
  }
}

private struct MenuBarPreviewItem: View, Animatable {
  let from: MenuBarLayout
  let to: MenuBarLayout
  var progress: Double

  nonisolated var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    let image = menuBarImage(interpolate(from, to, progress))
    // Larger than the real item so it reads at a glance; the image redraws at any size.
    Image(nsImage: image)
      .resizable()
      .renderingMode(.template)
      .frame(width: image.size.width * 1.35, height: image.size.height * 1.35)
  }
}
