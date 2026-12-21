import AppKit
import Foundation
import SwiftUI

/// Asks for a sponsorship or a star after Defi updates to a new major version.
@MainActor
public enum SupportPrompt {
  public static let afterUpdatesKey = "askForSupportAfterUpdates"
  static let lastVersionKey = "lastLaunchedVersion"
  private static var panel: NSPanel?

  /// Never on the first launch, a minor or patch update, or a downgrade.
  /// Pre-1.0, bumping the second component (0.13 -> 0.14) counts as major.
  nonisolated static func isMajorUpdate(from previous: String?, to current: String) -> Bool {
    guard let previous else { return false }
    func series(_ version: String) -> String {
      let parts = version.split(separator: ".")
      guard let major = parts.first else { return version }
      if major == "0", parts.count >= 2 { return "0.\(parts[1])" }
      return String(major)
    }
    return isNewerVersion(series(current), than: series(previous))
  }

  /// Release builds only, so tests and development builds never show it.
  public static func showAfterUpdate() {
    guard AppUpdater.shared.isEligible,
      let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    else { return }
    let defaults = UserDefaults.standard
    let previous = defaults.string(forKey: lastVersionKey)
    defaults.set(current, forKey: lastVersionKey)
    guard isMajorUpdate(from: previous, to: current),
      defaults.object(forKey: afterUpdatesKey) as? Bool ?? true
    else { return }
    Task {
      async let highlights = ReleaseHighlights.fetch(version: current)
      // After the restored workspaces have settled.
      try? await Task.sleep(for: .seconds(5))
      show(await highlights)
    }
  }

  /// Also opened from the menu bar, so supporting Defi never depends on an update.
  public static func show() { show(nil) }

  static func show(_ highlights: ReleaseHighlights?) {
    guard panel == nil else { return }
    // Room for the header, the support text, and the buttons around the list.
    let maxHeight = max(160, (NSScreen.main?.visibleFrame.height ?? 800) - 440)
    panel = presentFloatingPanel(
      title: "Support Defi", glass: true,
      content: SupportPromptContent(highlights: highlights, highlightsMaxHeight: maxHeight))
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

/// The bullets a release page opens with, as script/release_notes.sh writes them.
struct ReleaseHighlights: Equatable, Sendable {
  let version: String
  let bullets: [AttributedString]
  /// Such as "Plus 3 more bug fixes."
  let more: String?

  /// Nil for a page without highlights, such as one published before they existed.
  init?(version: String, body: String) {
    var bullets: [AttributedString] = []
    var more: String?
    for line in body.split(whereSeparator: \.isNewline) {
      if line.hasPrefix("### Plus ") {
        more = String(line.dropFirst(4))
        continue
      }
      if line.hasPrefix("#") || line.hasPrefix("<details>") { break }
      guard line.hasPrefix("- ") else { continue }
      let text = String(line.dropFirst(2).replacing(/\s*<!--.*?-->/, with: ""))
      bullets.append(
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
          ?? AttributedString(text))
    }
    guard !bullets.isEmpty else { return nil }
    self.version = version
    self.bullets = bullets
    self.more = more
  }

  var releaseURL: URL { URL(string: "https://github.com/qeude/Defi/releases/tag/v\(version)")! }

  /// Nil when GitHub is slow or unreachable: the panel then only asks for support.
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
  /// Keeps the panel on screen: a longer list scrolls.
  var highlightsMaxHeight: CGFloat = .infinity
  /// The edges with bullets beyond them, which fade out.
  @State private var fadedEdges: Edge.Set = []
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
    .frame(width: highlights == nil ? 344 : 420)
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
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(highlights.bullets.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(verbatim: "•").accessibilityHidden(true)
              Text(highlights.bullets[index])
            }
          }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      // A fade instead of a scroller says more bullets lie beyond an edge.
      .scrollIndicators(.never)
      .onScrollGeometryChange(for: Edge.Set.self) { geometry in
        var edges: Edge.Set = []
        if geometry.contentOffset.y > 1 { edges.insert(.top) }
        if geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height > 1 {
          edges.insert(.bottom)
        }
        return edges
      } action: { _, edges in
        withAnimation(.easeOut(duration: 0.2)) { fadedEdges = edges }
      }
      .mask {
        VStack(spacing: 0) {
          EdgeFade(edge: .top, isActive: fadedEdges.contains(.top))
          Rectangle()
          EdgeFade(edge: .bottom, isActive: fadedEdges.contains(.bottom))
        }
      }
      .frame(maxHeight: highlightsMaxHeight)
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

/// A mask that fades content out toward `edge`, along the smoothstep curve of Defi's panel surface.
private struct EdgeFade: View {
  let edge: VerticalEdge
  let isActive: Bool

  var body: some View {
    ZStack {
      LinearGradient(
        stops: (0...8).map { step in
          let t = Double(step) / 8
          return .init(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: t)
        },
        startPoint: edge == .top ? .bottom : .top, endPoint: edge == .top ? .top : .bottom)
      // Covers the gradient while nothing lies beyond the edge; its opacity animates.
      Rectangle().opacity(isActive ? 0 : 1)
    }
    .frame(height: 36)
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
