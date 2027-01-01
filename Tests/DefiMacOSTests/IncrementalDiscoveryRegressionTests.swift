import ApplicationServices
import DefiConfig
import DefiModel
import DefiRuntime
import Synchronization
import Testing
@testable import DefiMacOS
@testable import DefiUI

struct IncrementalDiscoveryRegressionTests {
  @MainActor private func fixture() -> (MacOSPlatform, DiscoveryReadFixture, Window, AXUIElement) {
    let platform = makeTestPlatform()
    let engine = platform.snapshotEngine
    let reads = DiscoveryReadFixture()
    reads.revealsNewWindow = false
    reads.failsProcess = nil
    let element = AXUIElementCreateApplication(-61001)
    let window = Window(id: WindowID(rawValue: 4101), appID: "measurement", title: "known", frame: reads.frame,
      role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: 41, floating: true, floatingOrigin: .configured)
    reads.windowLists = [41: [element]]
    reads.windowsByHash = [CFHash(element): window]
    engine.discoveryMeasurementAccess = reads.access()
    engine.primeCachedWindows(
      processIDs: [41], appID: { _ in "measurement" }, windows: [window],
      elementsByID: [window.id: element], applicationWindows: [41: [element]]
    )
    engine.overviewPresentationActive = true
    engine.retainedWindowDeadlines = [window.id: 1]
    return (platform, reads, window, element)
  }

  @MainActor @Test(arguments: [false, true])
  func failedReadsAreDeliveredOnce(preparedFullRead: Bool) {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    reads.failsProcess = 41
    var access = reads.access()
    access.windowAttributes = { _, _ in
      reads.state.withLock { $0.attributeCalls += 1 }
      return AXWindowAttributes(minimized: nil, frame: nil, title: "", role: nil, subrole: nil)
    }
    engine.discoveryMeasurementAccess = access
    let prepared = preparedFullRead ? engine.prepareWindowAttributes(processIDs: [41])
      : (attributes: [:], owners: [:], applications: [:])
    let result = engine.testDiscoverWindows(
      config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
      incrementalProcessIDs: [41], forceWindowListRefresh: true,
      preparedWindowAttributes: prepared.attributes, preparedTransientOwnerWindowIDs: prepared.owners,
      preparedApplicationWindows: prepared.applications,
      publicCGWindows: { [.test(id: 4101, processID: 41, title: window.title, frame: window.frame)] }
    )
    #expect(reads.state.withLock { $0.listCalls[41] } == 1)
    #expect(reads.state.withLock { $0.attributeCalls } == 1)
    #expect(result.windows.map(\.id) == [window.id])
    #expect(result.nextRetainedWindowIDs == [window.id])
    #expect(result.nextElements[window.id] != nil)
  }

  @MainActor @Test func removedCachedWindowHasNoPreparedAttributeRead() {
    let (platform, reads, _, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    reads.windowLists = [41: []]
    let result = engine.testDiscoverWindows(incrementalProcessIDs: [41], forceWindowListRefresh: true)
    #expect(reads.state.withLock { $0.listCalls[41] } == 1)
    #expect(reads.state.withLock { $0.attributeCalls } == 0)
    #expect(result.windows.isEmpty)
  }

  @MainActor @Test(arguments: [false, true])
  func invalidatedPreparedDeliveryIsDropped(inputChanged: Bool) {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    let touched = Mutex(false)
    var access = reads.access()
    let base = access.windowAttributes
    access.windowAttributes = { element, pid in
      let first = touched.withLock { flag in let previous = flag; flag = true; return !previous }
      if first {
        if inputChanged { engine.userInputTracker.recordCapturedCommand(at: 99) }
        else { engine.recordObservation(.frame, processID: pid, windowID: window.id) }
      }
      return base(element, pid)
    }
    engine.discoveryMeasurementAccess = access
    let prepared = engine.prepareIncrementalDiscoveryReads(processIDs: [41], listProcessIDs: [],
      windowListRefreshProcessIDs: [], frameRefreshWindowIDs: [window.id], explicitlyDestroyedWindowIDs: [],
      shouldReadProcess: { _ in true })
    #expect(prepared.attributes.isEmpty)
    #expect(reads.state.withLock { $0.attributeCalls } == 1)
  }
  @MainActor @Test func failedOwnerLookupDoesNotRepeatItsPreparedRead() {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    var access = reads.access()
    let base = access.windowAttributes
    access.windowAttributes = { element, pid in
      let attributes = base(element, pid)
      return AXWindowAttributes(minimized: attributes.minimized, frame: attributes.frame, title: attributes.title,
        role: attributes.role, subrole: attributes.subrole, modal: true)
    }
    engine.discoveryMeasurementAccess = access
    let result = engine.testDiscoverWindows(
      config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
      incrementalProcessIDs: [41], frameRefreshWindowIDs: [window.id],
      publicCGWindows: { [.test(id: 4101, processID: 41, title: window.title, frame: window.frame)] }
    )
    #expect(result.windows.map(\.id) == [window.id])
    #expect(reads.state.withLock { $0.attributeCalls } == 1)
    #expect(reads.state.withLock { $0.relationshipCalls } == 1)
    #expect(engine.transientOwnerResolutionAttempts[window.id] == 1)

    // The next lookup reads that app alone, at its deadline.
    engine.transientOwnerResolutionRetryAfter[window.id] = 1_000
    #expect(engine.nextProcessWindowRetryAt(now: 900) == 1_000)
    #expect(engine.dueProcessWindowRetryIDs(now: 999).isEmpty)
    #expect(engine.dueProcessWindowRetryIDs(now: 1_000) == [41])
  }

  @MainActor @Test func nonBatchedPreparationKeepsRelationshipsOnly() {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    engine.multipleAttributeReadsSupportedByProcess = [41: false]
    let prepared = engine.prepareWindowAttributes(processIDs: [41])
    #expect(prepared.attributes.isEmpty)
    #expect(reads.state.withLock { $0.attributeCalls } == 0)
    #expect(reads.state.withLock { $0.relationshipCalls } == 1)
    #expect(reads.state.withLock { $0.listCalls[41] } == 1)
    let result = engine.testDiscoverWindows(
      config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
      incrementalProcessIDs: [41], forceWindowListRefresh: true,
      preparedWindowAttributes: prepared.attributes, preparedTransientOwnerWindowIDs: prepared.owners,
      preparedApplicationWindows: prepared.applications,
      publicCGWindows: { [.test(id: 4101, processID: 41, title: window.title, frame: window.frame)] }
    )
    #expect(result.windows.map(\.id) == [window.id])
    #expect(reads.state.withLock { $0.attributeCalls } == 1)
    #expect(reads.state.withLock { $0.relationshipCalls } == 1)
    #expect(reads.state.withLock { $0.listCalls[41] } == 1)
  }

  @MainActor @Test(arguments: [false, true])
  func deferredNonBatchedProcessPerformsNoReads(fullPreparation: Bool) {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    engine.multipleAttributeReadsSupportedByProcess = [41: false]
    var admissions = 0
    let eligible: (pid_t) -> Bool = { _ in admissions += 1; return false }
    if fullPreparation { _ = engine.prepareWindowAttributes(processIDs: [41], shouldReadProcess: eligible) }
    else {
      let result = engine.testDiscoverWindows(
        incrementalProcessIDs: [41], forceWindowListRefresh: true, shouldReadProcess: eligible
      )
      #expect(result.windows.map(\.id) == [window.id])
    }
    #expect(admissions == 1)
    #expect(reads.state.withLock { $0.attributeCalls } == 0)
    #expect(reads.state.withLock { $0.relationshipCalls } == 0)
    #expect(reads.state.withLock { $0.listCalls.values.reduce(0, +) } == 0)
  }

  @MainActor @Test func singleProcessSnapshotPreservesUnobservedCachedGeometry() {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    let siblingElement = AXUIElementCreateApplication(-61002)
    let sibling = Window(id: WindowID(rawValue: 4102), appID: "measurement", title: "sibling",
      frame: Rect(x: 500, y: 20, width: 400, height: 300), role: kAXWindowRole,
      subrole: kAXStandardWindowSubrole, processID: 41, floating: true, floatingOrigin: .configured)
    engine.elements[sibling.id] = siblingElement
    engine.processIDs[sibling.id] = 41
    engine.lastApplicationWindowElements[41, default: []].append(siblingElement)
    engine.lastSnapshotWindows.append(sibling)
    let cg = [CGWindowRecord(id: 4101, processID: 41, layer: 0, title: "known",
      frame: Rect(x: 10, y: 20, width: 400, height: 300), isOnscreen: true),
      CGWindowRecord(id: 4102, processID: 41, layer: 0, title: "sibling",
        frame: Rect(x: 500, y: 20, width: 400, height: 300), isOnscreen: true)]
    var access = reads.access()
    access.snapshotCGWindows = { cg }
    access.nativeFocus = { _ in nil }
    engine.discoveryMeasurementAccess = access
    engine.publishCGWindowInventory(CGWindowInventory(records: cg, generation: 0,
      capturedAt: ProcessInfo.processInfo.systemUptime))
    engine.recordObservation(.frame, processID: 41, windowID: window.id)
    let snapshot = engine.snapshot(config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
      forceFullWindowRefresh: false, forceWindowListRefresh: false, forceApplicationInventoryRefresh: false)
    let observed = snapshot.windows.sorted { $0.id.rawValue < $1.id.rawValue }
    #expect(observed.map { $0.id.rawValue } == [4101, 4102])
    #expect(observed.map(\.frame) == [Rect(x: 10, y: 20, width: 400, height: 300),
      Rect(x: 500, y: 20, width: 400, height: 300)])
    #expect(observed.map(\.title) == ["known", "sibling"])
    #expect(observed.map { $0.processID } == [41, 41])
    #expect(observed.allSatisfy { $0.floating && $0.floatingOrigin == .configured })
    #expect(reads.state.withLock { $0.attributeCalls } == 1)
    engine.recordObservation(.frame, processID: 41)
    let processWide = engine.snapshot(config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
      forceFullWindowRefresh: false, forceWindowListRefresh: false, forceApplicationInventoryRefresh: false)
    #expect(processWide.windows.map(\.id.rawValue).sorted() == [4101, 4102])
    #expect(reads.state.withLock { $0.attributeCalls } == 3, "A process-wide frame event reads each of its windows")
    #expect(reads.state.withLock { $0.listCalls.values.reduce(0, +) } == 0)
    #expect(reads.state.withLock { $0.relationshipCalls } == 0)
  }

  enum Departure: CaseIterable { case minimized, minimizedAndUnlisted, applicationHidden }

  @MainActor @Test(arguments: Departure.allCases, [false, true])
  func minimizedAndHiddenApplicationWindowsAreReportedUntilTheyReturnOrClose(departure: Departure, besideFullscreen: Bool) {
    let (platform, reads, window, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    var away = false
    let minimizes = Mutex(false)
    let records = Mutex([CGWindowRecord.test(id: 4101, processID: 41, title: window.title, frame: window.frame)])
    var access = reads.access()
    let listed = access.applicationWindows
    access.applicationWindows = { element, pid in
      departure == .minimizedAndUnlisted && minimizes.withLock { $0 } ? [] : listed(element, pid)
    }
    access.cachedWindowState = { _ in (.success, minimizes.withLock { $0 }) }
    access.windowAttributes = { _, _ in
      AXWindowAttributes(minimized: minimizes.withLock { $0 }, frame: window.frame, title: window.title,
        role: kAXWindowRole, subrole: kAXStandardWindowSubrole)
    }
    access.snapshotCGWindows = { records.withLock { $0 } }
    access.nativeFocus = { _ in nil }
    engine.discoveryMeasurementAccess = access
    engine.readApplicationFacts = { _, _ in
      RunningApplicationFacts(terminated: false, regular: true, hidden: departure == .applicationHidden && away,
        bundleIdentifier: "measurement", localizedName: "Measurement")
    }
    func snapshot(away isAway: Bool) -> DesktopSnapshot {
      if besideFullscreen { engine.nativeFullscreenExitDeadlines = [WindowID(rawValue: 4199): .infinity] }
      away = isAway
      minimizes.withLock { $0 = isAway && departure != .applicationHidden }
      engine.recordObservation(.applicationVisibility, processID: 41)
      return engine.snapshot(config: Config(rules: [Rule(appID: "measurement", window: .forceFloating)]),
        forceFullWindowRefresh: false, forceWindowListRefresh: true, forceApplicationInventoryRefresh: false)
    }

    #expect(snapshot(away: false).hiddenWindowIDs.isEmpty)
    for _ in 1...2 {
      let hidden = snapshot(away: true)
      #expect(hidden.windows.isEmpty && hidden.hiddenWindowIDs == [window.id])
      #expect(hidden.nativeFullscreenWindowIDs.isEmpty != besideFullscreen && !hidden.pendingWindowIDs.contains(window.id))
    }
    let returned = snapshot(away: false)
    #expect(returned.windows.map(\.id) == [window.id] && returned.hiddenWindowIDs.isEmpty)

    #expect(snapshot(away: true).hiddenWindowIDs == [window.id])
    records.withLock { $0 = [] }
    #expect(snapshot(away: true).hiddenWindowIDs.isEmpty, "WindowServer no longer lists it: it closed")
    onNavigationActor { platform.restoreHiddenWindows([window.id]) }
    #expect(snapshot(away: true).hiddenWindowIDs.isEmpty, "It closed while Defi was stopped")
  }

  /// Discussion #790: another desktop of Mission Control shows, then the first one again.
  @MainActor @Test(arguments: [false, true], [false, true])
  func windowsKeepTheirPlacesWhileAnotherDesktopShows(stillSliding: Bool, sameApp: Bool) throws {
    let (platform, reads, _, _) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    let elements = (0..<5).map { AXUIElementCreateApplication(-61010 - pid_t($0)) }
    // Four windows on the first desktop, and one on the second, maybe of the same app and at the same frame.
    let all = (0..<5).map {
      Window(id: WindowID(rawValue: 4110 + UInt64($0)), appID: "measurement", title: "window \($0)", frame: reads.frame,
        role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: sameApp && $0 == 4 ? 41 : 41 + pid_t($0))
    }
    let first = Array(all[0..<4]), other = all[4]
    engine.primeCachedWindows(
      processIDs: Set(all.map { $0.processID! }), appID: { _ in "measurement" }, windows: first,
      elementsByID: Dictionary(uniqueKeysWithValues: zip(first.map(\.id), elements)),
      applicationWindows: Dictionary(grouping: zip(all, elements), by: { $0.0.processID! })
        .mapValues { $0.filter { $0.0.id != other.id }.map(\.1) })
    engine.processIDs = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0.processID!) })
    for (window, element) in zip(all, elements) { reads.windowsByHash[CFHash(element)] = window }
    engine.readApplicationFacts = { _, _ in
      RunningApplicationFacts(terminated: false, regular: true, bundleIdentifier: "measurement", localizedName: "Measurement")
    }
    let config = Config(rules: [Rule(appID: "measurement", window: .forceTiled)])
    var state = RuntimeState(config: config)
    state.attachMonitor(MonitorID(rawValue: 1))
    for window in first { try discoverWindow(window, decision: RuleDecision(), state: &state) }
    let active = state.monitors[0].workspaces[0].id
    state.monitors[0].workspaces[0].columns = [Column(windows: [all[0].id, all[1].id], focusedWindow: 1, width: .fraction(0.3)),
      Column(windows: [all[3].id], focusedWindow: 0, width: .fraction(0.9))]
    let inactive = WorkspaceID(rawValue: "second")
    state.monitors[0].workspaces.insert(Workspace(id: inactive, kind: .ordinary,
      columns: [Column(windows: [all[2].id], focusedWindow: 0, width: .fraction(0.7))]), at: 1)
    state.maintainWorkspaceLifecycle()
    let before = state.monitors[0].workspaces.map(\.columns)
    let selected = state.monitors[0].workspaces.map(\.selectedWindowID)
    #expect(selected[0] == all[1].id)

    func show(desktop: UInt64, sliding: Bool = false, unread: Set<WindowID> = [], now: Double) -> DesktopSnapshot {
      reads.state.withLock { $0.now = now }
      let shown = desktop == 1 ? first : [other]
      reads.windowLists = Dictionary(grouping: zip(all, elements), by: { $0.0.processID! }).mapValues {
        $0.filter { window, _ in shown.contains { $0.id == window.id } && !unread.contains(window.id) }.map(\.1)
      }
      var access = reads.access()
      access.nativeFocus = { _ in nil }
      access.cachedWindowState = { _ in (.success, false) }
      access.snapshotCGWindows = {
        all.map { window in
          CGWindowRecord(id: UInt32(window.id.rawValue), processID: window.processID!, layer: 0, title: window.title,
            frame: window.frame, isOnscreen: shown.contains { $0.id == window.id } || sliding && window.id == all[1].id)
        }
      }
      access.spaces = SkyLightSpaceObserver(
        displaySpaces: { [SkyLightDisplaySpace(displayUUID: "A", currentSpaceType: 0, currentSpaceID: desktop, desktopSpaceIDs: [1, 2])] },
        spaceType: { _ in 0 }, displayUUID: { _ in "A" }, spaceIDsForWindow: { $0 == 4114 ? [2] : [1] })
      engine.discoveryMeasurementAccess = access
      for window in all { engine.recordObservation(.windows, processID: window.processID) }
      let snapshot = engine.snapshot(config: config, forceFullWindowRefresh: false, forceWindowListRefresh: true)
      reconcileWindows(snapshot.windows, config: config, windowIDReplacements: snapshot.windowIDReplacements,
        explicitlyRemovedWindowIDs: snapshot.explicitlyDestroyedWindowIDs, pendingWindowIDs: snapshot.pendingWindowIDs,
        hiddenWindowIDs: snapshot.hiddenWindowIDs, state: &state)
      return snapshot
    }
    for round in 0..<2 {
      let start = Double(round) * 10
      _ = show(desktop: 2, sliding: stillSliding, now: start + 1)
      #expect(Set(state.windows.keys) == [other.id], "The other windows leave together, without waiting")
      _ = show(desktop: 2, now: start + 5)
      #expect(Set(state.windows.keys) == [other.id])
      #expect(state.monitors[0].workspaces.first { $0.id == active }?.columns.map(\.windows) == [[other.id]], "No gap")
      _ = show(desktop: 1, unread: [all[0].id, all[2].id], now: start + 7)
      #expect(state.windows.isEmpty, "They come back together, not as their apps are read")
      #expect(engine.nextProcessWindowRetryAt(now: start + 7) == start + 7.05)
      _ = show(desktop: 1, now: start + 7.05)
      #expect(state.monitors[0].workspaces.map(\.columns) == before)
      #expect(state.monitors[0].workspaces.map(\.selectedWindowID) == selected)
    }
    _ = show(desktop: 2, now: 21)
    _ = show(desktop: 1, unread: [all[3].id], now: 25)
    #expect(state.windows.isEmpty)
    engine.unresponsiveRetries[44] = (1, 25.2)
    #expect(engine.dueProcessWindowRetryIDs(now: 25.1).isDisjoint(with: [44]), "A hung app keeps its own retry")
    #expect(engine.dueProcessWindowRetryIDs(now: 25.2).contains(44))
    _ = show(desktop: 1, unread: [all[3].id], now: 26)
    #expect(Set(state.windows.keys) == Set(first.dropLast().map(\.id)), "An app that does not answer holds nothing back")
    _ = show(desktop: 1, now: 27)
    #expect(state.monitors[0].workspaces.map(\.columns) == before)
  }

  /// Issue #583: the desktop's windows are unlisted during a video's fullscreen, and an app too busy to
  /// answer as it ends still has only that empty list cached.
  @MainActor @Test(arguments: [true, false])
  func slowNeighborKeepsItsPlaceWhenVideoFullscreenEnds(closesInstead: Bool) throws {
    let (platform, reads, browser, element) = fixture()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    let tiledBrowser = {
      var window = browser
      (window.floating, window.floatingOrigin) = (false, nil)
      return window
    }()
    let slowElement = AXUIElementCreateApplication(-61002)
    let slow = Window(id: WindowID(rawValue: 4102), appID: "measurement", title: "slow", frame: reads.frame,
      role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: 42)
    engine.primeCachedWindows(
      processIDs: [41, 42], appID: { _ in "measurement" }, windows: [tiledBrowser, slow],
      elementsByID: [browser.id: element, slow.id: slowElement], applicationWindows: [41: [element], 42: [slowElement]]
    )
    engine.processIDs = [browser.id: 41, slow.id: 42]
    reads.windowsByHash[CFHash(slowElement)] = slow
    let config = Config()
    var state = RuntimeState(config: config)
    state.attachMonitor(MonitorID(rawValue: 1))
    for window in [tiledBrowser, slow] { try discoverWindow(window, decision: RuleDecision(), state: &state) }
    let stack = Column(windows: [browser.id, slow.id], focusedWindow: 0, width: .fraction(0.5))
    state.monitors[0].workspaces[0].columns = [stack]

    func snap(desktopShown: Bool, listed slowIsListed: Bool = true) {
      var access = reads.access()
      access.nativeFocus = { _ in nil }
      access.snapshotCGWindows = {
        (slowIsListed ? [tiledBrowser, slow] : [tiledBrowser]).map {
          CGWindowRecord(id: UInt32($0.id.rawValue), processID: $0.processID!, layer: 0, title: $0.title,
            frame: $0.frame, isOnscreen: desktopShown)
        }
      }
      engine.discoveryMeasurementAccess = access
      engine.recordObservation(.windows, processID: 42)
      let snapshot = engine.snapshot(config: config, forceFullWindowRefresh: false, forceWindowListRefresh: true)
      reconcileWindows(snapshot.windows, config: config, nativeFullscreenWindowIDs: snapshot.nativeFullscreenWindowIDs,
        explicitlyRemovedWindowIDs: snapshot.explicitlyDestroyedWindowIDs,
        pendingWindowIDs: snapshot.pendingWindowIDs, state: &state)
    }
    reads.windowLists = [41: [element], 42: []]
    for now in [0.0, 1] {
      engine.nativeFullscreenExitDeadlines = [browser.id: .infinity]
      reads.state.withLock { $0.now = now }
      snap(desktopShown: false)
    }
    #expect(state.nativeFullscreenWindowIDs == [browser.id])
    #expect(engine.lastSnapshotWindows.map(\.id) == [browser.id])
    reads.failsProcess = 42
    for _ in 1...3 { snap(desktopShown: true) }
    #expect(state.nativeFullscreenWindowIDs.isEmpty)
    #expect(engine.lastSnapshotWindows.contains { $0.id == slow.id }, "The overlay draws the windows of the last snapshot")
    #expect(state.monitors[0].workspaces[0].columns.map { $0.windows } == [stack.windows])

    if closesInstead {
      snap(desktopShown: true, listed: false)
      #expect(state.monitors[0].workspaces[0].columns.map { $0.windows } == [[browser.id]])
    } else {
      reads.failsProcess = nil
      reads.windowLists = [41: [element], 42: [slowElement]]
      snap(desktopShown: true)
      #expect(engine.lastSnapshotWindows.contains { $0.id == slow.id })
      #expect(state.monitors[0].workspaces[0].columns.map { $0.windows } == [stack.windows])
    }
  }

  @MainActor @Test func inventoryRefreshReadsCachedProcessOnce() {
    let processID: pid_t = 61_003
    let platform = makeTestPlatform()
    let engine = platform.snapshotEngine
    defer { withExtendedLifetime(platform) {} }
    let reads = DiscoveryReadFixture()
    reads.revealsNewWindow = false
    reads.failsProcess = nil
    let element = AXUIElementCreateApplication(-61002)
    let window = Window(id: WindowID(rawValue: 4102), appID: "measurement", title: "cached", frame: reads.frame,
      role: kAXWindowRole, subrole: kAXStandardWindowSubrole, processID: processID)
    reads.windowLists = [processID: [element]]
    reads.windowsByHash = [CFHash(element): window]
    var access = reads.access()
    access.runningProcessIDs = { [processID] }
    engine.discoveryMeasurementAccess = access
    engine.primeCachedWindows(
      processIDs: [processID], appID: { _ in "measurement" }, windows: [window],
      elementsByID: [window.id: element], applicationWindows: [processID: [element]]
    )
    engine.applications = [processID: AXUIElementCreateApplication(processID)]
    engine.overviewPresentationActive = true
    let result = engine.testDiscoverWindows(
      incrementalProcessIDs: [], forceApplicationInventoryRefresh: true,
      publicCGWindows: { [.test(id: 4102, processID: processID, title: window.title, frame: window.frame)] }
    )
    #expect(result.windows.map(\.id) == [window.id])
    #expect(reads.state.withLock { $0.listCalls[processID] } == 1)
  }

}
