import AppKit
import ApplicationServices
import DefiConfig
import DefiMacOS
import Foundation
import Observation

public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
  case welcome = 0
  case permissions = 1
  case modKey = 2
  case navigation = 3

  public var id: Int { rawValue }

  public var next: OnboardingStep? {
    OnboardingStep(rawValue: rawValue + 1)
  }

  public var previous: OnboardingStep? {
    OnboardingStep(rawValue: rawValue - 1)
  }
}

public struct OnboardingModifierCap: Equatable, Identifiable, Sendable {
  public let token: String
  public let symbol: String
  public let label: LocalizedStringResource
  public let flag: NSEvent.ModifierFlags

  public var id: String { token }
}

public enum OnboardingTutorialMission: Int, CaseIterable, Identifiable, Sendable {
  case cheatsheet = 0
  case navigate = 1
  case workspace = 2
  case resize = 3
  case overview = 4

  public var id: Int { rawValue }
}

@MainActor
@Observable
public final class OnboardingState {
  public static let completedKey = "hasCompletedOnboarding"
  static let startedKey = "hasStartedOnboarding"

  public var step: OnboardingStep = .welcome
  /// +1 moving forward, -1 moving back, used for directional spring transitions.
  public private(set) var navigationDirection: Int = 1
  public private(set) var accessibilityState: AccessibilityPermissionState
  public var accessibilityGranted: Bool { accessibilityState == .granted }
  public private(set) var screenRecordingGranted: Bool
  public private(set) var conflictingWindowManagers: [ConflictingWindowManager]
  public private(set) var activeModifiers: NSEvent.ModifierFlags = []
  public private(set) var modHoldProgress: Double = 0

  // Interactive Step 3 fake-strip playground state
  public private(set) var playgroundFocusedColumn: Int = 1
  public private(set) var playgroundWorkspace: Int = 0
  public private(set) var playgroundColumnWide: Bool = false
  public private(set) var playgroundOverviewOpen: Bool = false
  public private(set) var playgroundCheatsheetVisible: Bool = false

  // Step 3 gated 1-by-1 tutorial missions
  public private(set) var missionCheatsheetDone: Bool = false
  public private(set) var missionNavigateDone: Bool = false
  public private(set) var missionWorkspaceDone: Bool = false
  public private(set) var missionResizeDone: Bool = false
  public private(set) var missionOverviewDone: Bool = false
  public private(set) var tutorialSkipped: Bool = false

  public var activeTutorialMission: OnboardingTutorialMission? {
    if !missionCheatsheetDone { return .cheatsheet }
    if !missionNavigateDone { return .navigate }
    if !missionWorkspaceDone { return .workspace }
    if !missionResizeDone { return .resize }
    if !missionOverviewDone { return .overview }
    return nil
  }

  public var completedTutorialCount: Int {
    [missionCheatsheetDone, missionNavigateDone, missionWorkspaceDone, missionResizeDone, missionOverviewDone]
      .filter { $0 }.count
  }

  public var isTutorialComplete: Bool {
    activeTutorialMission == nil
  }

  public var canAdvanceFromCurrentStep: Bool {
    switch step {
    case .modKey: isTutorialComplete || tutorialSkipped
    default: true
    }
  }

  private let defaults: UserDefaults
  private let checkAccessibility: () -> AccessibilityPermissionState
  private let checkScreenRecording: () -> Bool
  private let checkConflictingWindowManagers: () -> [ConflictingWindowManager]
  private let onRequestAccessibility: () -> Void
  private let onRequestScreenRecording: () -> Void
  private let onQuitConflictingWindowManager: (ConflictingWindowManager) -> Void
  public var onAccessibilityBecameGranted: (() -> Void)?
  var onScreenRecordingUsable: (() -> Void)?
  private var holdTask: Task<Void, Never>?

  public init(
    defaults: UserDefaults = .standard,
    checkAccessibility: @escaping () -> AccessibilityPermissionState = {
      AccessibilityPermission.state()
    },
    checkScreenRecording: (() -> Bool)? = nil,
    checkConflictingWindowManagers: @escaping () -> [ConflictingWindowManager] = {
      ConflictingWindowManager.running()
    },
    onRequestAccessibility: @escaping () -> Void = {
      if AccessibilityPermission.state() != .limited {
        _ = AccessibilityPermission.isTrusted(prompt: true)
      }
      openDefiAccessibilitySettings()
    },
    onRequestScreenRecording: @escaping () -> Void = {
      if !CGPreflightScreenCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
        openDefiScreenRecordingSettings()
      }
    },
    onQuitConflictingWindowManager: @escaping (ConflictingWindowManager) -> Void = {
      _ = ConflictingWindowManager.quit($0)
    }
  ) {
    self.defaults = defaults
    self.checkAccessibility = checkAccessibility
    self.checkScreenRecording = checkScreenRecording ?? { ScreenCaptureAccess.shared.isGranted() }
    self.checkConflictingWindowManagers = checkConflictingWindowManagers
    self.onRequestAccessibility = onRequestAccessibility
    self.onRequestScreenRecording = onRequestScreenRecording
    self.onQuitConflictingWindowManager = onQuitConflictingWindowManager
    accessibilityState = checkAccessibility()
    screenRecordingGranted = self.checkScreenRecording()
    conflictingWindowManagers = checkConflictingWindowManagers()
  }

  /// Auto-opens on the packaged app's first launch and until it is finished, because macOS restarts Defi
  /// to grant Screen Recording. Never for existing users updating from a previous version, CLI runs, or
  /// automated E2E tests.
  public static func shouldShowOnFirstLaunch(
    defaults: UserDefaults = .standard,
    isAppBundle: Bool = Bundle.main.bundleURL.pathExtension == "app",
    isE2E: Bool = ProcessInfo.processInfo.environment["DEFI_E2E"] != nil
  ) -> Bool {
    guard isAppBundle, !isE2E else { return false }
    guard !defaults.bool(forKey: completedKey) else { return false }
    guard defaults.bool(forKey: startedKey) || defaults.string(forKey: SupportPrompt.lastVersionKey) == nil
    else { return false }
    defaults.set(true, forKey: startedKey)
    return true
  }

  public func markCompleted() {
    defaults.set(true, forKey: Self.completedKey)
  }

  public func refreshPermissions() {
    let wasGranted = accessibilityGranted
    accessibilityState = checkAccessibility()
    screenRecordingGranted = checkScreenRecording()
    conflictingWindowManagers = checkConflictingWindowManagers()
    if !wasGranted && accessibilityGranted {
      onAccessibilityBecameGranted?()
    }
    if screenRecordingGranted, let usable = onScreenRecordingUsable {
      onScreenRecordingUsable = nil
      usable()
    }
  }

  public func quitConflictingWindowManager(_ manager: ConflictingWindowManager) {
    onQuitConflictingWindowManager(manager)
    conflictingWindowManagers.removeAll { $0.id == manager.id }
  }

  public func requestAccessibility() {
    guard !accessibilityGranted else { return }
    onRequestAccessibility()
    refreshPermissions()
  }

  public func requestScreenRecording() {
    guard !screenRecordingGranted else { return }
    onRequestScreenRecording()
    refreshPermissions()
  }

  public func advance() {
    guard canAdvanceFromCurrentStep, let next = step.next else { return }
    navigationDirection = 1
    step = next
  }

  public func goBack() {
    if let previous = step.previous {
      navigationDirection = -1
      step = previous
    }
  }

  public func canJump(to target: OnboardingStep) -> Bool {
    if target.rawValue > OnboardingStep.modKey.rawValue && !isTutorialComplete && !tutorialSkipped {
      return false
    }
    return true
  }

  public func go(to target: OnboardingStep) {
    guard target != step, canJump(to: target) else { return }
    navigationDirection = target.rawValue > step.rawValue ? 1 : -1
    step = target
  }

  public func skipTutorial() {
    tutorialSkipped = true
    if step == .modKey {
      advance()
    }
  }

  public var config: Config {
    DefiSettingsRuntimeStatus.shared.lastValidConfig ?? Config()
  }

  public var modCaps: [OnboardingModifierCap] {
    Self.modKeyCaps(for: config)
  }

  public var modSymbolText: String {
    modifierSymbols(Set(modCaps.map(\.token)))
  }

  public var requiredModFlags: NSEvent.ModifierFlags {
    Self.requiredModFlags(for: config)
  }

  public func updateModifiers(_ flags: NSEvent.ModifierFlags) {
    activeModifiers = flags
    guard step == .modKey else {
      cancelModHold()
      playgroundCheatsheetVisible = false
      return
    }
    if holdsMod(flags) {
      startModHoldIfNeeded()
    } else {
      cancelModHold()
      playgroundCheatsheetVisible = false
    }
  }

  private func holdsMod(_ flags: NSEvent.ModifierFlags) -> Bool {
    !requiredModFlags.isEmpty
      && modifiersMatch(held: UInt64(flags.rawValue), wanted: UInt64(requiredModFlags.rawValue))
  }

  /// Handles `mod + key` actions inside the Step 3 fake-strip playground.
  /// Returns `true` when the key event was handled and should be consumed.
  @discardableResult
  public func handlePlaygroundKeyDown(
    keyCode: UInt16,
    charactersIgnoringModifiers: String?,
    modifiers: NSEvent.ModifierFlags
  ) -> Bool {
    guard step == .modKey else { return false }
    guard holdsMod(modifiers) else { return false }

    // Pressing a chord dismisses the hold-cheatsheet just like the real daemon.
    cancelModHold()
    playgroundCheatsheetVisible = false

    let key = charactersIgnoringModifiers?.lowercased()
    switch (keyCode, key) {
    case (123, _), (_, "h"):
      playgroundOverviewOpen = false
      playgroundFocusedColumn = max(0, playgroundFocusedColumn - 1)
      missionNavigateDone = true
      return true
    case (124, _), (_, "l"):
      playgroundOverviewOpen = false
      playgroundFocusedColumn = min(3, playgroundFocusedColumn + 1)
      missionNavigateDone = true
      return true
    case (125, _), (_, "j"):
      playgroundOverviewOpen = false
      playgroundWorkspace = min(1, playgroundWorkspace + 1)
      missionWorkspaceDone = true
      return true
    case (126, _), (_, "k"):
      playgroundOverviewOpen = false
      playgroundWorkspace = max(0, playgroundWorkspace - 1)
      missionWorkspaceDone = true
      return true
    case (15, _), (_, "r"):
      playgroundOverviewOpen = false
      playgroundColumnWide.toggle()
      missionResizeDone = true
      return true
    case (31, _), (_, "o"):
      playgroundOverviewOpen.toggle()
      missionOverviewDone = true
      return true
    default:
      return false
    }
  }

  public func completeCheatsheetMission() {
    holdTask?.cancel()
    holdTask = nil
    modHoldProgress = 1
    missionCheatsheetDone = true
    playgroundCheatsheetVisible = true
  }

  public func stopTasks() {
    holdTask?.cancel()
    holdTask = nil
  }

  private func startModHoldIfNeeded() {
    guard holdTask == nil, !playgroundCheatsheetVisible else { return }
    let duration: Double = 0.60
    let started = ProcessInfo.processInfo.systemUptime
    holdTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let progress = min(elapsed / duration, 1)
        self.modHoldProgress = progress
        if progress >= 1 {
          self.missionCheatsheetDone = true
          self.playgroundCheatsheetVisible = true
          self.holdTask = nil
          return
        }
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
  }

  private func cancelModHold() {
    holdTask?.cancel()
    holdTask = nil
    modHoldProgress = 0
  }

  public static func modKeyCaps(for config: Config) -> [OnboardingModifierCap] {
    guard let normalized = normalizedAccelerator("mod-a", aliases: config.modifierAliases) else {
      return defaultCaps
    }
    let tokens = normalized.split(separator: "-").dropLast().map(String.init)
    let ordered: [OnboardingModifierCap] = [
      OnboardingModifierCap(token: "ctrl", symbol: "⌃", label: "control", flag: .control),
      OnboardingModifierCap(token: "alt", symbol: "⌥", label: "option", flag: .option),
      OnboardingModifierCap(token: "shift", symbol: "⇧", label: "shift", flag: .shift),
      OnboardingModifierCap(token: "cmd", symbol: "⌘", label: "command", flag: .command),
    ]
    let matched = ordered.flatMap { cap in
      tokens.filter { modifierParts($0)?.base == cap.token }.map { token in
        guard let side = modifierParts(token)?.side, let flags = modifierFlags(named: token) else { return cap }
        return OnboardingModifierCap(token: token, symbol: cap.symbol,
          label: side == "l" ? "left \(cap.label)" : "right \(cap.label)", flag: NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)))
      }
    }
    return matched.isEmpty ? defaultCaps : matched
  }

  public static func requiredModFlags(for config: Config) -> NSEvent.ModifierFlags {
    modKeyCaps(for: config).reduce(into: NSEvent.ModifierFlags()) { result, cap in
      result.insert(cap.flag)
    }
  }

  private static let defaultCaps: [OnboardingModifierCap] = [
    OnboardingModifierCap(token: "ctrl", symbol: "⌃", label: "control", flag: .control),
    OnboardingModifierCap(token: "alt", symbol: "⌥", label: "option", flag: .option),
  ]
}
