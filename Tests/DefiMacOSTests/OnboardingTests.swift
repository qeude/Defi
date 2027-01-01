import AppKit
import DefiConfig
import Foundation
import Testing
@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct OnboardingTests {
  private func isolatedDefaults() -> (UserDefaults, String) {
    let suite = "com.qeude.defi.tests.onboarding.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
  }

  @Test
  func firstLaunchShowsOnlyForFreshPackagedApp() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set("0.14.0", forKey: SupportPrompt.lastVersionKey)
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))

    defaults.removeObject(forKey: SupportPrompt.lastVersionKey)
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: false, isE2E: false))
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: true))
    #expect(OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))

    // The same launch records its version; macOS then restarts Defi before the last step.
    defaults.set("0.14.0", forKey: SupportPrompt.lastVersionKey)
    #expect(OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))
    defaults.set(true, forKey: OnboardingState.completedKey)
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))
  }

  @Test
  func stepNavigationAndCompletionPersist() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { .denied },
      checkScreenRecording: { false },
      onRequestAccessibility: {},
      onRequestScreenRecording: {}
    )
    #expect(state.step == .welcome)
    state.advance()
    #expect(state.step == .permissions)
    state.advance()
    #expect(state.step == .modKey)

    // Step 3 gates progression until the interactive tutorial finishes (or is skipped).
    #expect(!state.canAdvanceFromCurrentStep)
    #expect(!state.canJump(to: .navigation))
    state.advance()
    #expect(state.step == .modKey)

    // Complete all four 1-by-1 playground missions.
    #expect(state.activeTutorialMission == .cheatsheet)
    state.completeCheatsheetMission()
    #expect(state.missionCheatsheetDone)
    #expect(state.playgroundCheatsheetVisible)
    #expect(state.activeTutorialMission == .navigate)

    let handledMove = state.handlePlaygroundKeyDown(
      keyCode: 124, charactersIgnoringModifiers: nil, modifiers: [.control, .option]
    )
    #expect(handledMove)
    #expect(state.playgroundFocusedColumn == 2)
    #expect(state.missionNavigateDone)
    #expect(!state.playgroundCheatsheetVisible)
    #expect(state.activeTutorialMission == .workspace)

    let handledWorkspace = state.handlePlaygroundKeyDown(
      keyCode: 125, charactersIgnoringModifiers: nil, modifiers: [.control, .option]
    )
    #expect(handledWorkspace)
    #expect(state.playgroundWorkspace == 1)
    #expect(state.missionWorkspaceDone)
    #expect(state.activeTutorialMission == .resize)

    let handledResize = state.handlePlaygroundKeyDown(
      keyCode: 15, charactersIgnoringModifiers: "r", modifiers: [.control, .option]
    )
    #expect(handledResize)
    #expect(state.playgroundColumnWide)
    #expect(state.missionResizeDone)
    #expect(state.activeTutorialMission == .overview)
    #expect(!state.isTutorialComplete)

    let handledOverview = state.handlePlaygroundKeyDown(
      keyCode: 31, charactersIgnoringModifiers: "o", modifiers: [.control, .option]
    )
    #expect(handledOverview)
    #expect(state.playgroundOverviewOpen)
    #expect(state.missionOverviewDone)
    #expect(state.isTutorialComplete)
    #expect(state.canAdvanceFromCurrentStep)
    #expect(state.canJump(to: .navigation))

    state.advance()
    #expect(state.step == .navigation)
    state.advance()
    #expect(state.step == .navigation)
    state.goBack()
    #expect(state.step == .modKey)

    state.markCompleted()
    #expect(defaults.bool(forKey: OnboardingState.completedKey))
  }

  /// macOS quits Defi to grant Screen Recording, which closes the walkthrough before its last step.
  @Test
  func onlyFinishingTheWalkthroughCompletesIt() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { .denied },
      checkScreenRecording: { false },
      onRequestAccessibility: {},
      onRequestScreenRecording: {}
    )
    let controller = OnboardingController(state: state, onDismiss: nil)
    controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    #expect(!defaults.bool(forKey: OnboardingState.completedKey))
    controller.finishAndClose()
    #expect(defaults.bool(forKey: OnboardingState.completedKey))
  }

  @Test
  func permissionRequestsNeverPromptWhenAlreadyGranted() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    var axPromptCount = 0
    var srPromptCount = 0
    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { .granted },
      checkScreenRecording: { true },
      onRequestAccessibility: { axPromptCount += 1 },
      onRequestScreenRecording: { srPromptCount += 1 }
    )
    state.requestAccessibility()
    state.requestScreenRecording()
    #expect(axPromptCount == 0)
    #expect(srPromptCount == 0)
  }

  /// macOS confirms direct screen access at the first capture, which otherwise waits for the walkthrough to end.
  @Test
  func screenRecordingIsUsedOnceAsSoonAsGranted() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    var granted = false
    var uses = 0
    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { .denied },
      checkScreenRecording: { granted },
      onRequestAccessibility: {},
      onRequestScreenRecording: {}
    )
    state.onScreenRecordingUsable = { uses += 1 }
    state.refreshPermissions()
    #expect(uses == 0)
    granted = true
    state.refreshPermissions()
    state.refreshPermissions()
    #expect(uses == 1)
  }

  @Test
  func limitedChooseAppsAccessIsNotGranted() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    var access = AccessibilityPermissionState.limited
    var requests = 0
    var becameGranted = 0
    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { access },
      checkScreenRecording: { false },
      onRequestAccessibility: { requests += 1 },
      onRequestScreenRecording: {}
    )
    state.onAccessibilityBecameGranted = { becameGranted += 1 }
    #expect(state.accessibilityState == .limited)
    #expect(!state.accessibilityGranted)

    state.requestAccessibility()
    #expect(requests == 1)

    access = .granted
    state.refreshPermissions()
    #expect(state.accessibilityGranted)
    #expect(becameGranted == 1)

    access = .limited
    state.refreshPermissions()
    #expect(state.accessibilityState == .limited)
    #expect(!state.accessibilityGranted)
    #expect(becameGranted == 1)
  }

  @Test
  func modKeyCapsReflectConfiguredModifier() {
    let defaultConfig = Config()
    let defaultCaps = OnboardingState.modKeyCaps(for: defaultConfig)
    #expect(defaultCaps.map(\.symbol) == ["⌃", "⌥"])
    #expect(OnboardingState.requiredModFlags(for: defaultConfig) == [.control, .option])

    let customConfig = Config(mod: "cmd+shift")
    let customCaps = OnboardingState.modKeyCaps(for: customConfig)
    #expect(customCaps.map(\.symbol) == ["⇧", "⌘"])
    #expect(OnboardingState.requiredModFlags(for: customConfig) == [.shift, .command])

    let leftOption = OnboardingState.modKeyCaps(for: Config(mod: "lalt"))
    #expect(leftOption.map { String(localized: $0.label) } == ["left option"])
    #expect(OnboardingState.requiredModFlags(for: Config(mod: "lalt")).rawValue == NSEvent.ModifierFlags.option.rawValue | 0x20)
  }

  @Test
  func accessibilityMonitorCanWaitWithoutPrompting() {
    let center = NotificationCenter()
    var prompts: [Bool] = []
    var trusted = false
    var granted = false
    let monitor = AccessibilityPermissionMonitor(center: center) { prompt in
      prompts.append(prompt)
      return trusted
    }
    monitor.start(prompt: false) {
      granted = true
    }
    #expect(!prompts.contains(true))
    #expect(!granted)

    trusted = true
    center.post(name: AccessibilityPermissionMonitor.notification, object: nil)
    #expect(granted)
    monitor.stop()
  }

  @Test
  func detectsDedicatedConflictingWindowManagersOnly() {
    let detected = ConflictingWindowManager.detect(
      in: [
        .init(bundleIdentifier: "com.knollsoft.Rectangle", localizedName: "Rectangle", processID: 101),
        .init(bundleIdentifier: "COM.CROWDCAFE.WINDOWMAGNET", localizedName: "Magnet", processID: 102),
        .init(bundleIdentifier: "com.crowdcafe.windowmagnet", localizedName: "Magnet", processID: 103),
        .init(bundleIdentifier: "bobko.aerospace", localizedName: "AeroSpace", processID: 104, isTerminated: true),
        .init(bundleIdentifier: "com.raycast.macos", localizedName: "Raycast", processID: 105),
        .init(bundleIdentifier: "com.hegenberg.BetterTouchTool", localizedName: "BetterTouchTool", processID: 106),
        .init(bundleIdentifier: nil, localizedName: "Unknown", processID: 107),
      ],
      processes: [
        .init(name: "yabai", processID: 201),
        .init(name: "paneru", processID: 202),
        .init(name: "zsh", processID: 203),
      ]
    )

    #expect(detected.map(\.name) == ["Magnet", "Paneru", "Rectangle", "yabai"])
    #expect(detected.map(\.processID) == [102, 202, 101, 201])
  }

  @Test
  func runningProcessIDsIncludeCurrentProcess() {
    let pids = ConflictingWindowManager.runningProcessIDs()
    #expect(pids.contains(ProcessInfo.processInfo.processIdentifier))
  }

  @Test
  func quitRejectsStaleOrMismatchedProcessIdentity() {
    let currentPID = ProcessInfo.processInfo.processIdentifier
    let staleGUI = ConflictingWindowManager(
      name: "Magnet", bundleIdentifier: "com.crowdcafe.windowmagnet", processID: currentPID
    )
    let staleCLI = ConflictingWindowManager(name: "yabai", bundleIdentifier: nil, processID: currentPID)
    #expect(!ConflictingWindowManager.quit(staleGUI))
    #expect(!ConflictingWindowManager.quit(staleCLI))
  }

  @Test
  func onboardingTracksAndQuitsConflictingWindowManagers() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    var running = [
      ConflictingWindowManager(name: "Magnet", bundleIdentifier: "com.crowdcafe.windowmagnet", processID: 42),
    ]
    var quitPIDs: [pid_t] = []
    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { .granted },
      checkScreenRecording: { true },
      checkConflictingWindowManagers: { running },
      onRequestAccessibility: {},
      onRequestScreenRecording: {},
      onQuitConflictingWindowManager: { manager in
        quitPIDs.append(manager.processID)
      }
    )

    #expect(state.conflictingWindowManagers.map(\.name) == ["Magnet"])
    // Quit clears optimistically even while termination is still asynchronous.
    state.quitConflictingWindowManager(state.conflictingWindowManagers[0])
    #expect(quitPIDs == [42])
    #expect(state.conflictingWindowManagers.isEmpty)

    // A later refresh restores the warning if termination did not succeed.
    state.refreshPermissions()
    #expect(state.conflictingWindowManagers.map(\.name) == ["Magnet"])

    running.removeAll()
    state.refreshPermissions()
    #expect(state.conflictingWindowManagers.isEmpty)
  }
}
