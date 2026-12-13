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

    #expect(OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: false, isE2E: false))
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: true))

    defaults.set("0.14.0", forKey: SupportPrompt.lastVersionKey)
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))

    defaults.removeObject(forKey: SupportPrompt.lastVersionKey)
    defaults.set(true, forKey: OnboardingState.completedKey)
    #expect(!OnboardingState.shouldShowOnFirstLaunch(defaults: defaults, isAppBundle: true, isE2E: false))
  }

  @Test
  func stepNavigationAndCompletionPersist() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { false },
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

  @Test
  func permissionRequestsNeverPromptWhenAlreadyGranted() {
    let (defaults, suite) = isolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    var axPromptCount = 0
    var srPromptCount = 0
    let state = OnboardingState(
      defaults: defaults,
      checkAccessibility: { true },
      checkScreenRecording: { true },
      onRequestAccessibility: { axPromptCount += 1 },
      onRequestScreenRecording: { srPromptCount += 1 }
    )
    state.requestAccessibility()
    state.requestScreenRecording()
    #expect(axPromptCount == 0)
    #expect(srPromptCount == 0)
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
}
