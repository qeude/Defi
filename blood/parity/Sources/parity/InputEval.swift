import DefiCore
import DefiModel
import Foundation
@testable import DefiMacOS

private func number(_ v: Double?) -> String { v.map { "\($0)" } ?? "-" }
private func text(_ v: Rect?) -> String { v.map { t($0) } ?? "-" }
private func text(_ p: CGPoint) -> String { "\(Double(p.x)),\(Double(p.y))" }
private func ids(_ s: Set<WindowID>) -> String { s.map(\.rawValue).sorted().map { "\($0)" }.joined(separator: ",") }

@MainActor func checkIntents(_ random: inout Random) {
  let tracker = UserInputTracker()
  var expected: [String] = [], rows: [String] = [], now = 10.0
  func maybe(_ random: inout Random) -> UInt64? { random.pick([nil, 1, 2, 3]) }
  func shown(_ id: WindowID?) -> String { id.map { "\($0.rawValue)" } ?? "-" }
  func shown(_ id: pid_t?) -> String { id.map { "\($0)" } ?? "-" }
  for _ in 0..<14 {
    now += random.pick([0, 0.25, 0.5, 1.5])
    let at = random.chance(0.15) ? now - 0.5 : now
    var row = "", said = ""
    let kind = Int.random(in: 0..<14, using: &random)
    switch kind {
    case 0...3:
      let source: UserInputTracker.FocusIntentSource? = random.pick([nil, .keyboard, .keyboard, .mouse(windowID: nil), .mouse(windowID: WindowID(rawValue: 1)), .mouse(windowID: WindowID(rawValue: 2))])
      let closes = random.chance(0.15), typing = random.chance(0.2), press = random.chance(0.4), aside = random.chance(0.3)
      tracker.record(timestamp: at, focusIntent: source, closeIntent: closes, typing: typing, press: press, scrollOrShift: aside)
      let name = switch source {
      case nil: "-"
      case .keyboard?: "key"
      case .mouse(let id)?: id.map { "\($0.rawValue)" } ?? "0"
      }
      row = "record,\(at),\(name),\(closes),\(typing),\(press),\(aside)"
    case 4: tracker.recordCapturedCommand(at: at); row = "command,\(at)"
    case 5 where random.chance(0.3): tracker.invalidate(at: at); row = "invalidate,\(at)"
    case 6, 7, 5:
      let window = maybe(&random).map(WindowID.init(rawValue:)), pid = maybe(&random).map { pid_t($0) }
      tracker.recordObservedFocus(windowID: window, processID: pid)
      row = "observe,\(at),\(shown(window)),\(shown(pid))"
    case 8: let pid = pid_t(Int.random(in: 1...3, using: &random)); tracker.recordApplicationActivation(processID: pid, at: at); row = "activation,\(at),\(pid)"
    case 9:
      let pid = pid_t(Int.random(in: 1...3, using: &random))
      if random.chance(0.25) { tracker.forgetActiveProcess(pid); row = "forget,\(at),\(pid)" } else { tracker.activeProcessID = pid; row = "active,\(at),\(pid)" }
    case 10:
      let front = tracker.snapshot.applicationActivation?.processID ?? 1
      let pid: pid_t? = random.pick([front, front, nil, 2]), a = tracker.pendingApplicationActivation(frontmostProcessID: pid, at: at)
      said = a.map { "\($0.processID)@\($0.timestamp)" } ?? "-"
      cover("activation pending", a != nil)
      row = "pending,\(at),\(shown(pid))"
    case 11 where random.chance(0.4):
      let snapshot = tracker.snapshot, pid = snapshot.applicationActivation?.processID ?? 1
      let time = random.pick([snapshot.applicationActivation?.timestamp ?? at, snapshot.latestFocusIntent?.timestamp ?? at])
      tracker.consumeApplicationActivation(processID: pid, at: time)
      tracker.consumeFocusIntent(at: time)
      row = "consume,\(time),\(pid)"
    default:
      let after = now - random.pick([0.0, 0.5, 1, 2, 4]), f = (0..<4).map { _ in maybe(&random) }
      let target = tracker.focusRecoveryTarget(
        after: after, excludingWindowID: f[0].map(WindowID.init(rawValue:)), excludingProcessID: f[1].map { pid_t($0) },
        fallbackWindowID: f[2].map(WindowID.init(rawValue:)), fallbackProcessID: f[3].map { pid_t($0) })
      said = target.map { "\($0.timestamp) \(shown($0.windowID)) \(shown($0.processID))" } ?? "-"
      cover("focus recovered", target != nil)
      row = "recovery,\(after),\(f.map { $0.map { "\($0)" } ?? "-" }.joined(separator: ","))"
    }
    rows.append(row)
    let s = tracker.snapshot
    let focus = s.latestFocusIntent.map { intent in
      switch intent.source {
      case .keyboard: "key@\(intent.timestamp)"
      case .mouse(let id): "\(shown(id))@\(intent.timestamp)"
      }
    } ?? "-"
    expected.append("\(row.split(separator: ",")[0]) \(said) \(s.latestEventTimestamp) \(tracker.latestRequestTimestamp) \(s.latestCapturedCommandTimestamp) \(focus) \(s.latestCloseIntent) \(s.latestTyping) \(s.latestPress) \(s.latestSwitchInput) \(s.applicationActivation.map { "\($0.processID)@\($0.timestamp)" } ?? "-") \(shown(tracker.activeProcessID)) \(shown(s.replacedProcessID))")
  }
  let fields = ["intents", rows.joined(separator: ";")]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}

@MainActor func checkEchoes(_ random: inout Random) {
  var echoes: [WindowID: InternalFocusSuppression] = [:], owners: [WindowID: pid_t] = [:], rows: [String] = [], expected: [String] = []
  let source: UserInputTracker.FocusIntentSource? = random.pick([nil, .keyboard, .keyboard, .mouse(windowID: nil), .mouse(windowID: WindowID(rawValue: 1))])
  let at = random.pick([8.0, 9, 9.5, 11]), focus = source.map { UserInputTracker.FocusIntent(timestamp: at, source: $0) }
  let results: [NativeFocusResult] = [.completed, .completedWithoutMutation, .frameSuperseded, .superseded, .supersededAfterMutation, .cancelled, .cancelledAfterMutation, .cancelledAfterInputMutation, .failed, .failedAfterMutation]
  func show(_ e: InternalFocusSuppression) -> String { "\(e.requestID) \(e.deadline) \(e.maximumInputTimestamp) \(number(e.completedAt))" }
  for id in 1...3 as ClosedRange<UInt64> where random.chance(0.8) {
    let window = WindowID(rawValue: id)
    let e = InternalFocusSuppression(requestID: id, deadline: random.pick([9.0, 10, 11]), maximumInputTimestamp: random.pick([7.0, 8, 9]), completedAt: random.pick([nil, 9, 9.5]))
    let pid = pid_t(Int.random(in: 1...2, using: &random)), request = random.pick([id, id, 9]), result = random.pick(results)
    let input = random.pick([8.0, 9.5]), deadline = random.pick([8.0, 12])
    (echoes[window], owners[window]) = (e, pid)
    let plain = internalFocusSuppressionConsumesEvent(e, suppressedWindowID: window, latestFocusIntent: focus)
    let activation = internalFocusSuppressionConsumesEvent(e, suppressedWindowID: window, latestFocusIntent: focus, applicationActivation: true)
    let after = internalFocusSuppressionAfterCompletion(e, requestID: request, result: result, at: 10)
    expected.append("\(id) \(plain) \(activation) \(show(extendingInternalFocusSuppression(e, through: input, deadline: deadline))) \(after.map(show) ?? "-")")
    cover("echo consumed", plain && focus != nil)
    cover("echo superseded", !plain)
    rows.append("\(id),\(e.requestID),\(e.deadline),\(e.maximumInputTimestamp),\(number(e.completedAt)),\(pid),\(request),\(result),\(input),\(deadline)")
  }
  for keep in [true, false] { expected.append("kept \(ids(Set(focusSuppressionsAfterRecoveryInvalidation(echoes, now: 10, preservingCompleted: keep).keys)))") }
  for pid in [1, 2] as [pid_t] { expected.append("echo \(activationEchoesInternalFocus(processID: pid, suppressions: echoes, owners: owners, latestFocusIntent: focus, now: 10))") }
  let name = switch source {
  case nil: "-"
  case .keyboard?: "key"
  case .mouse(let id)?: id.map { "\($0.rawValue)" } ?? "0"
  }
  let fields = ["echoes", rows.joined(separator: ";"), "\(name),\(at)"]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}

@MainActor func checkFrames(_ random: inout Random) {
  let displays = random.chance(0.5) ? [Rect(x: 0, y: 0, width: 1512, height: 982)]
    : [Rect(x: 0, y: 0, width: 1512, height: 982), Rect(x: 1512, y: random.pick([0.0, 982]), width: 1920, height: 1080)]
  // Frames in a column, over an edge, parked, or close to one another.
  var r = (0..<7).map { _ in
    Rect(x: random.pick([0.0, 0.4, 2, 700, 1511, 1512, 1900, -699]), y: random.pick([30.0, 30, 30.4, 32, 60, 90, 950, 1020]),
      width: random.pick([700.0, 700, 701, 900, 1500]), height: random.pick([900.0, 900, 902, 500]))
  }
  if random.chance(0.3) {
    r[6] = r[1]
    r[2] = Rect(x: (r[0].x + r[1].x) / 2, y: r[1].y, width: r[0].width, height: r[1].height)
  }
  let s = (0..<7).map { _ in random.chance(0.5) }, deadline = random.pick([9.5, 11, 11, 11]), down = random.chance(0.15)
  let reference = frameApplicationReference(
    pendingCorrection: s[0] ? r[0] : nil, completedPosition: s[1] ? CGPoint(x: r[1].x, y: r[1].y) : nil, previousTarget: s[2] ? r[2] : nil,
    prefersCompletedPosition: s[3], previousTargetUnwritten: s[4], unconfirmedPosition: s[5] ? CGPoint(x: r[3].x, y: r[3].y) : nil, nativeReference: s[6] ? r[4] : nil)
  func at(_ f: Rect) -> CGPoint { CGPoint(x: f.x, y: f.y) }
  func size(_ f: Rect) -> CGSize { CGSize(width: f.width, height: f.height) }
  var expected = ["reference \(text(reference))"]
  let intent = frameWriteIntent(reference: r[0], target: r[1], positionsOnly: s[3], horizontalOnly: s[4])
  let late = shouldDeferAnimatedSizeUntilMovementCompletes(from: r[0], to: r[1], displayFrames: displays)
  expected.append("intent \(intent.position) \(intent.size) \(text(frameWritePosition(target: at(r[1]), from: at(r[0]), horizontalOnly: s[4]))) \(framesShareDisplay(r[0], r[1], displays: displays)) \(late)")
  let sliver = requiresVerifiedOffscreenWrite(frame: r[5], monitorFrames: displays), kept = parkedPointKeepingSliver(at(r[5]), spotSize: size(r[5]), actualSize: size(r[0]), monitorFrames: displays)
  expected.append("parked \(parkedPositionHolds(at(r[0]), target: at(r[1]))) \(sliver) \(text(kept))")
  let commit = FrameCommitExpectation(from: r[0], target: r[1], issuedAt: 9, deadline: deadline, observedAt: nil)
  let explains = frameIsOnExpectedCommitPath(actual: r[2], currentTarget: r[6], expectation: commit, now: 10, leftMouseButtonDown: down)
  expected.append("explains \(explains) repair \(initialFrameNeedsRepair(actual: r[0], target: r[6]))")
  cover("resized after its move", late)
  cover("sliver kept", kept != at(r[5]))
  cover("frame landing", explains)

  let coordinator = AXFrameCoordinator(), samples = (0..<8).map { _ in random.pick([1.0, 3, 6, 11, 13, 40, 200, -2]) }
  expected.append(samples.map { sample in
    coordinator.recordProcessLatencySamples([7: sample])
    let slow = coordinator.slowProcessIDs.contains(7)
    cover("slow app", slow)
    return "\(coordinator.predictedProcessLatency(processID: 7)) \(slow)"
  }.joined(separator: " "))

  func some(_ random: inout Random, _ p: Double) -> Set<WindowID> { Set(([1, 2, 3, 4] as [UInt64]).filter { _ in random.chance(p) }.map(WindowID.init(rawValue:))) }
  func frames(_ random: inout Random) -> [WindowID: Rect] {
    var out: [WindowID: Rect] = [:]
    for id in some(&random, 0.85) { out[id] = random.pick([r[5], r[5], Rect(x: r[5].x + 0.5, y: r[5].y, width: r[5].width, height: r[5].height), r[0]]) }
    return out
  }
  let targets = frames(&random), seen = frames(&random), first = some(&random, 0.2), second = some(&random, 0.4), third = some(&random, 0.3)
  let assigned = some(&random, 0.6).map { FrameAssignment(windowID: $0, frame: random.pick(r)) }
  func placed(_ f: [WindowID: Rect]) -> [(key: WindowID, value: Rect)] { f.sorted { $0.key.rawValue < $1.key.rawValue } }
  expected.append("targets \(placed(frameTargetsPreservingSkippedWindows(previous: targets, assignments: assigned, skippedWindowIDs: first)).map { "\($0.key.rawValue):\(t($0.value))" }.joined(separator: " "))")
  let owed = unresolvedPositionDebtWindowIDs(pendingWindowIDs: first, debtWindowIDs: second, targetFrames: targets, observedFrames: seen)
  let pruned = prunedFrameDebtWindowIDs(debtWindowIDs: second, liveWindowIDs: third, targetFrames: targets, observedFrames: seen)
  expected.append("owed \(ids(owed)) pruned \(ids(pruned)) hidden \(ids(hiddenWindowsPreservingSkippedWindows(previous: second, desired: third, skippedWindowIDs: first)))")
  let ready = overviewExitFramesAreReady(
    windowIDs: [WindowID(rawValue: 1), WindowID(rawValue: 2)], hiddenWindowIDs: second, pendingWriteWindowIDs: third, unresolvedWindowIDs: first, targets: targets, observed: seen, monitorFrames: displays)
  expected.append("exit \(ready)")
  cover("overview exit ready", ready)
  var answer = WidthAnswer(refusedWidth: 500, deadline: 10.3), drift: InitialSettlementDriftSample?, now = 10.0, rows: [String] = []
  for _ in 0..<6 {
    now += random.pick([0.03, 0.05, 0.1])
    let width: Double? = random.pick([nil, 500, 480, 480, 481.5, 450]), generation = UInt64(random.chance(0.1) ? 2 : 1)
    let frame = width.map { Rect(x: 0, y: 0, width: $0, height: 100) }
    let settled = answer.observe(frame, at: now), actual = frame ?? r[0]
    let holds = initialSettlementDriftIsStable(previous: drift, generation: generation, actual: actual, now: now)
    drift = updatedInitialSettlementDriftSample(previous: drift, generation: generation, actual: actual, now: now)
    expected.append("answer \(settled) \(text(answer.frame)) drift \(drift?.observedAt ?? 0) \(holds)")
    cover("width answered", settled)
    cover("drift held", holds)
    rows.append("\(now),\(number(width)),\(generation)")
  }
  let fields: [String] = [
    "frames", displays.map(t).joined(separator: ";"), r.map(t).joined(separator: ";"), (s.map { "\($0)" } + ["\(deadline)", "\(down)"]).joined(separator: ","),
    samples.map { "\($0)" }.joined(separator: ","), placed(targets).map { "\($0.key.rawValue),\(t($0.value))" }.joined(separator: ";"),
    placed(seen).map { "\($0.key.rawValue),\(t($0.value))" }.joined(separator: ";"), assigned.map { "\($0.windowID.rawValue),\(t($0.frame))" }.joined(separator: ";"),
    ids(first), ids(second), ids(third), rows.joined(separator: ";"),
  ]
  expect(fields, blood(fields), expected.joined(separator: "\n"))
}
