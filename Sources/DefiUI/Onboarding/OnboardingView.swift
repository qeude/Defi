import AppKit
import DefiMacOS
import SwiftUI

struct OnboardingView: View {
  let state: OnboardingState
  let onOpenSettings: (SettingsPage?) -> Void
  let onFinish: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Namespace private var progressNamespace

  var body: some View {
    let dir = CGFloat(state.navigationDirection)
    let stepTransition: AnyTransition = reduceMotion
      ? .opacity
      : .asymmetric(
          insertion: .opacity.combined(with: .offset(x: dir * 24)),
          removal: .opacity.combined(with: .offset(x: -dir * 18))
        )

    VStack(spacing: 0) {
      ZStack {
        Group {
          switch state.step {
          case .welcome:
            WelcomeStepView()
          case .permissions:
            PermissionsStepView(state: state)
          case .modKey:
            ModKeyStepView(state: state)
          case .navigation:
            NavigationStepView(state: state, onOpenSettings: { onOpenSettings(.shortcuts) })
          }
        }
        .id(state.step)
        .transition(stepTransition)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .padding(.horizontal, 24)
      .padding(.top, 22)
      .padding(.bottom, 10)
      .animation(
        reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.42, dampingFraction: 0.88),
        value: state.step
      )

      OnboardingFooterBar(
        state: state,
        progressNamespace: progressNamespace,
        onFinish: onFinish
      )
      .padding(.horizontal, 24)
      .padding(.top, 6)
      .padding(.bottom, 16)
    }
    .frame(width: 620, height: 528)
    .background {
      if reduceTransparency {
        Color(nsColor: .windowBackgroundColor)
      } else {
        OnboardingVibrancyBackdrop()
      }
    }
    .ignoresSafeArea(.container, edges: .top)
  }
}

/// Real behind-window macOS vibrancy matching `DefiSettingsView`'s wallpaper-tinted glass.
private struct OnboardingVibrancyBackdrop: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .underWindowBackground
    view.blendingMode = .behindWindow
    view.state = .active
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Step 1: Welcome

private struct WelcomeStepView: View {
  var body: some View {
    VStack(spacing: 18) {
      VStack(spacing: 10) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .scaledToFit()
          .frame(width: 58, height: 58)
          .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
          .accessibilityHidden(true)

        VStack(spacing: 5) {
          Text("Welcome to Defi")
            .font(.title.weight(.semibold))
          Text("Your windows glide side by side on a continuous scrolling strip, so every app keeps its space.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      OnboardingWelcomeStage()
    }
  }
}

// MARK: - Step 2: Permissions

private struct PermissionsStepView: View {
  let state: OnboardingState

  private var hasConflicts: Bool {
    !state.conflictingWindowManagers.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: hasConflicts ? 11 : 16) {
      OnboardingPermissionsStage(
        accessibilityGranted: state.accessibilityGranted,
        screenRecordingGranted: state.screenRecordingGranted,
        compact: hasConflicts
      )

      VStack(alignment: .leading, spacing: 4) {
        Text("Two quick permissions")
          .font(.title2.weight(.semibold))
        Text("\(AccessibilityPermissionCopy.displayName) lets Defi arrange windows. Screen Recording is optional for smooth 120fps motion and Overview previews.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      VStack(spacing: 0) {
        OnboardingPermissionRow(
          symbol: "accessibility",
          color: .blue,
          title: AccessibilityPermissionCopy.displayName,
          badge: state.accessibilityState == .limited ? "Limited" : "Required",
          detail: AccessibilityPermissionCopy.onboardingDetail(for: state.accessibilityState),
          granted: state.accessibilityGranted,
          buttonTitle: state.accessibilityState == .limited ? "Fix…" : "Grant…",
          action: state.requestAccessibility
        )
        Divider().padding(.leading, 54)
        OnboardingPermissionRow(
          symbol: "record.circle",
          color: .orange,
          title: "Screen Recording",
          badge: "Optional",
          detail: "Used only for 120fps window animations and Overview previews. macOS calls this \"Screen & System Audio Recording\", but Defi never records audio.",
          granted: state.screenRecordingGranted,
          buttonTitle: "Grant…",
          action: state.requestScreenRecording
        )
      }
      .background(SettingsCardBackground())

      if hasConflicts {
        OnboardingConflictingWMsCard(
          managers: state.conflictingWindowManagers,
          onQuit: state.quitConflictingWindowManager
        )
      }
    }
    .animation(.spring(response: 0.32, dampingFraction: 0.85), value: state.conflictingWindowManagers)
  }
}

private struct OnboardingConflictingWMsCard: View {
  let managers: [ConflictingWindowManager]
  let onQuit: (ConflictingWindowManager) -> Void

  private var title: String {
    let names = managers.map(\.name).formatted(.list(type: .and))
    return managers.count == 1
      ? String(localized: "\(names) is running")
      : String(localized: "\(names) are running")
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SettingsIcon(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)

      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.callout.weight(.semibold))
        Text("Another window manager can fight Defi over window sizes and shortcuts. Quit it while using Defi to avoid layout glitches.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer(minLength: 8)

      HStack(spacing: 6) {
        ForEach(managers.prefix(2)) { manager in
          Button(managers.count == 1 ? "Quit" : "Quit \(manager.name)") {
            onQuit(manager)
          }
          .controlSize(.small)
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .background(SettingsCardBackground())
  }
}

private struct OnboardingPermissionRow: View {
  let symbol: String
  let color: Color
  let title: LocalizedStringResource
  let badge: LocalizedStringResource
  let detail: LocalizedStringResource
  let granted: Bool
  let buttonTitle: LocalizedStringResource
  let action: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SettingsIcon(symbol: granted ? "checkmark" : symbol, color: granted ? .green : color, size: 28)

      VStack(alignment: .leading, spacing: 2.5) {
        HStack(spacing: 6) {
          Text(title)
            .font(.callout.weight(.semibold))
          if !granted {
            Text(badge)
              .font(.caption2.weight(.medium))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(.quaternary, in: Capsule())
          }
        }
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer(minLength: 8)

      if granted {
        Text("Granted")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.green)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(Color.green.opacity(0.14), in: Capsule())
      } else {
        Button(buttonTitle, action: action)
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
  }
}

// MARK: - Step 3: Guided 1-by-1 Interactive Tutorial

private struct ModKeyStepView: View {
  let state: OnboardingState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      OnboardingModKeyStage(state: state)

      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Try Defi right here")
            .font(.title2.weight(.semibold))
          Text(subtitleText)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        if !state.isTutorialComplete {
          Button("Skip tutorial") { state.skipTutorial() }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
      }

      // Single focused mission card that smoothly transitions across the five core moves.
      Group {
        if let mission = state.activeTutorialMission {
          GuidedMissionPrompt(
            state: state,
            mission: mission,
            title: title(for: mission),
            detail: detail(for: mission)
          )
          .id(mission)
        } else {
          HStack(spacing: 12) {
            SettingsIcon(symbol: "checkmark", color: .green, size: 32)
            VStack(alignment: .leading, spacing: 2) {
              Text("You've got the basics")
                .font(.callout.weight(.semibold))
              Text("Keep playing with the strip above, or continue when you're ready.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
          .padding(.vertical, 10)
          .id("done")
        }
      }
      .transition(
        reduceMotion
          ? .opacity
          : .asymmetric(
              insertion: .opacity.combined(with: .offset(x: 16)),
              removal: .opacity.combined(with: .offset(x: -14))
            )
      )
      .padding(16)
      .background(SettingsCardBackground())
      .animation(
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.85),
        value: state.activeTutorialMission
      )
    }
  }

  private var subtitleText: String {
    if state.isTutorialComplete {
      return String(localized: "All core moves unlocked.")
    }
    return String(localized: "Press each shortcut on your keyboard to control the strip above.")
  }

  private func title(for mission: OnboardingTutorialMission) -> LocalizedStringResource {
    switch mission {
    case .cheatsheet: "Hold to open the cheatsheet"
    case .navigate: "Glide between columns"
    case .workspace: "Switch workspaces"
    case .resize: "Cycle column width"
    case .overview: "Zoom out to Overview"
    }
  }

  private func detail(for mission: OnboardingTutorialMission) -> LocalizedStringResource {
    switch mission {
    case .cheatsheet: "Hold \(state.modSymbolText) briefly to see every shortcut anytime."
    case .navigate: "Use Left or Right arrow while holding \(state.modSymbolText)."
    case .workspace: "Use Up or Down arrow while holding \(state.modSymbolText) to move between workspaces."
    case .resize: "Press R while holding \(state.modSymbolText) to expand or shrink a column."
    case .overview: "Press O while holding \(state.modSymbolText) to see all workspaces."
    }
  }
}

private struct GuidedMissionPrompt: View {
  let state: OnboardingState
  let mission: OnboardingTutorialMission
  let title: LocalizedStringResource
  let detail: LocalizedStringResource

  var body: some View {
    VStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.callout.weight(.semibold))
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      // Big, tactile physical MacBook keycaps that depress and glow live as the user presses them.
      VStack(spacing: 8) {
        HStack(spacing: 8) {
          ForEach(state.modCaps) { cap in
            BigTutorialKeyCap(
              symbol: cap.symbol,
              label: cap.label,
              pressed: state.activeModifiers.contains(cap.flag)
            )
          }

          if mission != .cheatsheet {
            Image(systemName: "plus")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 2)
          }

          switch mission {
          case .cheatsheet:
            EmptyView()
          case .navigate:
            BigTutorialKeyCap(symbol: "←", label: "left", pressed: false)
            BigTutorialKeyCap(symbol: "→", label: "right", pressed: false)
          case .workspace:
            BigTutorialKeyCap(symbol: "↑", label: "up", pressed: false)
            BigTutorialKeyCap(symbol: "↓", label: "down", pressed: false)
          case .resize:
            BigTutorialKeyCap(symbol: "R", label: "resize", pressed: false)
          case .overview:
            BigTutorialKeyCap(symbol: "O", label: "overview", pressed: false)
          }
        }

        // Fixed-height slot underneath the keycaps so holding Mod never shifts the layout.
        ZStack(alignment: .leading) {
          Capsule()
            .fill(Color.secondary.opacity(0.18))
            .frame(width: 132, height: 4)
          Capsule()
            .fill(Color.accentColor)
            .frame(width: 132 * state.modHoldProgress, height: 4)
        }
        .opacity(mission == .cheatsheet ? 1 : 0)
      }
      .frame(maxWidth: .infinity)
    }
  }
}

private struct BigTutorialKeyCap: View {
  let symbol: String
  let label: LocalizedStringResource
  let pressed: Bool
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(spacing: 2) {
      Text(symbol)
        .font(.system(size: 20, weight: .semibold))
      Text(label)
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(pressed ? .white.opacity(0.92) : .secondary)
    }
    .foregroundStyle(pressed ? .white : .primary)
    .frame(width: 62, height: 50)
    .background {
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .fill(
          pressed
            ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x3A7BFF), Color(hex: 0x1D4FD8)], startPoint: .top, endPoint: .bottom))
            : AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.92))
        )
    }
    .overlay {
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .strokeBorder(
          pressed ? Color(hex: 0x70BEFF) : Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12),
          lineWidth: pressed ? 1.5 : 1
        )
    }
    .shadow(
      color: pressed ? Color(hex: 0x2B6DF2).opacity(0.45) : .black.opacity(colorScheme == .dark ? 0.35 : 0.12),
      radius: pressed ? 8 : 3,
      y: pressed ? 0.5 : 2.5
    )
    .scaleEffect(pressed ? 0.96 : 1)
    .offset(y: pressed ? 2 : 0)
    .animation(.spring(response: 0.16, dampingFraction: 0.72), value: pressed)
  }
}

// MARK: - Step 4: Scrolling, Menu Bar & Make It Yours

private struct NavigationStepView: View {
  let state: OnboardingState
  let onOpenSettings: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      OnboardingNavigationStage(config: state.config, modSymbolText: state.modSymbolText)

      VStack(alignment: .leading, spacing: 3) {
        Text("You're ready to roll")
          .font(.title2.weight(.semibold))
        Text("A couple of quick tips, then make Defi yours.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }

      VStack(spacing: 0) {
        OnboardingTipRow(
          symbol: "hand.draw",
          color: .teal,
          title: "Trackpad gestures use \(state.modSymbolText) by default",
          detail: "Hold \(state.modSymbolText) while swiping, or set the modifier to None in Mouse & Trackpad."
        )
        Divider().padding(.leading, 54)
        OnboardingTipRow(
          symbol: "menubar.rectangle",
          color: .blue,
          title: "Right-click the menu bar for Settings",
          detail: "Left-click any workspace pill to switch. Right-click for workspaces, Settings (⌘,), or Quit."
        )
        Divider().padding(.leading, 54)
        HStack(alignment: .center, spacing: 12) {
          SettingsIcon(symbol: "slider.horizontal.3", color: .indigo, size: 28)
          VStack(alignment: .leading, spacing: 2) {
            Text("Make it yours")
              .font(.callout.weight(.semibold))
            Text("Customize your shortcuts, Mod key, borders, and trackpad preferences.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 8)
          Button("Open Settings…", action: onOpenSettings)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
      }
      .background(SettingsCardBackground())
    }
  }
}

private struct OnboardingTipRow: View {
  let symbol: String
  let color: Color
  let title: LocalizedStringResource
  let detail: LocalizedStringResource

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      SettingsIcon(symbol: symbol, color: color, size: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.callout.weight(.semibold))
        Text(detail)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }
}

// MARK: - Footer Bar

private struct OnboardingFooterBar: View {
  let state: OnboardingState
  let progressNamespace: Namespace.ID
  let onFinish: () -> Void

  var body: some View {
    ZStack {
      HStack(spacing: 7) {
        ForEach(OnboardingStep.allCases) { step in
          Button {
            state.go(to: step)
          } label: {
            ZStack {
              if step == state.step {
                Capsule()
                  .fill(Color.accentColor)
                  .frame(width: 20, height: 7)
                  .matchedGeometryEffect(id: "activeStepPill", in: progressNamespace)
              } else {
                Circle()
                  .fill(Color.secondary.opacity(state.canJump(to: step) ? 0.34 : 0.16))
                  .frame(width: 7, height: 7)
              }
            }
            .frame(height: 16)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(!state.canJump(to: step))
          .focusable(false)
          .accessibilityLabel("Step \(step.rawValue + 1)")
        }
      }
      .animation(.spring(response: 0.36, dampingFraction: 0.8), value: state.step)

      HStack {
        Group {
          if state.step == .welcome {
            Button("Skip", action: onFinish)
              .keyboardShortcut(.cancelAction)
          } else {
            Button("Back") { state.goBack() }
          }
        }
        .onboardingSecondaryButton()
        .focusEffectDisabled()

        Spacer()

        Button(primaryTitle, action: primaryAction)
          .onboardingPrimaryButton(prominent: isPrimaryProminent)
          .disabled(!state.canAdvanceFromCurrentStep)
          .keyboardShortcut(.defaultAction)
      }
    }
  }

  private var primaryTitle: String {
    switch state.step {
    case .welcome: String(localized: "Get Started")
    case .permissions: state.accessibilityGranted ? String(localized: "Continue") : String(localized: "Skip for Now")
    case .modKey: String(localized: "Continue")
    case .navigation: String(localized: "Start Using Defi")
    }
  }

  private var isPrimaryProminent: Bool {
    switch state.step {
    case .permissions: state.accessibilityGranted
    case .modKey: state.canAdvanceFromCurrentStep
    default: true
    }
  }

  private func primaryAction() {
    if state.step == .navigation {
      onFinish()
    } else {
      state.advance()
    }
  }
}

private extension View {
  @ViewBuilder func onboardingPrimaryButton(prominent: Bool) -> some View {
    let sized = controlSize(.large).buttonBorderShape(.capsule)
    if #available(macOS 26, *) {
      if prominent { sized.buttonStyle(.glassProminent) } else { sized.buttonStyle(.glass) }
    } else {
      if prominent { sized.buttonStyle(.borderedProminent) } else { sized.buttonStyle(.bordered) }
    }
  }

  @ViewBuilder func onboardingSecondaryButton() -> some View {
    let sized = controlSize(.large).buttonBorderShape(.capsule)
    if #available(macOS 26, *) {
      sized.buttonStyle(.glass)
    } else {
      sized.buttonStyle(.bordered)
    }
  }
}
