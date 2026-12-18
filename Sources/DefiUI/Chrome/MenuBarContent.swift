import SwiftUI
import DefiMacOS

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
        Button(title) {
          openDefiAccessibilitySettings()
        }
      }
      if !state.conflictingWindowManagers.isEmpty {
        ForEach(state.conflictingWindowManagers) { manager in
          Button("Quit \(manager.name) (Conflicts with Defi)") {
            state.quitConflictingWindowManager(manager)
          }
        }
        Divider()
      }
      if !state.workspaces.isEmpty {
        Menu("Workspaces") {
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
      Button("Settings…") { openDefiSettings() }
      .keyboardShortcut(",", modifiers: .command)
      if let version = AppUpdater.shared.availableVersion {
        Divider()
        Button("Update to Defi \(version)") {
          AppUpdater.shared.install()
        }
        .disabled(AppUpdater.shared.status == .installing)
      } else if AppUpdater.shared.isEligible {
        Divider()
        Button("Check for Updates…") {
          Task { await AppUpdater.shared.check() }
        }
        .disabled(AppUpdater.shared.status == .checking)
      }
      Divider()
      Button("Support Defi…") { SupportPrompt.show() }
      Divider()
      Button("Quit Defi") {
        commandHandler("quit")
      }
      .keyboardShortcut("q")
    }
    .onAppear {
      state.refreshAccessibilityPermission()
    }
  }

}
