import AppKit
import Foundation
import SwiftUI

/// Shows what changed after each update, with a word on how to support Defi.
@MainActor
public enum SupportPrompt {
  public static let afterUpdatesKey = "askForSupportAfterUpdates"
  static let lastVersionKey = "lastLaunchedVersion"
  private static var panel: NSPanel?

  /// Never on the first launch or a downgrade.
  nonisolated static func isUpdate(from previous: String?, to current: String) -> Bool {
    previous.map { isNewerVersion(current, than: $0) } ?? false
  }

  /// Release builds only, so tests and development builds never show it.
  public static func showAfterUpdate() {
    guard AppUpdater.shared.isEligible,
      let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    else { return }
    let defaults = UserDefaults.standard
    let previous = defaults.string(forKey: lastVersionKey)
    defaults.set(current, forKey: lastVersionKey)
    guard isUpdate(from: previous, to: current),
      defaults.object(forKey: afterUpdatesKey) as? Bool ?? true
    else { return }
    Task {
      async let highlights = ReleaseHighlights.fetch(version: current)
      // After the restored workspaces have settled.
      try? await Task.sleep(for: .seconds(5))
      // Without the notes the panel would only ask for support, too often for every update.
      if let highlights = await highlights { show(highlights) }
    }
  }

  /// Also opened from the menu bar, so supporting Defi never depends on an update.
  public static func show() { show(nil) }

  static func show(_ highlights: ReleaseHighlights?) {
    guard panel == nil else { return }
    panel = presentFloatingPanel(
      title: "Support Defi", glass: true,
      content: SupportPromptContent(highlights: highlights))
  }

  static func open(_ url: URL) {
    NSWorkspace.shared.open(url)
    dismiss()
  }

  static func dismiss() {
    panel?.close()
    panel = nil
  }
}

let defiRepositoryURL = URL(string: "https://github.com/qeude/Defi")!

/// The short names of the bullets a release page opens with, as script/release_notes.sh writes them.
struct ReleaseHighlights: Equatable, Sendable {
  let version: String
  let titles: [String]
  /// Such as "Plus 3 more bug fixes."
  let more: String?

  /// Nil for a page without highlights, such as one published before they existed.
  init?(version: String, body: String) {
    var titles: [String] = []
    var more: String?
    for line in body.split(whereSeparator: \.isNewline) {
      if line.hasPrefix("### Plus ") {
        more = String(line.dropFirst(4))
        continue
      }
      if line.hasPrefix("#") || line.hasPrefix("<details>") { break }
      guard line.hasPrefix("- ") else { continue }
      let text = line.dropFirst(2).replacing(/\s*<!--.*?-->/, with: "")
      titles.append(text.firstMatch(of: /^\*\*(.+?)\.?\*\*/).map { String($0.1) } ?? String(text))
    }
    guard !titles.isEmpty else { return nil }
    self.version = version
    self.titles = titles
    self.more = more
  }

  var releaseURL: URL { URL(string: "https://github.com/qeude/Defi/releases/tag/v\(version)")! }

  /// Nil when GitHub is slow or unreachable.
  static func fetch(version: String) async -> ReleaseHighlights? {
    struct Payload: Decodable { let body: String? }
    guard let url = URL(string: "https://api.github.com/repos/qeude/Defi/releases/tags/v\(version)") else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200,
      let body = try? JSONDecoder().decode(Payload.self, from: data).body
    else { return nil }
    return ReleaseHighlights(version: version, body: body)
  }
}

/// The light of the landing page, in the blues of the app icon.
private extension Color {
  static let defiAccent = Color(red: 0x2b / 255, green: 0x6d / 255, blue: 0xf2 / 255)
  static let defiLight = Color(red: 0x54 / 255, green: 0xaf / 255, blue: 0xff / 255)
}

struct SupportPromptContent: View {
  var highlights: ReleaseHighlights? = nil
  @AppStorage(SupportPrompt.afterUpdatesKey) private var afterUpdates = true

  var body: some View {
    VStack(spacing: 0) {
      if let highlights {
        whatsNew(highlights)
      } else {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .frame(width: 72, height: 72)
          .accessibilityHidden(true)
          .padding(.top, 24)
          .padding(.bottom, 8)
        VStack(spacing: 8) {
          Text("Support Defi")
            .font(.title3.weight(.semibold))
          supportText
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
      }
      VStack(spacing: 8) {
        // A full-width label makes the capsule fill the panel.
        Button { SupportPrompt.open(defiSponsorsURL) } label: {
          Label("Sponsor…", systemImage: "heart.fill").frame(maxWidth: .infinity)
        }
          .supportPromptStyle(prominent: true)
          .keyboardShortcut(.defaultAction)
        Button { SupportPrompt.open(defiRepositoryURL) } label: {
          Label("Star on GitHub…", systemImage: "star").frame(maxWidth: .infinity)
        }
          .supportPromptStyle(prominent: false)
        Button { SupportPrompt.dismiss() } label: { Text("Not Now").frame(maxWidth: .infinity) }
          .supportPromptStyle(prominent: false)
          .keyboardShortcut(.cancelAction)
        // The suppression checkbox of a macOS alert; Settings › General has the same switch.
        Toggle("Don't show after updates", isOn: Binding(get: { !afterUpdates }, set: { afterUpdates = !$0 }))
          .toggleStyle(.checkbox)
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(.top, 8)
      }
      .padding(.horizontal, 24)
      .padding(.top, 24)
      .padding(.bottom, 16)
    }
    .frame(width: 344)
    .background(alignment: .bottom) { DefiColumnsLight().frame(height: 200) }
    // A borderless panel has no title bar to drag; everything but the buttons moves it.
    .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()) }
    .clipShape(.rect(cornerRadius: 20, style: .continuous))
    .defiPanelSurface()
  }

  private var supportText: some View {
    Text("Defi is free and open source, built in my spare time. If you enjoy it, a star or a sponsorship is a nice way to say thanks.")
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  /// Reads like a document, so everything aligns to the leading edge.
  private func whatsNew(_ highlights: ReleaseHighlights) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .frame(width: 48, height: 48)
          .accessibilityHidden(true)
        Text("What's New in Defi \(highlights.version)")
          .font(.title3.weight(.semibold))
      }
      VStack(alignment: .leading, spacing: 8) {
        ForEach(highlights.titles, id: \.self) { title in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "•").accessibilityHidden(true)
            Text(verbatim: title)
          }
        }
      }
      .font(.callout)
      .fixedSize(horizontal: false, vertical: true)
      HStack(alignment: .firstTextBaseline) {
        if let more = highlights.more {
          Text(verbatim: more)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Link("Full Changelog", destination: highlights.releaseURL)
      }
      .font(.callout)
      Divider()
        .padding(.vertical, 4)
      supportText
    }
    .padding(.horizontal, 24)
    .padding(.top, 24)
  }
}

/// Defi's columns as light rising from the bottom of a surface, as on the landing page:
/// preset widths, 8 pt gaps, the focused one brighter. They rise once as they appear.
struct DefiColumnsLight: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var rise: CGFloat = 1
  private let widths: [CGFloat] = [64, 40, 64, 104, 64, 40, 64]

  var body: some View {
    HStack(alignment: .bottom, spacing: 8) {
      ForEach(widths.indices, id: \.self) { index in
        let focused = index == 3
        UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16, style: .continuous)
          .fill(
            LinearGradient(
              colors: [.defiLight.opacity(focused ? 0.9 : 0.5), .defiAccent.opacity(focused ? 0.4 : 0.2), .clear],
              startPoint: .bottom, endPoint: .top)
          )
          .frame(width: widths[index])
      }
    }
    .blur(radius: 12)
    .frame(maxWidth: .infinity)
    .offset(y: rise * 64)
    .opacity(1 - rise)
    .mask(
      LinearGradient(
        stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.6)],
        startPoint: .top, endPoint: .bottom))
    .onAppear {
      if reduceMotion { rise = 0 } else { withAnimation(.easeOut(duration: 0.25)) { rise = 0 } }
    }
    .accessibilityHidden(true)
  }
}

private extension View {
  /// Full-width capsules, in Liquid Glass where the system has it.
  @ViewBuilder func supportPromptStyle(prominent: Bool) -> some View {
    let sized = controlSize(.large)
      .buttonBorderShape(.capsule)
    if #available(macOS 26, *) {
      if prominent { sized.buttonStyle(.glassProminent) } else { sized.buttonStyle(.glass) }
    } else {
      if prominent { sized.buttonStyle(.borderedProminent) } else { sized.buttonStyle(.bordered) }
    }
  }
}
