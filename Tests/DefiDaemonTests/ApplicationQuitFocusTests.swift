import DefiMacOS
import DefiModel
import Foundation
import Testing

@testable import DefiDaemon

/// Quitting an app keeps the workspace. Apps are real child processes, so an exit is the kernel's.
struct ApplicationQuitFocusTests {
  enum Order: CaseIterable { case activationFirst, together, removalFirst }
  enum Kind: CaseIterable { case tiled, floating, fullscreen }
  /// What the last press before macOS picked the next app was.
  enum Press: CaseIterable { case commandQ, menu, none, typingAfterQuit }

  final class App {
    let processID: pid_t
    private var exited = false
    init() throws {
      var pid: pid_t = 0
      var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
      defer { arguments.forEach { free($0) } }
      try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, &arguments, nil) == 0)
      processID = pid
    }
    func exit() {
      guard !exited else { return }
      exited = true
      kill(processID, SIGKILL)
      waitpid(processID, nil, 0)
    }
    deinit { exit() }
  }

  @NavigationActor
  struct Scene {
    let desktop: SimulatedDesktop
    let app: App, next: App, neighborApp: App
    var closing: Set<WindowID>
    let neighbor: WindowID?, other: WindowID
    var tracker: UserInputTracker { desktop.daemon.platform.userInputTracker }

    init(_ desktop: SimulatedDesktop, windowCount: Int = 1, kind: Kind = .tiled, leavesNeighbor: Bool = true) throws {
      self.desktop = desktop
      app = try App(); next = try App(); neighborApp = try App()
      try desktop.run("workspace b")
      other = desktop.openWindow(processID: next.processID)
      try desktop.run("workspace a")
      neighbor = leavesNeighbor ? desktop.openWindow(processID: neighborApp.processID) : nil
      closing = []
      for _ in 0..<windowCount { closing.insert(desktop.openWindow(processID: app.processID)) }
      if kind == .floating { try desktop.run("toggle-floating") }
      let selected = try #require(desktop.focusedWindowID)
      if kind == .fullscreen {
        desktop.nativeFullscreenWindowIDs = closing
        desktop.sync()
        try desktop.run("focus-window-id \(selected.rawValue)")
      }
      tracker.activeProcessID = app.processID
      desktop.syncNative(focused: selected, focusEvent: false)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == selected)
    }

    func press(_ press: Press) {
      let now = ProcessInfo.processInfo.systemUptime
      switch press {
      case .commandQ, .typingAfterQuit: tracker.record(timestamp: now, closeIntent: true, press: true)
      case .menu: tracker.record(timestamp: now, focusIntent: .mouse(windowID: WindowID(rawValue: 9_999)), press: true)
      case .none: break
      }
    }

    func activateNext() {
      tracker.activeProcessID = next.processID
      tracker.recordApplicationActivation(processID: next.processID)
    }

    func quit(_ order: Order, press: Press) {
      self.press(press)
      app.exit()
      let typed = press == .typingAfterQuit
      if order == .removalFirst {
        desktop.syncNative(focused: nil, removing: closing, inputAfterRemoval: press == .menu)
      }
      activateNext()
      if typed { tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, typing: true, press: true) }
      if order == .activationFirst { desktop.syncNative(focused: other) }
      if order != .removalFirst {
        desktop.syncNative(focused: other, removing: closing, inputAfterRemoval: press == .menu || typed)
      } else {
        desktop.syncNative(focused: other)
      }
      // The app macOS activated reports its focused window again.
      if desktop.focusedWindowID == other, !typed { desktop.syncNative(focused: other) }
    }
  }

  @NavigationActor
  private func withDesktop(_ body: @NavigationActor (SimulatedDesktop) throws -> Void) async throws {
    let desktop = try await SimulatedDesktop.make(config: "[workspaces]\nnames = [\"a\", \"b\", \"c\"]\n")
    defer { desktop.cleanup() }
    try body(desktop)
  }

  @Test(arguments: Order.allCases, Press.allCases) @NavigationActor
  func `Quitting stays on the workspace and focuses the neighbor`(order: Order, press: Press) async throws {
    for kind in Kind.allCases {
      try await withDesktop { desktop in
        let scene = try Scene(desktop, kind: kind)
        scene.quit(order, press: press)
        #expect(desktop.activeWorkspaceID() == "a", "\(kind)")
        #expect(desktop.selectedWindowID() == scene.neighbor, "\(kind)")
        #expect(desktop.focusRequests.last?.windowID == scene.neighbor, "\(kind)")
      }
    }
  }

  /// macOS hides the desktop's windows until its Space has slid back over the fullscreen one.
  @Test @NavigationActor
  func `Quitting in fullscreen leaves the other windows on their workspaces`() async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop, kind: .fullscreen)
      scene.press(.commandQ)
      scene.app.exit()
      scene.activateNext()
      desktop.syncNative(focused: scene.other, removing: scene.closing, desktopHidden: true)
      desktop.syncNative(focused: scene.other, desktopHidden: true)
      desktop.syncNative(focused: scene.other)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == scene.neighbor)
      #expect(desktop.columns(of: "b") == [[scene.other]])
    }
  }

  @Test(arguments: Order.allCases, Press.allCases) @NavigationActor
  func `Quitting the only app of a workspace leaves it active and empty`(order: Order, press: Press) async throws {
    for windowCount in [1, 3] {
      try await withDesktop { desktop in
        let scene = try Scene(desktop, windowCount: windowCount, leavesNeighbor: false)
        scene.quit(order, press: press)
        #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == nil, "\(windowCount) windows")
      }
    }
  }

  @Test @NavigationActor
  func `The same activation without a quit switches`() async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop)
      scene.press(.menu)
      scene.activateNext()
      desktop.syncNative(focused: scene.other)
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == scene.other)
    }
  }

  enum Switch: CaseIterable { case commandTab, dock, window }

  @Test(arguments: Switch.allCases, [false, true]) @NavigationActor
  func `Switching apps on purpose around a quit switches at once`(gesture: Switch, quitsAfter: Bool) async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop)
      if !quitsAfter { scene.press(.commandQ) }
      let intent: UserInputTracker.FocusIntentSource = switch gesture {
      case .commandTab: .keyboard
      case .dock: .mouse(windowID: WindowID(rawValue: 9_998))
      case .window: .mouse(windowID: scene.other)
      }
      scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, focusIntent: intent, press: true)
      if !quitsAfter { scene.app.exit() }
      scene.activateNext()
      desktop.syncNative(focused: scene.other, pressedDock: gesture == .dock)
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == scene.other)
      if quitsAfter { scene.app.exit() }
      desktop.syncNative(focused: scene.other, removing: scene.closing)
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == scene.other)
    }
  }

  /// The snapshot that shows the app macOS picked is applied after the user has asked for a third one.
  @Test(arguments: [Switch.commandTab, .dock], [false, true]) @NavigationActor
  func `Switching to a third app while the quit is applied still switches`(
    gesture: Switch, activatesInTime: Bool
  ) async throws {
    for order in Order.allCases {
      try await withDesktop { desktop in
        let third = try App()
        try desktop.run("workspace c")
        let wanted = desktop.openWindow(processID: third.processID)
        let scene = try Scene(desktop)
        let activate = {
          scene.tracker.activeProcessID = third.processID
          scene.tracker.recordApplicationActivation(processID: third.processID)
        }
        scene.press(.commandQ)
        scene.app.exit()
        if order == .removalFirst { desktop.syncNative(focused: nil, removing: scene.closing) }
        scene.activateNext()
        if order == .activationFirst { desktop.syncNative(focused: scene.other) }
        desktop.syncNative(focused: scene.other, removing: order == .removalFirst ? [] : scene.closing) {
          scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime,
            focusIntent: gesture == .dock ? .mouse(windowID: WindowID(rawValue: 9_998)) : .keyboard, press: true)
          if activatesInTime { activate() }
        }
        #expect(desktop.activeWorkspaceID() == "a", "\(order)")
        if !activatesInTime { activate() }
        desktop.syncNative(focused: wanted, pressedDock: gesture == .dock)
        #expect(desktop.activeWorkspaceID() == "c" && desktop.selectedWindowID() == wanted, "\(order)")
      }
    }
  }

  /// The app macOS activates after the quit has only a minimized window.
  @Test @NavigationActor
  func `A minimized window restored after a quit returns to its workspace and focus follows`() async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop)
      desktop.hiddenWindowIDs = [scene.other]
      desktop.syncNative(focused: desktop.focusedWindowID, focusEvent: false)
      #expect(desktop.columns(of: "b").isEmpty)
      scene.press(.commandQ)
      scene.app.exit()
      scene.activateNext()
      desktop.syncNative(focused: nil, removing: scene.closing)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == scene.neighbor)
      scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime,
        focusIntent: .mouse(windowID: WindowID(rawValue: 9_998)), press: true)
      desktop.hiddenWindowIDs = []
      desktop.syncNative(focused: scene.other, pressedDock: true)
      #expect(desktop.columns(of: "b") == [[scene.other]])
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == scene.other)
    }
  }

  @Test(arguments: Switch.allCases, [false, true]) @NavigationActor
  func `Typing right after a switch around a quit keeps the switch`(
    gesture: Switch, macOSPicksAnotherFirst: Bool
  ) async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop)
      scene.press(.commandQ)
      scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime,
        focusIntent: gesture == .commandTab ? .keyboard
          : .mouse(windowID: gesture == .window ? scene.other : WindowID(rawValue: 9_998)), press: true)
      scene.app.exit()
      if macOSPicksAnotherFirst { scene.tracker.activeProcessID = scene.neighborApp.processID }
      scene.activateNext()
      scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, typing: true, press: true)
      desktop.syncNative(focused: scene.other, removing: scene.closing, pressedDock: gesture == .dock)
      #expect(desktop.activeWorkspaceID() == "b" && desktop.selectedWindowID() == scene.other)
    }
  }

  /// As `exit` typed in a terminal reached with Command-Tab.
  @Test @NavigationActor
  func `The switch that led to the quitting app is no request to leave it`() async throws {
    for order in Order.allCases {
      try await withDesktop { desktop in
        let scene = try Scene(desktop)
        scene.tracker.activeProcessID = scene.next.processID
        scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, focusIntent: .keyboard, press: true)
        scene.tracker.activeProcessID = scene.app.processID
        scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, typing: true, press: true)
        scene.quit(order, press: .none)
        #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == scene.neighbor, "\(order)")
      }
    }
  }

  @Test(arguments: Order.allCases) @NavigationActor
  func `Typing while the quit is applied still focuses the neighbor`(order: Order) async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop)
      let type = { scene.tracker.record(timestamp: ProcessInfo.processInfo.systemUptime, typing: true, press: true) }
      scene.press(.commandQ)
      scene.app.exit()
      if order == .removalFirst { desktop.syncNative(focused: nil, removing: scene.closing) }
      scene.activateNext()
      if order == .activationFirst { desktop.syncNative(focused: scene.other, beforeApplying: type) }
      desktop.syncNative(focused: scene.other, removing: order == .removalFirst ? [] : scene.closing, beforeApplying: type)
      #expect(desktop.activeWorkspaceID() == "a")
      #expect(desktop.focusRequests.last?.windowID == scene.neighbor)
      #expect(desktop.focusedWindowID == scene.neighbor)
    }
  }

  @Test @NavigationActor
  func `Closing the last window of an app that keeps running stays on the empty workspace`() async throws {
    try await withDesktop { desktop in
      let scene = try Scene(desktop, leavesNeighbor: false)
      scene.press(.commandQ)
      desktop.syncNative(focused: nil, removing: scene.closing)
      scene.activateNext()
      desktop.syncNative(focused: scene.other)
      desktop.syncNative(focused: scene.other, focusEvent: false)
      #expect(desktop.activeWorkspaceID() == "a" && desktop.selectedWindowID() == nil)
    }
  }
}
