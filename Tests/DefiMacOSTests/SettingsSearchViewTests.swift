import AppKit
import SwiftUI
import Testing

@testable import DefiMacOS
@testable import DefiUI

@Suite(.serialized)
@MainActor
struct SettingsSearchViewTests {
  // Prebuilding all pages takes most of a test's time, and views to search grow with every page.
  private func hostSettings(prebuildPause: Duration = .seconds(3600)) throws -> (NSWindow, URL) {
    SettingsPageStack.Coordinator.prebuildPauses = (prebuildPause, prebuildPause)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configURL = directory.appendingPathComponent("config.toml")
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 920, height: 680),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: DefiSettingsView(configURL: configURL, managesActivationPolicy: false)
    )
    return (window, directory)
  }

  private func descendants(_ window: NSWindow) -> [NSView] {
    var views: [NSView] = []
    func collect(_ view: NSView) {
      views.append(view)
      view.subviews.forEach(collect)
    }
    window.contentView.map(collect)
    return views
  }

  // real-time: SwiftUI updates the hosted view on the main run loop, which async tests must turn.
  private func turnMainRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

  // Counts turns, not seconds: under load, other MainActor tests can fill any wall-clock deadline
  // before the hosted view gets a single turn.
  private func converge(_ condition: () -> Bool, turns: Int = 200) async -> Bool {
    for _ in 0..<turns where !condition() {
      // real-time: SwiftUI updates the hosted view on the main run loop and MainActor tasks
      try? await Task.sleep(for: .milliseconds(10))
      turnMainRunLoop()
    }
    return condition()
  }

  private func arrowDown(_ window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
      charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
  }

  @Test
  func aShortcutMenuOffersEachSideOnce() async throws {
    var picked = ModifierSide.either
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let content = NSHostingView(rootView: Color.clear.frame(width: 200, height: 100).contentShape(Rectangle())
      .contextMenu {
        ModifierSidePicker(modifier: ("alt", "⌥", "Option"), side: Binding(get: { picked }, set: { picked = $0 }))
      }
      .toggleStyle(SettingsRowToggleStyle()))
    window.contentView = content
    let event = try #require(NSEvent.mouseEvent(
      with: .rightMouseDown, location: NSPoint(x: 100, y: 50), modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    var menu: NSMenu?
    #expect(await converge { menu = content.menu(for: event); return menu?.items.isEmpty == false })
    let sides = try #require(menu?.items.first?.submenu)
    sides.update()
    #expect(sides.items.map(\.title) == ["Left or right ⌥", "Left ⌥", "Right ⌥"])
    sides.performActionForItem(at: 2)
    #expect(await converge { picked == .right })
  }

  private func isVisibleInViewport(_ view: NSView) -> Bool {
    guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty,
      let scroll = view.enclosingScrollView else { return false }
    return !view.convert(view.visibleRect, to: scroll.contentView)
      .intersection(scroll.contentView.bounds).isEmpty
  }

  @Test func cancelAfterKeyboardSelectionRestoresPages() async throws {
    let policy = NSApplication.shared.activationPolicy()
    let (window, directory) = try hostSettings()
    defer {
      window.close()
      try? FileManager.default.removeItem(at: directory)
    }
    let sidebarRowCount = SettingsPage.allCases.count + SettingsPage.sidebarGroups.filter { $0.title != nil }.count
    func rows() -> Int? {
      window.contentView?.layoutSubtreeIfNeeded()
      return descendants(window).compactMap { $0 as? NSTableView }.first?.numberOfRows
    }
    func shortcutFilter() -> String? {
      window.contentView?.layoutSubtreeIfNeeded()
      return descendants(window).compactMap { $0 as? NSTextField }
        .first { $0.placeholderString == "Search shortcuts" }?.stringValue
    }
    #expect(await converge { descendants(window).contains { $0 is NSSearchField } })
    let search = try #require(descendants(window).compactMap { $0 as? NSSearchField }.first)
    #expect(window.makeFirstResponder(search))
    let editor = try #require(search.currentEditor() as? NSTextView)
    editor.insertText("column first", replacementRange: NSRange(location: 0, length: 0))
    search.stringValue = "column first"
    search.sendAction(search.action, to: search.target)
    #expect(await converge { rows() == 2 },
      "Sidebar must list the matching settings, got \(String(describing: rows())) for \(search.stringValue)")
    window.sendEvent(try arrowDown(window))
    #expect(await converge { shortcutFilter() == "focus-column first" }, "Down must select and reveal the actual shortcut action")
    #expect(search.currentEditor() == nil, "Down must transfer focus into the results")
    window.sendEvent(try arrowDown(window))
    #expect(await converge { shortcutFilter() == "move-column first" }, "Further arrows must navigate the native result list")
    #expect(await converge {
      descendants(window).compactMap { $0 as? ShortcutRecorderButton }.contains {
        $0.accessibilityLabel() == "Record shortcut for move-column first" && isVisibleInViewport($0)
      }
    }, "The selected shortcut's recorder must be visible inside the detail viewport")
    let cancel = try #require((search.cell as? NSSearchFieldCell)?.cancelButtonCell)
    cancel.performClick(search)
    #expect(search.stringValue == "")
    #expect(await converge { rows() == sidebarRowCount }, "Native cancel must restore the settings pages after keyboard selection")
    #expect((shortcutFilter() ?? "") == "", "Native cancel must remove the exact shortcut filter")
    #expect(window.makeFirstResponder(search))
    let focusedEditor = try #require(search.currentEditor() as? NSTextView)
    focusedEditor.insertText("border width", replacementRange: NSRange(location: 0, length: 0))
    search.stringValue = "border width"
    search.sendAction(search.action, to: search.target)
    #expect(await converge { rows() == 1 })
    #expect(search.currentEditor() === focusedEditor, "Typing must retain search focus")
    cancel.performClick(search)
    #expect(await converge { rows() == sidebarRowCount }, "Cancel must also restore pages while search remains focused")
    #expect(NSApplication.shared.activationPolicy() == policy)
  }

  @Test func closingTheWindowFreesTheHiddenPages() async throws {
    let delay = SettingsPageStack.Coordinator.releaseDelay
    SettingsPageStack.Coordinator.releaseDelay = .zero
    let (window, directory) = try hostSettings(prebuildPause: .zero)
    defer {
      SettingsPageStack.Coordinator.releaseDelay = delay
      window.close()
      try? FileManager.default.removeItem(at: directory)
    }
    func pages() -> [NSHostingView<AnyView>] { descendants(window).compactMap { $0 as? NSHostingView<AnyView> } }
    #expect(await converge { pages().count == SettingsPage.allCases.count }, "The idle window prebuilds every page")
    let shown = try #require(pages().first { !$0.isHidden })
    window.close()
    #expect(await converge { pages().count == 1 }, "Only the shown page may outlive the window, got \(pages().count)")
    #expect(pages().first === shown)
    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(await converge { pages().count == SettingsPage.allCases.count }, "A reopened window prebuilds its pages again")
  }

  @Test func typingInTheShortcutSearchKeepsFocus() async throws {
    let (window, directory) = try hostSettings()
    defer {
      window.close()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = await converge { descendants(window).contains { $0 is NSTableView } }
    let sidebar = try #require(descendants(window).compactMap { $0 as? NSTableView }.first)
    let keyboard = try #require(SettingsPage.sidebarRowIndex(of: .keyboard))
    sidebar.selectRowIndexes([keyboard], byExtendingSelection: false)
    func field() -> NSTextField? {
      descendants(window).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "Search shortcuts" }
    }
    #expect(await converge { field() != nil })
    let search = try #require(field())
    #expect(search.controlSize == .large)
    #expect(window.makeFirstResponder(search))
    for (offset, character) in "cen".enumerated() {
      let editor = try #require(search.currentEditor() as? NSTextView, "Focus left the field before character \(offset + 1)")
      editor.insertText(String(character), replacementRange: NSRange(location: offset, length: 0))
      _ = await converge({ false }, turns: 3)
    }
    #expect(search.stringValue == "cen")
    #expect(search.currentEditor() != nil, "The results appearing must not take focus from the search field")
  }

  @Test func keyboardShortcutsResultScrollsTheShortcutListBackToItsSection() async throws {
    let (window, directory) = try hostSettings()
    defer {
      window.close()
      try? FileManager.default.removeItem(at: directory)
    }
    func rows() -> Int? { descendants(window).compactMap { $0 as? NSTableView }.first?.numberOfRows }
    // The full shortcut list is the tallest visible scroll view on the Keyboard page.
    func list() -> NSScrollView? {
      descendants(window).compactMap { $0 as? NSScrollView }
        .filter { !$0.isHiddenOrHasHiddenAncestor && !($0.documentView is NSTableView) }
        .max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }
    #expect(await converge { descendants(window).contains { $0 is NSTableView } })
    let sidebar = try #require(descendants(window).compactMap { $0 as? NSTableView }.first)
    sidebar.selectRowIndexes([try #require(SettingsPage.sidebarRowIndex(of: .keyboard))], byExtendingSelection: false)
    #expect(await converge { (list()?.documentView?.frame.height ?? 0) > 3000 })
    let scroll = try #require(list())
    let document = try #require(scroll.documentView)
    document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.maxY : 0))
    scroll.reflectScrolledClipView(scroll.contentView)
    #expect(await converge { scroll.contentView.bounds.minY > 2000 }, "The list must start scrolled far past its first sections")
    let pages = sidebar.numberOfRows
    let search = try #require(descendants(window).compactMap { $0 as? NSSearchField }
      .first { $0.placeholderString == "Search settings" })
    #expect(window.makeFirstResponder(search))
    try #require(search.currentEditor() as? NSTextView).insertText("Keyboard shortcuts", replacementRange: NSRange(location: 0, length: 0))
    #expect(await converge { (rows() ?? 0) > 0 && rows() != pages })
    window.sendEvent(try arrowDown(window))
    #expect(await converge { scroll.contentView.bounds.minY < 600 },
      "Choosing Keyboard shortcuts must scroll the full list back to that section")
  }
}
