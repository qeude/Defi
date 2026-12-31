import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct MenuBarSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    let menuBar = model.config.menuBar
    Form {
      Section {
        SettingsMenuBarPreview(config: model.config, displayCount: model.displays.count)
      }
      Section("Workspaces", symbol: "rectangle.3.group", color: .indigo) {
        settingsToggle(model, title: SettingsOption.menuBar.title, table: "menu_bar", key: "enabled", value: menuBar.enabled)
          .settingsSearchTarget(.menuBar)
        if menuBar.enabled || request.reveals(.workspaceDisplay, .menuBarIndicator, .menuBarInactiveStyle,
          .menuBarEqualWidth, .menuBarDisplays) {
          Picker(SettingsOption.workspaceDisplay.title,
            selection: rawBinding(model, table: "menu_bar", key: "workspace_style", value: menuBar.workspaceStyle)) {
            Text("Name only").tag(WorkspaceLabelStyle.name)
            Text("Icon only").tag(WorkspaceLabelStyle.icon)
            Text("Icon and name").tag(WorkspaceLabelStyle.iconAndName)
            Text("Number").tag(WorkspaceLabelStyle.number)
            Text("None").tag(WorkspaceLabelStyle.none)
          }
          .settingsSearchTarget(.workspaceDisplay)
          Picker(SettingsOption.menuBarIndicator.title,
            selection: rawBinding(model, table: "menu_bar", key: "indicator", value: menuBar.indicator)) {
            Text("Dots").tag(MenuBarIndicator.dot)
            Text("Pills").tag(MenuBarIndicator.pill)
            Text("Boxes").tag(MenuBarIndicator.box)
            Text("Circles").tag(MenuBarIndicator.circle)
          }
          .settingsSearchTarget(.menuBarIndicator)
          Picker(SettingsOption.menuBarInactiveStyle.title,
            selection: rawBinding(model, table: "menu_bar", key: "inactive_style", value: menuBar.inactiveStyle)) {
            Text("Filled").tag(MenuBarInactiveStyle.filled)
            Text("Outlined").tag(MenuBarInactiveStyle.outlined)
          }
          .settingsSearchTarget(.menuBarInactiveStyle)
          settingsToggle(model, title: SettingsOption.menuBarEqualWidth.title, table: "menu_bar", key: "equal_width", value: menuBar.equalWidth)
            .settingsSearchTarget(.menuBarEqualWidth)
          Picker(SettingsOption.menuBarDisplays.title,
            selection: rawBinding(model, table: "menu_bar", key: "show", value: menuBar.show)) {
            Text("All displays").tag(MenuBarDisplays.all)
            Text("Focused display").tag(MenuBarDisplays.current)
            Text("Active workspace").tag(MenuBarDisplays.active)
          }
          .help("Every display's menu bar shows this same item. With All displays, a click switches the display the workspace belongs to.")
          .settingsSearchTarget(.menuBarDisplays)
        }
      }
      Section("Columns", symbol: "rectangle.split.3x1", color: .teal) {
        settingsToggle(model, title: SettingsOption.menuBarColumns.title, table: "menu_bar", key: "columns", value: menuBar.columns)
          .settingsSearchTarget(.menuBarColumns)
        if menuBar.columns || request.reveals(.menuBarColumnsStyle, .menuBarColumnsAppColors, .menuBarColumnsWidth) {
          Picker(SettingsOption.menuBarColumnsStyle.title,
            selection: rawBinding(model, table: "menu_bar", key: "columns_style", value: menuBar.columnsStyle)) {
            Text("Bars").tag(MenuBarColumnsStyle.bars)
            Text("App icons").tag(MenuBarColumnsStyle.icons)
          }
          .settingsSearchTarget(.menuBarColumnsStyle)
          if menuBar.columnsStyle == .icons || request.reveals(.menuBarColumnsAppColors) {
            settingsToggle(model, title: SettingsOption.menuBarColumnsAppColors.title, table: "menu_bar",
              key: "columns_app_colors", value: menuBar.columnsAppColors)
              .settingsSearchTarget(.menuBarColumnsAppColors)
          }
          SettingsNumberRow(
            title: SettingsOption.menuBarColumnsWidth.title, value: menuBar.columnsWidth,
            range: 30...300, step: 10, unit: "pt",
            onChange: { model.set(table: "menu_bar", key: "columns_width", value: String($0)) }
          )
            .settingsSearchTarget(.menuBarColumnsWidth)
        }
      }
    }
    .formStyle(.settingsCards)
    .animation(.smooth(duration: 0.3), value: menuBar.enabled)
    .animation(.smooth(duration: 0.3), value: menuBar.columns)
    .animation(.smooth(duration: 0.3), value: menuBar.columnsStyle)
    .modifier(SettingsRevealModifier(request: request))
  }
}
