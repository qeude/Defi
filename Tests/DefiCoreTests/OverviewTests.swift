import DefiCore
import DefiModel
import Testing

struct OverviewTests {
  let monitorID = MonitorID(rawValue: 1)
  let monitorFrame = Rect(x: 0, y: 0, width: 1_000, height: 800)

  @Test(arguments: [
    ("", true), ("saf", true), ("SAFARI", true), ("cafe", true), ("Café", true),
    ("safari menu", true), ("menu safari", true), ("  menu  ", true), ("safari mail", false), ("x", false),
  ])
  func filterMatchesEveryWordIgnoringCaseAndAccents(query: String, matches: Bool) {
    let document = OverviewFilterDocument(title: "Café menu", appNames: ["Safari"])
    #expect((overviewFilterScore(query: query, document: document) != nil) == matches)
  }

  @Test(arguments: [
    ("messages", true),
    ("alice", true),
    ("alice messages", true),
    ("imessage", true),
    ("sms", true),
    ("comms", true),
    ("comms alice", true),
    ("safari", false),
  ])
  func filterScoreMatchesAcrossTitleAppNamesKeywordsAndWorkspace(query: String, matches: Bool) {
    let document = OverviewFilterDocument(
      title: "Alice Martin",
      appNames: ["Messages"],
      appID: "com.apple.MobileSMS",
      keywords: ["Messages iChat iMessage", "SMS"],
      workspaceName: "comms"
    )
    #expect((overviewFilterScore(query: query, document: document) != nil) == matches)
  }

  @Test func filterScoreMatchesAcronymsAndRanksAppNameAheadOfTitleSubstring() {
    let vscode = OverviewFilterDocument(
      title: "Overview.swift",
      appNames: ["Visual Studio Code"],
      appID: "com.microsoft.VSCode"
    )
    #expect(overviewFilterScore(query: "vsc", document: vscode) != nil)
    #expect(overviewFilterScore(query: "vs", document: vscode) != nil)
    #expect(overviewFilterScore(query: "v", document: vscode) != nil)

    let messagesApp = OverviewFilterDocument(
      title: "Alice Martin",
      appNames: ["Messages"],
      appID: "com.apple.MobileSMS"
    )
    let safariArticle = OverviewFilterDocument(
      title: "Reading about messages in Swift",
      appNames: ["Safari"],
      appID: "com.apple.Safari"
    )
    let appScore = overviewFilterScore(query: "messages", document: messagesApp)
    let titleSubstringScore = overviewFilterScore(query: "messages", document: safariArticle)
    #expect(appScore != nil && titleSubstringScore != nil)
    #expect(appScore! > titleSubstringScore!)
  }

  @Test func floatingMovementUsesWorkspaceRelativePosition() {
    func projection(workspaceX: Double, windowX: Double) -> OverviewProjection {
      OverviewProjection(monitorID: monitorID, workspaces: [OverviewWorkspaceProjection(
        workspaceID: WorkspaceID(rawValue: "test"),
        frame: Rect(x: workspaceX, y: 0, width: 1000, height: 800),
        windows: [OverviewWindowProjection(windowID: WindowID(rawValue: 1),
          frame: Rect(x: windowX, y: 100, width: 200, height: 200),
          layer: .floating, isNativeFullscreen: false, canDrag: true)])])
    }
    let source = projection(workspaceX: 0, windowX: 100)
    #expect(overviewProjectionReordersExistingCards(from: source,
      to: projection(workspaceX: 0, windowX: 200)))
    #expect(!overviewProjectionReordersExistingCards(from: source,
      to: projection(workspaceX: -50, windowX: 50)))
  }

  @Test
  func resizedCardsAnimateSizeAndPositionTogether() {
    func projection(x: Double, width: Double) -> OverviewProjection {
      OverviewProjection(monitorID: monitorID, workspaces: [
        OverviewWorkspaceProjection(
          workspaceID: WorkspaceID(rawValue: "dev"), frame: monitorFrame,
          windows: [OverviewWindowProjection(
            windowID: WindowID(rawValue: 1),
            frame: Rect(x: x, y: 0, width: width, height: 100),
            layer: .tiled(columnIndex: 0, windowIndex: 0),
            isNativeFullscreen: false, canDrag: true
          )]
        )
      ])
    }
    let from = projection(x: 0, width: 100)
    let to = projection(x: 50, width: 200)
    #expect(overviewProjectionResizesExistingCards(from: from, to: to))
    #expect(!overviewProjectionResizesExistingCards(from: from, to: from))
    #expect(!overviewProjectionResizesExistingCards(
      from: from, to: projection(x: 50, width: 100)))
    let middle = interpolateOverviewProjection(from: from, to: to, progress: 0.5)
    #expect(middle.workspaces[0].windows[0].frame == Rect(
      x: 25, y: 0, width: 150, height: 100))
  }

  private func makeSnapshot(
    workspaces: [Workspace],
    active: WorkspaceID? = nil,
    windows: [WindowID: Window] = [:],
    floatingFrames: [WindowID: Rect] = [:]
  ) -> OverviewSnapshot {
    OverviewSnapshot(
      monitors: [Monitor(id: monitorID, workspaces: workspaces, activeWorkspace: active ?? workspaces[0].id)],
      monitorFrames: [monitorID: monitorFrame],
      windows: windows,
      floatingFrames: floatingFrames
    )
  }

  private func project(
    _ snapshot: OverviewSnapshot,
    bounds: Rect? = nil,
    viewport: OverviewViewport = OverviewViewport(),
    layout: LayoutSettings = LayoutSettings(),
    zoom: Double = 0.5,
    includeOffscreenContent: Bool = false,
    shownTab: WindowID? = nil,
    draggedWindow: WindowID? = nil
  ) -> OverviewProjection {
    projectOverview(
      snapshot: snapshot, monitorID: monitorID, bounds: bounds ?? monitorFrame,
      viewport: viewport, layout: layout, zoom: zoom,
      includeOffscreenContent: includeOffscreenContent, shownTab: shownTab, draggedWindow: draggedWindow
    )
  }

  @Test
  func `Projection uses the monitor's layout override`() {
    let windowID = WindowID(rawValue: 1)
    let workspace = Workspace(
      id: WorkspaceID(rawValue: "dev"),
      columns: [Column(window: windowID, width: .fraction(1))],
      focusedColumn: 0
    )
    let snapshot = makeSnapshot(
      workspaces: [workspace], active: workspace.id,
      windows: [windowID: Window(id: windowID, appID: "app", title: "one", frame: monitorFrame)]
    )
    let global = LayoutSettings(outerRightGap: 40, outerLeftGap: 40)
    let monitor = LayoutSettings(outerRightGap: 10, outerLeftGap: 10)
    let overridden = projectOverview(
      snapshot: snapshot, monitorID: monitorID, bounds: monitorFrame,
      viewport: OverviewViewport(), layout: global, monitorLayouts: [monitorID: monitor])
    let expected = projectOverview(
      snapshot: snapshot, monitorID: monitorID, bounds: monitorFrame,
      viewport: OverviewViewport(), layout: monitor)
    let globalOnly = projectOverview(
      snapshot: snapshot, monitorID: monitorID, bounds: monitorFrame,
      viewport: OverviewViewport(), layout: global)
    #expect(overridden == expected)
    #expect(overridden != globalOnly)
  }

  @Test
  func `Projection culls workspaces without mutating real scroll`() {
    let workspaceIDs = (1...9).map { WorkspaceID(rawValue: String($0)) }
    var active = Workspace(
      id: workspaceIDs[4],
      columns: [Column(window: WindowID(rawValue: 1), width: .fraction(0.8))],
      scrollOffset: 0.25, targetScrollOffset: 0.25
    )
    active.focusedColumn = 0
    let workspaces = workspaceIDs.map { $0 == active.id ? active : Workspace(id: $0) }
    let snapshot = makeSnapshot(
      workspaces: workspaces, active: active.id,
      windows: [WindowID(rawValue: 1): Window(id: WindowID(rawValue: 1), appID: "app", title: "one", frame: monitorFrame)]
    )

    let projection = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [active.id: 1]))
    #expect(projection.workspaces.count < workspaces.count)
    #expect(projection.workspaces.contains(where: { $0.workspaceID == active.id }))

    let captureProjection = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [active.id: 100]),
      includeOffscreenContent: true)
    #expect(captureProjection.workspaces.count == workspaces.count)
    #expect(captureProjection.workspaces.flatMap(\.windows).map(\.windowID) == [WindowID(rawValue: 1)])
  }

  @Test
  func `Captures take the cards on screen, and those beyond it only while they have no picture`() {
    let workspaces = (1...3).map { number in
      Workspace(id: WorkspaceID(rawValue: String(number)),
        columns: [Column(window: WindowID(rawValue: UInt64(number)), width: .fraction(1))], focusedColumn: 0)
    }
    let windows = Dictionary(uniqueKeysWithValues: (1...3).map { (number: UInt64) in
      let id = WindowID(rawValue: number)
      return (id, Window(id: id, appID: "app", title: "", frame: monitorFrame))
    })
    // At half size the screen shows a neighbour's near half; the workspace two away is off screen.
    let projection = project(makeSnapshot(workspaces: workspaces, windows: windows))
    #expect(projection.workspaces.count == 3)
    let pictured = projection.windowIDsToCapture(in: monitorFrame, hasPicture: { _ in true })
    #expect(pictured.map(\.rawValue) == [1, 2])
    let missing = projection.windowIDsToCapture(in: monitorFrame, hasPicture: { $0.rawValue != 3 })
    #expect(missing.map(\.rawValue) == [1, 2, 3])
  }

  @Test
  func `Adjacent active workspace projections retain entering and leaving ribbons`() {
    let workspaceIDs = (1...9).map { WorkspaceID(rawValue: String($0)) }
    let workspaces = workspaceIDs.map { Workspace(id: $0) }
    let source = project(makeSnapshot(workspaces: workspaces, active: workspaceIDs[4]))
    let target = project(makeSnapshot(workspaces: workspaces, active: workspaceIDs[5]))
    let isVisible: (OverviewWorkspaceProjection) -> Bool = {
      $0.frame.y < monitorFrame.y + monitorFrame.height && $0.frame.y + $0.frame.height > monitorFrame.y
    }
    #expect(Set(target.workspaces.filter(isVisible).map(\.workspaceID)).isSubset(of: Set(source.workspaces.map(\.workspaceID))))
    #expect(Set(source.workspaces.filter(isVisible).map(\.workspaceID)).isSubset(of: Set(target.workspaces.map(\.workspaceID))))
  }

  @Test
  func `Workspace projects as a centered half-height ribbon`() {
    let (windowID, floatingID) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    let workspace = Workspace(id: WorkspaceID(rawValue: "dev"),
      columns: [Column(window: windowID, width: .fraction(1))], floatingWindows: [floatingID])
    let bounds = Rect(x: 40, y: 20, width: 1_200, height: 600)
    let floatingFrame = Rect(x: 200, y: 100, width: 400, height: 200)
    let snapshot = makeSnapshot(
      workspaces: [workspace],
      windows: [
        windowID: Window(id: windowID, appID: "app", title: "window", frame: monitorFrame),
        floatingID: Window(id: floatingID, appID: "floating", title: "floating", frame: floatingFrame, floating: true),
      ],
      floatingFrames: [floatingID: floatingFrame]
    )
    let projection = project(snapshot, bounds: bounds)
    let ribbon = projection.workspaces[0].frame
    let tiled = projection.workspaces[0].windows.first { if case .tiled = $0.layer { return true }; return false }!
    let floating = projection.workspaces[0].windows.first { $0.layer == .floating }!

    #expect(ribbon.x == bounds.x)
    #expect(ribbon.width == bounds.width)
    #expect(ribbon.height == 272)
    #expect(ribbon.y == bounds.y + (bounds.height - ribbon.height) / 2)
    #expect(projection.workspaces[0].visibleFrame == Rect(
      x: ribbon.x + (ribbon.width - monitorFrame.width * ribbon.height / monitorFrame.height) / 2,
      y: ribbon.y, width: monitorFrame.width * ribbon.height / monitorFrame.height, height: ribbon.height
    ))
    #expect(tiled.frame.x > projection.workspaces[0].visibleFrame.x)
    #expect(tiled.frame.x < projection.workspaces[0].visibleFrame.x + ribbon.width / 4)
    #expect(floating.frame.x == projection.workspaces[0].visibleFrame.x + 200 * ribbon.height / monitorFrame.height)
    #expect(floating.frame.y == ribbon.y + 100 * ribbon.height / monitorFrame.height)
    #expect(floating.frame.width / floating.frame.height == 2)
    let zoomed = project(makeSnapshot(workspaces: [workspace]), bounds: bounds, zoom: 0.25)
    #expect(zoomed.workspaces[0].frame.height == 136, "Zoom scales the ribbon")
  }

  @Test
  func `Desktop stays centered while the ribbon pans`() {
    let windowID = WindowID(rawValue: 1)
    let workspace = Workspace(id: WorkspaceID(rawValue: "web"),
      columns: [Column(window: windowID, width: .fraction(1))], scrollOffset: 0.1, targetScrollOffset: 0.25)
    let snapshot = makeSnapshot(workspaces: [workspace],
      windows: [windowID: Window(id: windowID, appID: "app", title: "window", frame: monitorFrame)])
    let real = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [workspace.id: 0.25])).workspaces[0]
    let panned = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [workspace.id: 0.5])).workspaces[0]
    #expect(panned.visibleFrame == real.visibleFrame)
    #expect(panned.windows[0].frame.x < real.windows[0].frame.x)
    // A free pan moves the desktop with its windows, as one surface.
    let free = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [workspace.id: 0.25], pan: 0.25)).workspaces[0]
    let shift = real.visibleFrame.x - free.visibleFrame.x
    #expect(abs(shift - 0.25 * real.visibleFrame.width) < 1e-9)
    #expect(abs(real.windows[0].frame.x - free.windows[0].frame.x - shift) < 1e-9)
    #expect(free.frame == real.frame)
  }

  @Test
  func `Adjacent workspaces remain half visible`() {
    let workspaces = (0..<3).map { Workspace(id: WorkspaceID(rawValue: "\($0)")) }
    let bounds = Rect(x: 0, y: 20, width: 1_200, height: 600)
    let projection = project(makeSnapshot(workspaces: workspaces, active: workspaces[1].id), bounds: bounds)
    let (previous, active, next) = (projection.workspaces[0].frame, projection.workspaces[1].frame, projection.workspaces[2].frame)
    #expect(active.y + active.height / 2 == bounds.y + bounds.height / 2)
    #expect(previous.y + previous.height - bounds.y == active.height / 2)
    #expect(bounds.y + bounds.height - next.y == active.height / 2)
  }

  @Test
  func `Hit test prefers floating windows`() {
    let (tiledID, floatingID) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    let workspace = Workspace(id: WorkspaceID(rawValue: "1"),
      columns: [Column(window: tiledID, width: .fraction(1))], floatingWindows: [floatingID])
    let snapshot = makeSnapshot(workspaces: [workspace], windows: [
      tiledID: Window(id: tiledID, appID: "app", title: "tiled", frame: monitorFrame),
      floatingID: Window(id: floatingID, appID: "app", title: "floating",
        frame: Rect(x: 200, y: 200, width: 400, height: 300), floating: true),
    ])
    let projection = project(snapshot)
    let floating = projection.workspaces[0].windows.last!
    let hit = projection.hitTest(OverviewPoint(x: floating.frame.x + 1, y: floating.frame.y + 1))
    #expect(hit == .window(windowID: floatingID, monitorID: monitorID, workspaceID: workspace.id))
  }

  @Test(arguments: [(-250.0, 0.0), (-150.0, 0.0), (850.0, 600.0)])
  func `A floating window in a reserved edge keeps a whole card to click`(windowY: Double, cardY: Double) throws {
    let id = WindowID(rawValue: 1)
    let workspace = Workspace(id: WorkspaceID(rawValue: "1"), columns: [], floatingWindows: [id])
    let frame = Rect(x: 200, y: windowY, width: 400, height: 200)
    let projection = project(makeSnapshot(workspaces: [workspace],
      windows: [id: Window(id: id, appID: "app", title: "floating", frame: frame, floating: true)]))
    let strip = projection.workspaces[0].frame
    let card = try #require(projection.workspaces[0].windows.first?.frame)
    #expect(abs(card.y - strip.y - cardY * strip.height / monitorFrame.height) < 1e-9)
    let hit = projection.hitTest(OverviewPoint(x: card.x + 1, y: card.y + card.height / 2))
    #expect(hit == .window(windowID: id, monitorID: monitorID, workspaceID: workspace.id))
  }

  @Test
  func `Four scrolling columns remain reachable through overview scroll`() {
    let windowIDs = (1...4).map { WindowID(rawValue: UInt64($0)) }
    let workspace = Workspace(id: WorkspaceID(rawValue: "terminals"),
      columns: windowIDs.map { Column(window: $0, width: .fraction(0.8)) })
    let snapshot = makeSnapshot(workspaces: [workspace],
      windows: Dictionary(uniqueKeysWithValues: windowIDs.map { ($0, Window(id: $0, appID: "terminal", title: "terminal", frame: monitorFrame)) }))
    let visibleWindowIDs = Set([0.0, 0.8, 1.6, 2.4].flatMap { offset in
      project(snapshot, viewport: OverviewViewport(horizontalOffsets: [workspace.id: offset])).workspaces[0].windows.map(\.windowID)
    })
    #expect(visibleWindowIDs == Set(windowIDs))
  }

  @Test
  func `Projection reports windows hidden on each side of the strip`() {
    let windowIDs = (1...8).map { WindowID(rawValue: UInt64($0)) }
    let workspace = Workspace(id: WorkspaceID(rawValue: "terminals"),
      columns: windowIDs.map { Column(window: $0, width: .fraction(0.8)) })
    let snapshot = makeSnapshot(workspaces: [workspace],
      windows: Dictionary(uniqueKeysWithValues: windowIDs.map { ($0, Window(id: $0, appID: "terminal", title: "terminal", frame: monitorFrame)) }))
    let start = project(snapshot).workspaces[0]
    let middle = project(snapshot, viewport: OverviewViewport(horizontalOffsets: [workspace.id: 2])).workspaces[0]
    #expect(start.hiddenTiledWindowCountBefore == 0)
    #expect(start.hiddenTiledWindowCountAfter > 0)
    #expect(middle.hiddenTiledWindowCountBefore > 0)
    #expect(middle.hiddenTiledWindowCountAfter < start.hiddenTiledWindowCountAfter)
  }

  @Test
  func `Projection interpolation follows reordered windows`() throws {
    let workspaceID = WorkspaceID(rawValue: "dev")
    let first = WindowID(rawValue: 1)
    let second = WindowID(rawValue: 2)
    func card(_ windowID: WindowID, x: Double, column: Int) -> OverviewWindowProjection {
      OverviewWindowProjection(
        windowID: windowID,
        frame: Rect(x: x, y: 0, width: 100, height: 100),
        layer: .tiled(columnIndex: column, windowIndex: 0),
        isNativeFullscreen: false,
        canDrag: true
      )
    }
    func projection(_ windows: [OverviewWindowProjection]) -> OverviewProjection {
      OverviewProjection(
        monitorID: monitorID,
        workspaces: [
          OverviewWorkspaceProjection(
            workspaceID: workspaceID,
            frame: monitorFrame,
            windows: windows
          )
        ]
      )
    }
    let source = projection([
      card(first, x: 0, column: 0),
      card(second, x: 100, column: 1),
    ])
    let target = projection([
      card(second, x: 0, column: 0),
      card(first, x: 100, column: 1),
    ])

    #expect(overviewProjectionReordersExistingCards(from: source, to: target))
    #expect(!overviewProjectionReordersExistingCards(from: source, to: source))
    #expect(!overviewProjectionReordersExistingCards(from: source, to: projection([
      card(first, x: -50, column: 0), card(second, x: 50, column: 1)
    ]))) // Scrolling has its own timeline.

    let middle = interpolateOverviewProjection(from: source, to: target, progress: 0.5)
    let windows = try #require(middle.workspaces.first?.windows)
    let movedFirst = try #require(windows.first(where: { $0.windowID == first }))
    let movedSecond = try #require(windows.first(where: { $0.windowID == second }))

    #expect(movedFirst.frame.x == 50)
    #expect(movedSecond.frame.x == 50)
    #expect(movedFirst.layer == .tiled(columnIndex: 1, windowIndex: 0))

    let returning = interpolateOverviewProjection(
      from: target,
      to: source,
      progress: 0.5,
      foregroundWindowID: first
    )
    #expect(
      returning.hitTest(OverviewPoint(x: 50, y: 50))
        == .window(windowID: first, monitorID: monitorID, workspaceID: workspaceID)
    )
  }

  @Test
  func `Projection interpolation follows a window between workspaces`() throws {
    let firstWorkspace = WorkspaceID(rawValue: "1")
    let secondWorkspace = WorkspaceID(rawValue: "2")
    let windowID = WindowID(rawValue: 1)
    let card = OverviewWindowProjection(
      windowID: windowID,
      frame: Rect(x: 0, y: 0, width: 100, height: 100),
      layer: .tiled(columnIndex: 0, windowIndex: 0),
      isNativeFullscreen: false,
      canDrag: true
    )
    let source = OverviewProjection(
      monitorID: monitorID,
      workspaces: [
        OverviewWorkspaceProjection(
          workspaceID: firstWorkspace,
          frame: Rect(x: 0, y: 0, width: 100, height: 100),
          windows: [card]
        ),
        OverviewWorkspaceProjection(
          workspaceID: secondWorkspace,
          frame: Rect(x: 0, y: 100, width: 100, height: 100),
          windows: []
        ),
      ]
    )
    let target = OverviewProjection(
      monitorID: monitorID,
      workspaces: [
        OverviewWorkspaceProjection(
          workspaceID: firstWorkspace,
          frame: Rect(x: 0, y: 0, width: 100, height: 100),
          windows: []
        ),
        OverviewWorkspaceProjection(
          workspaceID: secondWorkspace,
          frame: Rect(x: 0, y: 100, width: 100, height: 100),
          windows: [
            OverviewWindowProjection(
              windowID: windowID,
              frame: Rect(x: 0, y: 100, width: 100, height: 100),
              layer: card.layer,
              isNativeFullscreen: false,
              canDrag: true
            )
          ]
        ),
      ]
    )

    let middle = interpolateOverviewProjection(
      from: source,
      to: target,
      progress: 0.5,
      foregroundWindowID: windowID
    )
    let start = interpolateOverviewProjection(
      from: source,
      to: target,
      progress: 0,
      foregroundWindowID: windowID
    )

    #expect(middle.workspaces[1].windows[0].frame.y == 50)
    #expect(
      start.hitTest(OverviewPoint(x: 50, y: 50))
        == .window(
          windowID: windowID,
          monitorID: monitorID,
          workspaceID: secondWorkspace
        )
    )
  }

  @Test
  func `A new workspace opens from its gap and the dropped card flies from the pointer`() {
    let (above, inserted, below) = (WorkspaceID(rawValue: "1"), WorkspaceID(rawValue: "new"), WorkspaceID(rawValue: "2"))
    let windowID = WindowID(rawValue: 1)
    func strip(_ id: WorkspaceID, y: Double, windows: [OverviewWindowProjection] = []) -> OverviewWorkspaceProjection {
      OverviewWorkspaceProjection(workspaceID: id, frame: Rect(x: 0, y: y, width: 100, height: 80), windows: windows)
    }
    let card = OverviewWindowProjection(
      windowID: windowID, frame: Rect(x: 10, y: 110, width: 50, height: 60),
      layer: .tiled(columnIndex: 0, windowIndex: 0), isNativeFullscreen: false, canDrag: true)
    let source = OverviewProjection(monitorID: monitorID, workspaces: [strip(above, y: 0), strip(below, y: 100)])
      .placing(card, at: Rect(x: 30, y: 85, width: 50, height: 60))
    let target = OverviewProjection(
      monitorID: monitorID, workspaces: [strip(above, y: -50), strip(inserted, y: 50, windows: [card]), strip(below, y: 150)])

    let start = interpolateOverviewProjection(from: source, to: target, progress: 0, foregroundWindowID: windowID)
    #expect(start.workspaces[1].frame == Rect(x: 0, y: 90, width: 100, height: 0))
    #expect(start.workspaces[1].windows[0].frame == Rect(x: 30, y: 85, width: 50, height: 60))
    #expect(interpolateOverviewProjection(from: source, to: target, progress: 1, foregroundWindowID: windowID)
      .workspaces.map(\.frame) == target.workspaces.map(\.frame))
  }

  @Test
  func `A tabbed column shows its selected tab, and a drop on it adds a tab`() {
    let ids = (1...3).map { WindowID(rawValue: $0) }
    let workspace = Workspace(id: WorkspaceID(rawValue: "1"), columns: [
      Column(windows: [ids[0], ids[1]], focusedWindow: 1, width: .fraction(0.5), display: .tabbed),
      Column(window: ids[2], width: .fraction(0.5)),
    ])
    let snapshot = makeSnapshot(workspaces: [workspace],
      windows: Dictionary(uniqueKeysWithValues: ids.map { ($0, Window(id: $0, appID: "app", title: "window", frame: monitorFrame)) }))
    let projection = project(snapshot)
    let cards = projection.workspaces[0].windows
    #expect(cards.map(\.windowID) == [ids[1], ids[2]])
    #expect(cards.map(\.tabs) == [[ids[0], ids[1]], []])
    // The opening and closing animation keeps the tabs on the card.
    let animated = interpolateOverviewProjection(from: projection, to: projection, progress: 0.5)
    #expect(animated.workspaces[0].windows.map(\.tabs) == cards.map(\.tabs))
    let tab = cards[0].frame
    #expect(overviewDropTarget(at: OverviewPoint(x: tab.x + tab.width / 2, y: tab.y + 1),
      sourceWindowID: ids[2], projection: projection, snapshot: snapshot)
      == .stack(monitorID: monitorID, workspaceID: workspace.id, columnIndex: 0, windowIndex: 2))
    let selected = project(snapshot, shownTab: ids[0])
    #expect(selected.workspaces[0].windows.map(\.windowID) == [ids[0], ids[2]])
    // The dragged tab has left: its column shows the remaining tab.
    let dragging = project(snapshot, shownTab: ids[1], draggedWindow: ids[1])
    #expect(dragging.workspaces[0].windows.map(\.windowID) == [ids[0], ids[2]])
    #expect(dragging.workspaces[0].windows.map(\.tabs) == [[ids[0]], []])
  }

  @Test
  func `Drop target distinguishes stacks and new columns`() {
    let (first, second) = (WindowID(rawValue: 1), WindowID(rawValue: 2))
    let workspace = Workspace(id: WorkspaceID(rawValue: "1"),
      columns: [Column(windows: [first, second], focusedWindow: 0, width: .fraction(0.5))])
    let snapshot = makeSnapshot(workspaces: [workspace], windows: [
      first: Window(id: first, appID: "app", title: "window", frame: monitorFrame, floating: true, forceTiling: true),
      second: Window(id: second, appID: "app", title: "window", frame: monitorFrame),
    ])
    let projection = project(snapshot)
    let firstCard = projection.workspaces[0].windows[0].frame
    let card = projection.workspaces[0].frame
    let cases: [(OverviewPoint, OverviewDropTarget)] = [
      (OverviewPoint(x: firstCard.x + firstCard.width / 2, y: firstCard.y + firstCard.height - 1),
        .stack(monitorID: monitorID, workspaceID: workspace.id, columnIndex: 0, windowIndex: 1)),
      (OverviewPoint(x: firstCard.x + firstCard.width * 0.2, y: firstCard.y + firstCard.height / 2),
        .newColumn(monitorID: monitorID, workspaceID: workspace.id, columnIndex: 0)),
      (OverviewPoint(x: firstCard.x + firstCard.width * 0.8, y: firstCard.y + firstCard.height / 2),
        .newColumn(monitorID: monitorID, workspaceID: workspace.id, columnIndex: 1)),
      (OverviewPoint(x: card.x + card.width - 1, y: card.y + 1),
        .newColumn(monitorID: monitorID, workspaceID: workspace.id, columnIndex: 1)),
    ]
    for (point, expected) in cases {
      #expect(overviewDropTarget(at: point, sourceWindowID: first, projection: projection, snapshot: snapshot) == expected)
    }
  }

  @Test
  func `Space outside the strips inserts a workspace where Niri does`() {
    let windowID = WindowID(rawValue: 1)
    let workspaces = (0..<3).map { Workspace(id: WorkspaceID(rawValue: "\($0)")) }
    let window = Window(id: windowID, appID: "app", title: "window", frame: monitorFrame)
    func target(_ y: ([Rect]) -> Double, active: Int) -> OverviewDropTarget? {
      let snapshot = makeSnapshot(workspaces: workspaces, active: workspaces[active].id, windows: [windowID: window])
      let projection = project(snapshot, includeOffscreenContent: true)
      let frames = projection.workspaces.map(\.frame)
      return overviewDropTarget(at: OverviewPoint(x: 10, y: y(frames)), sourceWindowID: windowID,
        projection: projection, snapshot: snapshot)
    }
    #expect(target({ $0[0].y - 1 }, active: 0) == .newWorkspace(monitorID: monitorID, index: 0))
    #expect(target({ $0[1].y - 1 }, active: 1) == .newWorkspace(monitorID: monitorID, index: 1))
    #expect(target({ $0[2].y + $0[2].height + 1 }, active: 2) == .newWorkspace(monitorID: monitorID, index: 3))
    let many = (0..<5).map { Workspace(id: WorkspaceID(rawValue: "\($0)")) }
    let culled = makeSnapshot(workspaces: many, active: many[4].id, windows: [windowID: window])
    let culledProjection = project(culled)
    #expect(culledProjection.workspaces.first?.workspaceID != many[0].id)
    #expect(overviewDropTarget(at: OverviewPoint(x: 10, y: culledProjection.workspaces[0].frame.y - 1),
      sourceWindowID: windowID, projection: culledProjection, snapshot: culled) == nil)
  }
}

struct OverviewNeighborTests {
  private func id(_ raw: UInt64) -> WindowID { WindowID(rawValue: raw) }
  private func workspace(_ columns: [[UInt64]], floating: [UInt64] = []) -> Workspace {
    Workspace(id: WorkspaceID(rawValue: "w"),
      columns: columns.map { Column(windows: $0.map(id), focusedWindow: 0, width: .fraction(0.5)) },
      floatingWindows: floating.map(id))
  }

  // closed window, columns before, columns after, expected selection
  @Test(arguments: [
    (2, [[1, 2, 3]], [[1, 3]], 3),
    (3, [[1, 2, 3]], [[1, 2]], 2),
    (2, [[1], [2], [3]], [[1], [3]], 3),
    (3, [[1], [2], [3]], [[1], [2]], 2),
    (1, [[1]], [], nil),
  ] as [(UInt64, [[UInt64]], [[UInt64]], UInt64?)])
  func tiledNeighbor(closed: UInt64, before: [[UInt64]], after: [[UInt64]], expected: UInt64?) {
    #expect(overviewNeighbor(ofClosed: id(closed), in: workspace(before), remaining: workspace(after))
      == expected.map(id))
  }

  @Test func floatingNeighborPrefersFloatingThenTiled() {
    #expect(overviewNeighbor(ofClosed: id(5), in: workspace([[1]], floating: [4, 5]),
      remaining: workspace([[1]], floating: [4])) == id(4))
    #expect(overviewNeighbor(ofClosed: id(5), in: workspace([[1]], floating: [5]),
      remaining: workspace([[1]])) == id(1))
  }
}
