import DefiModel
import Testing

@testable import DefiMacOS
@testable import DefiUI

struct FrameCommitTransitionTests {
  private let expectation = FrameCommitExpectation(
    from: Rect(x: 900, y: 80, width: 700, height: 600), target: Rect(x: 100, y: 40, width: 1_200, height: 900),
    issuedAt: 10, deadline: 10.8, observedAt: nil)

  @Test
  func commandLatencyCorrelatesLatestCommandStages() {
    let first = WindowID(rawValue: 1), second = WindowID(rawValue: 2)
    let from = Rect(x: 0, y: 0, width: 100, height: 100), target = Rect(x: 100, y: 0, width: 100, height: 100)
    let context = CommandPerformanceContext(generation: 1, inputTimestamp: 10)
    var latency = CommandLatencyAccumulator()
    latency.begin(context)
    latency.recordFocusExpectation(context, expectsFocus: true)
    #expect(abs((latency.recordPlan(context, expectedWindowIDs: [first, second], at: 10.002) ?? 0) - 2) < 0.001)
    #expect(abs((latency.recordWrite(context, at: 10.003) ?? 0) - 3) < 0.001)
    #expect(latency.recordWrite(context, at: 10.004) == nil)
    let firstObservation = latency.recordObservation(context, windowID: first, from: from, actual: target, target: target, at: 10.010)
    #expect(abs((firstObservation.firstObservationMS ?? 0) - 10) < 0.001 && firstObservation.convergenceMS == nil)
    let convergence = latency.recordObservation(context, windowID: second, from: from, actual: target, target: target, at: 10.020)
    #expect(convergence.firstObservationMS == nil && abs((convergence.convergenceMS ?? 0) - 20) < 0.001)
    #expect(latency.takeDiagnosticSamples().isEmpty)
    let timing = NativeFocusTiming(submittedAt: 10.25, startedAt: 10.5, selectionMS: 3, activationMS: 4, frontmostWaitMS: 5, floatingRaiseMS: 6, frameAcceptedAt: 10.125)
    #expect(abs((latency.recordFocus(context, timing: timing, at: 10.025) ?? 0) - 25) < 0.001)
    let sample = latency.takeDiagnosticSamples().first
    #expect(sample?.generation == 1 && sample?.outcome == .completed && sample?.expectedWindowCount == 2)
    #expect(abs((sample?.firstWriteMS ?? 0) - 3) < 0.001 && abs((sample?.lastWriteMS ?? 0) - 4) < 0.001)
    #expect(sample?.focusBreakdown == CommandFocusBreakdown(
      frameAcceptedMS: 125, submitMS: 250, startMS: 500, selectionMS: 3, activationMS: 4, frontmostWaitMS: 5, floatingRaiseMS: 6))
    #expect(abs((sample?.planMS ?? 0) - 2) < 0.001 && abs((sample?.convergenceMS ?? 0) - 20) < 0.001 && abs((sample?.focusMS ?? 0) - 25) < 0.001)
    let performance = latency.performance
    #expect(performance.started == 1 && performance.superseded == 0)
    #expect(abs(performance.plan.p95MS - 2) < 0.001 && abs(performance.firstWrite.p95MS - 3) < 0.001)
    #expect(abs(performance.firstObservation.p95MS - 10) < 0.001 && abs(performance.convergence.p95MS - 20) < 0.001)
    #expect(abs(performance.focus.p95MS - 25) < 0.001)

    let superseded = CommandPerformanceContext(generation: 2, inputTimestamp: 20)
    latency.begin(superseded)
    _ = latency.recordPlan(superseded, expectedWindowIDs: [first], at: 20.001)
    latency.begin(CommandPerformanceContext(generation: 3, inputTimestamp: 21))
    let third = CommandPerformanceContext(generation: 3, inputTimestamp: 21)
    var earlierMove = timing
    earlierMove.frameAcceptedAt = 20.5
    _ = latency.recordFocus(third, timing: earlierMove, at: 21.002)
    #expect(latency.record?.focusBreakdown != nil && latency.record?.focusBreakdown?.frameAcceptedMS == nil)
    #expect(latency.recordWrite(superseded, at: 21.001) == nil && latency.performance.superseded == 1)
    let samples = latency.takeDiagnosticSamples()
    #expect(samples.count == 1 && samples.first?.generation == 2 && samples.first?.outcome == .superseded)
    #expect(latency.takeDiagnosticSamples().isEmpty)
  }

  @Test
  func commandLatencyKeepsOnlyItsLatestSamples() {
    var latency = CommandLatencyAccumulator()
    for generation in 1...121 {
      let context = CommandPerformanceContext(generation: UInt64(generation), inputTimestamp: Double(generation))
      latency.begin(context)
      _ = latency.recordPlan(context, expectedWindowIDs: [], hasFrameWrites: false, at: Double(generation) + Double(generation) / 1_000)
    }
    #expect(latency.performance.plan.count == 120 && abs(latency.performance.plan.p50MS - 62) < 0.001)
  }

  @Test
  func onlyHighSignalTraceEventsBecomePersistentAnomalies() {
    #expect(traceEventIsDiagnosticAnomaly("parking-repair wid=1"))
    #expect(traceEventIsDiagnosticAnomaly("parking-unverified wid=1"))
    #expect(traceEventIsDiagnosticAnomaly("command-focus-exhausted cg=1 window=1 result=failed"))
    #expect(traceEventIsDiagnosticAnomaly("slow g=1 pid=2 windows=1 ms=20"))
    #expect(!traceEventIsDiagnosticAnomaly("sample g=1 i=2 p=0.4"))
    #expect(!traceEventIsDiagnosticAnomaly("command-plan cg=1 windows=2 ms=2"))
  }

  @Test
  func commandConvergenceUsesLatestObservationForEveryWindow() {
    let first = WindowID(rawValue: 1), second = WindowID(rawValue: 2)
    let from = Rect(x: 0, y: 0, width: 100, height: 100), target = Rect(x: 100, y: 0, width: 100, height: 100)
    let context = CommandPerformanceContext(generation: 1, inputTimestamp: 10)
    var latency = CommandLatencyAccumulator()
    latency.begin(context)
    _ = latency.recordPlan(context, expectedWindowIDs: [first, second], at: 10.001)
    _ = latency.recordObservation(context, windowID: first, from: from, actual: target, target: target, at: 10.010)
    _ = latency.recordObservation(context, windowID: first, from: from, actual: Rect(x: 80, y: 0, width: 100, height: 100), target: target, at: 10.020)
    #expect(latency.recordObservation(context, windowID: second, from: from, actual: target, target: target, at: 10.030).convergenceMS == nil)
    #expect(abs((latency.recordObservation(context, windowID: first, from: from, actual: target, target: target, at: 10.040).convergenceMS ?? 0) - 40) < 0.001)
  }

  @Test
  func plansWithoutMeasuredWindowsConvergeAfterTheirWriteOrFocus() {
    let parked = WindowID(rawValue: 1)
    let parkingOnly = commandPerformanceFramePlan(writeWindowIDs: [parked], hiddenWindowIDs: [parked], availableWindowIDs: [parked])
    #expect(parkingOnly.expectedWindowIDs.isEmpty && !parkingOnly.hasMeasuredFrameWrites)
    let context = CommandPerformanceContext(generation: 1, inputTimestamp: 10)
    // expects focus, has frame writes, writes, focuses -> converged, superseded
    for (expectsFocus, writes, wrote, focused, converged, superseded) in [
      (false, parkingOnly.hasMeasuredFrameWrites, false, false, 1, 0),
      (false, true, true, false, 1, 0), (true, false, false, false, 0, 1), (true, false, false, true, 1, 0),
    ] {
      var latency = CommandLatencyAccumulator()
      latency.begin(context)
      latency.recordFocusExpectation(context, expectsFocus: expectsFocus)
      _ = latency.recordPlan(context, expectedWindowIDs: parkingOnly.expectedWindowIDs, hasFrameWrites: writes, at: 10.002)
      if writes { #expect(latency.performance.convergence.count == 0) }
      if wrote { _ = latency.recordWrite(context, at: 10.003) }
      if focused { _ = latency.recordFocus(context, at: 10.010) }
      latency.begin(CommandPerformanceContext(generation: 2, inputTimestamp: 20))
      #expect(latency.performance.convergence.count == converged && latency.performance.superseded == superseded)
    }
  }

  static let positionOnlyExpectation = FrameCommitExpectation(
    from: Rect(x: 900, y: 40, width: 800, height: 700), target: Rect(x: 100, y: 40, width: 800, height: 700),
    issuedAt: 10, deadline: 10.65, observedAt: nil)

  struct CommitPathCase: CustomTestStringConvertible, Sendable {
    let name: String
    var commit: FrameCommitExpectation?
    let actual: Rect
    let now: Double
    var observedAt: Double?
    var leftMouseButtonDown = false
    let isOnPath: Bool
    var testDescription: String { name }
  }

  static let commitPathCases = [
    CommitPathCase(name: "intermediate position and size commit is quarantined", actual: Rect(x: 480, y: 60, width: 1_000, height: 760), now: 10.4, isOnPath: true),
    CommitPathCase(name: "expected horizontal commit lag is quarantined", commit: positionOnlyExpectation, actual: Rect(x: 420, y: 40, width: 800, height: 700), now: 10.4, isOnPath: true),
    CommitPathCase(name: "late intermediate rollback remains quarantined after target was observed", commit: positionOnlyExpectation, actual: Rect(x: 260, y: 40, width: 800, height: 700), now: 10.5, observedAt: 10.2, isOnPath: true),
    CommitPathCase(name: "geometry outside own commit path remains external", actual: Rect(x: 480, y: 60, width: 1_280, height: 760), now: 10.4, isOnPath: false),
    CommitPathCase(name: "expired movement is not quarantined", commit: positionOnlyExpectation, actual: Rect(x: 420, y: 40, width: 800, height: 700), now: 10.7, isOnPath: false),
    CommitPathCase(name: "external movement is not quarantined", commit: positionOnlyExpectation, actual: Rect(x: 1_400, y: 180, width: 800, height: 700), now: 10.4, isOnPath: false),
    CommitPathCase(name: "mouse resize bypasses commit quarantine", actual: Rect(x: 480, y: 60, width: 1_000, height: 760), now: 10.4, leftMouseButtonDown: true, isOnPath: false),
    CommitPathCase(name: "held mouse button bypasses horizontal commit quarantine", commit: positionOnlyExpectation, actual: Rect(x: 420, y: 40, width: 800, height: 700), now: 10.4, leftMouseButtonDown: true, isOnPath: false),
  ]

  @Test(arguments: commitPathCases)
  func frameCommitPathQuarantinesOnlyOwnCommitGeometry(_ scenario: CommitPathCase) {
    var commitExpectation = scenario.commit ?? expectation
    commitExpectation.observedAt = scenario.observedAt
    #expect(frameIsOnExpectedCommitPath(actual: scenario.actual, currentTarget: commitExpectation.target,
      expectation: commitExpectation, now: scenario.now, leftMouseButtonDown: scenario.leftMouseButtonDown) == scenario.isOnPath)
  }

  @Test
  func targetWithoutFreshObservationRemainsPending() {
    #expect(frameTransitionIsPending(target: expectation.target, observed: nil))
    #expect(!frameTransitionIsPending(target: expectation.target, observed: expectation.target))
  }

  @Test
  func borderRefreshSettleGateExpiresWithTheExpectationDeadline() {
    let windowID = WindowID(rawValue: 7), liveWindowIDs: Set<WindowID> = [windowID]
    #expect(borderRefreshBlockedBySettling(liveWindowIDs: liveWindowIDs, expectations: [windowID: expectation], now: 10.5))
    // Past the deadline the expectation is stale bookkeeping and must never block border geometry updates.
    #expect(!borderRefreshBlockedBySettling(liveWindowIDs: liveWindowIDs, expectations: [windowID: expectation], now: 10.8))
    var observed = expectation
    observed.observedAt = 10.4
    #expect(!borderRefreshBlockedBySettling(liveWindowIDs: liveWindowIDs, expectations: [windowID: observed], now: 10.5))
    #expect(!borderRefreshBlockedBySettling(liveWindowIDs: [WindowID(rawValue: 9)], expectations: [windowID: expectation], now: 10.5))
  }

  @Test
  func bordersStopWaitingOnceTheWrittenFrameShows() {
    let windowID = WindowID(rawValue: 7), target = expectation.target
    func unseen(_ expectations: [WindowID: FrameCommitExpectation], shown: Rect?) -> Bool {
      borderWritesAreUnseen(liveWindowIDs: [windowID], expectations: expectations) { _ in shown }
    }
    #expect(!unseen([windowID: expectation], shown: target))
    #expect(unseen([windowID: expectation], shown: expectation.from))
    #expect(unseen([windowID: expectation], shown: nil))
    #expect(!unseen([:], shown: nil))
  }

  @Test
  func minimumSizeDebtDoesNotBlockFocusReadiness() {
    let windowID = WindowID(rawValue: 1), target = Rect(x: 100, y: 40, width: 800, height: 900)
    #expect(unresolvedPositionDebtWindowIDs(pendingWindowIDs: [], debtWindowIDs: [windowID], targetFrames: [windowID: target],
      observedFrames: [windowID: Rect(x: 100, y: 40, width: 1_000, height: 900)]).isEmpty)
    #expect(unresolvedPositionDebtWindowIDs(pendingWindowIDs: [], debtWindowIDs: [windowID], targetFrames: [windowID: target],
      observedFrames: [windowID: Rect(x: 101.5, y: 40, width: 1_000, height: 900)]) == [windowID])
  }

  @Test
  func frameDebtPrunesConvergedAndRemovedWindows() {
    let converged = WindowID(rawValue: 1), drifting = WindowID(rawValue: 2), removed = WindowID(rawValue: 3)
    let target = Rect(x: 100, y: 40, width: 1_200, height: 900)
    #expect(prunedFrameDebtWindowIDs(debtWindowIDs: [converged, drifting, removed], liveWindowIDs: [converged, drifting],
      targetFrames: [converged: target, drifting: target],
      observedFrames: [converged: target, drifting: Rect(x: 900, y: 40, width: 1_200, height: 900)]) == [drifting])
  }
}
