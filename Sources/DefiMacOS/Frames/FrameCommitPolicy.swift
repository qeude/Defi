import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

struct FrameCommitExpectation: Equatable, Sendable {
  let commitID: UInt64
  let from: Rect
  let target: Rect
  let issuedAt: TimeInterval
  let deadline: TimeInterval
  let command: CommandPerformanceContext?
  var observedAt: TimeInterval?
  var verification: FrameCommitVerification
  var verificationAttempts = 0

  init(
    commitID: UInt64 = 0,
    from: Rect,
    target: Rect,
    issuedAt: TimeInterval,
    deadline: TimeInterval,
    command: CommandPerformanceContext? = nil,
    observedAt: TimeInterval?,
    firstVerificationAt: TimeInterval? = nil
  ) {
    self.commitID = commitID
    self.verification = .scheduled(min(firstVerificationAt ?? deadline, deadline))
    self.from = from
    self.target = target
    self.issuedAt = issuedAt
    self.deadline = deadline
    self.command = command
    self.observedAt = observedAt
  }
}

enum FrameCommitVerification: Equatable, Sendable {
  case scheduled(TimeInterval)
  case requested
  case watchdog
}

struct FrameCommitRead: Sendable {
  let expectation: FrameCommitExpectation
  let binding: BorderGeometryReadTarget
  let revisions: PreparedWindowReadRevisions
  let inputTimestamp: TimeInterval
}

enum FrameCommitObservation {
  case stale
  case deferred
  case matched(firstLatencyMS: Double?)
  case mismatch
}

struct ParkingVerificationSchedule: Equatable {
  let expectedPoint: CGPoint
  let deadline: TimeInterval
  var monitorFrames: [Rect] = []
}

func parkingVerificationShouldSchedule(
  current: ParkingVerificationSchedule?,
  expectedPoint: CGPoint,
  now: TimeInterval
) -> Bool {
  guard let current else { return true }
  return current.expectedPoint != expectedPoint || current.deadline <= now
}

public struct CommandPerformanceContext: Equatable, Sendable {
  public let generation: UInt64
  public let inputTimestamp: TimeInterval

  public init(generation: UInt64, inputTimestamp: TimeInterval) {
    self.generation = generation
    self.inputTimestamp = inputTimestamp
  }
}

public struct LatencyPercentiles: Equatable, Sendable {
  public let count: Int
  public let p50MS: Double
  public let p95MS: Double
  public let p99MS: Double
}

public struct CommandLatencyPerformance: Equatable, Sendable {
  public let started: Int
  public let superseded: Int
  public let plan: LatencyPercentiles
  public let firstWrite: LatencyPercentiles
  public let firstObservation: LatencyPercentiles
  public let convergence: LatencyPercentiles
  public let focus: LatencyPercentiles
}

public enum CommandDiagnosticOutcome: String, Equatable, Sendable {
  case completed
  case superseded
  case stopped
}

/// Tells whether Defi or the application held a command's focus.
public struct CommandFocusBreakdown: Equatable, Sendable {
  /// From the input until the application accepted the window's move; nil without a move, or when it never answered.
  public let frameAcceptedMS: Double?
  /// From the input to the focus request, and to its first Accessibility call.
  public let submitMS: Double
  public let startMS: Double
  public let selectionMS: Double
  public let activationMS: Double
  public let frontmostWaitMS: Double
  public let floatingRaiseMS: Double

  public init(
    frameAcceptedMS: Double?, submitMS: Double, startMS: Double,
    selectionMS: Double, activationMS: Double, frontmostWaitMS: Double, floatingRaiseMS: Double
  ) {
    self.frameAcceptedMS = frameAcceptedMS
    self.submitMS = submitMS
    self.startMS = startMS
    self.selectionMS = selectionMS
    self.activationMS = activationMS
    self.frontmostWaitMS = frontmostWaitMS
    self.floatingRaiseMS = floatingRaiseMS
  }
}

public struct CommandDiagnosticSample: Equatable, Sendable {
  public let generation: UInt64
  public let inputTimestamp: TimeInterval
  public let expectedWindowCount: Int
  public let expectsFocus: Bool
  public let planMS: Double?
  public let firstWriteMS: Double?
  public let lastWriteMS: Double?
  public let firstObservationMS: Double?
  public let convergenceMS: Double?
  public let focusMS: Double?
  public let focusBreakdown: CommandFocusBreakdown?
  public let outcome: CommandDiagnosticOutcome

  public init(
    generation: UInt64,
    inputTimestamp: TimeInterval,
    expectedWindowCount: Int,
    expectsFocus: Bool,
    planMS: Double?,
    firstWriteMS: Double?,
    lastWriteMS: Double? = nil,
    firstObservationMS: Double?,
    convergenceMS: Double?,
    focusMS: Double?,
    focusBreakdown: CommandFocusBreakdown? = nil,
    outcome: CommandDiagnosticOutcome
  ) {
    self.generation = generation
    self.inputTimestamp = inputTimestamp
    self.expectedWindowCount = expectedWindowCount
    self.expectsFocus = expectsFocus
    self.planMS = planMS
    self.firstWriteMS = firstWriteMS
    self.lastWriteMS = lastWriteMS
    self.firstObservationMS = firstObservationMS
    self.convergenceMS = convergenceMS
    self.focusMS = focusMS
    self.focusBreakdown = focusBreakdown
    self.outcome = outcome
  }
}

struct CommandLatencyRecord: Equatable {
  let context: CommandPerformanceContext
  var expectedWindowIDs = Set<WindowID>()
  var convergedWindowIDs = Set<WindowID>()
  var expectsFocus = false
  var planMS: Double?
  var firstWriteMS: Double?
  var lastWriteMS: Double?
  var firstObservationMS: Double?
  var convergenceMS: Double?
  var focusMS: Double?
  var focusBreakdown: CommandFocusBreakdown?
  var diagnosticRecorded = false

  var diagnosticIsComplete: Bool {
    convergenceMS != nil && (!expectsFocus || focusMS != nil)
  }

  func diagnosticSample(
    outcome: CommandDiagnosticOutcome
  ) -> CommandDiagnosticSample {
    CommandDiagnosticSample(
      generation: context.generation,
      inputTimestamp: context.inputTimestamp,
      expectedWindowCount: expectedWindowIDs.count,
      expectsFocus: expectsFocus,
      planMS: planMS,
      firstWriteMS: firstWriteMS,
      lastWriteMS: lastWriteMS,
      firstObservationMS: firstObservationMS,
      convergenceMS: convergenceMS,
      focusMS: focusMS,
      focusBreakdown: focusBreakdown,
      outcome: outcome
    )
  }
}

struct CommandLatencyAccumulator {
  private(set) var latestGeneration: UInt64 = 0
  private(set) var started = 0
  private(set) var superseded = 0
  private(set) var record: CommandLatencyRecord?
  private(set) var planSamplesMS: [Double] = []
  private(set) var firstWriteSamplesMS: [Double] = []
  private(set) var firstObservationSamplesMS: [Double] = []
  private(set) var convergenceSamplesMS: [Double] = []
  private(set) var focusSamplesMS: [Double] = []
  private var pendingDiagnosticSamples: [CommandDiagnosticSample] = []

  mutating func begin(_ context: CommandPerformanceContext) {
    guard context.generation > latestGeneration else { return }
    if let previous = record,
      previous.convergenceMS == nil
        && (previous.expectsFocus
          || !previous.expectedWindowIDs.isEmpty
          || previous.firstWriteMS != nil
          || previous.firstObservationMS != nil)
    {
      superseded += 1
    }
    if let previous = record, !previous.diagnosticRecorded {
      pendingDiagnosticSamples.append(
        previous.diagnosticSample(
          outcome: previous.diagnosticIsComplete ? .completed : .superseded
        )
      )
    }
    latestGeneration = context.generation
    record = CommandLatencyRecord(context: context)
    started += 1
  }

  mutating func recordFocusExpectation(
    _ context: CommandPerformanceContext,
    expectsFocus: Bool
  ) {
    guard var record = currentRecord(for: context) else { return }
    record.expectsFocus = expectsFocus
    self.record = record
  }

  mutating func recordPlan(
    _ context: CommandPerformanceContext,
    expectedWindowIDs: Set<WindowID>,
    hasFrameWrites: Bool = true,
    at timestamp: TimeInterval
  ) -> Double? {
    guard var record = currentRecord(for: context) else { return nil }
    record.expectedWindowIDs = expectedWindowIDs
    let latency = latencyMS(from: context, to: timestamp)
    record.planMS = latency
    recordDurationSample(latency, in: &planSamplesMS)
    if expectedWindowIDs.isEmpty,
      !record.expectsFocus,
      !hasFrameWrites,
      record.convergenceMS == nil
    {
      record.convergenceMS = latency
      recordDurationSample(latency, in: &convergenceSamplesMS)
    }
    self.record = record
    queueDiagnosticIfComplete(context)
    return latency
  }

  /// The latency of the command's first write; nil for the later ones.
  mutating func recordWrite(
    _ context: CommandPerformanceContext,
    at timestamp: TimeInterval
  ) -> Double? {
    guard var record = currentRecord(for: context) else { return nil }
    let latency = latencyMS(from: context, to: timestamp)
    record.lastWriteMS = max(record.lastWriteMS ?? latency, latency)
    guard record.firstWriteMS == nil else {
      self.record = record
      return nil
    }
    record.firstWriteMS = latency
    recordDurationSample(latency, in: &firstWriteSamplesMS)
    if record.expectedWindowIDs.isEmpty,
      !record.expectsFocus,
      record.convergenceMS == nil
    {
      record.convergenceMS = latency
      recordDurationSample(latency, in: &convergenceSamplesMS)
    }
    self.record = record
    queueDiagnosticIfComplete(context)
    return latency
  }

  mutating func recordObservation(
    _ context: CommandPerformanceContext,
    windowID: WindowID,
    from: Rect,
    actual: Rect,
    target: Rect,
    at timestamp: TimeInterval
  ) -> (firstObservationMS: Double?, convergenceMS: Double?) {
    guard var record = currentRecord(for: context) else { return (nil, nil) }
    var firstObservationMS: Double?
    if record.firstObservationMS == nil,
      frameDistance(from, actual) >= 0.5
    {
      firstObservationMS = latencyMS(from: context, to: timestamp)
      record.firstObservationMS = firstObservationMS
      recordDurationSample(
        firstObservationMS ?? 0,
        in: &firstObservationSamplesMS
      )
    }
    if approximatelyEqual(actual, target) {
      record.convergedWindowIDs.insert(windowID)
    } else {
      record.convergedWindowIDs.remove(windowID)
    }
    var convergenceMS: Double?
    if record.convergenceMS == nil,
      !record.expectedWindowIDs.isEmpty,
      record.expectedWindowIDs.isSubset(of: record.convergedWindowIDs)
    {
      convergenceMS = latencyMS(from: context, to: timestamp)
      record.convergenceMS = convergenceMS
      recordDurationSample(convergenceMS ?? 0, in: &convergenceSamplesMS)
    }
    self.record = record
    queueDiagnosticIfComplete(context)
    return (firstObservationMS, convergenceMS)
  }

  mutating func recordFocus(
    _ context: CommandPerformanceContext,
    timing: NativeFocusTiming? = nil,
    at timestamp: TimeInterval
  ) -> Double? {
    guard var record = currentRecord(for: context), record.focusMS == nil
    else { return nil }
    let latency = latencyMS(from: context, to: timestamp)
    record.focusMS = latency
    record.focusBreakdown = timing.map {
      CommandFocusBreakdown(
        // An older write belongs to an earlier command.
        frameAcceptedMS: $0.frameAcceptedAt.flatMap { $0 >= context.inputTimestamp ? latencyMS(from: context, to: $0) : nil },
        submitMS: latencyMS(from: context, to: $0.submittedAt), startMS: latencyMS(from: context, to: $0.startedAt),
        selectionMS: $0.selectionMS, activationMS: $0.activationMS, frontmostWaitMS: $0.frontmostWaitMS,
        floatingRaiseMS: $0.floatingRaiseMS)
    }
    recordDurationSample(latency, in: &focusSamplesMS)
    if record.expectedWindowIDs.isEmpty,
      record.expectsFocus,
      record.convergenceMS == nil
    {
      record.convergenceMS = latency
      recordDurationSample(latency, in: &convergenceSamplesMS)
    }
    self.record = record
    queueDiagnosticIfComplete(context)
    return latency
  }

  mutating func finishCurrentDiagnostic() {
    guard var record, !record.diagnosticRecorded else { return }
    pendingDiagnosticSamples.append(record.diagnosticSample(outcome: .stopped))
    record.diagnosticRecorded = true
    self.record = record
  }

  mutating func takeDiagnosticSamples() -> [CommandDiagnosticSample] {
    defer { pendingDiagnosticSamples.removeAll(keepingCapacity: true) }
    return pendingDiagnosticSamples
  }

  var performance: CommandLatencyPerformance {
    CommandLatencyPerformance(
      started: started,
      superseded: superseded,
      plan: percentiles(planSamplesMS),
      firstWrite: percentiles(firstWriteSamplesMS),
      firstObservation: percentiles(firstObservationSamplesMS),
      convergence: percentiles(convergenceSamplesMS),
      focus: percentiles(focusSamplesMS)
    )
  }

  private func currentRecord(
    for context: CommandPerformanceContext
  ) -> CommandLatencyRecord? {
    guard context.generation == latestGeneration,
      let record,
      record.context.inputTimestamp == context.inputTimestamp
    else { return nil }
    return record
  }

  private mutating func queueDiagnosticIfComplete(
    _ context: CommandPerformanceContext
  ) {
    guard var record = currentRecord(for: context),
      record.diagnosticIsComplete,
      !record.diagnosticRecorded
    else { return }
    pendingDiagnosticSamples.append(record.diagnosticSample(outcome: .completed))
    record.diagnosticRecorded = true
    self.record = record
  }

  private func latencyMS(
    from context: CommandPerformanceContext,
    to timestamp: TimeInterval
  ) -> Double {
    max(timestamp - context.inputTimestamp, 0) * 1_000
  }

  private func percentiles(_ samples: [Double]) -> LatencyPercentiles {
    let sorted = samples.sorted()
    return LatencyPercentiles(
      count: samples.count,
      p50MS: durationPercentile(0.50, sortedSamples: sorted),
      p95MS: durationPercentile(0.95, sortedSamples: sorted),
      p99MS: durationPercentile(0.99, sortedSamples: sorted)
    )
  }
}

func frameCommitQuarantineDuration(initialFrameSettlement: Bool) -> TimeInterval {
  initialFrameSettlement ? 0.18 : 0.8
}

func initialFrameNeedsRepair(
  actual: Rect,
  target: Rect,
  tolerance: Double = 1
) -> Bool {
  abs(actual.x - target.x) > tolerance
    || abs(actual.y - target.y) > tolerance
    || abs(actual.width - target.width) > tolerance
    || abs(actual.height - target.height) > tolerance
}

enum InitialSettlementObservation: Equatable {
  case expired
  case stable
  case drifted
}

struct InitialSettlementDriftSample: Equatable, Sendable {
  let generation: UInt64
  let frame: Rect
  let observedAt: TimeInterval
}

func updatedInitialSettlementDriftSample(
  previous: InitialSettlementDriftSample?,
  generation: UInt64,
  actual: Rect,
  now: TimeInterval,
  tolerance: Double = 2
) -> InitialSettlementDriftSample {
  let preservesFirstObservation = previous.map {
    $0.generation == generation
      && frameDistance($0.frame, actual) <= tolerance
  } ?? false
  return InitialSettlementDriftSample(
    generation: generation,
    frame: actual,
    observedAt: preservesFirstObservation
      ? previous?.observedAt ?? now
      : now
  )
}

func initialSettlementDriftIsStable(
  previous: InitialSettlementDriftSample?,
  generation: UInt64,
  actual: Rect,
  now: TimeInterval,
  minimumStableDuration: TimeInterval = 0.06,
  tolerance: Double = 2
) -> Bool {
  guard let previous,
    previous.generation == generation,
    now - previous.observedAt >= minimumStableDuration
  else {
    return false
  }
  return frameDistance(previous.frame, actual) <= tolerance
}

func initialSettlementFollowUpDelay(
  now: TimeInterval,
  deadline: TimeInterval,
  minimumStableDuration: TimeInterval = 0.06
) -> TimeInterval? {
  let remaining = deadline - now
  guard remaining > minimumStableDuration else { return nil }
  return minimumStableDuration
}

func initialSettlementObservation(
  actual: Rect,
  target: Rect,
  now: TimeInterval,
  deadline: TimeInterval
) -> InitialSettlementObservation {
  guard now < deadline else { return .expired }
  return initialFrameNeedsRepair(actual: actual, target: target)
    ? .drifted
    : .stable
}

func initialSettlementRepairIsCurrent(
  expectedGeneration: UInt64,
  currentGeneration: UInt64?,
  repairsSuspended: Bool,
  leftMouseButtonDown: Bool
) -> Bool {
  !repairsSuspended
    && !leftMouseButtonDown
    && currentGeneration == expectedGeneration
}

func incrementalWindowRefreshProcessIDs(
  hasCompletedSnapshot: Bool,
  eventPending: Bool,
  requiresFullSnapshot: Bool,
  processIDs: Set<pid_t>,
  coalescedProcessIDs: Set<pid_t> = [],
  coalescedEventRequiresFullSnapshot: Bool = false,
  allowsCoalescedProcessRefresh: Bool = false,
  allowsCachedRefresh: Bool = false
) -> Set<pid_t>? {
  let affectedProcessIDs = processIDs.union(coalescedProcessIDs)
  guard hasCompletedSnapshot,
    !requiresFullSnapshot,
    !coalescedEventRequiresFullSnapshot
  else {
    return nil
  }
  if eventPending && !affectedProcessIDs.isEmpty {
    return affectedProcessIDs
  }
  if allowsCoalescedProcessRefresh && !coalescedProcessIDs.isEmpty {
    return coalescedProcessIDs
  }
  return allowsCachedRefresh ? [] : nil
}

func frameIsOnExpectedCommitPath(
  actual: Rect,
  currentTarget: Rect,
  expectation: FrameCommitExpectation,
  now: TimeInterval,
  leftMouseButtonDown: Bool,
  tolerance: Double = 3
) -> Bool {
  guard !leftMouseButtonDown,
    now < expectation.deadline,
    frameDistance(currentTarget, expectation.target) <= tolerance
  else {
    return false
  }
  return [
    (actual.x, expectation.from.x, expectation.target.x),
    (actual.y, expectation.from.y, expectation.target.y),
    (actual.width, expectation.from.width, expectation.target.width),
    (actual.height, expectation.from.height, expectation.target.height),
  ].allSatisfy { value, from, target in
    value >= min(from, target) - tolerance
      && value <= max(from, target) + tolerance
  }
}

/// Decides whether border replanning must wait for frame writes to settle.
/// Only unresolved expectations whose deadline has not passed count: an
/// expired expectation is stale bookkeeping that an application may never
/// confirm with a fresh observation, and it must never freeze border
/// geometry updates.
func borderRefreshBlockedBySettling(
  liveWindowIDs: Set<WindowID>,
  expectations: [WindowID: FrameCommitExpectation],
  now: TimeInterval
) -> Bool {
  liveWindowIDs.contains { windowID in
    guard let expectation = expectations[windowID] else {
      return false
    }
    return expectation.observedAt == nil && expectation.deadline > now
  }
}

/// Whether a visible border's window has yet to reach its written frame. WindowServer shows it
/// there well before the next snapshot confirms the write.
func borderWritesAreUnseen(
  liveWindowIDs: Set<WindowID>,
  expectations: [WindowID: FrameCommitExpectation],
  shownFrame: (WindowID) -> Rect?
) -> Bool {
  liveWindowIDs.contains { windowID in
    guard let expectation = expectations[windowID], expectation.observedAt == nil else { return false }
    return shownFrame(windowID).map { !approximatelyEqual($0, expectation.target) } ?? true
  }
}

/// Whether macOS left a parked window where `parkedFrame` expects it; an app
/// with a taller title bar stops a little higher.
func parkedPositionHolds(_ actual: CGPoint, target: CGPoint) -> Bool {
  abs(actual.x - target.x) <= 1
    && actual.y <= target.y + 1 && actual.y >= target.y - parkingVerticalSlack
}

/// Where a parked window the app sized differently from its spot keeps its sliver: a
/// spot left of a display shows the window's right edge, so that edge stays put.
func parkedPointKeepingSliver(
  _ point: CGPoint, spotSize: CGSize, actualSize: CGSize, monitorFrames: [Rect]
) -> CGPoint {
  func hidden(_ x: Double) -> Bool {
    requiresVerifiedOffscreenWrite(
      frame: Rect(x: x, y: point.y, width: actualSize.width, height: actualSize.height),
      monitorFrames: monitorFrames)
  }
  // macOS pulls a window that touches no display back in, by more than a sliver.
  func touchesADisplay(_ x: Double) -> Bool {
    monitorFrames.contains {
      targetIntersects(Rect(x: x, y: point.y, width: actualSize.width, height: actualSize.height), monitor: $0)
    }
  }
  let keptRightEdge = point.x + spotSize.width - actualSize.width
  guard abs(actualSize.width - spotSize.width) >= 1, !hidden(point.x) || !touchesADisplay(point.x),
    hidden(keptRightEdge), touchesADisplay(keptRightEdge)
  else { return point }
  return CGPoint(x: keptRightEdge, y: point.y)
}

func sizesMatch(_ first: CGSize, _ second: CGSize) -> Bool {
  abs(first.width - second.width) < 1 && abs(first.height - second.height) < 1
}

/// How many times in a row a window was asked for a size, and the one it was seen at each time after.
struct SizeInsistence {
  static let limit = 4
  let asked: CGSize
  var kept: CGSize?
  var times = 1

  /// `seen` is the window's size once an earlier ask had its time; nil when that is not known.
  mutating func askAgain(seen: CGSize?) {
    guard let seen else { return }
    let same = kept.map { sizesMatch($0, seen) } ?? true
    kept = seen
    times = same ? times + 1 : 1
  }
}

/// Where a window goes once its app refused the size asked for good, at the size it kept; nil until then.
func frameKeepingRefusedSize(
  _ frame: Rect, insistence: SizeInsistence?, actual: Rect?, monitorFrames: [Rect]
) -> Rect? {
  guard let insistence, insistence.times >= SizeInsistence.limit, let kept = insistence.kept, let actual,
    sizesMatch(kept, CGSize(width: actual.width, height: actual.height))
  else { return nil }
  let point = requiresVerifiedOffscreenWrite(frame: frame, monitorFrames: monitorFrames)
    ? parkedPointKeepingSliver(CGPoint(x: frame.x, y: frame.y), spotSize: insistence.asked,
      actualSize: kept, monitorFrames: monitorFrames)
    : CGPoint(x: frame.x, y: frame.y)
  return Rect(x: point.x, y: point.y, width: actual.width, height: actual.height)
}

func parkedFrameHolds(_ actual: Rect, target: Rect) -> Bool {
  abs(actual.width - target.width) < 1 && abs(actual.height - target.height) < 1
    && parkedPositionHolds(CGPoint(x: actual.x, y: actual.y), target: CGPoint(x: target.x, y: target.y))
}

/// Whether a frame shows at most a sliver (a corner, an edge column or row) on
/// every display.
func requiresVerifiedOffscreenWrite(
  frame: Rect,
  monitorFrames: [Rect],
  maximumVisibleWidth: Double = parkedSliverWidth + 0.5
) -> Bool {
  monitorFrames.allSatisfy { monitor in
    let width = min(frame.x + frame.width, monitor.x + monitor.width) - max(frame.x, monitor.x)
    let height = min(frame.y + frame.height, monitor.y + monitor.height) - max(frame.y, monitor.y)
    return width <= 0 || height <= 0 || min(width, height) <= maximumVisibleWidth
  }
}

func axProcessIsLatencySensitive(
  previouslySensitive: Bool,
  predictedLatencyMS: Double,
  enterThresholdMS: Double = 12,
  exitThresholdMS: Double = 7
) -> Bool {
  guard predictedLatencyMS.isFinite else { return previouslySensitive }
  return previouslySensitive
    ? predictedLatencyMS >= exitThresholdMS
    : predictedLatencyMS >= enterThresholdMS
}

struct ProcessLatencyStreak: Equatable, Sendable {
  var highSamples = 0
}

/// Confirms slow-lane entry only after consecutive high samples so a single
/// spike cannot downgrade an application's animation lane. Exit stays
/// prediction-driven so recovering applications return to animation promptly.
func processLatencyEntryIsConfirmed(
  sampleMS: Double,
  streak: inout ProcessLatencyStreak,
  enterThresholdMS: Double = 12,
  requiredConsecutiveSamples: Int = 2
) -> Bool {
  guard sampleMS.isFinite else { return false }
  if sampleMS >= enterThresholdMS {
    streak.highSamples += 1
  } else {
    streak.highSamples = 0
  }
  if streak.highSamples >= requiredConsecutiveSamples {
    streak.highSamples = 0
    return true
  }
  return false
}

func frameTargetsPreservingSkippedWindows(
  previous: [WindowID: Rect],
  assignments: [FrameAssignment],
  skippedWindowIDs: Set<WindowID>
) -> [WindowID: Rect] {
  let assignedWindowIDs = Set(assignments.map(\.windowID))
  var next = Dictionary(
    uniqueKeysWithValues: assignments.compactMap { assignment in
      skippedWindowIDs.contains(assignment.windowID)
        ? nil
        : (assignment.windowID, assignment.frame)
    }
  )
  for windowID in skippedWindowIDs where assignedWindowIDs.contains(windowID) {
    next[windowID] = previous[windowID]
  }
  return next
}

func unresolvedPositionDebtWindowIDs(
  pendingWindowIDs: Set<WindowID>,
  debtWindowIDs: Set<WindowID>,
  targetFrames: [WindowID: Rect],
  observedFrames: [WindowID: Rect],
  tolerance: Double = 1
) -> Set<WindowID> {
  pendingWindowIDs.union(
    debtWindowIDs.filter { windowID in
      guard let target = targetFrames[windowID] else { return false }
      guard let observed = observedFrames[windowID] else { return true }
      return abs(observed.x - target.x) + abs(observed.y - target.y) > tolerance
    }
  )
}

func prunedFrameDebtWindowIDs(
  debtWindowIDs: Set<WindowID>,
  liveWindowIDs: Set<WindowID>,
  targetFrames: [WindowID: Rect],
  observedFrames: [WindowID: Rect],
  tolerance: Double = 1
) -> Set<WindowID> {
  debtWindowIDs.filter { windowID in
    guard liveWindowIDs.contains(windowID),
      let target = targetFrames[windowID]
    else {
      return false
    }
    guard let observed = observedFrames[windowID] else { return true }
    return frameDistance(observed, target) > tolerance
  }
}

func hiddenWindowsPreservingSkippedWindows(
  previous: Set<WindowID>,
  desired: Set<WindowID>,
  skippedWindowIDs: Set<WindowID>
) -> Set<WindowID> {
  desired.subtracting(skippedWindowIDs)
    .union(previous.intersection(skippedWindowIDs))
}

func commandPerformanceFramePlan(
  writeWindowIDs: Set<WindowID>,
  hiddenWindowIDs: Set<WindowID>,
  availableWindowIDs: Set<WindowID>
) -> (expectedWindowIDs: Set<WindowID>, hasMeasuredFrameWrites: Bool) {
  let expectedWindowIDs = writeWindowIDs.subtracting(hiddenWindowIDs)
    .intersection(availableWindowIDs)
  return (expectedWindowIDs, expectedWindowIDs.isEmpty == false)
}

func overviewExitFramesAreReady(
  windowIDs: Set<WindowID>, hiddenWindowIDs: Set<WindowID>,
  pendingWriteWindowIDs: Set<WindowID>, unresolvedWindowIDs: Set<WindowID>,
  targets: [WindowID: Rect], observed: [WindowID: Rect], monitorFrames: [Rect]
) -> Bool {
  guard pendingWriteWindowIDs.isDisjoint(with: windowIDs),
    unresolvedWindowIDs.isDisjoint(with: windowIDs.subtracting(hiddenWindowIDs))
  else { return false }
  return windowIDs.allSatisfy { id in
    guard let target = targets[id], let actual = observed[id] else { return false }
    if hiddenWindowIDs.contains(id) {
      // Native apps may clamp a parked frame vertically. Exact geometry there
      // must not cancel the visible zoom, but a parking leak remains unsafe.
      return !monitorFrames.isEmpty
        && requiresVerifiedOffscreenWrite(frame: actual, monitorFrames: monitorFrames)
    }
    return frameDistance(actual, target) <= 1
  }
}
