import DefiMacOS
import DefiConfig
import DefiModel
import DefiRuntime
import Foundation
import SwiftUI
import DefiUI

/// SwiftUI starts with the first Settings window: as the app's own life cycle it costs memory from launch on.
@main
@MainActor
enum DefiDaemonMain {
  static func main() {
    guard #available(macOS 26, *) else { return SettingsApp.main() }
    let launched = LaunchedDaemon()
    let configURL = launched.daemon.configURL
    installSettingsScene { settingsScene(configURL) }
    withExtendedLifetime(launched) { NSApplication.shared.run() }
  }
}

private struct SettingsApp: App {
  private let launched = LaunchedDaemon()
  var body: some Scene { settingsScene(launched.daemon.configURL) }
}

@MainActor
private func settingsScene(_ configURL: URL) -> some Scene {
  Settings {
    DefiSettingsView(configURL: configURL)
  }
  .defaultSize(width: 920, height: 740)
}

@MainActor
private struct LaunchedDaemon {
  let daemon: Daemon
  private let menuBarController: MenuBarController

  init() {
    // macOS 15 aborts on a status item created before NSApplication connects to the WindowServer.
    _ = NSApplication.shared
    Self.migrateLegacyPreferences()
    // Quit in the app menu, and a logout, end the process without `finishShutdown`.
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in endScreenReads() }
    do {
      let options = try DaemonOptions(arguments: Array(CommandLine.arguments.dropFirst()))
      let menuBar = MenuBarState()
      let (daemon, menuBarEnabled, config) = try NavigationActor.shared.queue.sync {
        try NavigationActor.assumeIsolated {
          let daemon = try Daemon(options: options, menuBar: menuBar)
          return (daemon, daemon.config.menuBar.enabled, daemon.config)
        }
      }
      menuBar.isInserted = menuBarEnabled
      self.daemon = daemon
      menuBarController = MenuBarController(
        state: menuBar,
        commandHandler: { command in NavigationActor.enqueue { daemon.handleMenuCommand(command) } }
      )
      DefiSettingsRuntimeStatus.shared.updateConfiguration(config)
      let showingOnboarding = MainActor.assumeIsolated {
        let saves = settingsSaveThrottle(for: daemon)
        DefiSettingsRuntimeStatus.shared.onSave = { saves.submit($0) }
        OnboardingController.onVisibilityChanged = { visible in
          NavigationActor.enqueue { daemon.setOnboardingVisible(visible) }
        }
        let shown = OnboardingController.showOnFirstLaunchIfNeeded {
          NavigationActor.enqueue { daemon.finishOnboarding() }
        }
        AppUpdater.shared.start(isMenuBarShown: { menuBar.isInserted }) {
          NavigationActor.enqueue { daemon.handleMenuCommand("quit") }
        }
        SupportPrompt.showAfterUpdate()
        return shown
      }
      NavigationActor.enqueue { daemon.start(deferWindowManagement: showingOnboarding) }
    } catch DaemonInstanceLockError.alreadyRunning {
      exit(0)
    } catch {
      presentDefiStartupError(error)
      FileHandle.standardError.write(Data("defi-daemon: \(error)\n".utf8))
      exit(1)
    }
  }

  /// Copies settings stored under the pre-0.5 bundle identifier without overwriting new ones.
  private static func migrateLegacyPreferences() {
    let current = UserDefaults.standard
    for (key, value) in current.persistentDomain(forName: "com.quentin.defi") ?? [:]
    where current.object(forKey: key) == nil {
      current.set(value, forKey: key)
    }
  }
}
