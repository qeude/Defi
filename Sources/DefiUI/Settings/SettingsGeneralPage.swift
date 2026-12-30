import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
struct GeneralSettingsView: View {
  let model: DefiSettingsModel
  let request: SettingsRevealRequest

  var body: some View {
    Form {
      if !model.conflictingWindowManagers.isEmpty {
        Section("Conflicting Window Manager") {
          ForEach(model.conflictingWindowManagers) { manager in
            HStack(spacing: 12) {
              SettingsLabel("\(manager.name) is running",
                "Another window manager can fight Defi over window sizes and shortcuts. Quit it while using Defi to avoid layout glitches.")
              Spacer(minLength: 8)
              Button("Quit \(manager.name)") {
                model.quitConflictingWindowManager(manager)
              }
            }
          }
        }
      }
      Section("Permissions") {
        PermissionRow(
          title: AccessibilityPermissionCopy.displayName, purpose: "Moves and focuses your windows. Defi needs it to work.",
          granted: model.accessibilityState == .granted,
          buttonTitle: model.accessibilityState == .limited ? "Fix…" : "Grant…",
          grant: model.openAccessibilitySettings)
          .settingsSearchTarget(.accessibility)
        if let note = AccessibilityPermissionCopy.settingsNote(for: model.accessibilityState) {
          Text(note).settingsNote()
        }
        PermissionRow(
          title: SettingsOption.screenRecording.title, purpose: "Draws smooth motion and the pictures in the Overview.",
          granted: model.screenCaptureAvailable, grant: model.openScreenRecordingSettings)
          .settingsSearchTarget(.screenRecording)
      }
      Section("Startup and updates") {
        Toggle(
          SettingsOption.launchAtLogin.title,
          isOn: Binding(
            get: { model.launchAtLoginEnabled },
            set: { model.setLaunchAtLogin($0) }
          ))
          .settingsSearchTarget(.launchAtLogin)
        if let notice = model.launchAtLoginNotice {
          Text(notice)
            .settingsNote()
        }
        AutomaticUpdatesToggle()
          .settingsSearchTarget(.automaticUpdates)
        SupportPromptToggle()
          .settingsSearchTarget(.supportPrompt)
      }
      Section("Configuration file") {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 1) {
            Text(URL(filePath: model.configurationPath).lastPathComponent)
            Text((model.configurationPath as NSString).abbreviatingWithTildeInPath)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .textSelection(.enabled)
            if !model.unknownKeys.isEmpty {
              Text("Unknown keys, ignored: \(model.unknownKeys.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
          }
          Spacer(minLength: 8)
          Button("Open") { model.openConfiguration() }
            .help(SettingsOption.configurationFile.title)
            .settingsSearchTarget(.configurationFile)
          Button("Guide") { model.openDocumentation() }
            .help(SettingsOption.configurationGuide.title)
            .settingsSearchTarget(.configurationGuide)
        }
      }
      Section("Something wrong?") {
        TriageRow()
        HStack {
          Text("Logs")
          Spacer(minLength: 8)
          Button("Open Folder") { model.openLogs() }
            .help(SettingsOption.logs.title)
        }
        .settingsSearchTarget(.logs)
      }
    }
    .formStyle(.settingsCards)
    .modifier(SettingsRevealModifier(request: request))
  }
}

@MainActor
struct AutomaticUpdatesToggle: View {
  @AppStorage(AppUpdater.automaticChecksKey) private var automaticChecks = true

  var body: some View {
    if AppUpdater.shared.isEligible {
      Toggle(SettingsOption.automaticUpdates.title, isOn: $automaticChecks)
    }
  }
}

@MainActor
struct SupportPromptToggle: View {
  @AppStorage(SupportPrompt.afterUpdatesKey) private var afterUpdates = true

  var body: some View {
    if AppUpdater.shared.isEligible {
      Toggle(SettingsOption.supportPrompt.title, isOn: $afterUpdates)
    }
  }
}

@MainActor
struct TriageRow: View {
  @State private var failure: LocalizedStringResource?

  private var cliURL: URL? {
    Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "defi")
  }

  var body: some View {
    if let cliURL, FileManager.default.isExecutableFile(atPath: cliURL.path) {
      HStack(spacing: 12) {
        SettingsLabel("Investigate a problem",
          failure ?? "Your own coding agent investigates a problem in Terminal and drafts an issue. It asks before it fixes or posts anything.")
        Spacer(minLength: 8)
        Button("Start Triage") {
          do {
            let launcher = try writeTriageLauncher(
              cli: cliURL, directory: FileManager.default.temporaryDirectory)
            if NSWorkspace.shared.open(launcher) {
              failure = nil
            } else {
              try? FileManager.default.removeItem(at: launcher)
              failure = "Could not open a terminal. Run defi triage from one instead."
            }
          } catch {
            failure = "Could not start triage: \(error.localizedDescription)"
          }
        }
      }
    }
  }
}

/// One permission: what it is for, and that it is granted or a way to grant it.
struct PermissionRow: View {
  let title: LocalizedStringResource
  let purpose: LocalizedStringResource
  let granted: Bool
  var buttonTitle: LocalizedStringResource = "Grant…"
  let grant: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      SettingsLabel(title, purpose)
      Spacer(minLength: 8)
      if granted {
        Label("Allowed", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
      } else {
        Button(buttonTitle, action: grant)
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// Opening a `.command` file runs it in the user's terminal, with their login PATH, and needs no
/// Automation permission.
func writeTriageLauncher(cli: URL, directory: URL) throws -> URL {
  let quoted = "'" + cli.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  let url = directory.appending(path: "defi-triage-\(UUID().uuidString).command")
  try "#!/bin/sh\nrm -f \"$0\"\nexec \(quoted) triage\n".write(to: url, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  return url
}
