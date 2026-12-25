import SwiftUI
import DefiMacOS

// NSHostingMenu shows LocalizedStringKey labels untranslated, so labels arrive as resolved Strings.
public struct MenuBarContent: View {
  let state: MenuBarState
  let commandHandler: (String) -> Void

  public init(state: MenuBarState, commandHandler: @escaping (String) -> Void) {
    self.state = state
    self.commandHandler = commandHandler
  }

  public var body: some View {
    Group {
      if let title = AccessibilityPermissionCopy.menuActionTitle(for: state.accessibilityState) {
        Button(String(localized: title)) {
          openDefiAccessibilitySettings()
        }
      }
      if !state.conflictingWindowManagers.isEmpty {
        ForEach(state.conflictingWindowManagers) { manager in
          Button(String(localized: "Quit \(manager.name) (Conflicts with Defi)")) {
            state.quitConflictingWindowManager(manager)
          }
        }
        Divider()
      }
      if !state.workspaces.isEmpty {
        Menu(String(localized: "Workspaces")) {
          ForEach(state.workspaces, id: \.id) { workspace in
            Toggle(
              workspace.label,
              isOn: Binding(
                get: { workspace.id == state.activeWorkspace },
                set: { _ in commandHandler("workspace \(workspace.id)") }
              )
            )
          }
        }
      }
      Button(String(localized: "Settings…")) { openDefiSettings() }
      .keyboardShortcut(",", modifiers: .command)
      if let version = AppUpdater.shared.availableVersion {
        Divider()
        Button(String(localized: "Update to Defi \(version)")) {
          AppUpdater.shared.install()
        }
        .disabled(AppUpdater.shared.status == .installing)
        Button(String(localized: "What's New…")) { AppUpdater.shared.openReleasePage() }
      } else if AppUpdater.shared.isEligible {
        Divider()
        Button(String(localized: "Check for Updates…")) {
          Task { await AppUpdater.shared.check() }
        }
        .disabled(AppUpdater.shared.status == .checking)
      }
      Divider()
      Button(String(localized: "Support Defi…")) { SupportPrompt.show() }
      Divider()
      Button(String(localized: "Quit Defi")) {
        commandHandler("quit")
      }
      .keyboardShortcut("q")
    }
    .onAppear {
      state.refreshAccessibilityPermission()
    }
  }

}
