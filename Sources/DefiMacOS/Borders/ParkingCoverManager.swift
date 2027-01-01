import AppKit
import DefiCore
import DefiModel
import Synchronization

/// Draws the wallpaper over the slivers and shadows parked windows leave at the side edges of a display.
/// Only the app that owns a window can turn its shadow off, so a strip of wallpaper goes right above the
/// frontmost parked window, under the visible ones: their shadows still fall on it.
/// An app that comes forward brings its parked windows over that strip, and a frame or two shows them before
/// Defi puts it back: at rest, a guard above every window shows the same pixels, shadows included. It leaves
/// once the stack is right again, or at once when a visible window moves.
@MainActor
final class ParkingCoverManager {
  static let shared = ParkingCoverManager()

  private struct Key: Hashable {
    let display: CGDirectDisplayID
    let edge: ParkingCoverEdge
    /// A panel lives on the Space it was shown on and slides with it, as the parked windows do.
    let space: UInt64
  }

  /// `layout.hide_parked_edges`; off until the daemon starts managing windows.
  var enabled = false {
    didSet {
      guard enabled != oldValue else { return }
      Self.coversNow.store(covers, ordering: .relaxed)
      if enabled { observe(); refreshWallpaper(); watchWallpaper() } else { clear() }
      ParkingEdgeLineManager.shared.refresh()
    }
  }
  /// The windows the layout hides, and what brings buried ones forward; set by the platform.
  var hiddenWindowIDs: () -> Set<WindowID> = { [] }
  var processIDs: () -> [WindowID: pid_t] = { [:] }
  var targetFrames: () -> [WindowID: Rect] = { [:] }
  var raise: ([WindowID]) -> Void = { _ in }

  private var strips: [Key: ParkingCoverStrip] = [:]
  private var wallpapers: [CGDirectDisplayID: ParkingWallpaper] = [:] {
    didSet { Self.coversNow.store(covers, ordering: .relaxed) }
  }
  private var capturing = false, captureAgain = false
  private var updateQueued = false, waitsForLanding = false
  private var observed: Set<WindowID> = []
  private var lastRaise: (windows: [WindowID], at: TimeInterval, count: Int) = ([], 0, 0)
  private var observes = false
  private var wallpaperWatch: Task<Void, Never>?
  private var wallpaperStore: DispatchSourceFileSystemObject?

  /// The covers have a wallpaper to draw: no black line, and no sliver in the motion overlay.
  var covers: Bool { enabled && !wallpapers.isEmpty }
  func covers(_ display: CGDirectDisplayID) -> Bool { enabled && wallpapers[display] != nil }
  nonisolated static let coversNow = Atomic(false)
  var surfaceWindowIDs: Set<CGWindowID> { Set(strips.values.flatMap(\.windowIDs)) }

  private func observe() {
    guard !observes else { return }
    observes = true
    SkyLight.observeStacking { [weak self] windowID, reordered in
      guard let self, enabled else { return }
      if reordered, currentHidden().contains(WindowID(rawValue: UInt64(windowID))) { expectBuried() }
      // A buried window Defi raises does not take the focus.
      if reordered, !(liftIsBrief && brought.windows.contains(WindowID(rawValue: UInt64(windowID)))) {
        focusMoves(to: WindowID(rawValue: UInt64(windowID)))
      }
      // Nothing else tells where a window Defi does not manage went.
      let unmanaged = processIDs()[WindowID(rawValue: UInt64(windowID))] == nil
      if unmanaged, !reordered { standsDownUntil = ProcessInfo.processInfo.systemUptime + 0.15 }
      if reordered || unmanaged || currentHidden().contains(WindowID(rawValue: UInt64(windowID))) || ProcessInfo.processInfo.systemUptime < landedAt + 0.15 {
        update()
      } else {
        changedSinceApplied = true
        rearmGuards()
      }
    }
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { Self.shared.watchWallpaper() } }
    let store = URL.applicationSupportDirectory.appending(path: "com.apple.wallpaper/Store")
    let descriptor = open(store.path(percentEncoded: false), O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { Self.shared.watchWallpaper() } }
    source.setCancelHandler { close(descriptor) }
    source.activate()
    wallpaperStore = source
  }

  /// Defi is quitting: the covers stay to the end, without reading the screen again (see `ScreenReads`).
  func stopReading() {
    reads = false
    screenReads.stop()
    wallpaperWatch?.cancel()
    disarmGuards()
    dropGuards()
  }
  private var reads = true

  /// At once, or as a running motion lands: the window list waits on a WindowServer transaction,
  /// which stalls the motion, and nothing shows under the overlay meanwhile.
  func update() {
    guard enabled else { return }
    if RibbonProxyStore.shared.isMoving {
      rearmGuards()
      guard !waitsForLanding else { return }
      waitsForLanding = true
      Task { @MainActor in
        await RibbonProxyStore.shared.untilStill()
        waitsForLanding = false
        update()
      }
      return
    }
    guard !updateQueued else { return }
    updateQueued = true
    // At once after a quiet moment; events come in bursts, and each pass lists every window.
    let wait = max(0, appliedAt + 0.016 - ProcessInfo.processInfo.systemUptime)
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
      updateQueued = false
      apply()
    }
  }
  private var appliedAt: TimeInterval = 0, changedSinceApplied = false

  /// A window left the screen: the next layout looks at them all.
  func windowLeft() { changedSinceApplied = true }

  /// The motion overlay is about to lift: the covers go in place under it first.
  func settle() async {
    guard enabled, !RibbonProxyStore.shared.isMoving else { return }
    apply()
    // The cover hides the shadow of a visible window left under a parked one.
    // macOS can hold a read for minutes, and the overlay is over the windows until this returns.
    if leavesBuried { _ = await ribbonProxyWait(atMost: 0.1) { await self.drawGuards(priority: .userInitiated) } }
    CATransaction.flush()
  }

  private func apply() {
    guard enabled, !RibbonProxyStore.shared.isMoving else { return update() }
    appliedAt = ProcessInfo.processInfo.systemUptime
    changedSinceApplied = false
    let hidden = currentHidden(), managed = Set(processIDs().keys)
    let own = surfaceWindowIDs, ownProcessID = getpid()
    var stack: [ParkingStackWindow] = [], order: [CGWindowID] = [], rings: [CGRect] = []
    var missionControl = false, ownFrames: [CGWindowID: CGRect] = [:]
    for window in screenWindows() {
      let number = window.id, frame = window.frame
      // Its Spaces bar: see `missionControlIsShown`.
      if window.layer > 0, !missionControl, wallpapers.values.contains(where: {
        abs(frame.width - $0.display.width) <= 2 && frame.height < $0.display.height / 2
      }) {
        missionControl = isWindowManager(window.processID)
      }
      guard window.layer == NSWindow.Level.normal.rawValue, window.alpha > 0.01 else { continue }
      if own.contains(number) { order.append(number); ownFrames[number] = CGRect(frame); continue }
      let id = WindowID(rawValue: UInt64(number))
      // Defi's rings and rails hug a window that counts by itself.
      guard managed.contains(id) || window.processID != ownProcessID else {
        if frame.width > 4 { rings.append(CGRect(frame)) }
        continue
      }
      order.append(number)
      stack.append(ParkingStackWindow(
        id: id, frame: frame, hidden: hidden.contains(id) || managed.contains(id) && isParked(frame)))
    }
    let ids = Set(stack.map(\.id))
    if ids != observed {
      observed = ids
      SkyLight.requestEvents(for: Set(ids.compactMap { CGWindowID(exactly: $0.rawValue) }), subscriber: .parkingCover)
    }
    let covers = wallpapers.mapValues { parkingCovers(windows: stack, display: $0.display) }
    let parked = Set(covers.values.flatMap(\.values).flatMap(\.parked))
    let lost = covered.intersection(hidden).intersection(ids).subtracting(parked)
    // Leaving a full-screen Space, macOS shows hidden windows of its app for a moment: no wallpaper over those.
    let away = missionControl || ProcessInfo.processInfo.systemUptime < landsUntil ? [] : stack.filter(\.hidden).map { CGRect($0.frame) }
    for strip in strips.values { strip.leaveRoom(for: away, at: strip.windowID.flatMap { ownFrames[$0] }) }
    guard !waitsForSystem(lost: lost, missionControl) else { return }
    covered = parked
    noteHiddenWindows()
    let now = ProcessInfo.processInfo.systemUptime
    let landed = !isLanding(stack, hidden: hidden)
    // An app may refuse its target.
    if landed || landsUntil <= now {
      if landed, landsUntil > 0 { landedAt = now }
      landsUntil = 0
      coming = []
    }
    let spaces = parkingCoverSpaces()
    var shown: Set<Key> = [], buried: [WindowID] = []
    var shaded: [Key: Shade] = [:], reach: [Key: Shade] = [:]
    for (display, wallpaper) in wallpapers {
      guard let space = spaces(display) else { continue }
      let covers = covers[display] ?? [:]
      for (edge, cover) in covers {
        guard let image = wallpaper.images[edge] else { continue }
        let key = Key(display: display, edge: edge, space: space)
        let strip = strips[key] ?? ParkingCoverStrip(display: wallpaper.display, edge: edge)
        strips[key] = strip
        shown.insert(key)
        strip.draw(cover, image: image, on: wallpaper.display, coming: coming)
        strip.order(cover, in: order)
        let area = CGRect(cover.area)
        let parkedFrames = stack.filter { cover.parked.contains($0.id) }.map { CGRect($0.frame) }
        reach[key] = Shade(area: area, openings: stack.filter { !$0.hidden }.map { CGRect($0.frame) }.filter(area.intersects), windows: [],
          parked: cover.parked.compactMap { CGWindowID(exactly: $0.rawValue) }, parkedFrames: parkedFrames, front: [])
        if !cover.buried.isEmpty {
          // Those behind the visible window leave it alone.
          let front = stack.firstIndex { $0.id == cover.buried.last } ?? 0, parked = Set(cover.parked)
          let shading = stack[..<front].map(\.id).filter(parked.contains)
          shaded[key] = Shade(area: area, openings: cover.openings.map { CGRect($0) }, windows: cover.buried.reversed().compactMap { CGWindowID(exactly: $0.rawValue) },
            parked: shading.compactMap { CGWindowID(exactly: $0.rawValue) }, parkedFrames: parkedFrames,
            front: stack[..<front].filter { !$0.hidden }.map { CGRect($0.frame) })
        }
        for id in cover.buried where managed.contains(id) && !buried.contains(id) { buried.append(id) }
      }
      // An edge is bare for a moment between a window leaving its parking and the next one reaching it.
      for edge in ParkingCoverEdge.allCases where covers[edge] == nil && landsUntil <= now {
        strips[Key(display: display, edge: edge, space: space)]?.hide()
      }
    }
    // Only a window near a cover shows in its picture, shadow included.
    let near = shown.compactMap { strips[$0]?.area?.insetBy(dx: -64, dy: -64) }
    let frames = Dictionary(stack.filter { window in
      !window.hidden && near.contains { $0.intersects(CGRect(window.frame)) }
    }.map { ($0.id, $0.frame) }) { first, _ in first }
    let still = now < landedAt + 0.15 || frames == arrangement.frames
    // Back in front: the light goes, unless its app brings more windows.
    if arrangement.shaded.keys.contains(where: { shaded[$0] == nil }) { expectedUntil = 0 }
    arrangement = Arrangement(
      shown: shown, windows: stack.filter { !$0.hidden }.compactMap { CGWindowID(exactly: $0.id.rawValue) },
      openings: stack.filter { !$0.hidden }.map { CGRect($0.frame) } + rings, frames: frames, shaded: shaded, reach: reach)
    // A new window may still be opening: its shadow is not there yet.
    let known = seen
    seen = Set(order)
    let new = frames.keys.contains { id in CGWindowID(exactly: id.rawValue).map { !known.contains($0) } == true }
    // The parked windows may have come over the cover in the same moment.
    let hold = new && now < landedAt + 0.15 ? 0.05 : 0
    if hold > 0 { for strip in strips.values { strip.open(Array(frames.values.map { CGRect($0) })) } }
    let picture = GuardedPicture(stack: stack, rings: rings, shown: shown, shaded: shaded, coming: coming,
      focused: focused?.window)
    if picture != guardedPicture || hold > 0 || now < landedAt + 0.15 || landsUntil > now {
      guardedPicture = picture
      pictureChangedAt = now
    }
    if pictureChangedAt == now || !shown.allSatisfy({ strips[$0]?.guarded != nil }) {
      rearmGuards(swap: still && !new && now >= standsDownUntil, hold: hold)
    } else if !guardIsArmed, now < pictureChangedAt + 0.6 {
      // Nothing moved since: only a slow app's shadow may still change.
      armGuards(prepares: false)
    }
    leavesBuried = !buried.isEmpty
    if now < expectedUntil { showPrepared() } else { dropPrepared() }
    raiseAgain(buried)
  }
  private var leavesBuried = false

  /// What the guards show, but for shadows: passes come several to a motion, and most find it as it was.
  private struct GuardedPicture: Equatable {
    let stack: [ParkingStackWindow], rings: [CGRect], shown: Set<Key>, shaded: [Key: Shade], coming: [CGRect]
    let focused: WindowID?
  }
  private var guardedPicture: GuardedPicture?, pictureChangedAt: TimeInterval = 0

  /// The hidden set follows a motion by up to 75 ms, once the overlay lifts: only Defi leaves one point of a window.
  private func isParked(_ frame: Rect) -> Bool {
    let shown = wallpapers.values.map { CGRect(frame).intersection(CGRect($0.display)) }.filter { !$0.isEmpty }
    return frame.width > 8 && !shown.isEmpty && shown.allSatisfy { $0.width <= 1.5 }
  }

  /// A hidden window is still on screen, or a shown one still where it was parked.
  private func isLanding(_ stack: [ParkingStackWindow], hidden: Set<WindowID>) -> Bool {
    let targets = targetFrames()
    return stack.contains { window in
      guard hidden.contains(window.id) else {
        return targets[window.id].map { abs($0.x - window.frame.x) > 4 || abs($0.y - window.frame.y) > 4 } == true
      }
      return wallpapers.values.contains {
        let shown = CGRect(window.frame).intersection(CGRect($0.display))
        return shown.width > 4 && shown.height > 4
      }
    }
  }

  /// Mission Control and a full-screen Space sliding in or out move parked windows without Defi: the covers stay
  /// as they are until those are back, which nothing reports.
  private func waitsForSystem(lost: Set<WindowID>, _ missionControl: Bool) -> Bool {
    let now = ProcessInfo.processInfo.systemUptime
    guard missionControl || !lost.isEmpty else { lostSince = nil; return false }
    let since = lostSince ?? now
    lostSince = since
    guard missionControl || now - since < 1 else { return false }
    // The desktop slides with its windows, and the guards would keep the picture of before.
    if !missionControl { disarmGuards(); dropGuards() }
    systemWait?.cancel()
    systemWait = Task { @MainActor in
      try? await Task.sleep(for: .seconds(missionControl ? 0.1 : 0.016))
      if !Task.isCancelled { update() }
    }
    return true
  }
  private var covered: Set<WindowID> = [], lostSince: TimeInterval?
  private var systemWait: Task<Void, Never>?

  /// An app raising its windows one by one buries again the one Defi just raised, so it is asked a few times.
  /// One that refuses keeps its window cut out of the cover.
  private func raiseAgain(_ buried: [WindowID]) {
    let now = ProcessInfo.processInfo.systemUptime
    if buried != lastRaise.windows || now - lastRaise.at > 1 { lastRaise = (buried, 0, 0) }
    guard !buried.isEmpty, lastRaise.count < 4, now - lastRaise.at > 0.05 else { return }
    lastRaise = (buried, now, lastRaise.count + 1)
    brought = (buried, now)
    raise(buried)
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(0.06))
      update()
    }
  }

  private struct Shade: Hashable {
    var area: CGRect, openings: [CGRect], windows: [CGWindowID], parked: [CGWindowID], parkedFrames: [CGRect]
    /// Visible windows in front of the parked ones, which no shadow of theirs reaches.
    var front: [CGRect]
  }
  private struct Arrangement {
    var shown: Set<Key> = [], windows: [CGWindowID] = [], openings: [CGRect] = [], frames: [WindowID: Rect] = [:]
    /// Visible windows left under parked ones, whose shadows fall on them.
    var shaded: [Key: Shade] = [:]
    /// Every visible window a parked shadow would fall on, should its app come forward.
    var reach: [Key: Shade] = [:]
  }
  private var arrangement = Arrangement()
  private var seen: Set<CGWindowID> = []
  private var guardArming: Task<Void, Never>?
  /// Without the motion overlay, windows reach their parking one by one over a few frames: the guards wait for
  /// them, cut out where the shown ones arrive.
  private var guardedHidden: Set<WindowID> = [], landsUntil: TimeInterval = 0, landedAt: TimeInterval = 0, coming: [CGRect] = []

  private var announced: (hidden: Set<WindowID>, until: TimeInterval)?
  private var laidOut: (hidden: Set<WindowID>, targets: [WindowID: Rect]) = ([], [:])

  /// The platform is about to move these windows away, and records it once their frames are on their way.
  func willHide(_ hidden: Set<WindowID>) {
    guard enabled else { return }
    let targets = targetFrames(), now = ProcessInfo.processInfo.systemUptime
    // The layout that follows a focus change moves nothing, and the pass of its reorder event just went by.
    if SkyLight.reportsStacking, now < appliedAt + 0.05, !changedSinceApplied, lostSince == nil,
      hidden == laidOut.hidden, targets == laidOut.targets, currentHidden() == hidden, landsUntil == 0, now >= landedAt + 0.15,
      !RibbonProxyStore.shared.isMoving, let guardedPicture, guardedPicture.focused == focused?.window { return }
    laidOut = (hidden, targets)
    announced = (hidden, ProcessInfo.processInfo.systemUptime + 0.25)
    let changes = currentHidden() != guardedHidden
    noteHiddenWindows()
    // Something else had just changed: no guard yet, and these windows are about to pass over the covers.
    if changes, !RibbonProxyStore.shared.isMoving, strips.values.allSatisfy({ $0.guarded == nil }) {
      Task { await drawGuards(priority: .userInitiated) }
    }
    update()
  }

  private func currentHidden() -> Set<WindowID> {
    let hidden = hiddenWindowIDs()
    if let next = announced {
      if hidden != next.hidden, ProcessInfo.processInfo.systemUptime < next.until { return next.hidden }
      announced = nil
    }
    return hidden
  }

  private func noteHiddenWindows() {
    let hidden = currentHidden()
    guard hidden != guardedHidden else { return }
    guardedHidden = hidden
    // The motion overlay covers the landing.
    guard !RibbonProxyStore.shared.isMoving else { landsUntil = 0; coming = []; return }
    landsUntil = ProcessInfo.processInfo.systemUptime + 0.5
    coming = targetFrames().filter { !hidden.contains($0.key) }.map { CGRect($0.value) }
    for strip in strips.values { strip.open(coming) }
  }

  /// What gives the light back if parked windows come over visible ones, ready at rest: reading the screen once they
  /// did left the shadow on screen for four frames.
  private var prepared: [Key: (shade: Shade, light: ParkingShadowLift, picture: CGImage)] = [:]
  /// The light of recent arrangements, for the way back to one.
  private var knownLights: [(shade: Shade, light: ParkingShadowLift)] = []
  private var expectedUntil: TimeInterval = 0, expecting: Task<Void, Never>?

  /// An app is coming forward, or about to. The light shows only where a shadow took some (see `ParkingCoverStrip.lift`),
  /// so it may be there too early, or for nothing.
  func expectBuried() {
    guard enabled, !RibbonProxyStore.shared.isMoving, !prepared.isEmpty else { return }
    expectedUntil = ProcessInfo.processInfo.systemUptime + 0.4
    showPrepared()
    guard expecting == nil else { return }
    expecting = Task { @MainActor [weak self] in
      while let self, case let left = expectedUntil - ProcessInfo.processInfo.systemUptime, left > 0 {
        try? await Task.sleep(for: .seconds(left))
      }
      guard let self else { return }
      expecting = nil
      dropPrepared()
    }
  }

  /// A press outside every window: on the Dock, maybe.
  func pressed(at point: CGPoint) {
    if !arrangement.openings.contains(where: { $0.contains(point) }) { expectBuried() }
  }

  private func showPrepared() {
    for (key, ready) in prepared where arrangement.shaded[key] == nil && ready.shade == arrangement.reach[key] {
      strips[key]?.lift(ready.light, atMost: ready.picture)
    }
  }

  private func dropPrepared() {
    for (key, strip) in strips where arrangement.shaded[key] == nil { strip.lift(nil) }
  }

  private struct FocusedArrangement: Hashable { let frames: [WindowID: Rect], focused: WindowID }
  /// The guards of each window that recently had the focus with the others where they are: its shadow changes with the
  /// focus, and reading the screen again takes a frame or two.
  private var knownGuards: [KnownGuard] = []
  private struct KnownGuard {
    let at: FocusedArrangement, order: [CGWindowID], pictures: [Key: (CGImage, CGRect)]
    /// Two reads in a row agreed: an app slow to draw its shadow is not caught halfway.
    let isSettled: Bool
  }
  private var focused: (window: WindowID?, process: pid_t)? {
    didSet { if let focused, let window = focused.window { lastFocused[focused.process] = window } }
  }
  private var lastFocused: [pid_t: WindowID] = [:]
  /// The window Defi last asked for, and the one last raised. An app, or Defi for a buried window, may also raise one
  /// without giving it the focus: no shadow changes then.
  private var asked: (window: WindowID, until: TimeInterval)?, raised: WindowID?

  private func remember(_ pictures: [Key: (CGImage, CGRect)], for focused: WindowID, in arrangement: Arrangement) {
    let at = FocusedArrangement(frames: arrangement.frames, focused: focused)
    let settled = knownGuards.last { $0.at == at && $0.order == arrangement.windows }.map { known in
      known.pictures.count == pictures.count && pictures.allSatisfy { key, picture in
        known.pictures[key].map { $0.1 == picture.1 && parkingImagesMatch($0.0, picture.0) } == true
      }
    } == true
    knownGuards.removeAll { $0.at == at }
    knownGuards.append(KnownGuard(at: at, order: arrangement.windows, pictures: pictures, isSettled: settled))
    if knownGuards.count > 8 { knownGuards.removeFirst() }
  }

  /// A window about to come forward, or doing so. Its shadow and the one of the window it takes the focus from
  /// change at once, and the guards show the old ones: they leave, unless its app brings parked windows along.
  /// `raisesOnly`: Defi asked for this window of the app in front, whose other windows stay where they are.
  func focusMoves(to windowID: WindowID, raisesOnly: Bool? = nil) {
    let owners = processIDs()
    guard let processID = owners[windowID], !currentHidden().contains(windowID) else { return }
    if raisesOnly == nil {
      raised = windowID
      guard focused?.window != windowID else { return }
    }
    if raisesOnly != nil { asked = (windowID, ProcessInfo.processInfo.systemUptime + 0.3) }
    let comes = raisesOnly == nil && asked?.window == windowID && ProcessInfo.processInfo.systemUptime < asked!.until
    focusMoves(to: windowID, of: processID, owners: owners, raisesOnly: raisesOnly, comes: comes ? 0.005 : nil)
  }

  /// macOS says so a frame or two before the app draws its new shadow, and about 5 ms before it
  /// when Defi asked (macOS 27.3).
  func activated(_ processID: pid_t) {
    let owners = processIDs(), hidden = currentHidden()
    lastFocused = lastFocused.filter { owners[$0.value] == $0.key }
    let window = [asked?.window, focused?.window, raised, lastFocused[processID]].lazy.compactMap { $0 }
      .first { owners[$0] == processID && !hidden.contains($0) }
    focusMoves(to: window, of: processID, owners: owners, raisesOnly: nil,
      comes: asked.map { $0.until > ProcessInfo.processInfo.systemUptime } == true ? 0.005 : 0.012)
  }

  private func focusMoves(to windowID: WindowID?, of processID: pid_t, owners: [WindowID: pid_t], raisesOnly: Bool?, comes delay: TimeInterval?) {
    guard enabled else { return }
    if delay != nil || raisesOnly != nil || focused?.process == processID { focused = (windowID, processID) }
    guard !RibbonProxyStore.shared.isMoving, landsUntil == 0 else { return }
    for strip in strips.values { strip.boundLift(true) }
    guard !parkingFollowsFocus(of: processID, raisesOnly: raisesOnly == true,
      parkedOwners: Set(covered.compactMap { owners[$0] })) else {
      if raisesOnly == nil { expectBuried() }
      guard let delay, let windowID,
        let known = knownGuards.last(where: { $0.at == FocusedArrangement(frames: arrangement.frames, focused: windowID) }) else {
        if raisesOnly == nil { followShadows() }
        return
      }
      following?.cancel()
      let drops = guardDrops
      knownUntil = ProcessInfo.processInfo.systemUptime + 0.1
      func show() {
        for (key, picture) in known.pictures where strips[key]?.guarded != nil {
          strips[key]?.showGuard(picture.0, over: picture.1, except: arrangement.openings)
        }
      }
      guard delay > 0 else { return show() }
      following = Task { @MainActor [self] in
        try? await Task.sleep(for: .seconds(delay))
        if !Task.isCancelled, drops == guardDrops, !RibbonProxyStore.shared.isMoving { show() }
      }
      return
    }
    standsDownUntil = ProcessInfo.processInfo.systemUptime + 0.15
    rearmGuards()
  }
  private var standsDownUntil: TimeInterval = 0, knownUntil: TimeInterval = 0

  /// An app draws its new shadow some frames after it came forward, and nothing says when: a read takes 40 to
  /// 65 ms while an app comes forward (macOS 27.3).
  private func followShadows() {
    following?.cancel()
    following = Task { @MainActor [weak self] in
      for _ in 0..<4 {
        try? await Task.sleep(for: .seconds(0.025))
        guard !Task.isCancelled, let self, enabled, !RibbonProxyStore.shared.isMoving,
          strips.values.contains(where: { $0.guarded != nil }) else { return }
        swapGuards()
      }
    }
  }
  private var following: Task<Void, Never>?

  /// Takes the guards away, and draws them again once nothing has changed for a moment.
  /// `swap`: the visible windows are where they were, so the guards only change picture, for a shadow that did.
  func rearmGuards(swap: Bool = false, hold: TimeInterval = 0) {
    disarmGuards()
    noteHiddenWindows()
    if RibbonProxyStore.shared.isMoving {
      // Under the overlay, taking a guard away would only delay its first frame.
      for (key, strip) in strips where !RibbonProxyStore.shared.covers(key.display) { strip.dropGuard() }
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    let landing = max(landsUntil - now, hold)
    if landing <= 0, !swap { dropGuards() }
    guard enabled, !arrangement.shown.isEmpty else { return }
    if landing <= 0, swap, now >= knownUntil { swapGuards() }
    armGuards(landing: landing)
  }

  /// Draws the guards once nothing has changed for a moment. `prepares`: with the light for parked windows that
  /// would come over them.
  private func armGuards(landing: TimeInterval = 0, prepares: Bool = true) {
    guardIsArmed = true
    guardArming = Task { @MainActor [weak self] in
      if landing > 0 {
        try? await Task.sleep(for: .seconds(landing))
        guard !Task.isCancelled, let self else { return }
        dropGuards()
        update()
      }
      try? await Task.sleep(for: .seconds(0.2))
      guard !Task.isCancelled, let self else { return }
      await drawGuards(priority: .utility, prepares: prepares)
      if !Task.isCancelled { guardIsArmed = false }
    }
  }
  private var guardIsArmed = false

  private func disarmGuards() {
    guardArming?.cancel()
    guardIsArmed = false
  }

  /// Events come in bursts, each of which would cancel the picture on its way.
  private func swapGuards() {
    swapAgain = true
    guard swapping == nil else { return }
    swapping = Task { @MainActor [self] in
      while swapAgain, !Task.isCancelled {
        swapAgain = false
        await drawGuards(priority: .userInitiated)
      }
      if !Task.isCancelled { swapping = nil }
    }
  }
  private var swapping: Task<Void, Never>?, swapAgain = false

  /// Pictures under way when the guards went show windows where they no longer are.
  private var guardDrops = 0

  private func dropGuards() {
    guardDrops += 1
    swapping?.cancel()
    swapping = nil
    for strip in strips.values { strip.dropGuard() }
  }

  private func drawGuards(priority: TaskPriority, prepares: Bool = false) async {
    guard reads, !Task.isCancelled, !RibbonProxyStore.shared.isMoving else { return }
    let arrangement = arrangement, hidden = currentHidden(), drops = guardDrops, focused = focused?.window
    let windows = arrangement.windows.filter { !hidden.contains(WindowID(rawValue: UInt64($0))) }
    let areas = arrangement.shown.compactMap { key in strips[key]?.area.map { (key, $0) } }
    let infos = onScreenWindowInfos(), desktops = Dictionary(uniqueKeysWithValues: areas.map { ($0.0, desktop($0.0, in: $0.1)) })
    let shaded = arrangement.shaded, reach = arrangement.reach, guards = strips.compactMapValues(\.guardID)
    let known = knownLights
    // What the desktop shows otherwise, `wallpaperChanged` finds.
    let settled = !prepares || !shaded.isEmpty || !coming.isEmpty ? nil : focused.flatMap { focused in
      knownGuards.last { guards in
        guards.isSettled && guards.at == FocusedArrangement(frames: arrangement.frames, focused: focused) && guards.order == arrangement.windows
          && guards.pictures.count == areas.count && areas.allSatisfy { guards.pictures[$0.0]?.1 == $0.1 }
      }
    }
    let own = Set(strips.values.flatMap(\.windowIDs)).union(hidden.compactMap { CGWindowID(exactly: $0.rawValue) })
    // What prepares the light, or gives it back, also needs the screen as it is.
    let lit = !parkingLiveFilters ? [] : areas.map(\.0).filter { key in
      shaded[key].map { !$0.openings.isEmpty } ?? (prepares && reach[key].map { !$0.openings.isEmpty && !$0.parked.isEmpty } == true)
    }
    let reads = settled == nil ? areas : []
    let guardReads = reads.map { stackRead(windows, in: $0.1, over: desktops[$0.0] ?? nil, among: infos) }
      + areas.filter { lit.contains($0.0) }.map { screenRead($0.1, under: guards[$0.0], over: desktops[$0.0] ?? nil, without: own, among: infos) }
    let shadowReads = Dictionary(uniqueKeysWithValues: areas.compactMap { key, area in
      (shaded[key] ?? reach[key]).map { (key, shadowRead($0.parked, in: area, among: infos)) }
    })
    let (pictures, lifts, ready) = await Task.detached(priority: priority) {
      let images = windowCaptureAreas?(guardReads) ?? []
      let pictures = settled.map { settled in areas.compactMap { key, area in settled.pictures[key].map { (key, area, $0.0) } } }
        ?? zip(reads, images).compactMap { area, image in image.map { (area.0, area.1, $0) } }
      let screens = Dictionary(uniqueKeysWithValues: zip(areas.map(\.0).filter(lit.contains), images.dropFirst(reads.count)))
        .compactMapValues { $0 }
      var lifts: [Key: (light: ParkingShadowLift, content: CGImage, picture: CGImage?)] = [:]
      var ready: [Key: (shade: Shade, light: ParkingShadowLift, picture: CGImage)] = [:]
      for (key, area, _) in pictures where parkingLiveFilters && shaded[key] == nil && prepares {
        guard let shade = reach[key], let screen = screens[key] else { continue }
        if let light = known.last(where: { $0.shade == shade })?.light { ready[key] = (shade, light, screen); continue }
        guard let shadows = shadowReads[key].flatMap(parkingRead), let light = parkingShadowLift(screen, shadows: shadows, shapes: nil,
          over: shade.openings.map { $0.offsetBy(dx: -area.minX, dy: -area.minY) }, size: area.size) else { continue }
        ready[key] = (shade, light, screen)
      }
      for (key, area, picture) in pictures {
        guard parkingLiveFilters, let shade = shaded[key], !shade.openings.isEmpty, let shadows = shadowReads[key].flatMap(parkingRead),
          let shapes = parkingRead(WindowAreaRead(windows: shade.windows, area: area)) else { continue }
        func local(_ frames: [CGRect]) -> [CGRect] { frames.map { $0.offsetBy(dx: -area.minX, dy: -area.minY) } }
        let screen = screens[key]
        lifts[key] = parkingShadowLift(screen ?? picture, shadows: shadows, shapes: shapes, over: local(shade.openings), under: local(shade.front),
          size: area.size).map { ($0, shapes, screen) }
      }
      return (pictures, lifts, ready)
    }.value
    guard !Task.isCancelled, drops == guardDrops, !RibbonProxyStore.shared.isMoving else { return }
    // A window raised behind the others changes no shadow.
    if priority == .utility, settled == nil, let focused, focused == self.focused?.window,
      self.focused?.process == NSWorkspace.shared.frontmostApplication?.processIdentifier {
      remember(Dictionary(uniqueKeysWithValues: pictures.map { ($0.0, ($0.2, $0.1)) }), for: focused, in: arrangement)
    }
    for (key, area, picture) in pictures {
      strips[key]?.showGuard(picture, over: area, except: arrangement.openings + coming)
      // It may have come back meanwhile.
      if let lift = lifts[key], self.arrangement.shaded[key] == shaded[key] {
        strips[key]?.lift(lift.light, atMost: lift.picture)
        strips[key]?.boundLift(liftIsBrief)
      } else if ProcessInfo.processInfo.systemUptime >= expectedUntil {
        strips[key]?.lift(nil)
      }
    }
    prepared.merge(ready) { $1 }
    for (shade, light, _) in ready.values where !knownLights.contains(where: { $0.shade == shade }) { knownLights.append((shade, light)) }
    knownLights.removeFirst(max(0, knownLights.count - 16))
    lifted = lifts.mapValues(\.content)
    if !lifted.isEmpty { watchLifted() }
  }

  /// Defi just asked for the buried window: it comes back a frame before the light can go.
  private var liftIsBrief: Bool { ProcessInfo.processInfo.systemUptime < brought.at + 0.3 }
  private var brought: (windows: [WindowID], at: TimeInterval) = ([], 0)

  /// The light given back follows the content, but not the edge of a rounded corner, which mixes both: read again as
  /// it changes, since no event reports that a window draws.
  private func watchLifted() {
    guard liftWatch == nil else { return }
    liftWatch = Task { @MainActor [weak self] in
      while let self, enabled, reads, leavesBuried, !lifted.isEmpty, !Task.isCancelled {
        try? await Task.sleep(for: .seconds(0.1))
        if RibbonProxyStore.shared.isMoving {
          await RibbonProxyStore.shared.untilStill()
          continue
        }
        let shown = lifted.compactMap { key, content in
          arrangement.shaded[key].flatMap { shade in strips[key]?.area.map { ($0, shade.windows, content) } }
        }
        let changed = await Task.detached(priority: .utility) {
          shown.contains { area, windows, content in parkingRead(WindowAreaRead(windows: windows, area: area)).map { !parkingImagesMatch($0, content) } == true }
        }.value
        if changed { await drawGuards(priority: .userInitiated) }
        if leavesBuried, !liftIsBrief, ProcessInfo.processInfo.systemUptime >= expectedUntil { for strip in strips.values { strip.boundLift(false) } }
      }
      self?.liftWatch = nil
    }
  }
  private var lifted: [Key: CGImage] = [:], liftWatch: Task<Void, Never>?

  /// The wallpaper may have changed: a new Space, display, appearance or picture.
  func refreshWallpaper() {
    guard enabled else { return }
    Task { await captureWallpaper() }
  }

  private func captureWallpaper() async {
    guard !capturing else { captureAgain = true; return }
    capturing = true
    defer { capturing = false }
    repeat { captureAgain = false; await captureWallpaperOnce() } while captureAgain && enabled
  }

  private func captureWallpaperOnce() async {
    guard reads else { return }
    let displays = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, Rect)? in
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return nil }
      let bounds = CGDisplayBounds(number.uint32Value)
      return (number.uint32Value, Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height))
    }
    let desktopSpace = parkingCoverSpaces()
    let granted = ScreenCaptureAccess.shared.isGranted()
    let infos = granted ? onScreenWindowInfos() : []
    let edges = displays.map { display, bounds in
      (display, bounds, ParkingCoverEdge.allCases.map { desktopRead(parkingCoverStrip($0, of: bounds), among: infos) })
    }
    let captured: [CGDirectDisplayID: ParkingWallpaper] = !granted ? [:] : await Task.detached(priority: .userInitiated) {
      var result: [CGDirectDisplayID: ParkingWallpaper] = [:]
      for (display, bounds, reads) in edges { result[display] = captureParkingWallpaper(bounds, reads) }
      return result
    }.value
    guard enabled else { return }
    let live = Dictionary(displays) { first, _ in first }
    var next = wallpapers.filter { live[$0.key] == $0.value.display && granted }
    let spaces = parkingCoverSpaces(), now = ProcessInfo.processInfo.systemUptime
    for (display, wallpaper) in captured {
      // A full-screen Space shows no wallpaper: the last picture waits for the desktop.
      guard let space = desktopSpace(display), spaces(display) == space else { blackSince[display] = nil; continue }
      if wallpaper.isBlack {
        let since = blackSince[display] ?? now
        blackSince[display] = since
        if !parkingBlackIsWallpaper(space: space, seenFor: now - since) { continue }
      } else {
        blackSince[display] = nil
      }
      next[display] = wallpaper
    }
    wallpapers = next
    knownGuards = []
    knownLights = []
    guardedPicture = nil
    for (key, strip) in strips where next[key.display] == nil { strip.close(); strips[key] = nil }
    forgetClosedStrips()
    ParkingEdgeLineManager.shared.refresh()
    update()
  }

  private var blackSince: [CGDirectDisplayID: TimeInterval] = [:]

  /// A display on its desktop whose picture could not be read yet.
  private var lacksWallpaper: Bool {
    let spaces = parkingCoverSpaces()
    return NSScreen.screens.contains { screen in
      screen.displayID.map { wallpapers[$0] == nil && spaces($0) != nil } == true
    }
  }

  /// macOS announces no change of the desktop picture, nor an icon dropped on it: compares what the covers show
  /// with the desktop, every frame or two after a hint or a change, then less and less often.
  func watchWallpaper() {
    guard enabled, reads else { return }
    wallpaperWatch?.cancel()
    wallpaperWatch = Task { [weak self] in
      var pause = 0.016, changes = 0, first = self?.wallpapers.isEmpty == true
      while true {
        try? await Task.sleep(for: .seconds(pause), tolerance: .seconds(pause / 4))
        guard !Task.isCancelled, let self, enabled else { return }
        let changed = await wallpaperChanged()
        guard !Task.isCancelled else { return }
        if changed { await captureWallpaper() }
        // Once it rests, and not at launch: this one goes through ScreenCaptureKit, for which macOS may ask again.
        if !changed {
          if changes > 0, !first { WindowCaptureCache.shared.wallpaperChanged() }
          first = first && wallpapers.isEmpty
        }
        changes = changed ? changes + 1 : 0
        // Followed frame by frame for a fade; a picture that never rests is worth ten reads a second.
        pause = !changed || lacksWallpaper ? min(pause * 1.25, parkingLongestPause()) : changes < 120 ? 0.016 : 0.1
      }
    }
  }

  /// The desktop under a guard, from the picture the covers show: `wallpaperChanged` keeps that one right.
  private func desktop(_ key: Key, in area: CGRect) -> CGImage? { wallpapers[key.display]?.part(key.edge, in: area) }

  private func wallpaperChanged() async -> Bool {
    guard reads, !RibbonProxyStore.shared.isMoving else { return false }
    guard ScreenCaptureAccess.shared.isGranted() else { return !wallpapers.isEmpty }
    guard !lacksWallpaper else { return true }
    let spaces = parkingCoverSpaces()
    var samples = strips.compactMap { key, strip -> (CGRect, CGImage)? in
      guard strip.isShown, spaces(key.display) == key.space, let area = strip.area,
        let part = wallpapers[key.display]?.part(key.edge, in: area) else { return nil }
      return (area, part)
    }
    // With nothing parked, the motion overlay still shows it, and so will the next cover.
    for (display, wallpaper) in wallpapers where spaces(display) != nil
      && !strips.contains(where: { $0.key.display == display && $0.key.space == spaces(display) && $0.value.isShown }) {
      let area = parkingCoverStrip(.left, of: wallpaper.display)
      if let part = wallpaper.part(.left, in: area) { samples.append((area, part)) }
    }
    let infos = onScreenWindowInfos(), windows = arrangement.windows, armed = guardArming
    let guards = strips.compactMap { key, strip -> (CGImage, WindowAreaRead)? in
      guard spaces(key.display) == key.space, let guarded = strip.guarded, let area = strip.area else { return nil }
      return (guarded, stackRead(windows, in: area, over: desktop(key, in: area), among: infos))
    }
    let reads = guards.map(\.1) + samples.map { desktopRead($0.0, among: infos) }
    // No event reports a window Defi does not watch.
    let (stale, changed) = await Task.detached(priority: .utility) { [samples] in
      let images = windowCaptureAreas?(reads) ?? []
      func differs(_ shown: [CGImage], _ read: ArraySlice<CGImage?>) -> Bool {
        zip(shown, read).contains { shown, read in read.map { !parkingImagesMatch($0, shown) } == true }
      }
      return (differs(guards.map(\.0), images.prefix(guards.count)), differs(samples.map(\.1), images.dropFirst(guards.count)))
    }.value
    if stale, armed == guardArming {
      knownGuards = []
      rearmGuards(swap: true)
    }
    // Even under a fresh guard, which fades out over the cover: something else may have redrawn it since the change.
    return changed
  }

  private func clear() {
    wallpaperWatch?.cancel()
    disarmGuards()
    guardedPicture = nil
    for strip in strips.values { strip.close() }
    strips = [:]
    wallpapers = [:]
    prepared = [:]
    lifted = [:]
    knownGuards = []
    knownLights = []
  }

  /// A Space that is gone hands its panels over to another one.
  func spaceChanged() {
    disarmGuards()
    dropGuards()
    strips = strips.filter { key, strip in
      guard key.space != 0, let number = strip.windowID,
        let spaces = SkyLightSpaceObserver.live.spaceIDsForWindow(number), !spaces.isEmpty,
        !spaces.contains(key.space) else { return true }
      strip.close()
      return false
    }
    forgetClosedStrips()
    refreshWallpaper()
    update()
  }

  private func forgetClosedStrips() {
    prepared = prepared.filter { strips[$0.key] != nil }
    lifted = lifted.filter { strips[$0.key] != nil }
  }
}

/// An app brings all its windows as it comes forward, and may whenever it likes.
func parkingFollowsFocus(of processID: pid_t, raisesOnly: Bool, parkedOwners: Set<pid_t>) -> Bool {
  !raisesOnly && parkedOwners.contains(processID)
}

/// The desktop Space each display shows, nil for a full-screen one; 0 when macOS cannot tell.
private func parkingCoverSpaces() -> (CGDirectDisplayID) -> UInt64? {
  let observer = SkyLightSpaceObserver.live
  guard let spaces = observer.displaySpaces() else { return { _ in 0 } }
  let byDisplay = Dictionary(spaces.map { ($0.displayUUID.uppercased(), $0) }) { first, _ in first }
  return { display in
    let uuid = observer.displayUUID(MonitorID(rawValue: UInt64(display)))?.uppercased()
    guard let space = uuid.flatMap({ byDisplay[$0] }) ?? byDisplay["MAIN"] ?? spaces.first else { return 0 }
    return space.currentSpaceType == fullscreenSpaceType ? nil : space.currentSpaceID ?? 0
  }
}

/// The desktop at both side edges of a display, as WindowServer draws it: icons and widgets included.
struct ParkingWallpaper: @unchecked Sendable {
  let display: Rect
  let images: [ParkingCoverEdge: CGImage]
  let isBlack: Bool

  func part(_ edge: ParkingCoverEdge, in area: CGRect) -> CGImage? {
    guard let image = images[edge] else { return nil }
    let strip = parkingCoverStrip(edge, of: display), scale = CGFloat(image.height) / strip.height
    return image.cropping(to: area.offsetBy(dx: -strip.minX, dy: -strip.minY)
      .applying(CGAffineTransform(scaleX: scale, y: scale)))
  }

}

func parkingCoverStrip(_ edge: ParkingCoverEdge, of display: Rect) -> CGRect {
  CGRect(x: edge == .left ? display.x : display.x + display.width - parkingCoverWidth, y: display.y,
    width: parkingCoverWidth, height: display.height)
}

private func captureParkingWallpaper(_ display: Rect, _ reads: [WindowAreaRead]) -> ParkingWallpaper? {
  let edges = ParkingCoverEdge.allCases, read = windowCaptureAreas?(reads) ?? []
  let images = Dictionary(uniqueKeysWithValues: zip(edges, read)).compactMapValues { $0 }
  guard images.count == edges.count else { return nil }
  return ParkingWallpaper(display: display, images: images, isBlack: images.values.allSatisfy(ribbonProxyImageIsBlack))
}

private func parkingLongestPause() -> TimeInterval {
  let anyInput = CGEventType(rawValue: ~0)!
  return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 30 ? 2 : 10
}

/// The desktop reads black up to 85 ms before macOS says that a full-screen Space is in front (macOS 27.3).
func parkingBlackIsWallpaper(space: UInt64, seenFor seconds: TimeInterval) -> Bool {
  space != 0 && seconds >= 0.5
}

/// Every window on screen, desktop included. WindowServer describes them all at each call: one for all the areas
/// of a read, on the main thread (see docs/internals/runtime-isolation.md).
@MainActor private func onScreenWindowInfos() -> [ScreenWindow] { screenWindows(includingDesktop: true) }

private func isWindowManager(_ processID: pid_t) -> Bool {
  var name = [CChar](repeating: 0, count: 64)
  return proc_name(processID, &name, UInt32(name.count)) > 0 && strcmp(name, "WindowManager") == 0
}

private func parkingRead(_ read: WindowAreaRead) -> CGImage? { windowCaptureAreas?([read])[0] }

/// The desktop in an area.
private func desktopRead(_ area: CGRect, among infos: [ScreenWindow]) -> WindowAreaRead {
  WindowAreaRead(area: area, desktop: infos.first { $0.layer < 0 && $0.bounds.intersects(area) }.map { .from($0.id) })
}

/// Some windows over the desktop, front to back: those that reach the area, shadow included.
private func stackRead(_ windows: [CGWindowID], in area: CGRect, over desktop: CGImage?, among infos: [ScreenWindow]) -> WindowAreaRead {
  let near = Set(infos.filter { $0.bounds.intersects(area.insetBy(dx: -64, dy: -64)) }.map(\.id))
  return WindowAreaRead(windows: windows.filter(near.contains), area: area,
    desktop: desktop.map { .picture($0) } ?? desktopRead(area, among: infos).desktop)
}

/// What the screen shows in an area under a guard, dims and rings included, without some windows.
private func screenRead(_ area: CGRect, under guardID: CGWindowID?, over desktop: CGImage?, without: Set<CGWindowID>,
  among infos: [ScreenWindow]) -> WindowAreaRead {
  let below = guardID.flatMap { id in infos.firstIndex { $0.id == id } }.map { infos[($0 + 1)...] } ?? infos[...]
  let ids = below.filter { (0...elevatedWindowDimLevel).contains($0.layer) }.map(\.id).filter { !without.contains($0) }
  return stackRead(ids, in: area, over: desktop, among: infos)
}

/// The shadows of parked windows. Those of one app parked at the same place cast the same one: read once.
private func shadowRead(_ parked: [CGWindowID], in area: CGRect, among infos: [ScreenWindow]) -> WindowAreaRead {
  let known = Dictionary(infos.map { ($0.id, $0) }) { first, _ in first }
  var alike: [[AnyHashable]: CGWindowID] = [:]
  return WindowAreaRead(windows: parked.map { number in
    guard let window = known[number] else { return number }
    let key: [AnyHashable] = [window.processID, window.bounds]
    alike[key] = alike[key] ?? number
    return alike[key]!
  }, area: area)
}

private func parkingImagesMatch(_ first: CGImage, _ second: CGImage) -> Bool {
  func pixels(_ image: CGImage) -> Data? {
    var data = Data(count: first.width * first.height * 4)
    let drawn = data.withUnsafeMutableBytes { bytes in
      CGContext(data: bytes.baseAddress, width: first.width, height: first.height, bitsPerComponent: 8,
        bytesPerRow: first.width * 4, space: first.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
        .draw(image, in: CGRect(x: 0, y: 0, width: first.width, height: first.height)) != nil
    }
    return drawn ? data : nil
  }
  guard first.width == second.width, first.height == second.height else { return false }
  // The same bytes need no drawing; others may only differ in padding.
  if first.bytesPerRow == second.bytesPerRow, first.bitmapInfo == second.bitmapInfo, first.colorSpace == second.colorSpace,
    let bytes = first.dataProvider?.data, bytes == second.dataProvider?.data { return true }
  return pixels(first) == pixels(second)
}

/// CABackdropLayer shows live what WindowServer draws below its window, through filters.
let parkingLiveFilters = NSClassFromString("CABackdropLayer") is CALayer.Type
  && (NSClassFromString("CAFilter") as? NSObject.Type)?.responds(to: NSSelectorFromString("filterWithType:")) == true

@MainActor private func parkingLiveLayer() -> CALayer? {
  guard parkingLiveFilters, let layer = (NSClassFromString("CABackdropLayer") as? CALayer.Type)?.init() else { return nil }
  layer.setValue(true, forKey: "windowServerAware")
  layer.setValue("Defi Parking \(ObjectIdentifier(layer))", forKey: "groupName")
  layer.setValue(1.0, forKey: "scale")
  return layer
}

/// What gives back to visible windows left under parked ones the light a shadow takes. A shadow of opacity `a`
/// leaves `1 - a` of the window: `a / (1 - a)` times what shows is missing.
struct ParkingShadowLift: @unchecked Sendable {
  /// Where to add light, how much as a share of `gain`, and the rounded corners, whose exact shape only the window
  /// knows: those come from the picture.
  let region: CGImage, share: CGImage, corners: CGImage
  let gain: Float
  /// The pixels all this changes, from the top left.
  let bounds: CGRect
}

/// `shapes`: the visible windows alone; without them, the corners get light as the rest does, which is right until the
/// cover comes under them.
func parkingShadowLift(_ picture: CGImage, shadows: CGImage, shapes: CGImage?, over openings: [CGRect],
  under front: [CGRect] = [], size: CGSize) -> ParkingShadowLift? {
  let width = picture.width, height = picture.height, row = width * 4
  guard width > 0, [shadows, shapes ?? shadows].allSatisfy({ $0.width == width && $0.height == height }) else { return nil }
  let space = picture.colorSpace ?? CGColorSpaceCreateDeviceRGB()
  let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
  func pixels(_ draw: (CGContext) -> Void) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: row * height)
    data.withUnsafeMutableBytes {
      if let context = CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
        space: space, bitmapInfo: info) {
        draw(context)
      }
    }
    return data
  }
  func image(_ pixels: [UInt8]) -> CGImage? {
    CGDataProvider(data: Data(pixels) as CFData).flatMap {
      CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: info), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
  }
  let whole = CGRect(x: 0, y: 0, width: width, height: height), scale = CGFloat(width) / size.width
  func within(_ frames: [CGRect], radius: CGFloat) -> [UInt8] {
    pixels { context in
      context.scaleBy(x: scale, y: scale)
      context.setFillColor(.white)
      for opening in frames {
        let rect = CGRect(x: opening.minX, y: size.height - opening.maxY, width: opening.width, height: opening.height)
        let radius = min(radius, rect.width / 2, rect.height / 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
      }
    }
  }
  let light = pixels { $0.draw(picture, in: whole) }, shade = pixels { $0.draw(shadows, in: whole) }
  let shape = shapes.map { shapes in pixels { $0.draw(shapes, in: whole) } }, frame = within(openings, radius: 0), body = within(openings, radius: 32)
  let above = within(front, radius: 0)
  var region = [UInt8](repeating: 0, count: row * height), corners = region, missing = [Float](repeating: 0, count: width * height)
  for pixel in 0..<width * height {
    let at = pixel * 4, opacity = Int(shade[at + 3])
    guard frame[at + 3] == 255, above[at + 3] == 0 else { continue }
    if let shape, body[at + 3] < 255, shape[at + 3] < 255 {
      corners.replaceSubrange(at..<at + 3, with: light[at..<at + 3])
      corners[at + 3] = 255
    } else if opacity > 2, opacity < 200 {
      region.replaceSubrange(at..<at + 4, with: repeatElement(255, count: 4))
      missing[pixel] = Float(opacity) / Float(255 - opacity)
    }
  }
  let gain = max(missing.max() ?? 0, 0.01)
  var share = [UInt8](repeating: 0, count: row * height)
  for pixel in missing.indices where missing[pixel] > 0 {
    share.replaceSubrange(pixel * 4..<pixel * 4 + 4, with: repeatElement(UInt8((missing[pixel] / gain * 255).rounded()), count: 4))
  }
  let changed = missing.indices.filter { region[$0 * 4 + 3] + corners[$0 * 4 + 3] > 0 }
  let columns = changed.map { $0 % width }, bounds = CGRect(x: columns.min() ?? 0, y: (changed.first ?? 0) / width,
    width: columns.max().map { $0 - columns.min()! + 1 } ?? 0, height: changed.last.map { $0 / width - changed[0] / width + 1 } ?? 0)
  guard let region = image(region), let share = image(share), let corners = image(corners) else { return nil }
  return ParkingShadowLift(region: region, share: share, corners: corners, gain: gain, bounds: bounds)
}

private func roundedPath(_ rect: CGRect) -> CGPath {
  let radius = min(defaultWindowCornerRadius, rect.width / 2, rect.height / 2)
  return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private extension CGRect {
  init(_ rect: Rect) { self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height) }
}

/// Opaque where parked shadows reach, then fading out to where they end.
private final class ParkingFadeLayer: CALayer {
  private let across = CAGradientLayer(), along = CAGradientLayer()

  override init() {
    super.init()
    across.mask = along
    mask = across
  }
  override init(layer: Any) { super.init(layer: layer) }
  required init?(coder: NSCoder) { nil }

  func fit(_ frame: CGRect, of area: CGRect, on display: Rect, _ edge: ParkingCoverEdge) {
    guard across.frame != frame else { return }
    across.frame = frame
    along.frame = across.bounds
    let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
    across.startPoint = CGPoint(x: edge == .left ? 1 : 0, y: 0.5)
    across.endPoint = CGPoint(x: edge == .left ? 0 : 1, y: 0.5)
    across.colors = [clear, solid]
    across.locations = [0, NSNumber(value: parkingCoverFade / area.width)]
    let top = area.minY > display.y, bottom = area.maxY < display.y + display.height
    let share = min(0.5, parkingCoverFade / area.height)
    along.startPoint = CGPoint(x: 0.5, y: 0)
    along.endPoint = CGPoint(x: 0.5, y: 1)
    along.colors = [bottom ? clear : solid, solid, solid, top ? clear : solid]
    along.locations = [0, NSNumber(value: share), NSNumber(value: 1 - share), 1]
  }
}

/// One strip along the full height of a side edge: only its mask changes, so it never resizes on screen.
/// Its panels stay ordered in and their layers hide: a panel ordered back in shows its last picture for a frame.
@MainActor
private final class ParkingCoverStrip {
  private let panel: NSPanel
  private let picture = CALayer(), mask = CAShapeLayer()
  private let guardPanel = makeOverlayPanel(level: NSWindow.Level(rawValue: elevatedWindowDimLevel))
  private let guardPicture = CALayer(), guardMask = CAShapeLayer(), guardFade = ParkingFadeLayer()
  private let guardLift = CALayer(), liftLive = parkingLiveLayer(), liftLight = parkingLiveLayer(), liftCorners = CALayer()
  private let liftRegion = CALayer(), liftShare = CALayer()
  private let liftMost = CALayer(), liftMostRegion = CALayer(), liftLeast = parkingLiveLayer(), liftLeastRegion = CALayer()
  private var drawn: ParkingCover?
  private var coming: [CGRect] = []
  private var display: Rect

  init(display: Rect, edge: ParkingCoverEdge) {
    self.display = display
    // Not transient: macOS takes those away for Mission Control and while a full-screen Space slides out.
    panel = makeOverlayPanel(collectionBehavior: [.ignoresCycle, .stationary])
    panel.title = "Defi Parking Cover"
    let view = NSView()
    view.wantsLayer = true
    panel.contentView = view
    mask.fillColor = .black
    picture.mask = mask
    picture.contentsGravity = .resize
    view.layer?.addSublayer(picture)
    guardPanel.title = "Defi Parking Guard"
    let guardView = NSView()
    guardView.wantsLayer = true
    guardPanel.contentView = guardView
    guardMask.fillColor = .black
    guardPicture.isHidden = true
    guardPicture.mask = guardMask
    // A shadow may change a frame or two before the guard does: without an edge, no square shows.
    guardFade.addSublayer(guardPicture)
    guardView.layer?.addSublayer(guardFade)
    guardLift.isHidden = true
    if let liftLive, let liftLight {
      liftLive.mask = liftRegion
      liftLight.mask = liftShare
      liftLight.compositingFilter = "linearDodgeBlendMode"
      guardLift.addSublayer(liftLive)
      guardLift.addSublayer(liftLight)
      liftMost.mask = liftMostRegion
      liftMost.compositingFilter = "darkenBlendMode"
      guardLift.addSublayer(liftMost)
      if let liftLeast {
        liftLeast.mask = liftLeastRegion
        liftLeast.compositingFilter = "lightenBlendMode"
        guardLift.addSublayer(liftLeast)
      }
    }
    guardLift.addSublayer(liftCorners)
    guardView.layer?.addSublayer(guardLift)
    place(on: display, edge: edge)
  }

  var isShown: Bool { panel.isVisible && panel.alphaValue > 0 && !picture.isHidden }
  var area: CGRect? {
    drawn.map { CGRect(x: $0.area.x, y: $0.area.y, width: $0.area.width, height: $0.area.height) }
  }
  var windowIDs: [CGWindowID] { [panel, guardPanel].compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil } }
  var guardID: CGWindowID? { guardPanel.windowNumber > 0 ? CGWindowID(guardPanel.windowNumber) : nil }
  var windowID: CGWindowID? { panel.windowNumber > 0 ? CGWindowID(panel.windowNumber) : nil }

  private func place(on display: Rect, edge: ParkingCoverEdge) {
    let strip = parkingCoverStrip(edge, of: display)
    self.edge = edge
    self.display = display
    panel.setFrame(CGRect(x: strip.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - strip.maxY,
      width: strip.width, height: strip.height), display: false)
    guardPanel.setFrame(panel.frame, display: false)
  }
  private var edge = ParkingCoverEdge.left

  func draw(_ cover: ParkingCover, image: CGImage, on display: Rect, coming: [CGRect]) {
    if display != self.display { place(on: display, edge: edge); drawn = nil }
    let moves = cover.area != drawn?.area || cover.openings != drawn?.openings || cover.buried.isEmpty != drawn?.buried.isEmpty || coming != self.coming
    let shows = picture.contents.map { ($0 as AnyObject) === image } == true
    guard moves || !shows || picture.isHidden else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    picture.isHidden = false
    if !shows {
      picture.contents = image
      picture.contentsScale = CGFloat(image.height) / display.height
    }
    guard moves else { return }
    drawn = cover
    self.coming = coming
    let strip = parkingCoverStrip(edge, of: display)
    picture.frame = CGRect(origin: .zero, size: strip.size)
    mask.frame = picture.frame
    mask.path = cutOut(cover.openings.map { CGRect($0) } + coming, from: solid(cover), in: strip)
  }

  /// It hides the shadow of a visible window left under a parked one, which only the guard then shows: no further
  /// than where the guard is opaque.
  private func solid(_ cover: ParkingCover) -> CGRect {
    var area = CGRect(cover.area)
    guard !cover.buried.isEmpty else { return area }
    area = area.divided(atDistance: parkingCoverFade, from: edge == .left ? .maxXEdge : .minXEdge).remainder
    if area.minY > display.y { area = area.divided(atDistance: parkingCoverFade, from: .minYEdge).remainder }
    if area.maxY < display.y + display.height { area = area.divided(atDistance: parkingCoverFade, from: .maxYEdge).remainder }
    return area
  }

  /// Windows are about to arrive there.
  func open(_ frames: [CGRect]) {
    guard let area, !frames.isEmpty else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    coming = frames
    mask.path = mask.path.map { cutOut(frames, from: $0, in: parkingCoverStrip(edge, of: display)) }
    guardMask.path = guardMask.path.map { cutOut(frames, from: $0, in: area) }
    CATransaction.commit()
  }

  private func cutOut(_ openings: [CGRect], from area: CGRect, in strip: CGRect) -> CGPath {
    cutOut(openings, from: CGPath(rect: local(area, in: strip), transform: nil), in: strip)
  }

  private func cutOut(_ openings: [CGRect], from path: CGPath, in strip: CGRect) -> CGPath {
    openings.filter { $0.intersects(strip) }.reduce(path) { $0.subtracting(roundedPath(local($1, in: strip))) }
  }

  private func local(_ rect: CGRect, in strip: CGRect) -> CGRect {
    CGRect(x: rect.minX - strip.minX, y: strip.maxY - rect.maxY, width: rect.width, height: rect.height)
  }

  /// Hides while a hidden window shows there. macOS freezes the content of a window whose Space slides, but not its
  /// opacity (27.3). `place`: where WindowServer has the cover, which slides as those windows do.
  func leaveRoom(for frames: [CGRect], at place: CGRect?) {
    let home = parkingCoverStrip(edge, of: display)
    let slid = place.map { CGVector(dx: home.minX - $0.minX, dy: home.minY - $0.minY) } ?? .zero
    let taken = frames.contains {
      let frame = $0.offsetBy(dx: slid.dx, dy: slid.dy)
      return frame.intersection(CGRect(display)).width > 4 && area.map(frame.intersects) == true
    }
    guard taken == (panel.alphaValue > 0) else { return }
    panel.alphaValue = taken ? 0 : 1
    if taken { dropGuard() }
  }

  /// Right above the frontmost parked window, unless nothing but parked windows is in between.
  func order(_ cover: ParkingCover, in order: [CGWindowID]) {
    guard let above = CGWindowID(exactly: cover.above.rawValue) else { return }
    if let own = windowID.flatMap({ order.firstIndex(of: $0) }), let parked = order.firstIndex(of: above),
      own + 1 == parked { return }
    let first = !panel.isVisible
    panel.order(.above, relativeTo: Int(above))
    if first { ribbonProxyClearEventShape?(panel.windowNumber) }
  }

  func showGuard(_ image: CGImage, over area: CGRect, except openings: [CGRect]) {
    guard isShown, area == self.area else { return }
    let strip = parkingCoverStrip(edge, of: display), path = cutOut(openings, from: area, in: area)
    if guardPanel.isVisible, guardedArea == area, guardMask.path == path, let guarded, parkingImagesMatch(guarded, image) { return }
    guardedArea = area
    CATransaction.begin(); CATransaction.setDisableActions(true)
    guardPicture.contents = image
    guardPicture.isHidden = false
    guardFade.frame = CGRect(x: area.minX - strip.minX, y: strip.maxY - area.maxY, width: area.width, height: area.height)
    guardPicture.frame = guardFade.bounds
    guardFade.fit(guardFade.bounds, of: area, on: display, edge)
    guardMask.frame = guardPicture.bounds
    guardMask.path = path
    CATransaction.commit()
    if !guardPanel.isVisible {
      guardPanel.orderFrontRegardless()
      ribbonProxyClearEventShape?(guardPanel.windowNumber)
    }
  }

  /// Gives back to a visible window left under a parked one the light its shadow takes.
  /// `atMost`: the screen without that shadow. No brighter than that nor darker than what shows, the light changes
  /// nothing where no shadow falls, and at worst what it adds shows for a moment if the content has changed since.
  func lift(_ light: ParkingShadowLift?, atMost picture: CGImage? = nil) {
    guard light != nil || !guardLift.isHidden else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    // It needs no guard: those leave for a moment at every change.
    guardLift.isHidden = light?.bounds.isEmpty != false || !isShown || !guardPanel.isVisible
    guard let light, let area else { return }
    // No larger than what it changes: while the window fades to its inactive dim, WindowServer may draw what lies
    // under it a frame ahead of the rest (macOS 27.3).
    let scale = area.width / CGFloat(light.region.width)
    guardLift.frame = local(light.bounds.applying(CGAffineTransform(scaleX: scale, y: scale)).offsetBy(dx: area.minX, dy: area.minY),
      in: parkingCoverStrip(edge, of: display))
    for layer in [liftLive, liftLight, liftCorners, liftRegion, liftShare, liftMost, liftMostRegion, liftLeast, liftLeastRegion] {
      layer?.frame = guardLift.bounds
    }
    for layer in [liftRegion, liftMostRegion, liftLeastRegion] { layer.contents = light.region.cropping(to: light.bounds) }
    liftMost.contents = picture?.cropping(to: light.bounds)
    liftMost.isHidden = picture == nil
    liftLeast?.isHidden = picture == nil
    liftShare.contents = light.share.cropping(to: light.bounds)
    liftCorners.contents = light.corners.cropping(to: light.bounds)
    let filter = (NSClassFromString("CAFilter") as? NSObject.Type)?
      .perform(NSSelectorFromString("filterWithType:"), with: "colorMatrix")?.takeUnretainedValue() as? NSObject
    var matrix: [Float] = (0..<20).map { $0 % 6 != 0 ? 0 : $0 == 18 ? 1 : light.gain }
    filter?.setValue(NSValue(bytes: &matrix, objCType: "{CAColorMatrix=ffffffffffffffffffff}"), forKey: "inputColorMatrix")
    liftLight?.filters = filter.map { [$0] }
  }

  /// Content that changes would show the shadow until its next picture.
  func boundLift(_ bounds: Bool) {
    let hides = !bounds || liftMost.contents == nil
    guard !guardLift.isHidden, liftMost.isHidden != hides else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    liftMost.isHidden = hides
    liftLeast?.isHidden = hides
    CATransaction.commit()
  }

  private var guardedArea: CGRect?
  /// The picture the guard shows.
  var guarded: CGImage? { guardPicture.isHidden ? nil : guardPicture.contents.map { $0 as! CGImage } }

  func dropGuard() { hide(guardPicture); hide(guardLift) }

  func hide() {
    dropGuard()
    hide(picture)
  }

  private func hide(_ layer: CALayer) {
    guard !layer.isHidden else { return }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    layer.isHidden = true
    CATransaction.commit()
  }

  func close() {
    panel.orderOut(nil)
    guardPanel.orderOut(nil)
  }
}
