import Foundation
@testable import DefiConfig
@testable import DefiCore
@testable import DefiIPC
@testable import DefiModel
@testable import DefiRuntime

/// What a scenario keeps besides the state: the counterpart of `Extras` in `eval_gestures.blood`.
struct Extras {
  var retry: WidthRetry?
  var switcher = RecentWindowsSwitcher()
  var cheatsheet = CheatsheetState()
  var drop: MouseDropTarget?
  var edge: DragEdgeScroll?
  var edgePointer = (x: 0.0, y: 0.0)
  var settlement: MouseGestureSettlement?
  var click: DeferredMouseFocusIntent?
  var focus = FocusState()
  var command: (PendingAnimatedFocus, FocusSubmissionID)?
  var workspace: (PendingWorkspaceFocus, FocusSubmissionID)?
  var pointer: PendingPointerFocus?
  var pointerSubmission: FocusSubmissionID?
  var sent = EventStreamState(workspaces: WorkspaceStateSnapshot(focusedMonitorID: nil, monitors: []), windows: [])
}

func shown(_ r: WidthRetry?) -> String {
  r.map { "\($0.windowID.rawValue) \($0.workspaceID.rawValue) \($0.width) \($0.refusedWidth) \(t($0.columnWidth)) \(t($0.currentColumnWidth)) \($0.followsCommand)" } ?? "-"
}

private func shown(_ s: MouseStackTarget) -> String { "\(s.monitorID.rawValue) \(s.workspaceID.rawValue) \(s.columnIndex) \(s.row)" }
private func shown(_ d: MouseDropTarget?) -> String {
  switch d {
  case nil: "-"
  case .column(let i): "column \(i)"
  case .stack(let s): "stack \(shown(s))"
  case .rejectedStack(let s): "rejected \(shown(s))"
  case .display(let m, let w, let gap): "display \(m.rawValue) \(w.rawValue) \(gap)"
  }
}

private func shown(_ e: any Error) -> String {
  guard let e = e as? OverviewRuntimeError else { return "OverviewError.Refused" }
  let name = switch e {
  case .staleWindow: "StaleWindow"
  case .staleSource: "StaleSource"
  case .transientWindow: "TransientWindow"
  case .nativeFullscreen: "NativeFullscreen"
  case .unknownMonitor: "UnknownMonitor"
  case .unknownWorkspace: "UnknownWorkspace"
  case .invalidDropTarget: "InvalidTarget"
  case .classificationChanged: "ClassificationChanged"
  }
  return "OverviewError.\(name)"
}

private func shown(_ frames: [WindowID: Rect]) -> String { byID(frames).map { "\($0.0):\(t($0.1))" }.joined(separator: " ") }

private func shown(_ r: PendingAnimatedFocus) -> String {
  "\(r.windowID.rawValue)|\(t(r.previousSelectedWindowID))|\(r.monitorID.rawValue)|\(r.sourceWorkspaceID.rawValue)|\(r.commandGeneration)|\(r.focusInputTimestamp)|\(t(r.cursorWarpInputTimestamp))|\(r.retryCount)"
}
private func shown(_ r: PendingWorkspaceFocus) -> String {
  "\(r.requestedWindowID.rawValue)|\(t(r.previousWorkspaceID))|\(r.monitorID.rawValue)|\(r.requestedWorkspaceID.rawValue)|\(r.restoresPreviousWorkspaceOnCancellation)|\(r.commandGeneration)|\(r.focusInputTimestamp)|\(t(r.cursorWarpInputTimestamp))|\(r.retryCount)"
}
private func shown(_ r: PendingPointerFocus?) -> String { r.map { "\($0.windowID.rawValue)|\($0.generation)|\($0.timestamp)|\($0.retryCount)" } ?? "-" }
private func shown(_ e: FocusCompletionEffect) -> String {
  switch e {
  case .stale: "stale"
  case .settled: "settled"
  case .selectionChanged(let m): "changed \(m.rawValue)"
  }
}
private func shown(_ f: FocusState) -> String {
  let displaced = switch f.displacedPointerFocusRecovery {
  case nil: "-"
  case .command(let r, let at): "c\(shown(r))@\(at)"
  case .workspace(let r, let at): "w\(shown(r))@\(at)"
  }
  let generation = f.submittedWorkspaceFocusGeneration.map { "\($0)" } ?? "-"
  return "[\(t(f.lastPointerWindowID)) \(f.pendingAnimatedFocus.map { shown($0) } ?? "-") \(f.submittedCommandFocus.map { shown($0) } ?? "-") \(f.pendingWorkspaceFocus.map { shown($0) } ?? "-") \(generation) \(displaced) \(shown(f.submittedPointerFocus)) \(shown(f.pendingPointerFocus)) \(f.pointerFocusGeneration)]"
}

private let results: [NativeFocusResult] = [
  .completed, .completed, .completedWithoutMutation, .frameSuperseded, .superseded, .supersededAfterMutation, .cancelled, .cancelled, .cancelledAfterMutation,
  .cancelledAfterInputMutation, .cancelledAfterInputMutation, .failed, .failed, .failed, .failedAfterMutation,
]

extension Scenario {
  func anyWindow(_ random: inout Random) -> WindowID {
    let ids = state.windows.keys.sorted { $0.rawValue < $1.rawValue }
    return random.chance(0.9) ? ids.randomElement(using: &random) ?? WindowID(rawValue: 1) : WindowID(rawValue: UInt64(random.int(1...Int(next))))
  }

  /// A window on screen most of the time, tiled if any is.
  func shownWindow(_ random: inout Random) -> WindowID {
    let ids = state.monitors.flatMap { m in m.workspaces.filter { $0.id == m.activeWorkspace }.flatMap(\.columns).flatMap(\.windows) }
    return random.chance(0.95) ? ids.randomElement(using: &random) ?? anyWindow(&random) : anyWindow(&random)
  }

  /// Near an edge or the middle of something drawn, or anywhere on the desk.
  func spot(_ random: inout Random, near id: WindowID? = nil) -> (x: Double, y: Double) {
    let frames = mouseDropPreviewFrames(in: state, viewports: viewports).sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
    if random.chance(0.75), let f = frames.randomElement(using: &random) {
      let x = f.x + f.width * random.pick([0, 0.1, 0.3, 0.5, 0.5, 0.8, 1]) + random.points(-30...30)
      return (x, f.y + f.height * random.pick([0, 0, 0.3, 0.5, 0.7, 1]) + random.points(-30...30))
    }
    guard let d = displays.randomElement(using: &random)?.frame else { return (0, 0) }
    return (d.x + random.points(-60...(d.width + 60)), d.y + random.points(-60...(d.height + 60)))
  }

  mutating func gesture(_ random: inout Random) throws {
    switch random.int(0...21) {
    case 20, 21: try report(&random)
    case 0, 1: retry(&random)
    case 2: recent(&random)
    case 3: sheet(&random)
    case 4...7: drag(&random)
    case 8, 9: push(&random)
    case 10: settle(&random)
    case 11, 12: edit(&random)
    case 13, 14: land(&random)
    case 15: claim(&random)
    default:
      let flow = random.pick([[0, 2, 4], [11, 15, 16, 14, 15, 16], [6, 8, 9], [11, 15, 16], [11, 14, 15, 16], []])
      let fails = random.chance(0.3)
      for op in flow { refocus(&random, op, fails: fails) }
      for _ in 0..<2 { refocus(&random, random.int(0...19)) }
    }
  }

  /// What scripts read: both lists, the first line of a subscription and the events since the last one.
  private mutating func report(_ random: inout Random) throws {
    let order = displays.map(\.id).shuffled(using: &random)
    let monitor = displays.randomElement(using: &random)?.id
    let open = random.chance(0.2)
    let hidden = Set(state.windows.keys.filter { $0.rawValue % 3 == 0 })
    let names = Dictionary(uniqueKeysWithValues: displays.compactMap { d in d.name.map { (d.id, $0) } })
    func workspaces(_ geometry: WorkspaceGeometry?) -> WorkspaceStateSnapshot {
      makeWorkspaceStateSnapshot(
        monitors: state.monitors, windows: state.windows, displayOrder: order, focusedMonitorID: monitor, workspaceIcons: config.workspaces.icons,
        nativeFullscreenWindowIDs: state.nativeFullscreenWindowIDs, scratchpadWindowIDs: Set(state.scratchpadWindowIDs), overviewOpen: open,
        layout: { state.layout(on: $0) }, geometry: geometry)
    }
    func windows(_ geometry: ((WindowID) -> WindowGeometry)?) -> WindowListSnapshot {
      makeWindowListSnapshot(
        monitors: state.monitors, windows: state.windows, displayOrder: order, focusedMonitorID: monitor,
        scratchpadWindowIDs: Set(state.scratchpadWindowIDs), nativeFullscreenWindowIDs: state.nativeFullscreenWindowIDs, layout: { state.layout(on: $0) },
        appName: { $0.processID == 100 ? "One/Two" : $0.processID == 102 ? "Three" : nil }, geometry: geometry)
    }
    let now = EventStreamState(workspaces: workspaces(nil), windows: windows(nil).windows)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    func json(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
    var lines = [
      try json(windows { WindowGeometry(frame: nil, observedFrame: nil, visible: !hidden.contains($0)) }),
      try json(workspaces(WorkspaceGeometry(names: names, frames: frames, visibleFrames: viewports))),
      try json(StreamEvent.snapshot(now)),
    ]
    let events = streamEvents(from: extras.sent, to: now)
    for e in events { cover("event \(e.event)", true) }
    lines += try events.map(json)
    lines += now.workspaces.monitors.map { m in "\(m.display): " + m.workspaces.map { $0.name ?? "\($0.position)" }.joined(separator: " ") }
    lines += now.windows.map { "\($0.id)\t\($0.appName ?? $0.appID)\t\($0.title)" }
    extras.sent = now
    step(
      ["report", order.map { "\($0.rawValue)" }.joined(separator: ","), t(monitor), "\(open)", displays.compactMap { d in d.name.map { "\(d.id.rawValue):\($0)" } }.joined(separator: ";"),
        hidden.map { "\($0.rawValue)" }.joined(separator: ",")], lines.joined(separator: "\n"))
  }

  private mutating func retry(_ random: inout Random) {
    if random.chance(0.6), let monitor = displays.randomElement(using: &random)?.id, let id = state.selectedWindowID(on: monitor), var actual = target(of: id) {
      actual.width += random.pick([60, 200])
      let learned = learnTiledWindowWidth(id, actualFrame: actual, state: &state, viewports: viewports)
      step(["width", t(id), t(actual)], "\(learned)")
      aim()
      run(random.pick(["set-column-width -200", "set-column-width -10%", "set-column-width 20%", "cycle-width previous"]), on: monitor)
    }
    if extras.retry == nil {
      let id = shownWindow(&random)
      extras.retry = openingWidthRetry(for: id, state: state, viewports: viewports)
      step(["opening", t(id)], shown(extras.retry))
    }
    guard let r = extras.retry, random.chance(0.8) else { return }
    let width = random.pick([r.width, r.width + 10, (r.width + r.refusedWidth) / 2, r.refusedWidth])
    extras.retry = nil
    let accepted = acceptWidthRetry(r, actualWidth: width, state: &state, viewports: viewports)
    cover("retry accepted", accepted)
    step(["answer", "\(width)"], "\(accepted)")
  }

  private mutating func recent(_ random: inout Random) {
    for _ in 0..<random.int(1...4) {
      var line = ["recent"], answer: String?
      switch random.int(0...9) {
      case 0...5:
        let forward = random.chance(0.6), same = random.chance(0.3), monitor = random.chance(0.9) ? displays.randomElement(using: &random)?.id : nil
        line += [forward ? "next" : "previous", "\(same)", t(monitor)]
        extras.switcher.step(forward: forward, sameApp: same, on: monitor, in: state)
      case 6, 7:
        let scope = random.pick([nil, nil, RecentWindowsScope.all, .monitor, .workspace])
        line += ["scope", scope.map { "\($0)" } ?? "-"]
        extras.switcher.setScope(scope, in: state)
        cover("switcher narrowed", extras.switcher.scope != .all)
      case 8:
        line.append("retain")
        extras.switcher.retainManagedWindows(in: state)
      default:
        line.append("close")
        answer = t(extras.switcher.close())
      }
      let w = extras.switcher
      step(line, answer ?? "\(t(w.windowIDs)) \(w.selection) \(w.scope) \(t(w.monitorID))")
    }
  }

  private mutating func sheet(_ random: inout Random) {
    for _ in 0..<random.int(1...4) {
      let a = random.chance(0.6), b = random.chance(0.4), hold = random.chance(0.8)
      let (name, input): (String, CheatsheetInput) = random.pick([
        ("modifiers", .modifiersChanged(matches: a, released: b)), ("modifiers", .modifiersChanged(matches: a, released: b)), ("key", .keyDown(modifiersHeld: a)),
        ("elapsed", .holdElapsed), ("elapsed", .holdElapsed), ("toggle", .toggle), ("dismiss", .dismiss),
      ])
      extras.cheatsheet.handle(input, holdEnabled: hold)
      cover("cheatsheet held", name == "elapsed" && extras.cheatsheet.isVisible)
      step(["sheet", name, "\(a)", "\(b)", "\(hold)"], "\(extras.cheatsheet.isVisible) \(extras.cheatsheet.holdPending)")
    }
  }

  /// Swift traps when such a window is dragged to the display its owner is on: it places the owner twice.
  private func isAwayFromOwner(_ id: WindowID) -> Bool {
    let root = transientRootWindowID(id, windows: state.windows)
    return root != id && state.location(containing: root)?.workspaceID != state.location(containing: id)?.workspaceID
  }

  private mutating func drag(_ random: inout Random) {
    let id = shownWindow(&random)
    guard !isAwayFromOwner(id) else { return }
    if random.chance(0.4) {
      let from = mouseDropPreviewFrames(in: state, viewports: viewports)[id] ?? target(of: id) ?? Rect(x: 0, y: 0, width: 300, height: 300)
      let to = spot(&random)
      var actual = from
      if random.chance(0.8) { actual.x = to.x - from.width / 2 }
      if random.chance(0.6) { actual.y = to.y - from.height / 2 }
      if random.chance(0.2) { actual.width += random.pick([-60, 1, 90]) }
      let initial = random.chance(0.6) ? from : nil
      let was = mouseTranslatedTiledWindowID(candidateWindowIDs: [id], externallyChangedFrames: [id: actual], state: state, viewports: viewports, monitorFrames: frames) == id
      var next = state
      let changed = reorderTiledWindowAfterCompletedMouseDrag(id, actualFrame: actual, initialFrame: initial, state: &next, viewports: viewports, monitorFrames: frames)
      if isBroken(next) { return }
      cover("dragged to another place", changed)
      cover("dragged to another display", changed && next.monitorID(containing: id) != state.monitorID(containing: id))
      state = next
      step(["dragged", t(id), t(actual), t(initial)], "\(was) \(changed)")
      return
    }
    extras.drop = nil
    step(["aimed", "0", "0,0", "true"], "- false - - " + shown(mouseDropHeldFrames(WindowID(rawValue: 0), nil, state: state, viewports: viewports, monitorFrames: frames)))
    for _ in 0..<random.int(1...3) {
      let p = spot(&random), stacks = random.chance(0.9)
      let next = mouseDropTarget(id, pointer: p, previous: extras.drop, allowsStacking: stacks, state: state, viewports: viewports, monitorFrames: frames)
      let moved = mouseDropSlotMoved(id, from: extras.drop, to: next, state: state, viewports: viewports, monitorFrames: frames)
      let hint = next.flatMap { mouseDropHintFrame(id, $0, state: state, viewports: viewports) }
      let rejected = mouseDropRejectedFrame(next, state: state, viewports: viewports)
      let held = mouseDropHeldFrames(id, next, state: state, viewports: viewports, monitorFrames: frames)
      if let next {
        var landed = state
        applyMouseDrop(id, next, state: &landed, viewports: viewports, monitorFrames: frames)
        if isBroken(landed) { return }
        switch next {
        case .column: cover("aimed at a column", true)
        case .stack: cover("aimed at a stack", true)
        case .rejectedStack: cover("aimed at a full stack", true)
        case .display: cover("aimed at a display", true)
        }
      }
      extras.drop = next
      step(["aimed", t(id), "\(p.x),\(p.y)", "\(stacks)"], "\(shown(next)) \(moved) \(t(hint)) \(t(rejected)) \(shown(held))")
    }
    guard let drop = extras.drop, random.chance(0.7) else { return }
    extras.drop = nil
    let changed = applyMouseDrop(id, drop, state: &state, viewports: viewports, monitorFrames: frames)
    cover("dropped", changed)
    step(["dropped", t(id)], "\(changed)")
  }

  private mutating func push(_ random: inout Random) {
    let id = shownWindow(&random)
    extras.edge = DragEdgeScroll(windowID: id, state: state, viewports: viewports, monitorFrames: frames)
    step(["edge", t(id)], "\(extras.edge != nil)")
    guard var edge = extras.edge else { return }
    let v = edge.viewport
    var p = (x: random.chance(0.5) ? v.x + random.points(-5...55) : v.x + v.width - random.points(-5...55), y: v.y + random.points(-10...600))
    for _ in 0..<random.int(2...8) {
      if random.chance(0.2) { p.x += random.points(-30...30) }
      if random.chance(0.03) { p = spot(&random) }
      clock += random.pick([0.008, 0.016, 0.1, 0.3])
      let refresh = random.pick([60.0, 120])
      let changed = edge.advance(pointer: p, now: clock, refreshRate: refresh, state: state)
      let to = edge.targetPointer(p)
      let anchor = WorkspaceScrollAnchor(monitorID: edge.anchor.monitorID, workspaceID: edge.anchor.workspaceID, scrollOffset: edge.offset)
      let kept = windowStaysInView(id, holding: anchor, state: state, viewports: viewports)
      let current = edge.isCurrent(state: state, viewports: viewports, monitorFrames: frames)
      cover("scrolled at an edge", edge.scrolled)
      extras.edge = edge
      step(["push", "\(p.x),\(p.y)", "\(clock)", "\(refresh)"], "\(changed) \(edge.offset) \(edge.isInEdgeZone) \(edge.scrolled) \(current) \(to.x),\(to.y) \(kept)")
    }
    guard random.chance(0.5) else { return }
    state = edge.applied(to: state)
    extras.edge = nil
    step(["applied"], "-")
  }

  private mutating func settle(_ random: inout Random) {
    var frame = random.rect(0...900, 0...900, 100...900, 100...900)
    let slow = random.chance(0.5)
    var s = MouseGestureSettlement(
      generation: 1, windowID: WindowID(rawValue: 1), initialFrame: frame, releasedFrame: frame, now: clock,
      maximumDuration: mouseGestureSettlementMaximumDuration(latencySensitive: slow))
    step(["settled", "begin", t(frame), "\(clock)", "\(slow)"], "-")
    for _ in 0..<random.int(1...5) {
      clock += random.pick([0.01, 0.05, 0.2])
      if random.chance(0.4) { frame.x += random.pick([0.5, 3, 40]) }
      if random.chance(0.2) { frame.height += random.pick([0.5, 40]) }
      let update = advanceMouseGestureSettlement(s, actualFrame: frame, now: clock)
      s = update.settlement
      cover("release settled", update.shouldFinish && s.observedPostReleaseChange)
      step(["settled", "advance", t(frame), "\(clock)"], "\(update.shouldFinish) \(s.observedPostReleaseChange) \(s.nextCheckAt) \(t(s.stableSince))")
    }
  }

  private func intent(_ id: WindowID, _ kind: String) -> OverviewWindowIntent {
    guard let at = state.location(containing: id) else {
      return OverviewWindowIntent(windowID: id, expectedAppID: "", sourceMonitorID: MonitorID(rawValue: 0), sourceWorkspaceID: WorkspaceID(rawValue: ""))
    }
    return OverviewWindowIntent(
      windowID: id, expectedAppID: kind == "stale" ? "other" : state.windows[id]?.appID ?? "", sourceMonitorID: at.monitorID, sourceWorkspaceID: at.workspaceID)
  }

  private mutating func edit(_ random: inout Random) {
    let id = anyWindow(&random), kind = random.pick(["window", "window", "card", "card", "card", "card", "stale"])
    let edits = layoutSpecs.filter { spec in (try? parseCommand(spec.argument.suggestions(workspaces: ["dev"]).first.map { "\(spec.name) \($0)" } ?? spec.name))?.editsSelectedLayout == true }
    let spec = random.chance(0.9) ? random.pick(edits) : random.pick(layoutSpecs)
    var line = spec.name
    if let argument = spec.argument.suggestions(workspaces: ["dev", "web", "1"]).randomElement(using: &random) { line += " \(argument)" }
    guard let command = try? parseCommand(line) else { return }
    let frame = random.chance(0.5) ? random.rect(0...1_500, 0...800, 200...900, 100...700) : nil
    let given = frame.map { [id: $0] } ?? [:]
    var next = state, answer: String
    do {
      let changed = kind == "window"
        ? try applyLayoutCommand(command, toWindow: id, viewports: viewports, displays: frames, floatingFrames: given, state: &next)
        : try applyOverviewLayoutCommand(command, intent: intent(id, kind), viewports: viewports, displays: frames, floatingFrames: given, state: &next)
      if isBroken(next) { return }
      cover("edited from a card", kind == "card" && next != state)
      cover("edited by window", kind == "window" && next != state)
      state = next
      answer = shown(changed)
    } catch {
      cover("edit refused", true)
      answer = shown(error)
    }
    step(["edit", kind, t(id), line, t(frame)], answer)
  }

  private mutating func land(_ random: inout Random) {
    guard let monitor = state.monitors.randomElement(using: &random), let workspace = monitor.workspaces.randomElement(using: &random) else { return }
    if random.chance(0.15) {
      let id = random.chance(0.9) ? monitor.id : MonitorID(rawValue: 9), name = random.chance(0.9) ? workspace.id : WorkspaceID(rawValue: "none")
      var next = state, answer: String
      do {
        answer = t(try focusOverviewWorkspace(monitorID: id, workspaceID: name, state: &next))
        state = next
      } catch { answer = shown(error) }
      return step(["show", t(id), name.rawValue], answer)
    }
    let id = anyWindow(&random)
    guard !state.monitors.contains(where: { $0.workspaces.contains { $0.scratchpadWindows?.contains(id) == true } }) else { return }
    let floating = state.windows[id]?.floating == true
    let column = random.int(0...workspace.columns.count + (random.chance(0.05) ? 1 : 0))
    let kind = random.chance(0.15) ? "new" : random.chance(floating ? 0.9 : 0.05) ? "floating" : random.pick(["column", "stack"])
    let to: OverviewDropTarget, line: [String]
    switch kind {
    case "new":
      let index = random.int(0...monitor.workspaces.count)
      (to, line) = (.newWorkspace(monitorID: monitor.id, index: index), ["-", "\(index)"])
    case "floating":
      let r = Rect(x: random.pick([-0.1, 0.2, 0.7]), y: random.pick([0, 0.4, 0.9]), width: random.pick([0.2, 0.5, 1.2]), height: random.pick([0.3, 0.8, 0]))
      (to, line) = (.floating(monitorID: monitor.id, workspaceID: workspace.id, relativeFrame: r), [workspace.id.rawValue, t(r)])
    case "column":
      (to, line) = (.newColumn(monitorID: monitor.id, workspaceID: workspace.id, columnIndex: column), [workspace.id.rawValue, "\(column)"])
    default:
      let rows = workspace.columns.indices.contains(column) ? workspace.columns[column].windows.count : 0
      let row = random.int(0...rows)
      (to, line) = (.stack(monitorID: monitor.id, workspaceID: workspace.id, columnIndex: column, windowIndex: row), [workspace.id.rawValue, "\(column)", "\(row)"])
    }
    var next = state, answer: String
    do {
      let r = try applyOverviewDrop(intent(id, "card"), target: to, viewports: viewports, state: &next)
      cover("card landed \(kind)", true)
      state = next
      answer = "\(r.monitorID.rawValue) \(r.workspaceID.rawValue) \(r.focusedWindowID.rawValue) \(shown(r.floatingFrameUpdates))"
    } catch {
      cover("card refused", true)
      answer = shown(error)
    }
    step(["land", t(id), t(monitor.id), kind] + line, answer)
  }

  private mutating func claim(_ random: inout Random) {
    func moment(_ r: inout Random) -> Double { Double(r.int(0...4)) }
    for _ in 0..<3 {
      let at = random.chance(0.7) ? moment(&random) : nil, window = random.chance(0.7) ? anyWindow(&random) : nil
      let consumed = moment(&random), focused = random.chance(0.4) ? window ?? anyWindow(&random) : anyWindow(&random)
      let changed = random.chance(0.6), released = random.chance(0.4), rebindable = random.chance(0.4)
      let latest = moment(&random), pressed = moment(&random), now = moment(&random)
      extras.click = updatedDeferredMouseFocusIntent(
        current: extras.click, consumedMouseFocusIntentTimestamp: consumed, mouseFocusIntentWindowID: at == nil ? nil : window, mouseFocusIntentTimestamp: at,
        focusedWindowID: focused, nativeFocusChanged: changed, mouseInteractionEnded: released, nativeFocusTargetIsNew: rebindable)
      let wants = mouseReleaseFocusIntentIsCurrent(
        focusedWindowID: focused, mouseFocusIntentWindowID: window, mouseFocusIntentTimestamp: at, latestCommandInputTimestamp: latest, nativeFocusChanged: changed)
      let explains = sameApplicationFocusIntentIsCurrent(sameApplication: true, latestPressTimestamp: pressed, latestCommandInputTimestamp: latest, now: now)
      let click = extras.click.map { "\($0.timestamp) \(t($0.windowID)) \($0.focusObserved) \($0.mouseInteractionEnded)" } ?? "-"
      cover("click followed", extras.click?.focusObserved == true)
      step(["click", t(at), t(window), "\(consumed)", t(focused), "\(changed)", "\(released)", "\(rebindable)", "\(latest)", "\(pressed)", "\(now)"], "\(click) \(wants) \(explains)")

      let f = (0..<8).map { _ in random.chance(0.5) }, activated = random.chance(0.4) ? moment(&random) : nil
      let ready = nativeFocusMutationIsReady(
        nativeFocusChanged: f[0], mouseInteractionEnded: false, leftMouseButtonDown: f[1], deferredMouseFocusPending: f[2], deferredMouseFocusReady: f[3],
        mouseReleaseFocusIntentCurrent: f[4], keyboardFocusIntentCurrent: f[5], nativeFocusSuppressed: f[7], applicationActivationTimestamp: activated,
        latestCommandInputTimestamp: latest, sameApplicationFocusIntentCurrent: f[6])
      step(["claim"] + f.map { "\($0)" } + [t(activated), "\(latest)"], "\(ready)")

      guard let monitor = state.monitors.randomElement(using: &random) else { return }
      let workspace = random.chance(0.8) ? monitor.activeWorkspace : monitor.workspaces.randomElement(using: &random)!.id
      let held = WindowRemovalFocusGuard(monitorID: monitor.id, workspaceID: workspace, inputTimestamp: 2, removedAt: random.pick([0.5, 1.5, 2.5]))
      let switched = min(latest, random.pick([0, 1, 2, 3]))
      let native = random.chance(0.8) ? anyWindow(&random) : nil
      let decision = windowRemovalFocusDecision(guard: held, nativeFocusedWindowID: native, nativeFocusChanged: changed, latestUserInputTimestamp: latest,
        latestSwitchInputTimestamp: switched, state: state)
      let text = switch decision {
      case .accept: "accept"
      case .contested(let id): "contested \(t(id))"
      case .wait(let id): "wait \(t(id))"
      case .preserve(let id): "preserve \(t(id))"
      }
      cover("focus preserved after a close", text.hasPrefix("preserve"))
      let actions = [true, false].map { t(guardedWindowRemovalFocusAction(decision: decision, focusGuard: held, newlyCreated: $0, latestUserInputTimestamp: latest)?.windowID) }
      step(["guard", t(monitor.id), workspace.rawValue, "2", t(native), "\(changed)", "\(latest)", "\(held.removedAt)", "\(switched)"], "\(text) \(actions.joined(separator: " "))")
    }
  }

  private mutating func refocus(_ random: inout Random, _ op: Int, fails: Bool = false) {
    var line: [String], answer = "-"
    let input = Double(random.int(0...4)), generation = UInt64(random.pick([1, 1, 1, 1, 2])), keeps = random.chance(0.15)
    let result = fails ? .failed : random.pick(results)
    guard let monitor = state.monitors.randomElement(using: &random) else { return }
    let chosen = random.chance(0.8) ? state.selectedWindowID(on: monitor.id) ?? anyWindow(&random) : anyWindow(&random)
    let warp = random.chance(0.4) ? input : nil
    switch op {
    case 0, 1:
      let workspace = random.chance(0.85) ? monitor.activeWorkspace : monitor.workspaces.randomElement(using: &random)!.id
      let siblings = state.monitors.flatMap(\.workspaces).first { $0.id == workspace }.map { $0.columns.flatMap(\.windows) } ?? []
      let previous = random.chance(0.8) ? siblings.randomElement(using: &random) : nil
      let r = PendingAnimatedFocus(
        windowID: chosen, previousSelectedWindowID: previous, monitorID: monitor.id, sourceWorkspaceID: workspace, commandGeneration: generation,
        focusInputTimestamp: input, cursorWarpInputTimestamp: warp, retryCount: random.int(0...3))
      extras.focus.queueCommand(r)
      line = ["queue", shown(r)]
    case 2, 3:
      if let r = extras.focus.pendingAnimatedFocus { extras.command = (r, extras.focus.submitCommand(r)) }
      line = ["submit"]
    case 4, 5:
      if let (r, submission) = extras.command {
        let e = extras.focus.completeCommand(r, submission: submission, result: result, commandGeneration: generation, keepsRequestedWindow: keeps, state: &state)
        answer = shown(e)
        cover("command focus rolled back", answer.hasPrefix("changed"))
        cover("command focus retried", extras.focus.pendingAnimatedFocus?.retryCount == r.retryCount + 1)
      }
      line = ["finish", "\(result)", "\(generation)", "\(keeps)"]
    case 6, 7:
      let r = PendingWorkspaceFocus(
        monitorID: monitor.id, requestedWorkspaceID: monitor.activeWorkspace, previousWorkspaceID: random.chance(0.8) ? monitor.workspaces.randomElement(using: &random)?.id : nil,
        requestedWindowID: chosen, restoresPreviousWorkspaceOnCancellation: random.chance(0.8), commandGeneration: generation,
        focusInputTimestamp: input, cursorWarpInputTimestamp: warp, retryCount: random.int(0...1))
      extras.focus.queueWorkspace(r)
      line = ["queue-workspace", shown(r)]
    case 8:
      if let r = extras.focus.pendingWorkspaceFocus { extras.workspace = (r, extras.focus.submitWorkspace(r)) }
      line = ["submit-workspace"]
    case 9, 10:
      if let (r, submission) = extras.workspace {
        answer = shown(extras.focus.completeWorkspace(r, submission: submission, result: result, commandGeneration: generation, keepsRequestedWindow: keeps, state: &state))
        cover("workspace focus rolled back", answer.hasPrefix("changed"))
      }
      line = ["finish-workspace", "\(result)", "\(generation)", "\(keeps)"]
    case 11, 12, 13:
      let under = random.chance(0.9) ? shownWindow(&random) : nil, latest = random.chance(0.8) ? 0 : 5.0
      let ready = random.chance(0.6), restores = random.chance(0.2), follows = random.chance(0.85)
      var settings = config.input
      settings.focusFollowsMouse = follows
      let e = extras.focus.observePointer(
        windowID: under, timestamp: input, latestInputTimestamp: latest, ready: ready, restoresNativeFocus: restores, activeMonitorID: active,
        viewports: viewports, input: settings, state: state)
      switch e {
      case .stale: answer = "stale"
      case .redundant: answer = "redundant"
      case .changed(let recovery, let request):
        if request != nil { extras.pointer = request }
        cover("pointer asked for focus", request != nil)
        answer = "changed \(t(recovery)) \(shown(request))"
      }
      line = ["observe", t(under), "\(input)", "\(latest)", "\(ready)", "\(restores)", t(active), "\(follows)"]
    case 14:
      let under = random.chance(0.8) ? extras.focus.pendingPointerFocus?.windowID : shownWindow(&random), latest = random.chance(0.8) ? 0 : 5.0, ready = random.chance(0.8)
      switch extras.focus.resumePointer(latestInputTimestamp: latest, ready: ready, windowUnderPointerID: under) {
      case .waiting: answer = "waiting"
      case .stale: answer = "stale"
      case .ready(let r):
        extras.pointer = r
        cover("pointer focus resumed", true)
        answer = "ready \(shown(r))"
      }
      line = ["resume", "\(latest)", "\(ready)", t(under)]
    case 15:
      if let r = extras.pointer { extras.pointerSubmission = extras.focus.submitPointer(r) }
      line = ["submit-pointer"]
    case 16, 17:
      let under = random.chance(0.8) ? extras.pointer?.windowID : shownWindow(&random), latest = random.chance(0.85) ? 0 : 5.0
      let most = random.pick([nil, 0, 0.5]), again = random.chance(0.2)
      if let r = extras.pointer, let submission = extras.pointerSubmission {
        let e = extras.focus.completePointer(
          r, submission: submission, result: result, latestInputTimestamp: latest, windowUnderPointerID: under, commandGeneration: generation,
          activeMonitorID: active, viewports: viewports, maximumScrollAmount: most, acceptsAlreadySelectedWindow: again, state: &state)
        answer = switch e {
        case .stale: "stale"
        case .ignored(let rearm): "ignored \(rearm)"
        case .recover(let id): "recover \(t(id))"
        case .selectionChanged(let m): "changed \(m.rawValue)"
        case .resumeDisplaced: "resume"
        case .refresh: "refresh"
        }
        cover("pointer focus landed", answer.hasPrefix("changed"))
        cover("pointer focus gave back", answer == "resume")
      } else if extras.pointer != nil {
        answer = "stale"
      }
      line = ["finish-pointer", "\(result)", "\(latest)", t(under), "\(generation)", t(active), t(most), "\(again)"]
    case 18:
      if random.chance(0.5) {
        let (command, workspace, displaced) = (extras.focus.pendingAnimatedFocus ?? extras.focus.submittedCommandFocus, extras.focus.pendingWorkspaceFocus, extras.focus.displacedPointerFocusRecovery)
        extras.focus.interrupt()
        extras.focus.requeuePreservedFocusAfterMonitorRetention(command: command, workspace: workspace, displaced: displaced, state: state)
        cover("focus queued again", extras.focus.pendingAnimatedFocus != nil || extras.focus.pendingWorkspaceFocus != nil)
        line = ["interrupt"]
      } else {
        extras.focus.discardSupersededPendingFocus(commandGeneration: generation)
        line = ["discard", "\(generation)"]
      }
    default:
      let targets = [extras.focus.submittedCommandFocus?.windowID, extras.focus.pendingWorkspaceFocus?.requestedWindowID, extras.focus.pendingAnimatedFocus?.windowID].compactMap { $0 }
      let old = targets.randomElement(using: &random) ?? chosen, pending = random.chance(0.4)
      let new = WindowID(rawValue: old.rawValue + 1_000)
      let r = extras.focus.rebind(using: [old: new], workspaceWritePending: pending)
      cover("focus followed a new number", r.command != nil || r.workspace != nil)
      line = ["rebind", t(old), t(new), "\(pending)"]
      answer = "\(t(r.command)) \(t(r.workspace))"
    }
    step(["focus"] + line, "\(answer) \(shown(extras.focus))")
  }
}
