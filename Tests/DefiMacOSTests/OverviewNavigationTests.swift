import AppKit
import DefiConfig
import DefiCore
import DefiModel
import Testing

@testable import DefiMacOS
@testable import DefiUI

@MainActor
struct OverviewNavigationTests {
  // No display has these IDs: opened on a real one, the Overview would show on the developer's desktop.
  private let testMonitor = MonitorID(rawValue: .max)
  private static let leftMonitor = MonitorID(rawValue: .max - 1), rightMonitor = MonitorID(rawValue: .max)

  private func makeWindow(
    _ id: WindowID, appID: String = "test", title: String = "Window", processID: Int32? = nil
  ) -> Window {
    Window(id: id, appID: appID, title: title, frame: Rect(x: 0, y: 0, width: 100, height: 100), processID: processID)
  }

  private func makeController(
    focusWindow: @escaping OverviewController.WindowHandler = { _, _, _, _ in },
    drop: @escaping OverviewController.DropHandler = { _, _, _, _, _ in },
    activateMonitor: @escaping OverviewController.MonitorHandler = { _ in },
    waitsForNativeSelectionCommit: Bool = false,
    scheduleAfter: (@MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void)? = nil,
    layoutCommand: (@MainActor @Sendable (Command, WindowID, String, MonitorID, WorkspaceID, UInt64) -> Void)? = nil
  ) -> OverviewController {
    OverviewController(
      focusWindow: focusWindow, focusWorkspace: { _, _ in }, drop: drop, activateMonitor: activateMonitor,
      openStateChanged: { _ in }, waitsForNativeSelectionCommit: waitsForNativeSelectionCommit,
      scheduleAfter: scheduleAfter ?? { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
      },
      notificationCenter: NotificationCenter(),
      layoutCommand: layoutCommand ?? { _, _, _, _, _, _ in }, commitScrollOffsets: { _ in }
    )
  }

  private func openSingleMonitor(
    _ controller: OverviewController, workspaces: [Workspace], activeIndex: Int = 0,
    windows: [Window], previews: Bool = false
  ) {
    controller.open(snapshot: OverviewSnapshot(
      monitors: [Monitor(id: testMonitor, workspaces: workspaces, activeWorkspace: workspaces[activeIndex].id)],
      monitorFrames: [:], windows: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    ), layout: LayoutSettings(), windowPreviewsEnabled: previews)
  }

  @Test(arguments: [false, true])
  func cancellationNeverCommitsDeferredSelection(pendingSelection: Bool) {
    let ids = [WindowID(rawValue: 1), WindowID(rawValue: 2)]
    let workspace = Workspace(id: WorkspaceID(rawValue: "test"), columns: ids.map { Column(window: $0, width: .fraction(0.5)) })
    var focuses: [WindowID] = [], drops = 0, edits = 0
    let controller = makeController(
      focusWindow: { id, _, _, _ in focuses.append(id) },
      drop: { _, _, _, _, _ in drops += 1 },
      waitsForNativeSelectionCommit: true,
      layoutCommand: { _, _, _, _, _, _ in edits += 1 }
    )
    openSingleMonitor(controller, workspaces: [workspace], windows: ids.map { makeWindow($0) }, previews: true)
    controller.handleKey(.right)
    #expect(focuses.isEmpty)
    if pendingSelection {
      controller.handleKey(.select)
      #expect(focuses == [ids[1]])
      controller.handleKey(.moveDown)
      #expect(!controller.applyLayoutCommand(.maximizeColumn))
      #expect(drops == 0 && edits == 0)
    }
    controller.handleKey(.cancel)
    #expect(!controller.isOpen && focuses == (pendingSelection ? [ids[1]] : []))
    controller.selectionCommitCompleted()
    #expect(!controller.isOpen)
  }

  @Test
  func `A selected floating card takes width commands and refuses the other column edits`() {
    var floating = makeWindow(WindowID(rawValue: 1))
    floating.floating = true
    let workspace = Workspace(
      id: WorkspaceID(rawValue: "test"), columns: [], floatingWindows: [floating.id], focusedLayer: .floating)
    var edits: [Command] = []
    let controller = makeController(layoutCommand: { command, _, _, _, _, _ in edits.append(command) })
    openSingleMonitor(controller, workspaces: [workspace], windows: [floating])
    #expect(controller.applyLayoutCommand(.cycleWidth(.next)))
    #expect(!controller.applyLayoutCommand(.maximizeColumn))
    #expect(edits == [.cycleWidth(.next)])
    controller.handleKey(.cancel)
  }

  /// Window 1 has focus; the pointer rests on `hovered` while four fingers swipe down.
  @Test(arguments: [
    (enabled: true, hovered: 2, commit: true, focuses: [2]),
    (enabled: false, hovered: 2, commit: true, focuses: []),
    (enabled: true, hovered: 1, commit: true, focuses: []),
    (enabled: true, hovered: nil, commit: true, focuses: []),
    (enabled: true, hovered: 2, commit: false, focuses: []),
  ] as [(enabled: Bool, hovered: UInt64?, commit: Bool, focuses: [UInt64])])
  func closingSwipeFocusesTheWindowUnderThePointer(
    _ swipe: (enabled: Bool, hovered: UInt64?, commit: Bool, focuses: [UInt64])
  ) {
    let monitor = MonitorID(rawValue: .max)
    let ids = [WindowID(rawValue: 1), WindowID(rawValue: 2)]
    let workspace = Workspace(id: WorkspaceID(rawValue: "test"), columns:
      ids.map { Column(window: $0, width: .fraction(0.5)) })
    var focuses: [WindowID] = []
    let controller = OverviewController(focusWindow: { id, _, _, _ in focuses.append(id) },
      focusWorkspace: { _, _ in }, drop: { _, _, _, _, _ in }, activateMonitor: { _ in },
      openStateChanged: { _ in }, waitsForNativeSelectionCommit: true,
      notificationCenter: NotificationCenter(), commitScrollOffsets: { _ in })
    controller.open(snapshot: OverviewSnapshot(monitors: [Monitor(id: monitor,
      workspaces: [workspace], activeWorkspace: workspace.id)], monitorFrames: [:],
      windows: Dictionary(uniqueKeysWithValues: ids.map { id in
        (id, Window(id: id, appID: "test", title: "Window", frame: Rect(x: 0, y: 0, width: 100, height: 100)))
      })), layout: LayoutSettings())
    defer { controller.close() }
    controller.swipeFocusesHoveredWindow = swipe.enabled
    if let hovered = swipe.hovered {
      controller.hover(.window(windowID: WindowID(rawValue: hovered), monitorID: monitor, workspaceID: workspace.id))
    }
    controller.handleSwipe(.began(opening: false))
    controller.handleSwipe(.changed(progress: 0.6))
    controller.handleSwipe(.ended(commit: swipe.commit))
    #expect(focuses == swipe.focuses.map(WindowID.init(rawValue:)))
    #expect(controller.isOpen == (!swipe.commit || !swipe.focuses.isEmpty),
      "A chosen window keeps the Overview open until its focus commits")
  }

  @Test(arguments: [(swipeFocusesHovered: true, chosen: 2), (swipeFocusesHovered: false, chosen: 0)])
  func pointerSelectsACardOnlyWhenTheSwipeFocusesIt(_ option: (swipeFocusesHovered: Bool, chosen: Int)) {
    let (controller, ids, focused) = filterFixture()
    defer { controller.close() }
    controller.swipeFocusesHoveredWindow = option.swipeFocusesHovered
    controller.hover(.window(windowID: ids[2], monitorID: MonitorID(rawValue: .max), workspaceID: WorkspaceID(rawValue: "b")))
    #expect(focused().isEmpty, "Pointing only moves the selection")
    controller.handleKey(.select)
    #expect(focused() == [ids[option.chosen]])
  }

  @Test func theHandShowsOverACard() throws {
    let controller = makeController()
    let view = OverviewView(monitorID: testMonitor, delegate: controller)
    view.showsSearchBar = false
    func show(cardAt x: Double) {
      let card = OverviewWindowProjection(windowID: WindowID(rawValue: 1), frame: Rect(x: x, y: 100, width: 200, height: 150),
        layer: .tiled(columnIndex: 0, windowIndex: 0), isNativeFullscreen: false, canDrag: true)
      let row = OverviewWorkspaceProjection(workspaceID: WorkspaceID(rawValue: "a"),
        frame: Rect(x: x, y: 100, width: 300, height: 150), windows: [card])
      view.update(snapshot: OverviewSnapshot(monitors: [], monitorFrames: [:], windows: [:]),
        projection: OverviewProjection(monitorID: testMonitor, workspaces: [row]), selection: nil, drag: nil,
        borderStyle: WindowBorderStyle(config: BordersConfig()), windowCornerRadius: 12, previews: [:], previewOpacities: [:])
    }
    show(cardAt: 0)
    for (point, hand) in [(NSPoint(x: 50, y: 150), true), (NSPoint(x: 250, y: 150), false), (NSPoint(x: 50, y: 50), false)] {
      view.pointer = point
      #expect(view.showsHand == hand, "\(point)")
    }
    view.pointer = NSPoint(x: 50, y: 150)
    show(cardAt: 400)
    #expect(!view.showsHand, "The card scrolled away under a still pointer")
    show(cardAt: 0)
    #expect(view.showsHand)
    view.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
    func press(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let drop = NSPoint(x: 250, y: 150)
    try view.mouseDown(with: press(.leftMouseDown, at: NSPoint(x: 50, y: 150)))
    try view.mouseDragged(with: press(.leftMouseDragged, at: drop))
    try view.mouseUp(with: press(.leftMouseUp, at: drop))
    #expect(!view.showsHand, "A card was dropped beside the cards")
    view.pointer = NSPoint(x: 50, y: 150)
    view.pointer = nil
    #expect(!view.showsHand, "The pointer left, or the Overview closed")
  }

  private func filterFixture() -> (OverviewController, [WindowID], () -> [WindowID]) {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let titles = ["Inbox", "Docs", "News"], apps = ["com.apple.mail", "com.apple.Safari", "com.apple.Safari"]
    let a = Workspace(id: WorkspaceID(rawValue: "a"), columns: [Column(window: ids[0], width: .fraction(0.5))])
    let b = Workspace(id: WorkspaceID(rawValue: "b"), columns: [
      Column(window: ids[1], width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))])
    let focused = Box<[WindowID]>([])
    let controller = makeController(focusWindow: { id, _, _, _ in focused.value.append(id) })
    openSingleMonitor(controller, workspaces: [a, b], windows: ids.indices.map { makeWindow(ids[$0], appID: apps[$0], title: titles[$0]) })
    return (controller, ids, { focused.value })
  }

  private func type(_ text: String, into controller: OverviewController) {
    for character in text { controller.handleKey(.filter(.text(String(character)))) }
  }

  @Test func filterSelectsTheFirstMatchAndTabCyclesMatches() {
    let (controller, ids, focused) = filterFixture()
    defer { controller.close() }
    type(" saf", into: controller)
    #expect(controller.filterQuery == "saf", "A leading space separates nothing")
    controller.handleKey(.filter(.next))
    controller.handleKey(.filter(.next))
    controller.handleKey(.filter(.previous))
    #expect(focused().isEmpty, "Filtering only moves the selection")
    controller.handleKey(.select)
    #expect(focused() == [ids[2]])
  }

  @Test func filterKeepsAStillMatchingSelectionAndEveryWordMustMatch() {
    let (controller, ids, focused) = filterFixture()
    defer { controller.close() }
    type("safari", into: controller)
    controller.handleKey(.filter(.next))
    type(" n", into: controller)
    controller.handleKey(.filter(.deleteBackward))
    #expect(controller.filterQuery == "safari ")
    type("docs", into: controller)
    controller.handleKey(.filter(.deleteWord))
    #expect(controller.filterQuery == "safari ")
    controller.handleKey(.select)
    #expect(focused() == [ids[1]], "\"safari docs\" moved the selection to its only match")
  }

  @Test func escapeClearsTheFilterThenClosesWithoutChoosing() {
    let (controller, _, focused) = filterFixture()
    type("nothing matches", into: controller)
    controller.handleKey(.escape)
    #expect(controller.filterQuery.isEmpty && controller.isOpen)
    controller.handleKey(.escape)
    #expect(!controller.isOpen && focused().isEmpty)
  }

  @Test func filterMatchesAppBundleNameKeywordsAndWorkspaceWithoutProcessID() {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let windows = [
      makeWindow(ids[0], appID: "com.apple.Safari", title: "Reading about messages in Swift"),
      makeWindow(ids[1], appID: "com.apple.MobileSMS", title: "Alice Martin"),
      makeWindow(ids[2], appID: "com.apple.Terminal", title: "zsh"),
    ]
    let web = Workspace(id: WorkspaceID(rawValue: "web"), name: "web",
      columns: [Column(window: ids[0], width: .fraction(0.5))])
    let comms = Workspace(id: WorkspaceID(rawValue: "comms"), name: "comms",
      columns: [Column(window: ids[1], width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))])
    let focused = Box<[WindowID]>([])
    let controller = makeController(focusWindow: { id, _, _, _ in focused.value.append(id) })
    openSingleMonitor(controller, workspaces: [web, comms], windows: windows)
    defer { controller.close() }

    type("imessage", into: controller)
    controller.handleKey(.select)
    #expect(focused.value == [ids[1]])

    focused.value = []
    openSingleMonitor(controller, workspaces: [web, comms], windows: windows)
    // Start on Terminal so neither candidate is pre-selected; Messages must rank ahead of Safari's title substring.
    controller.handleKey(.down)
    controller.handleKey(.right)
    type("messages", into: controller)
    controller.handleKey(.select)
    #expect(focused.value == [ids[1]], "App name 'Messages' should rank ahead of a title substring")

    focused.value = []
    openSingleMonitor(controller, workspaces: [web, comms], windows: windows)
    type("comms zsh", into: controller)
    controller.handleKey(.select)
    #expect(focused.value == [ids[2]], "Named workspace should be searchable alongside window title")
  }

  @Test func imeCompositionDefersFilteringUntilCommitAndTakesPrecedenceOverOverviewKeys() {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let a = Workspace(id: WorkspaceID(rawValue: "a"), columns: [Column(window: ids[0], width: .fraction(0.5))])
    let b = Workspace(id: WorkspaceID(rawValue: "b"), columns: [
      Column(window: ids[1], width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))])
    let focused = Box<[WindowID]>([])
    let controller = makeController(focusWindow: { id, _, _, _ in focused.value.append(id) })
    openSingleMonitor(controller, workspaces: [a, b], windows: [
      makeWindow(ids[0], appID: "com.apple.mail", title: "Inbox"),
      makeWindow(ids[1], appID: "com.apple.Safari", title: "日本語ドキュメント"),
      makeWindow(ids[2], appID: "com.apple.TextEdit", title: "Notes"),
    ])
    defer { controller.close() }

    let field = OverviewFilterField()
    field.onAction = { controller.handleKey($0) }

    // Composing ("にほんご") and converting ("日本語") display in the field without filtering.
    field.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(field.hasMarkedText())
    #expect(field.displayedText == "にほんご")
    #expect(controller.filterQuery.isEmpty)

    field.setMarkedText("日本語", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(field.hasMarkedText())
    #expect(field.displayedText == "日本語")
    #expect(controller.filterQuery.isEmpty)

    // During composition, Return, arrows, and Tab must not trigger Overview actions.
    field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    field.doCommand(by: #selector(NSResponder.moveRight(_:)))
    field.doCommand(by: #selector(NSResponder.insertTab(_:)))
    #expect(focused.value.isEmpty && controller.isOpen)

    // Committing updates the filter and moves selection to the matching window without activating it.
    field.insertText("日本語", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.update(query: controller.filterQuery, matchCount: 1)
    #expect(!field.hasMarkedText())
    #expect(controller.filterQuery == "日本語")
    #expect(focused.value.isEmpty && controller.isOpen)

    // Pressing Return after composition ends activates the selected window.
    field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(focused.value == [ids[1]])
  }

  @Test func cancelingImeCompositionPreservesCommittedFilterAndRevealsHiddenSearchBar() {
    let (controller, _, _) = filterFixture()
    defer { controller.close() }

    let view = OverviewView(monitorID: testMonitor, delegate: controller)
    view.showsSearchBar = false
    let field = view.filterField
    field.onAction = { controller.handleKey($0) }
    #expect(field.isHidden)

    // Starting composition reveals the hidden filter bar immediately.
    field.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!field.isHidden)

    // Canceling composition while empty hides it again without closing Overview.
    field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(!field.hasMarkedText() && field.isHidden && controller.isOpen)

    // Commit a filter, start a new composition, then cancel it: committed filter stays intact.
    field.insertText("safari", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.update(query: controller.filterQuery, matchCount: 2)
    #expect(controller.filterQuery == "safari")

    field.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(field.displayedText == "safariにほん")
    #expect(controller.filterQuery == "safari")

    field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(!field.hasMarkedText())
    #expect(controller.filterQuery == "safari")
    #expect(field.displayedText == "safari")
    #expect(controller.isOpen)

    // Next Escape (not composing) clears the committed filter.
    field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(controller.filterQuery.isEmpty && controller.isOpen)

    // Press-and-Hold / IME replacementRange replaces the specified range instead of appending.
    field.insertText("cafe", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.update(query: controller.filterQuery, matchCount: 0)
    field.insertText("é", replacementRange: NSRange(location: 3, length: 1))
    field.update(query: controller.filterQuery, matchCount: 0)
    #expect(controller.filterQuery == "café")
    field.insertText("s", replacementRange: NSRange(location: 4, length: 0))
    field.update(query: controller.filterQuery, matchCount: 0)
    #expect(controller.filterQuery == "cafés", "a range at the end appends")
    field.insertText("", replacementRange: NSRange(location: 4, length: 1))
    field.update(query: controller.filterQuery, matchCount: 0)

    // Finalizing composition via unmarkText() commits the marked text to the filter.
    field.setMarkedText(" ok", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    field.unmarkText()
    field.update(query: controller.filterQuery, matchCount: 0)
    #expect(!field.hasMarkedText() && controller.filterQuery == "café ok")
  }

  @Test(arguments: [WorkspaceTarget.named("b"), .position(2)])
  func directWorkspaceBindingSelectsItsFocusedWindow(target: WorkspaceTarget) {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let a = Workspace(id: WorkspaceID(rawValue: "a"), columns: [Column(window: ids[0], width: .fraction(0.5))])
    let b = Workspace(id: WorkspaceID(rawValue: "b"), columns: [
      Column(window: ids[1], width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))], focusedColumn: 1)
    var focused: [WindowID] = []
    let controller = makeController(focusWindow: { id, _, _, _ in focused.append(id) })
    openSingleMonitor(controller, workspaces: [a, b], windows: ids.map { makeWindow($0) }, previews: true)
    defer { controller.close() }
    controller.handleKey(.workspace(target))
    #expect(focused.isEmpty && controller.isOpen)
    controller.handleKey(.select)
    #expect(focused == [ids[2]])
  }

  @Test func layoutCommandUsesDeferredSelection() {
    let ids = [WindowID(rawValue: 1), WindowID(rawValue: 2)]
    let workspaces = ids.enumerated().map { Workspace(id: WorkspaceID(rawValue: String($0)), columns: [Column(window: $1, width: .fraction(0.5))]) }
    var edits: [WindowID] = [], nativeFocus: [WindowID] = []
    let controller = makeController(
      focusWindow: { id, _, _, _ in nativeFocus.append(id) },
      layoutCommand: { command, id, app, display, workspace, _ in
        #expect(command == .maximizeColumn && app == "test" && display == testMonitor && workspace == workspaces[1].id)
        edits.append(id)
      }
    )
    openSingleMonitor(controller, workspaces: workspaces, windows: ids.map { makeWindow($0) })
    defer { controller.close(); controller.close() }
    controller.handleKey(.workspaceDown)
    controller.handleKey(.layout(.maximizeColumn))
    #expect(edits == [ids[1]])
    #expect(controller.layoutCommandTarget(.maximizeColumn)?.windowID == ids[1])
    #expect(edits == [ids[1]], "IPC resolves the target without duplicating the keyboard mutation")
    controller.close()
    #expect(controller.layoutCommandTarget(.maximizeColumn) == nil && nativeFocus.isEmpty)
  }

  @Test(arguments: [OverviewKeyAction.firstColumn, .lastColumn])
  func endpointNavigationUsesLocallySelectedWorkspace(action: OverviewKeyAction) {
    let ids = (1...5).map { WindowID(rawValue: UInt64($0)) }
    let a = Workspace(id: WorkspaceID(rawValue: "native"), columns: [Column(window: ids[0], width: .fraction(0.5))])
    let b = Workspace(id: WorkspaceID(rawValue: "selected"), columns: [
      Column(windows: [ids[1], ids[2]], focusedWindow: 1, width: .fraction(0.5)),
      Column(window: ids[3], width: .fraction(0.5)), Column(window: ids[4], width: .fraction(0.5))], focusedColumn: 1)
    var focused: [WindowID] = []
    let controller = makeController(focusWindow: { id, _, _, _ in focused.append(id) })
    openSingleMonitor(controller, workspaces: [a, b], windows: ids.map { makeWindow($0, processID: 1) })
    defer { controller.close(); controller.close() }
    controller.handleKey(.workspaceDown)
    controller.handleKey(action)
    // Workspace bindings skip a stacked sibling and return to the remembered column.
    controller.handleKey(.workspaceUp)
    controller.handleKey(.workspaceDown)
    #expect(focused.isEmpty)
    controller.handleKey(.select)
    #expect(focused == [action == .firstColumn ? ids[2] : ids[4]])
  }

  @Test func returningToWorkspaceKeepsItsLocalSelection() {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let a = Workspace(id: WorkspaceID(rawValue: "a"), columns: ids.prefix(2).map { Column(window: $0, width: .fraction(0.5)) })
    let b = Workspace(id: WorkspaceID(rawValue: "b"), columns: [Column(window: ids[2], width: .fraction(0.5))])
    var focused: [WindowID] = []
    let controller = makeController(focusWindow: { id, _, _, _ in focused.append(id) })
    openSingleMonitor(controller, workspaces: [a, b], windows: ids.map { makeWindow($0, processID: 1) })
    defer { controller.close(); controller.close() }
    controller.handleKey(.right)
    controller.handleKey(.down)
    controller.handleKey(.up)
    #expect(focused.isEmpty)
    controller.handleKey(.select)
    #expect(focused == [ids[1]])
  }

  @Test(arguments: [OverviewKeyAction.left, .right, .up, .down])
  func delayedActivationAfterRepeatedArrowsKeepsOverviewOpen(action: OverviewKeyAction) {
    // A nonexistent display exercises the controller without creating desktop panels.
    let windows = (1...3).map { index in
      makeWindow(WindowID(rawValue: UInt64(index)), appID: "test.\(index)", title: "Test",
        processID: index == 2 ? NSRunningApplication.current.processIdentifier : Int32(index))
    }
    let startsAtEnd = action == .left || action == .up, vertical = action == .up || action == .down
    let workspaces = vertical
      ? windows.map { Workspace(id: WorkspaceID(rawValue: "test.\($0.id.rawValue)"), columns: [Column(window: $0.id, width: .fraction(0.5))]) }
      : [Workspace(id: WorkspaceID(rawValue: "test"), columns: windows.map { Column(window: $0.id, width: .fraction(0.5)) },
          focusedColumn: startsAtEnd ? 2 : 0)]
    var delayed: [@MainActor () -> Void] = [], focused: [WindowID] = []
    let controller = makeController(
      focusWindow: { id, _, _, _ in focused.append(id) },
      waitsForNativeSelectionCommit: true,
      scheduleAfter: { _, work in delayed.append(work) }
    )
    openSingleMonitor(controller, workspaces: workspaces, activeIndex: vertical && startsAtEnd ? 2 : 0, windows: windows, previews: true)
    defer { controller.close() }
    let lastWindowID = windows[startsAtEnd ? 0 : 2].id
    for _ in 0..<20 { controller.handleKey(action) }
    #expect(controller.isOpen && focused.isEmpty)
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.didActivateApplicationNotification, object: nil,
      userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
    #expect(controller.isOpen && focused.isEmpty)
    controller.handleKey(.select)
    #expect(focused == [lastWindowID])
    for work in delayed { work() }
    #expect(controller.isOpen, "The overview must cover pending native layout writes")
    controller.selectionCommitCompleted(sessionGeneration: controller.sessionGeneration &+ 1)
    #expect(controller.isOpen, "A different session cannot release the closing handoff")
    controller.selectionCommitCompleted()
    #expect(!controller.isOpen)
  }

  private static func twoMonitorSnapshot(routingFrames: [MonitorID: Rect] = [:]) -> OverviewSnapshot {
    let ids = (1...3).map { WindowID(rawValue: UInt64($0)) }
    let left = Monitor(id: Self.leftMonitor, workspaces: [Workspace(id: WorkspaceID(rawValue: "left"),
      columns: [Column(window: ids[0], width: .fraction(0.5))])], activeWorkspace: WorkspaceID(rawValue: "left"))
    let right = Monitor(id: Self.rightMonitor, workspaces: [Workspace(id: WorkspaceID(rawValue: "right"),
      columns: [Column(window: ids[1], width: .fraction(0.5)), Column(window: ids[2], width: .fraction(0.5))],
      focusedColumn: 1)], activeWorkspace: WorkspaceID(rawValue: "right"))
    return OverviewSnapshot(monitors: [left, right],
      monitorFrames: [left.id: Rect(x: 0, y: 0, width: 1000, height: 800), right.id: Rect(x: 1000, y: 0, width: 1000, height: 800)],
      windows: Dictionary(uniqueKeysWithValues: ids.map {
        ($0, Window(id: $0, appID: "test", title: "Window", frame: Rect(x: 0, y: 0, width: 100, height: 100)))
      }), activeMonitorID: left.id, routingFrames: routingFrames)
  }

  @Test func monitorBindingSelectsTheNeighborMonitorsFocusedWindow() {
    var focused: [WindowID] = [], activated: [MonitorID] = []
    let controller = makeController(focusWindow: { id, _, _, _ in focused.append(id) }, activateMonitor: { activated.append($0) })
    controller.open(snapshot: Self.twoMonitorSnapshot(), layout: LayoutSettings(), windowPreviewsEnabled: false)
    defer { controller.close(); controller.close() }
    controller.handleKey(.monitor(.left))
    controller.handleKey(.monitor(.right))
    controller.handleKey(.monitor(.right))
    #expect(activated == [Self.rightMonitor])
    controller.handleKey(.select)
    #expect(focused == [WindowID(rawValue: 3)])
  }

  @Test func moveToMonitorDropsTheSelectionAfterTheNeighborsFocusedColumn() {
    var drops: [(WindowID, MonitorID, OverviewDropTarget)] = []
    let controller = makeController(drop: { id, _, source, _, target in drops.append((id, source, target)) })
    controller.open(snapshot: Self.twoMonitorSnapshot(), layout: LayoutSettings(), windowPreviewsEnabled: false)
    defer { controller.close(); controller.close() }
    controller.handleKey(.moveToMonitor(.left))
    #expect(drops.isEmpty)
    controller.handleKey(.moveToMonitor(.right))
    #expect(drops.count == 1 && drops.first?.0 == WindowID(rawValue: 1) && drops.first?.1 == Self.leftMonitor)
    #expect(drops.first?.2 == .newColumn(monitorID: Self.rightMonitor, workspaceID: WorkspaceID(rawValue: "right"), columnIndex: 2))
  }

  @Test func monitorShortcutsFollowTheArrangedDeskOverTechnicalFrames() {
    var drops: [OverviewDropTarget] = []
    let controller = makeController(drop: { _, _, _, _, target in drops.append(target) })
    // The desk puts the second monitor left of the first, unlike its technical frame.
    controller.open(snapshot: Self.twoMonitorSnapshot(routingFrames: [
      Self.leftMonitor: Rect(x: 0, y: 0, width: 1000, height: 800),
      Self.rightMonitor: Rect(x: -1000, y: 0, width: 1000, height: 800),
    ]), layout: LayoutSettings(), windowPreviewsEnabled: false)
    defer { controller.close(); controller.close() }
    controller.handleKey(.moveToMonitor(.right))
    #expect(drops.isEmpty)
    controller.handleKey(.moveToMonitor(.left))
    #expect(drops == [.newColumn(monitorID: Self.rightMonitor, workspaceID: WorkspaceID(rawValue: "right"), columnIndex: 2)])
  }

  /// An Overview with one window in each of its workspaces, laid out off screen, whose frames the test draws one by one.
  @MainActor
  private final class OffscreenOverview {
    enum Carried { case pinnedColumn, scratchpad, coveringWindow }

    private(set) var time = 0.0
    private(set) var focused: [WindowID] = []
    private(set) var drops: [OverviewDropTarget] = []
    private(set) var quits: [WindowID] = []
    /// Work the controller asked to run later: the test decides when.
    private(set) var scheduled: [@MainActor () -> Void] = []
    private(set) var controller: OverviewController!
    private let screen: NSScreen
    private let monitorID: MonitorID
    private var windows: [Window]
    private let columnsPerWorkspace: Int

    init(
      windowCount: Int, columnsPerWorkspace: Int = 1, waitsForNativeSelectionCommit: Bool = false, on screen: NSScreen
    ) throws {
      self.columnsPerWorkspace = columnsPerWorkspace
      self.screen = screen
      let number = try #require(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
      monitorID = MonitorID(rawValue: number.uint64Value)
      windows = (0..<windowCount).map { index in
        Window(id: WindowID(rawValue: UInt64(index + 1)), appID: "test", title: "Offscreen window \(index)",
          frame: Rect(x: 0, y: 0, width: 700, height: 700), processID: getpid())
      }
      controller = OverviewController(focusWindow: { [weak self] id, _, _, _ in self?.focused.append(id) },
        focusWorkspace: { _, _ in }, drop: { [weak self] _, _, _, _, target in self?.drops.append(target) },
        activateMonitor: { _ in },
        openStateChanged: { _ in }, waitsForNativeSelectionCommit: waitsForNativeSelectionCommit,
        scheduleAfter: { [weak self] _, work in self?.scheduled.append(work) },
        notificationCenter: NotificationCenter(),
        quitApp: { [weak self] id, _, _ in self?.quits.append(id) }, commitScrollOffsets: { _ in })
      controller.offscreenClock = { [weak self] in self?.time ?? 0 }
    }

    /// `carried` follows the active workspace, as a pinned column or a shown scratchpad window does.
    func open(active: Int, carrying carried: Carried? = nil) {
      controller.open(snapshot: snapshot(active, carrying: carried), layout: LayoutSettings(), windowPreviewsEnabled: false)
    }
    func activate(_ index: Int, carrying carried: Carried? = nil) {
      controller.update(snapshot: snapshot(index, carrying: carried), layout: LayoutSettings())
    }

    func destroy(_ indices: Int...) {
      let ids = indices.map { WindowID(rawValue: UInt64($0 + 1)) }
      windows.removeAll { ids.contains($0.id) }
      activate(0)
    }
    func selectedCard() throws -> String? {
      cards(try view()).first { $0.isAccessibilitySelected() }?.accessibilityLabel()
    }

    /// Draws every refresh of a 120 Hz display for `seconds`.
    func play(_ seconds: Double) {
      for _ in 0..<Int((seconds * 120).rounded(.up)) { draw(after: 1.0 / 120) }
    }
    func draw(after interval: Double) {
      time += interval
      controller.renderFrame(on: monitorID, at: time, interval: interval)
    }
    /// How fast the window's card moves right now, in points per second.
    func speed(of index: Int) throws -> CGFloat {
      let before = try minY(index)
      draw(after: 1.0 / 2_000)
      return (try minY(index) - before) * 2_000
    }

    func view() throws -> OverviewView {
      func find(_ view: NSView) -> OverviewView? { (view as? OverviewView) ?? view.subviews.lazy.compactMap(find).first }
      return try #require(NSApplication.shared.windows.compactMap { $0.contentView.flatMap(find) }
        .first { cards($0).contains { $0.accessibilityLabel()?.hasPrefix("Offscreen window") == true } })
    }
    func cards(_ view: OverviewView) -> [NSAccessibilityElement] {
      (view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.filter { $0.accessibilityRole() == .button }
    }
    func minY(_ index: Int) throws -> CGFloat {
      try #require(cards(try view()).first { $0.accessibilityLabel() == "Offscreen window \(index)" }).accessibilityFrame().minY
    }
    func filterField() throws -> OverviewFilterField {
      try #require((try view().accessibilityChildren() ?? []).compactMap { $0 as? OverviewFilterField }.first)
    }
    func query() throws -> String? { try filterField().accessibilityValue() as? String }

    /// Where the window's card rests once workspace `active` is shown.
    func restingMinY(_ index: Int, active: Int) throws -> CGFloat {
      let view = try view(), bounds = view.projectionBounds
      let target = projectOverview(snapshot: snapshot(active), monitorID: monitorID,
        bounds: Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
        viewport: OverviewViewport(), layout: LayoutSettings(), zoom: 0.5)
      let card = try #require(target.workspaces.flatMap(\.windows).first { $0.windowID == windows[index].id }).frame
      return try #require(view.window).convertToScreen(view.convert(
        NSRect(x: card.x, y: card.y, width: card.width, height: card.height), to: nil)).minY
    }

    private func snapshot(_ active: Int, carrying carried: Carried? = nil) -> OverviewSnapshot {
      var windows = windows
      var workspaces = stride(from: 0, to: windows.count, by: columnsPerWorkspace).enumerated().map { index, first in
        Workspace(id: WorkspaceID(rawValue: "offscreen-\(index)"),
          columns: windows[first..<min(first + columnsPerWorkspace, windows.count)]
            .map { Column(window: $0.id, width: .fraction(0.5)) })
      }
      if workspaces.isEmpty { workspaces = [Workspace(id: WorkspaceID(rawValue: "offscreen-0"))] }
      if let carried {
        var window = Window(id: WindowID(rawValue: 100), appID: "test", title: "Carried window",
          frame: Rect(x: 100, y: 100, width: 300, height: 300), processID: getpid())
        switch carried {
        case .pinnedColumn:
          var column = Column(window: window.id, width: .fraction(0.3))
          column.pin = .left
          workspaces[active].columns.insert(column, at: 0)
          workspaces[active].focusedColumn = 1
        case .scratchpad, .coveringWindow:
          window.floating = true
          if carried == .coveringWindow { window.frame = Rect(x: 0, y: 0, width: 1_200, height: 800) }
          workspaces[active].floatingWindows = [window.id]
        }
        windows.append(window)
      }
      return OverviewSnapshot(
        monitors: [Monitor(id: monitorID, workspaces: workspaces, activeWorkspace: workspaces[active].id)],
        monitorFrames: [monitorID: Rect(x: 0, y: 0, width: screen.frame.width, height: screen.visibleFrame.height)],
        windows: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }), activeMonitorID: monitorID)
    }
  }

  @Test(arguments: [0.5, 1]) func stripSwipeScrollsTheOverviewUnderThePointer(height: Double) throws {
    let screen = try #require(NSScreen.main), pointer = NSPoint(x: screen.frame.midX, y: screen.frame.minY + screen.frame.height * height)
    let overview = try OffscreenOverview(windowCount: 3, on: screen), controller = overview.controller!
    controller.mouseLocation = { pointer }
    overview.open(active: 1)
    defer { controller.close(); controller.close() }
    let view = try overview.view()
    #expect(view.window?.isVisible == false, "This test must stay off screen")
    let before = try overview.minY(1)
    // One workspace of travel upward: the workspace below comes into view.
    controller.handleSwipe(.scrolled(dx: 0, dy: -scrollPanWorkspaceTravel))
    overview.play(1)
    let stride = overviewWorkspaceStride(boundsHeight: view.projectionBounds.height, zoom: 0.5)
    #expect(abs(try overview.minY(1) - before - stride) <= 1, "A workspace of travel must scroll one workspace")
  }

  @Test func pressingACardThroughAccessibilityChoosesItsWindowUnderAFloatingOne() throws {
    let overview = try OffscreenOverview(windowCount: 1, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 0, carrying: .coveringWindow)
    defer { controller.close(); controller.close() }
    let card = try #require(overview.cards(try overview.view()).first { $0.accessibilityLabel() == "Offscreen window 0" })
    try #require(card as? OverviewAccessibilityElement).press()
    #expect(overview.focused == [WindowID(rawValue: 1)])
  }

  @Test func aDropLandsUnderThePointerAfterTheOverviewScrolled() throws {
    let overview = try OffscreenOverview(windowCount: 3, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 1)
    defer { controller.close(); controller.close() }
    let view = try overview.view()
    let card = try #require(overview.cards(view).first { $0.accessibilityLabel() == "Offscreen window 0" }).accessibilityFrame()
    let screenHeight = try #require(view.window).frame.maxY
    let pointer = NSPoint(x: card.midX, y: min(card.minY + 40, screenHeight - 80))
    controller.overviewView(view, beganDragging: WindowID(rawValue: 1), at: pointer)
    // The pointer holds still while the next workspace comes under it.
    let stride = overviewWorkspaceStride(boundsHeight: view.projectionBounds.height, zoom: 0.5)
    controller.overviewView(view, scrolled: NSPoint(x: 0, y: -stride), hasPreciseScrollingDeltas: true,
      scrollsStrip: false, at: .zero)
    overview.play(0.1)
    controller.overviewView(view, endedDraggingAt: pointer)
    #expect(overview.drops.map(\.location.workspaceID) == [WorkspaceID(rawValue: "offscreen-1")])
  }

  @Test func aCardHeldAtASideEdgeScrollsToTheColumnsOutOfView() throws {
    let overview = try OffscreenOverview(windowCount: 12, columnsPerWorkspace: 12, on: try #require(NSScreen.main))
    let controller = overview.controller!
    overview.open(active: 0)
    defer { controller.close(); controller.close() }
    let view = try overview.view(), screen = try #require(view.window).frame
    let workspaceID = WorkspaceID(rawValue: "offscreen-0")
    func offset() -> Double { controller.scrollOffsets.values.first?[workspaceID] ?? 0 }
    let start = offset()
    controller.overviewView(view, beganDragging: WindowID(rawValue: 1), at: NSPoint(x: screen.midX, y: screen.midY))
    let edge = NSPoint(x: screen.maxX - 1, y: screen.midY)
    controller.overviewView(view, draggedTo: edge)
    overview.play(0.2)
    #expect(offset() == start, "A card crossing the edge toward another display must not scroll")
    overview.play(10)
    controller.overviewView(view, endedDraggingAt: edge)
    #expect(overview.drops == [.newColumn(monitorID: try #require(controller.scrollOffsets.keys.first),
      workspaceID: workspaceID, columnIndex: 12)], "The strip must stop at its last column")
    let end = offset()
    #expect(end > start)
    overview.play(1)
    #expect(offset() == end, "Letting go must stop the scroll")
  }

  @Test func navigationResumesFromTheDisplayedPosition() throws {
    // CI machines reduce motion, which leaves no animation to check.
    let options = AccessibilityDisplayOptions.shared, reduceMotion = options.reduceMotion
    options.reduceMotion = false
    defer { options.reduceMotion = reduceMotion }
    let overview = try OffscreenOverview(windowCount: 5, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 2)
    defer { controller.close(); controller.close() }
    let before = try overview.minY(2)
    controller.handleKey(.down)
    overview.play(0.05)
    let awaitingActivation = try overview.minY(2)
    #expect(abs(awaitingActivation - before) > 1, "Navigation must animate before native activation completes")
    #expect(overview.focused.isEmpty, "Overview arrows must not move native windows")
    overview.activate(2)
    #expect(abs(try overview.minY(2) - awaitingActivation) <= 1, "An unchanged runtime snapshot must preserve deferred navigation")
    overview.activate(3)
    #expect(abs(try overview.minY(2) - awaitingActivation) <= 1, "Activating the workspace must preserve the displayed position")
    overview.play(0.03)
    let intermediate = try overview.minY(2)
    #expect(abs(intermediate - awaitingActivation) > 1, "Activation must preserve the ongoing animation")
    #expect(abs(intermediate - (try overview.restingMinY(2, active: 3))) > 1, "The animation must still be running")
    controller.handleKey(.up)
    overview.activate(2)
    #expect(abs(try overview.minY(2) - intermediate) <= 1, "Repeated arrows must resume from the displayed position")
    for _ in 0..<60 { overview.activate(2); overview.play(1.0 / 120) }
    #expect(abs(try overview.minY(2) - before) <= 1, "Snapshot refreshes must not prevent the transition from finishing")

    controller.handleKey(.down)
    controller.handleKey(.up)
    overview.activate(2)
    for _ in 0..<60 {
      overview.play(1.0 / 120)
      #expect(abs(try overview.minY(2) - before) <= 1, "A reversal before the first refresh must cancel the superseded destination")
    }
    controller.handleKey(.down)
    overview.play(0.05)
    #expect(abs(try overview.minY(2) - before) > 1)
    overview.activate(1)
    overview.play(1)
    #expect(abs(try overview.minY(2) - (try overview.restingMinY(2, active: 1))) <= 1,
      "An unrelated workspace activation must supersede the predicted destination")
  }

  @Test func navigationKeepsItsSpeedWhenAnotherArrowRetargetsIt() throws {
    // CI machines reduce motion, which leaves no animation to check.
    let options = AccessibilityDisplayOptions.shared, reduceMotion = options.reduceMotion
    options.reduceMotion = false
    defer { options.reduceMotion = reduceMotion }
    let overview = try OffscreenOverview(windowCount: 5, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 1)
    defer { controller.close(); controller.close() }
    controller.handleKey(.down)
    let launch = abs(try overview.speed(of: 1))
    overview.play(0.05)
    let before = try overview.speed(of: 1)
    #expect(abs(before) > 1_000 && launch < abs(before) / 4, "A spring leaves from rest")
    controller.handleKey(.down)
    let after = try overview.speed(of: 1)
    #expect(abs(after - before) < abs(before) * 0.1, "A second arrow must not kick the cards")
    overview.play(1)
    #expect(abs(try overview.minY(1) - (try overview.restingMinY(1, active: 3))) <= 0.5)
  }

  @Test(arguments: [
    (rest: 1, carried: nil, framesReady: true, closesAtOnce: true),
    (rest: 0.05, carried: nil, framesReady: true, closesAtOnce: false),
    (rest: 1, carried: .pinnedColumn, framesReady: true, closesAtOnce: false),
    (rest: 1, carried: .scratchpad, framesReady: true, closesAtOnce: false),
    (rest: 1, carried: nil, framesReady: false, closesAtOnce: false),
  ] as [(rest: Double, carried: OffscreenOverview.Carried?, framesReady: Bool, closesAtOnce: Bool)])
  private func choosingACardWaitsOnlyForCardsStillMoving(
    _ choice: (rest: Double, carried: OffscreenOverview.Carried?, framesReady: Bool, closesAtOnce: Bool)
  ) throws {
    // CI machines reduce motion, which never waits for the cards.
    let options = AccessibilityDisplayOptions.shared, reduceMotion = options.reduceMotion
    options.reduceMotion = false
    defer { options.reduceMotion = reduceMotion }
    let overview = try OffscreenOverview(
      windowCount: 5, waitsForNativeSelectionCommit: true, on: try #require(NSScreen.main))
    let controller = overview.controller!
    overview.open(active: 1, carrying: choice.carried)
    defer { controller.close(); controller.close() }
    controller.handleKey(.down)
    overview.play(choice.rest)
    controller.handleKey(.select)
    #expect(overview.focused == [WindowID(rawValue: 3)])
    overview.activate(2, carrying: choice.carried)
    #expect(controller.isOpen, "The Overview must cover the native layout writes")
    controller.selectionCommitCompleted(nativeFramesReady: choice.framesReady)
    #expect(controller.isOpen == !choice.closesAtOnce)
    for work in overview.scheduled { work() }
    #expect(!controller.isOpen)
  }

  @Test func commandQQuitsTheSelectedCardsAppAndMovesToANeighborOnceItsWindowsAreGone() throws {
    let overview = try OffscreenOverview(windowCount: 5, columnsPerWorkspace: 5, on: try #require(NSScreen.main))
    let controller = overview.controller!
    overview.open(active: 0)
    defer { controller.close(); controller.close() }
    controller.handleKey(.right)
    controller.handleKey(.quitApp)
    #expect(overview.quits == [WindowID(rawValue: 2)] && overview.focused.isEmpty)
    overview.activate(0)
    #expect(try overview.selectedCard() == "Offscreen window 1", "An app that asks to save first keeps its card selected")
    overview.destroy(1, 2)
    #expect(try overview.selectedCard() == "Offscreen window 3", "The next card of another app follows")
    controller.handleKey(.filter(.text("window 4")))
    controller.handleKey(.quitApp)
    #expect(overview.quits.last == WindowID(rawValue: 5), "A search moves the selection, and Command-Q follows it")
    #expect(controller.isOpen && overview.quits.count == 2)
  }

  @Test func commandQOnAnEmptyWorkspaceQuitsNothing() throws {
    let overview = try OffscreenOverview(windowCount: 1, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 0)
    defer { controller.close(); controller.close() }
    overview.destroy(0)
    controller.handleKey(.quitApp)
    #expect(controller.isOpen && overview.quits.isEmpty)
  }

  @Test func filterFieldShowsTheQueryAndDimsOtherCards() throws {
    let overview = try OffscreenOverview(windowCount: 5, on: try #require(NSScreen.main)), controller = overview.controller!
    overview.open(active: 2)
    defer { controller.close(); controller.close() }
    #expect(try overview.query() == "", "The filter field must invite typing before the first key")
    let view = try overview.view()
    #expect(try overview.filterField().frame.maxY <= view.projectionBounds.minY, "The field must sit in the band above the cards")
    controller.handleKey(.filter(.text("window")))
    controller.handleKey(.filter(.text(" 4")))
    overview.play(1)
    #expect(try overview.query() == "window 4")
    let cards = overview.cards(view)
    #expect(cards.first { $0.isAccessibilitySelected() }?.accessibilityLabel() == "Offscreen window 4",
      "The selection must glide to the only card matching every word")
    #expect(cards.filter { $0.accessibilityHelp()?.contains("does not match") == true }.count == cards.count - 1,
      "Every other card must dim")
    controller.handleKey(.escape)
    #expect(try overview.query() == "" && controller.isOpen, "The first Escape must clear the filter and keep the Overview open")
    #expect(overview.focused.isEmpty, "Filtering must not move native windows")

    controller.handleKey(.filter(.text("window")))
    #expect(try overview.query() == "window")
    controller.close()
    overview.open(active: 2)
    #expect(try overview.query() == "", "A new Overview session must not show the last session's filter")
  }
}

private final class Box<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}
