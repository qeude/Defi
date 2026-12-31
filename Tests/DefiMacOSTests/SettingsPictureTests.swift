import AppKit
import SwiftUI
import Testing

@testable import DefiUI

/// Draws a Settings page into a PNG without a window on screen, for `script/dev.sh settings-picture`.
@MainActor
struct SettingsPictureTests {
  nonisolated static let environment = ProcessInfo.processInfo.environment

  // real-time: async tests must turn the main run loop for hosted views to draw.
  private func turnMainRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

  @Test(.enabled(if: environment["DEFI_SETTINGS_PICTURE"] != nil))
  func picture() async throws {
    let output = try #require(Self.environment["DEFI_SETTINGS_PICTURE"])
    let name = Self.environment["DEFI_SETTINGS_PAGE"] ?? "general"
    let page = try #require(SettingsPage.allCases.first { "\($0)" == name },
      "No page \(name); pages: \(SettingsPage.allCases.map { "\($0)" }.joined(separator: " "))")
    let height = Double(Self.environment["DEFI_SETTINGS_HEIGHT"] ?? "") ?? 900
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = directory.appendingPathComponent("config.toml")
    if let source = Self.environment["DEFI_SETTINGS_CONFIG"] {
      try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: config)
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: height),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: Self.environment["DEFI_SETTINGS_DARK"] == nil ? .aqua : .darkAqua)
    window.contentView = NSHostingView(rootView: DefiSettingsView(configURL: config, managesActivationPolicy: false))
    defer { window.close() }
    let content = try #require(window.contentView)
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    // real-time: SwiftUI lays the hosted page out on the main run loop
    func settle(_ turns: Int) async {
      for _ in 0..<turns {
        try? await Task.sleep(for: .milliseconds(10))
        turnMainRunLoop()
      }
    }
    await settle(20)
    let sidebar = try #require(views(content).compactMap { $0 as? NSTableView }.first)
    let row = try #require(SettingsPage.sidebarRowIndex(of: page))
    sidebar.selectRowIndexes([row], byExtendingSelection: false)
    await settle(60)
    if let query = Self.environment["DEFI_SETTINGS_SEARCH"] {
      let search = try #require(views(content).compactMap { $0 as? NSSearchField }.first { $0.placeholderString == "Search settings" })
      search.stringValue = query
      search.sendAction(search.action, to: search.target)
      await settle(20)
      _ = window.makeFirstResponder(search)
      window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{f701}", charactersIgnoringModifiers: "\u{f701}",
        isARepeat: false, keyCode: 125)))
      await settle(100)
    }
    content.layoutSubtreeIfNeeded()
    let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
    content.cacheDisplay(in: content.bounds, to: bitmap)
    // The window's glass draws nothing off screen: put its plain color behind the page.
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    window.appearance?.performAsCurrentDrawingAppearance {
      NSColor.windowBackgroundColor.setFill()
      NSRect(origin: .zero, size: content.bounds.size).fill(using: .destinationOver)
    }
    NSGraphicsContext.restoreGraphicsState()
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output))
  }
}
