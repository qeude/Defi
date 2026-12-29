import AppKit

/// The menus SwiftUI gives an app. Without them ⌘C, ⌘V and ⌘W do nothing in Defi's own windows.
@MainActor
enum MainMenu {
  static func install() {
    // SwiftUI holds these titles in the user's language.
    let words = Bundle(path: "/System/Library/Frameworks/SwiftUI.framework")
    func word(_ key: String) -> String {
      (words?.localizedString(forKey: key, value: key, table: "MainMenu") ?? key).replacingOccurrences(of: "%@", with: "Defi")
    }
    let bar = NSMenu()
    func menu(_ title: String) -> NSMenu {
      let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
      let menu = NSMenu(title: title)
      item.submenu = menu
      return menu
    }

    let app = menu("Defi")
    app.addItem(withTitle: word("About %@"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: word("Settings…"), action: #selector(SettingsMenuTarget.open), keyEquivalent: ",").target = SettingsMenuTarget.shared
    app.addItem(.separator())
    let services = NSMenu()
    app.addItem(withTitle: word("Services"), action: nil, keyEquivalent: "").submenu = services
    NSApp.servicesMenu = services
    app.addItem(.separator())
    app.addItem(withTitle: word("Hide %@"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(withTitle: word("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
      .keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: word("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: word("Quit %@"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let edit = menu(word("Edit"))
    edit.addItem(withTitle: word("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: word("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: word("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: word("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: word("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: word("Delete"), action: #selector(NSText.delete(_:)), keyEquivalent: "")
    edit.addItem(withTitle: word("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

    menu(word("View")).addItem(withTitle: word("Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
      .keyEquivalentModifierMask = .function

    let window = menu(word("Window"))
    window.addItem(withTitle: word("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    window.addItem(withTitle: word("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: word("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.addItem(.separator())
    window.addItem(withTitle: word("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    NSApp.windowsMenu = window
    let help = menu(word("Help"))
    help.addItem(withTitle: word("%@ Help"), action: #selector(NSApplication.showHelp(_:)), keyEquivalent: "?")
    NSApp.helpMenu = help
    NSApp.mainMenu = bar
  }
}

@MainActor
private final class SettingsMenuTarget: NSObject {
  static let shared = SettingsMenuTarget()
  @objc func open() { openDefiSettings() }
}
