import DefiConfig
import DefiCore
import DefiModel
import Foundation
@testable import DefiMacOS

private func list(_ ids: some Sequence<WindowID>) -> String { ids.map(\.rawValue).sorted().map { "\($0)" }.joined(separator: ",") }
private func list(_ ids: Set<pid_t>) -> String { ids.sorted().map { "\($0)" }.joined(separator: ",") }
private func pairs(_ t: [WindowID: pid_t], _ sign: String = ":", _ between: String = ",") -> String {
  t.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)\(sign)\($0.value)" }.joined(separator: between)
}
private func pairs(_ t: [WindowID: WindowID], _ sign: String = ":", _ between: String = ",") -> String {
  t.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)\(sign)\($0.value.rawValue)" }.joined(separator: between)
}

@MainActor func checkSurfaces(_ random: inout Random) {
  var monitors: [MonitorSnapshot] = [], x = 0.0
  for id in 1...(random.chance(0.4) ? 2 : 1) {
    let physical = Rect(x: x, y: 0, width: random.pick([1512.0, 1920]), height: random.pick([982.0, 1080]))
    let top = random.pick([25.0, 32])
    monitors.append(MonitorSnapshot(
      id: MonitorID(rawValue: UInt64(id)),
      frame: Rect(x: x, y: top, width: physical.width, height: physical.height - top - random.pick([0.0, 70])),
      physicalFrame: physical, notchHeight: random.chance(0.4) ? 32 : 0))
    x += physical.width
  }
  // Frames that fill a display, split one, slide, or sit in a column.
  func frame(_ random: inout Random) -> Rect {
    let m = random.pick(monitors), p = m.physicalFrame, jitter = random.pick([0.0, 0, 1, 2, 3])
    return switch Int.random(in: 0..<9, using: &random) {
    case 0, 1: Rect(x: p.x + jitter, y: p.y, width: p.width, height: p.height)
    case 2: Rect(x: p.x, y: p.y + m.notchHeight, width: p.width, height: p.height - m.notchHeight + jitter)
    case 3: Rect(x: p.x, y: p.y, width: p.width, height: 32)
    case 4: Rect(x: p.x, y: p.y + 32 + jitter, width: p.width, height: p.height - 32 - jitter)
    case 5: Rect(x: p.x + 300, y: p.y, width: p.width, height: p.height)
    case 6: Rect(x: p.x, y: p.y - jitter, width: p.width, height: 60)
    default: Rect(x: p.x + random.pick([8.0, 8, 400]), y: p.y + 40, width: random.pick([700.0, 700, 701, 780]), height: random.pick([900.0, 900, 500]))
    }
  }
  var windows: [Window] = [], surfaces: [CGWindowRecord] = []
  let titles = ["", "", "A", "B"]
  for id in 1...Int.random(in: 1...6, using: &random) {
    let at = frame(&random), pid = pid_t(Int.random(in: 1...3, using: &random)), title = random.pick(titles)
    if random.chance(0.85) {
      windows.append(Window(
        id: WindowID(rawValue: UInt64(id)), appID: "app", title: title, frame: at,
        subrole: random.pick([nil, "AXDialog", "AXStandardWindow"]), processID: random.chance(0.95) ? pid : nil))
    }
    if random.chance(0.85) {
      surfaces.append(CGWindowRecord(
        id: UInt32(id), processID: pid, layer: 0, title: random.chance(0.8) ? title : random.pick(titles),
        frame: random.chance(0.85) ? at : frame(&random), isOnscreen: random.chance(0.65)))
    }
  }
  for id in 20..<20 + Int.random(in: 0...3, using: &random) {
    surfaces.append(CGWindowRecord(
      id: UInt32(id), processID: pid_t(Int.random(in: 1...4, using: &random)), ownerName: random.pick(["WindowManager", "App"]),
      layer: random.pick([0, 0, 3, 20]), title: random.pick(titles), frame: frame(&random), isOnscreen: random.chance(0.7)))
  }
  surfaces.shuffle(using: &random)
  func ids(_ random: inout Random, _ p: Double) -> Set<WindowID> {
    Set(([1, 2, 3, 4, 5, 6, 20, 21] as [UInt64]).filter { _ in random.chance(p) }.map(WindowID.init(rawValue:)))
  }
  var last: [pid_t: WindowID] = [:], held: [WindowID: pid_t] = [:], deadlines: [WindowID: TimeInterval] = [:]
  for pid in 1...3 where random.chance(0.6) { last[pid_t(pid)] = WindowID(rawValue: UInt64(Int.random(in: 1...6, using: &random))) }
  for id in ids(&random, 0.3) { held[id] = pid_t(Int.random(in: 1...3, using: &random)) }
  for id in ids(&random, 0.3) { deadlines[id] = random.pick([.infinity, 9, 10, 10.5]) }
  let some = random.chance(0.15) ? [] : ids(&random, 0.4), space = ids(&random, 0.3), removed = ids(&random, 0.15), knows = random.chance(0.5)
  let now = 10.0
  let rows = monitors.map { SkyLightDisplaySpace(displayUUID: "\($0.id.rawValue)", currentSpaceType: $0.id.rawValue == 1 ? 4 : 0, currentSpaceID: nil) }
  let observer = SkyLightSpaceObserver(
    displaySpaces: { knows ? rows : nil },
    spaceType: { knows ? Int($0) : nil },
    displayUUID: { "\($0.rawValue)" },
    spaceIDsForWindow: { knows ? [space.contains(WindowID(rawValue: UInt64($0))) ? 4 : 0] : nil })

  let full = nativeFullscreenWindowIDs(windows: windows, cgWindows: surfaces, monitors: monitors, lastFocusedWindowByProcess: last)
  let processes = nativeFullscreenProcessIDs(cgWindows: surfaces, monitors: monitors)
  let heldWindows = held.mapValues { WindowID(rawValue: UInt64($0)) }
  let hosts = Dictionary(uniqueKeysWithValues: last.map { (WindowID(rawValue: UInt64($0.key)), $0.value) })
  let opened = elementFullscreenCompanionWindowIDs(
    windows: windows, previousWindowIDs: some, lastFocusedWindowByProcess: last, monitors: monitors, fullscreenSpaceWindowIDs: space)
  let playing = elementFullscreenCompanions(cgWindows: surfaces, monitors: monitors, spaceObserver: observer)
  let returned = returnedCompanionWindowIDs(among: some, cgWindows: surfaces, monitors: monitors, spaceObserver: observer)
  let active = activeNativeFullscreenWindowIDs(processIDsByWindowID: held, companionHosts: hosts, cgWindows: surfaces, monitors: monitors)
  let covering = nativeFullscreenSurfaceProcessIDs(cgWindows: surfaces, monitors: monitors)
  let retained = retainedNativeFullscreenProcessIDsByWindowID(
    detectedWindowIDs: full, previous: held,
    observedProcessIDs: Dictionary(uniqueKeysWithValues: windows.compactMap { w in w.processID.map { (w.id, $0) } }),
    fullscreenProcessIDs: processes, fullscreenSurfaceProcessIDs: covering, confirmedFullscreenWindowIDs: space, explicitlyRemovedWindowIDs: removed)
  let restored = restoredNativeFullscreenWindowIDs(cgWindows: surfaces, monitors: monitors)
  let steady = stabilizedNativeFullscreenWindowIDs(
    detectedWindowIDs: full, previousExitDeadlines: deadlines, explicitlyRemovedWindowIDs: removed, restoredWindowIDs: restored, now: now)
  let mission = missionControlIsShown(cgWindows: surfaces, monitors: monitors)
  var expected = [
    "full \(list(full))", "processes \(list(processes))",
    "hosts \(pairs(resolvedCompanionFullscreenHosts(activeCompanionIDs: some, previous: heldWindows, cgWindows: surfaces, windows: windows, lastFocusedWindowByProcess: last)))",
    "opened \(list(opened))", "playing \(list(playing.windowIDs))", "returned \(list(returned))", "shown \(list(active))", "mission \(mission)",
    "covering \(pairs(covering))", "retained \(pairs(retained))", "restored \(list(restored))",
    "steady \(steady.exitDeadlines.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue):\($0.value == .infinity ? "-" : "\($0.value)")" }.joined(separator: ","))",
  ]
  let used = Set(removed.map { UInt32($0.rawValue) })
  for w in windows {
    guard let pid = w.processID else { continue }
    let best = bestCGWindow(processID: pid, title: w.title, frame: w.frame, records: surfaces, excluding: used)
    let unsure = [nil, w.id].map { cgWindowDiscoveryNeedsExactID(
      preferredWindowID: $0, processID: pid, title: w.title, frame: w.frame, records: surfaces, excluding: used) }
    let exact = cgWindowRecordForDiscovery(preferredWindowID: w.id, processID: pid, title: w.title, frame: w.frame, records: surfaces, excluding: used)
    let on = DefiMacOS.monitor(containing: w.frame, monitors: monitors)?.id
    expected.append("match \(w.id.rawValue) \(best.map { "\($0.id)" } ?? "-") \(unsure[0]) \(unsure[1]) \(exact.map { "\($0.id)" } ?? "-") \(t(on))")
    cover("surface matched", best != nil)
    cover("surface unsure", unsure[0])
  }
  cover("fullscreen seen", !full.isEmpty)
  cover("fullscreen shown", !active.isEmpty)
  cover("fullscreen kept", !retained.isEmpty)
  cover("video opened", !opened.isEmpty)
  cover("video playing", !playing.windowIDs.isEmpty)
  cover("video returned", !returned.isEmpty)
  cover("mission control", mission)
  let fields = [
    "surfaces",
    surfaces.map { "\($0.id),\($0.processID),\($0.ownerName),\($0.layer),\($0.title),\($0.isOnscreen),\(t($0.frame))" }.joined(separator: ";"),
    monitors.map { "\($0.id.rawValue),\($0.notchHeight),\(t($0.frame)),\(t($0.physicalFrame))" }.joined(separator: ";"),
    windows.map { "\($0.id.rawValue),\($0.processID.map { "\($0)" } ?? "-"),\($0.title),\($0.subrole ?? "-"),\(t($0.frame))" }.joined(separator: ";"),
    last.map { "\($0.key),\($0.value.rawValue)" }.joined(separator: ";"),
    list(some), pairs(held, ",", ";"), list(space), list(removed), "\(knows)", "\(now)",
    deadlines.map { "\($0.key.rawValue),\($0.value == .infinity ? "-" : "\($0.value)")" }.joined(separator: ";"),
  ]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}

private func flag(_ v: Bool?) -> String { v.map { "\($0)" } ?? "-" }
private func number(_ v: Double?) -> String { v.map { "\($0)" } ?? "-" }

@MainActor func checkDiscovery(_ random: inout Random) {
  var expected: [String] = [], rows: [String] = []
  for _ in 0..<4 {
    let w = WindowClassificationInput(
      appID: random.pick(["app", "app", "app", "com.apple.Dock", "com.apple.archiveutility", "com.raycast.macos"]),
      role: random.pick([nil, "AXWindow", "AXWindow", "AXWindow", "AXWindow", "AXSheet", "AXOther"]),
      subrole: random.pick([nil, "AXStandardWindow", "AXStandardWindow", "AXStandardWindow", "AXDialog", "AXFloatingWindow", "AXSystemDialog", "AXSystemFloatingWindow", "AXSheet", "AXOdd"]),
      title: random.pick(["", "T"]), closeButton: random.pick([nil, true, false, true]), zoomButton: random.pick([nil, true, false]),
      fullScreenButton: random.pick([nil, true, false]), resizable: random.chance(0.8), fixedHeight: random.pick([nil, false, true, false]), modal: random.chance(0.2))
    let rule: RuleWindow? = random.pick([nil, nil, nil, .forceTiled, .forceFloating]), outcome = classifyWindow(w, rule: rule)
    let layer = Int.random(in: -1...2, using: &random)
    expected.append(windowClassificationTrace(WindowID(rawValue: 7), w, rule: rule, outcome))
    expected.append("layer \(windowLayerIsEligible(layer, role: w.role, subrole: w.subrole, allowsConfiguredNonzeroLayer: w.modal))")
    rows.append([w.appID, w.role ?? "-", w.subrole ?? "-", "\(!w.title.isEmpty)", flag(w.closeButton), flag(w.zoomButton), flag(w.fullScreenButton),
      "\(w.resizable)", "\(w.fixedHeight == true)", "\(w.modal)", rule == .forceTiled ? "tiled" : rule == .forceFloating ? "floating" : "-", "\(layer + 1)"].joined(separator: ","))
    cover("window tiles", outcome.reason == "standard-window")
    cover("window cannot grow", outcome.reason == "cannot-grow")
    cover("window is a text accessory", outcome.reason == "text-accessory")
  }
  let limits: [Double?] = [random.pick([nil, 100, 400]), random.pick([nil, 100, 400]), random.pick([nil, 100, 400]), random.pick([nil, 100, 400.5])]
  expected.append("limits \(windowHasNonTilingSizeConstraints(minimumWidth: limits[0], maximumWidth: limits[1], minimumHeight: limits[2], maximumHeight: limits[3]))")
  let window = Rect(x: 100, y: 50, width: 800, height: 600)
  let bar = Rect(x: random.pick([100.0, 96, 95, 180]), y: random.pick([48.0, 47, 78, 120]), width: random.pick([800.0, 804, 720, 390]), height: random.pick([28.0, 0, 80, 81]))
  expected.append("title bar \(nativeTabGroupFrameIsInWindowChrome(bar, windowFrame: window))")

  func ids(_ random: inout Random, _ p: Double) -> [UInt64] { ([1, 2, 3, 4, 5] as [UInt64]).filter { _ in random.chance(p) } }
  let places = [Rect(x: 0, y: 0, width: 500, height: 500), Rect(x: 1, y: 0, width: 500, height: 500), Rect(x: 520, y: 0, width: 500, height: 500)]
  func frames(_ random: inout Random, _ p: Double) -> [WindowID: Rect] {
    var out: [WindowID: Rect] = [:]
    for id in ids(&random, p) { out[WindowID(rawValue: id)] = random.pick(places) }
    return out
  }
  let before = frames(&random, 0.4), listed = frames(&random, 0.4), tabbed = ids(&random, 0.5), retained = ids(&random, 0.1)
  let records = ids(&random, 0.85).map { ($0, NativeTabSurface(frame: random.pick(places), isOnscreen: random.chance(0.5))) }
  var hidden: [WindowID: Set<WindowID>] = [:]
  for id in before.keys.sorted(by: { $0.rawValue < $1.rawValue }) where random.chance(0.5) {
    let members = ids(&random, 0.4).map(WindowID.init(rawValue:)).filter { $0 != id }
    if !members.isEmpty { hidden[id] = Set(members) }
  }
  let surfaces = Dictionary(uniqueKeysWithValues: records.map { (WindowID(rawValue: $0.0), $0.1) })
  let turn = nativeTabTransition(previousFrames: before, listedFrames: listed, tabbedIDs: Set(tabbed.map(WindowID.init(rawValue:))),
    hiddenMembersByVisibleID: hidden, surfaces: surfaces, retainedIDs: Set(retained.map(WindowID.init(rawValue:))))
  let settling = nativeTabGroupsAreSettling(turn.hiddenMembersByVisibleID, listedFrames: listed, surfaces: surfaces)
  let groups = turn.hiddenMembersByVisibleID.sorted { $0.key.rawValue < $1.key.rawValue }
    .map { "\($0.key.rawValue):\($0.value.map(\.rawValue).sorted().map { "\($0)" }.joined(separator: "+"))" }.joined(separator: ",")
  expected.append("tabs \(pairs(turn.replacements)) \(groups) \(settling)")
  cover("tab replaced", !turn.replacements.isEmpty)
  cover("tab hidden", !turn.hiddenMembersByVisibleID.isEmpty)
  let previous: Double? = random.pick([nil, 9, 10.5, 11]), has = random.chance(0.8), event = random.chance(0.4)
  expected.append("deadline \(number(nativeTabSettleDeadline(previous: previous, hasGroups: has, observedEvent: event, settling: settling, now: 10)))")
  let deadline = random.pick([5.0, 40]), interval = random.pick([0.3, 30]), input = random.pick([1.0, 38, 500])
  expected.append("ready \(observationWatchdogReadyAt(deadline: deadline, interval: interval, latestInputAt: input))")

  var rest = ObservationWatchdogRest(), clock = 0.0, events = 0, touched = 0.0, rests: [String] = []
  for _ in 0..<7 {
    clock += random.pick([30.0, 60, 200])
    if random.chance(0.15) { events += 1 }
    if random.chance(0.1) { touched = clock }
    let found = random.chance(0.1), later = random.pick([29.0, 31, 61, 130, 299, 301])
    rest.recordRefresh(at: clock, foundChange: found, eventCount: events, latestInputAt: touched)
    let holds = rest.holds(at: clock + later, eventCount: events, latestInputAt: touched)
    expected.append("holds \(holds)")
    cover("watchdog rests", holds)
    rests.append("\(clock),\(found),\(events),\(touched),\(later)")
  }

  var tracker = CGWindowDiscoveryRetryTracker(), steps: [String] = [], at = 10.0
  for _ in 0..<6 {
    var open: [CGWindowDiscoveryIdentity: String] = [:]
    for id in 1...3 where random.chance(0.8) {
      open[CGWindowDiscoveryIdentity(windowID: WindowID(rawValue: UInt64(id)), processID: pid_t(id == 3 ? 2 : 1), ownerName: "", title: "")] =
        random.pick(["AX-unavailable", "AX-unmatched"])
    }
    tracker.observe(observed: Set(open.keys), unresolved: open, now: at)
    let due = tracker.dueProcessIDs(now: at), listed = random.chance(0.8)
    var line = "due \(list(due)) next \(number(tracker.nextRetryAt)) pending \(list(tracker.pendingWindowIDs))"
    tracker.completeRetries(processIDs: due, now: at, unresolved: listed ? open : nil)
    let sorted = tracker.entries.sorted { $0.key.windowID.rawValue < $1.key.windowID.rawValue }
    for (key, e) in sorted { line += " \(key.windowID.rawValue)/\(key.processID):\(e.attempts):\(number(e.nextRetryAt)):\(e.lastOutcome)" }
    expected.append(line)
    cover("retry spent", tracker.entries.values.contains { $0.attempts == 3 })
    steps.append((["\(at)", "\(listed)"] + open.map { "\($0.key.windowID.rawValue):\($0.key.processID):\($0.value)" }).joined(separator: ","))
    at += random.pick([0.05, 0.15, 0.25, 0.45])
  }

  var diagnostics: [CGWindowDiscoveryDiagnostic] = [], facts: [String] = []
  for id in 1...Int.random(in: 1...10, using: &random) {
    let windowID = WindowID(rawValue: UInt64(id)), record = CGWindowRecord(id: UInt32(id), processID: 5, layer: 0, title: "", frame: window)
    let owner: pid_t? = random.pick([nil, nil, 5, 5, 6]), floating = random.chance(0.4), transient = random.chance(0.2)
    let full = random.chance(0.15), small = random.chance(0.15)
    let ignored: String? = random.pick([nil, nil, frameBelowMinimumAreaReason, "odd"]), process: String? = random.pick([nil, nil, nil, "accessory"])
    let app = random.pick(["app", "app", "com.apple.dock"]), since = 10 - Double.random(in: 0...3, using: &random)
    let (kind, reason) = cgWindowDiscoveryClassification(
      record: record, windows: [Window(id: windowID, appID: app, title: "", frame: window, processID: owner, floating: floating)],
      processIDsByWindowID: owner.map { [windowID: $0] } ?? [:], appIdentity: app, ignoredProcessReason: process,
      nativeFullscreenWindowIDs: full ? [windowID] : [], nativeFullscreenProcessIDs: [], monitors: [],
      transientWindowIDs: transient ? [windowID] : [], minimizedWindowIDs: small ? [windowID] : [], ignoredReasonsByWindowID: ignored.map { [windowID: $0] } ?? [:])
    diagnostics.append(CGWindowDiscoveryDiagnostic(
      identity: .init(windowID: windowID, processID: 5, ownerName: "", title: ""), appIdentity: app, classification: kind, reason: reason,
      retry: kind == .unresolved ? .init(firstObservedAt: since, attempts: 2, lastOutcome: "x") : nil))
    facts.append("\(id),\(owner.map { "\($0)" } ?? "-"),\(floating),\(transient),\(full && owner == 5),\(small),\(ignored ?? "-"),\(process ?? "-"),\(app),\(since)")
  }
  expected.append(formattedCGWindowDiscoveryStatus(diagnostics, now: 10))
  let attempt = Int.random(in: 0...9, using: &random), knows = random.chance(0.5), wait: Double? = random.pick([nil, 9, 11])
  expected.append("owner \(number(transientOwnerResolutionRetryDeadline(afterAttempt: attempt, now: 10))) \(transientOwnerResolutionIsDue(ownerKnown: knows, attempts: attempt, retryAfter: wait, now: 10))")

  func placed(_ frames: [WindowID: Rect]) -> String { frames.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue),\(t($0.value))" }.joined(separator: ";") }
  let tabRows = records.map { "\($0.0),5,,0,,\($0.1.isOnscreen),\(t($0.1.frame))" }.joined(separator: ";")
  let hiddenRows = hidden.flatMap { key, members in members.map { "\(key.rawValue),\($0.rawValue)" } }.joined(separator: ";")
  let fields: [String] = [
    "discovery", rows.joined(separator: ";"), limits.map(number).joined(separator: ","), "\(t(bar));\(t(window))",
    placed(before), placed(listed), tabbed.map { "\($0)" }.joined(separator: ","),
    tabRows, hiddenRows,
    retained.map { "\($0)" }.joined(separator: ","), "\(number(previous)),\(has),\(event),\(deadline),\(interval),\(input)",
    rests.joined(separator: ";"), steps.joined(separator: ";"), facts.joined(separator: ";"), "\(attempt),\(knows),\(number(wait))",
  ]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}
