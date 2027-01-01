import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

func applicationInventoryRefreshIsRequired(
  hasCompletedSnapshot: Bool,
  topologyRequiresFullSnapshot: Bool,
  forced: Bool
) -> Bool {
  !hasCompletedSnapshot || topologyRequiresFullSnapshot || forced
}

func missingApplicationProcessIDs(
  cgWindows: [CGWindowRecord],
  knownProcessIDs: Set<pid_t>,
  previouslyManagedProcessIDs: Set<pid_t>
) -> [pid_t] {
  Set(cgWindows.lazy.filter {
    $0.layer == 0 && $0.processID > 0
      && ($0.isOnscreen || previouslyManagedProcessIDs.contains($0.processID))
  }.map(\.processID))
    .subtracting(knownProcessIDs)
    .sorted()
}

func fallbackApplicationIdentity(
  bundleIdentifier: String?, ownerName: String?, processID: pid_t
) -> String {
  if let bundleIdentifier, !bundleIdentifier.isEmpty { return bundleIdentifier }
  if let ownerName, !ownerName.isEmpty { return ownerName }
  return "pid-\(processID)"
}

func missingApplicationFallbackIsEligible(
  isTerminated: Bool, isRegularApplication: Bool?, hasValidatedBundle: Bool
) -> Bool {
  !isTerminated && (isRegularApplication ?? hasValidatedBundle)
}

/// PID plus CG window ID identifies a surface; owner and title are diagnostic metadata.
struct CGWindowDiscoveryIdentity: Hashable, Sendable {
  let windowID: WindowID
  let processID: pid_t
  let ownerName: String
  let title: String

  init(record: CGWindowRecord) {
    self.init(
      windowID: WindowID(rawValue: UInt64(record.id)), processID: record.processID,
      ownerName: record.ownerName, title: record.title
    )
  }

  init(windowID: WindowID, processID: pid_t, ownerName: String, title: String) {
    self.windowID = windowID
    self.processID = processID
    self.ownerName = ownerName
    self.title = title
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.windowID == rhs.windowID && lhs.processID == rhs.processID
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(windowID)
    hasher.combine(processID)
  }
}

struct CGWindowDiscoveryRetry: Equatable, Sendable {
  let firstObservedAt: TimeInterval
  var attempts = 0
  var nextRetryAt: TimeInterval?
  var lastOutcome: String
}

struct CGWindowDiscoveryRetryTracker: Sendable {
  static let retryDelays: [TimeInterval] = [0.1, 0.2, 0.4]

  // Exhausted records stay diagnosable and wait for a new event or the
  // inventory watchdog.
  private(set) var entries: [CGWindowDiscoveryIdentity: CGWindowDiscoveryRetry] = [:]

  mutating func observe(
    observed: Set<CGWindowDiscoveryIdentity>,
    unresolved: [CGWindowDiscoveryIdentity: String],
    now: TimeInterval
  ) {
    entries = entries.filter { observed.contains($0.key) && unresolved[$0.key] != nil }
    for (identity, outcome) in unresolved where entries[identity] == nil {
      entries[identity] = CGWindowDiscoveryRetry(
        firstObservedAt: now, nextRetryAt: now + Self.retryDelays[0],
        lastOutcome: outcome
      )
    }
  }

  func dueProcessIDs(now: TimeInterval) -> Set<pid_t> {
    Set(entries.compactMap { identity, retry -> pid_t? in
      guard let nextRetryAt = retry.nextRetryAt, nextRetryAt <= now else {
        return nil
      }
      return identity.processID
    })
  }

  var nextRetryAt: TimeInterval? {
    entries.values.compactMap(\.nextRetryAt).min()
  }

  /// Windows still being retried because their app's Accessibility could not be read, as at launch.
  /// A window missing from a readable app's list has closed and is not held.
  var pendingWindowIDs: Set<WindowID> {
    Set(entries.compactMap { identity, retry in
      retry.nextRetryAt != nil && retry.lastOutcome.contains("unavailable") ? identity.windowID : nil
    })
  }

  func refreshInterval(now: TimeInterval) -> TimeInterval? {
    nextRetryAt.map { max($0 - now, 0) }
  }

  mutating func completeRetries(
    processIDs: Set<pid_t>, now: TimeInterval,
    unresolved: [CGWindowDiscoveryIdentity: String]?
  ) {
    for identity in entries.keys where processIDs.contains(identity.processID) {
      guard var retry = entries[identity],
        let dueAt = retry.nextRetryAt, dueAt <= now,
        let outcome = (unresolved == nil ? "CG-inventory-unavailable" : unresolved?[identity])
      else { continue }
      retry.attempts += 1
      retry.lastOutcome = outcome
      retry.nextRetryAt = retry.attempts < Self.retryDelays.count
        ? now + Self.retryDelays[retry.attempts] : nil
      entries[identity] = retry
    }
  }
}

/// How a window in the WindowServer inventory relates to Defi's model. The declaration order is
/// the order `defi status` lists them.
enum CGWindowDiscoveryClassification: String, CaseIterable, Sendable {
  case tiled
  case floating
  case transient
  case nativeFullscreen = "native-fullscreen"
  case minimized
  case ignored
  case unresolved
}

/// The reason `windowGeometryDiscovery` gives a window too small to tile. It also classifies the
/// window as transient, so producer and policy name it once.
let frameBelowMinimumAreaReason = "frame-below-80x60"
/// The reason an application's windows are excluded by policy rather than by shape or role.
let applicationPolicyIgnoreReason = "application-policy"

struct CGWindowDiscoveryDiagnostic: Equatable, Sendable {
  let identity: CGWindowDiscoveryIdentity
  let appIdentity: String
  let classification: CGWindowDiscoveryClassification
  let reason: String?
  var retry: CGWindowDiscoveryRetry?

  func detail(now: TimeInterval) -> String {
    var fields = [
      "id=\(identity.windowID.rawValue)", "pid=\(identity.processID)",
      "app=\(appIdentity)", "class=\(classification.rawValue)",
    ]
    if let reason { fields.append("reason=\(reason)") }
    if classification == .unresolved, let retry {
      fields.append("age=\(String(format: "%.2f", max(now - retry.firstObservedAt, 0)))s")
      fields.append("retry=\(retry.attempts)/\(CGWindowDiscoveryRetryTracker.retryDelays.count)")
      fields.append("outcome=\(retry.lastOutcome)")
    }
    return fields.joined(separator: ",")
  }

  var traceSignature: String {
    "\(appIdentity):\(classification.rawValue):\(reason ?? ""):"
      + "\(retry?.attempts ?? 0):\(retry?.lastOutcome ?? "")"
  }
}

func relevantCGWindowDiscoveryRecords(
  _ records: [CGWindowRecord], ownProcessID: pid_t,
  previouslyManagedProcessIDs: Set<pid_t>
) -> [CGWindowRecord] {
  records.filter {
    $0.layer == 0 && $0.processID > 0 && $0.processID != ownProcessID
      && ($0.isOnscreen || previouslyManagedProcessIDs.contains($0.processID))
  }
}

func uniquelyMatchedCGWindowReasons(
  records: [CGWindowRecord],
  candidatesByProcess: [pid_t: [IgnoredWindowCandidate]]
) -> [WindowID: String] {
  var reasons: [WindowID: String] = [:]
  for (processID, candidates) in candidatesByProcess {
    for candidate in candidates where !candidate.title.isEmpty {
      guard candidates.filter({ $0.title == candidate.title }).count == 1 else { continue }
      let matches = records.filter {
        $0.processID == processID && $0.layer == 0 && $0.title == candidate.title
      }
      guard matches.count == 1, let match = matches.first else { continue }
      reasons[WindowID(rawValue: UInt64(match.id))] = candidate.reason
    }
  }
  return reasons
}

func cgWindowDiscoveryClassification(
  record: CGWindowRecord,
  windows: [Window],
  processIDsByWindowID: [WindowID: pid_t],
  appIdentity: String?,
  ignoredProcessReason: String?,
  nativeFullscreenWindowIDs: Set<WindowID>,
  nativeFullscreenProcessIDs: Set<pid_t>,
  monitors: [MonitorSnapshot],
  transientWindowIDs: Set<WindowID>,
  minimizedWindowIDs: Set<WindowID>,
  ignoredReasonsByWindowID: [WindowID: String]
) -> (classification: CGWindowDiscoveryClassification, reason: String?) {
  let windowID = WindowID(rawValue: UInt64(record.id))
  if (nativeFullscreenWindowIDs.contains(windowID)
      && processIDsByWindowID[windowID] == record.processID)
    || (nativeFullscreenProcessIDs.contains(record.processID)
      && monitors.contains(where: {
        $0.hasFullscreenVideoFrame(record.frame)
      }))
  {
    return (.nativeFullscreen, nil)
  }
  if processIDsByWindowID[windowID] == record.processID,
    let window = windows.first(where: { $0.id == windowID && $0.processID == record.processID })
  {
    if transientWindowIDs.contains(windowID) || window.isModal
      || window.role == kAXSheetRole || window.subrole == kAXSheetRole
    {
      return (.transient, nil)
    }
    return (window.floating ? .floating : .tiled, nil)
  }
  if minimizedWindowIDs.contains(windowID) { return (.minimized, nil) }
  if let reason = ignoredReasonsByWindowID[windowID] {
    return (reason == frameBelowMinimumAreaReason ? .transient : .ignored, reason)
  }
  if let ignoredProcessReason { return (.ignored, ignoredProcessReason) }
  if isIgnoredWindowApplication(appIdentity ?? record.ownerName) {
    return (.ignored, applicationPolicyIgnoreReason)
  }
  return (.unresolved, nil)
}

func retainedCGWindowDiscoveryExclusions(
  _ diagnostics: [CGWindowDiscoveryDiagnostic],
  observed: Set<CGWindowDiscoveryIdentity>,
  refreshedProcessIDs: Set<pid_t>,
  destroyedWindowIDs: Set<WindowID> = []
) -> (reasonsByWindowID: [WindowID: String], minimizedWindowIDs: Set<WindowID>) {
  var reasons: [WindowID: String] = [:]
  var minimized = Set<WindowID>()
  for diagnostic in diagnostics
  where !refreshedProcessIDs.contains(diagnostic.identity.processID)
    && !destroyedWindowIDs.contains(diagnostic.identity.windowID)
  {
    guard let index = observed.firstIndex(of: diagnostic.identity),
      observed[index].ownerName == diagnostic.identity.ownerName,
      observed[index].title == diagnostic.identity.title
    else { continue }
    let windowID = diagnostic.identity.windowID
    switch diagnostic.classification {
    case .ignored, .transient:
      if let reason = diagnostic.reason { reasons[windowID] = reason }
    case .minimized:
      minimized.insert(windowID)
    case .tiled, .floating, .nativeFullscreen, .unresolved:
      break
    }
  }
  return (reasons, minimized)
}

func formattedCGWindowDiscoveryStatus(
  _ diagnostics: [CGWindowDiscoveryDiagnostic], now: TimeInterval,
  detailLimit: Int = 8
) -> String {
  let counts = Dictionary(grouping: diagnostics, by: \.classification).mapValues(\.count)
  let summary = CGWindowDiscoveryClassification.allCases.map {
    "\($0.rawValue)=\(counts[$0, default: 0])"
  }.joined(separator: ",")
  let details = diagnostics.prefix(detailLimit).map { $0.detail(now: now) }.joined(separator: ";")
  let omitted = max(diagnostics.count - detailLimit, 0)
  return "scope=layer0,pid>0,onscreen-or-managed ax=best-effort-not-one-to-one count=\(diagnostics.count)[\(summary)] details=[\(details)] omitted=\(omitted)"
}

func appBundleIdentifier(executablePath: String) -> String? {
  let executable = URL(fileURLWithPath: executablePath)
    .resolvingSymlinksInPath().standardizedFileURL
  let appURL = executable.deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  guard appURL.pathExtension == "app",
    executable.deletingLastPathComponent().path
      == appURL.appending(path: "Contents/MacOS").path,
    let bundle = Bundle(url: appURL),
    bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
    bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true,
    bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true
  else { return nil }
  return bundle.bundleIdentifier
}

func appBundleIdentifier(processID: pid_t) -> String? {
  var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
  guard proc_pidpath(processID, &path, UInt32(path.count)) > 0 else { return nil }
  return appBundleIdentifier(executablePath: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
}

func resolvedFrontmostProcessID(
  appKitProcessID: pid_t?,
  appKitBundleID: String?,
  expectedBundleID: String? = nil,
  accessibilityProcessID: pid_t?,
  accessibilityBundleID: String?,
  coreGraphicsProcessID: pid_t? = nil,
  coreGraphicsBundleID: String? = nil
) -> pid_t? {
  if let appKitProcessID, appKitProcessID > 0,
    expectedBundleID == nil || appKitBundleID == expectedBundleID
  { return appKitProcessID }
  guard let bundleID = expectedBundleID ?? appKitBundleID else {
    guard let accessibilityProcessID, accessibilityProcessID > 0,
      coreGraphicsProcessID == nil
        || coreGraphicsProcessID == accessibilityProcessID
    else { return nil }
    return accessibilityProcessID
  }
  if let coreGraphicsProcessID, coreGraphicsProcessID > 0,
    bundleID == coreGraphicsBundleID
  { return coreGraphicsProcessID }
  if let accessibilityProcessID, accessibilityProcessID > 0,
    bundleID == accessibilityBundleID
  { return accessibilityProcessID }
  return nil
}

func currentFrontmostProcessID(
  appKitProcessID: pid_t? = nil,
  appKitBundleID: String? = nil,
  cgWindows: [CGWindowRecord]? = nil,
  matchingBundleID: String? = nil
) -> pid_t? {
  if let appKitProcessID, appKitProcessID > 0,
    matchingBundleID == nil || appKitBundleID == matchingBundleID
  { return appKitProcessID }
  let coreGraphicsProcessID: pid_t?
  if let cgWindows {
    coreGraphicsProcessID = cgWindows.first {
      $0.isOnscreen && $0.layer == 0 && $0.processID > 0
    }?.processID
  } else {
    let frontmostWindow = (cgWindowInfoList() ?? []).first {
      $0.cgWindowLayer == 0 && ($0.cgWindowOwnerPID ?? 0) > 0
    }
    coreGraphicsProcessID = frontmostWindow?.cgWindowOwnerPID
  }
  let coreGraphicsBundleID = coreGraphicsProcessID.flatMap(appBundleIdentifier(processID:))
  if let resolved = resolvedFrontmostProcessID(
    appKitProcessID: appKitProcessID,
    appKitBundleID: appKitBundleID,
    expectedBundleID: matchingBundleID,
    accessibilityProcessID: nil,
    accessibilityBundleID: nil,
    coreGraphicsProcessID: coreGraphicsProcessID,
    coreGraphicsBundleID: coreGraphicsBundleID
  ) { return resolved }
  let system = AXUIElementCreateSystemWide()
  let focusedApplication: CFTypeRef? = AXMessagingTimeoutAccess.shared.withTimeout(
    accessibilityReadTimeoutSeconds,
    elements: [system]
  ) {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
      system, kAXFocusedApplicationAttribute as CFString, &value
    ) == .success else { return nil }
    return value
  }
  guard let focusedApplication else { return nil }
  let focusedElement = focusedApplication as! AXUIElement
  var accessibilityProcessID: pid_t = 0
  let readProcessID = AXMessagingTimeoutAccess.shared.withTimeout(
    accessibilityReadTimeoutSeconds,
    elements: [focusedElement]
  ) {
    AXUIElementGetPid(focusedElement, &accessibilityProcessID) == .success
  }
  return resolvedFrontmostProcessID(
    appKitProcessID: appKitProcessID,
    appKitBundleID: appKitBundleID,
    expectedBundleID: matchingBundleID,
    accessibilityProcessID: readProcessID ? accessibilityProcessID : nil,
    accessibilityBundleID: readProcessID
      ? appBundleIdentifier(processID: accessibilityProcessID) : nil,
    coreGraphicsProcessID: coreGraphicsProcessID,
    coreGraphicsBundleID: coreGraphicsBundleID
  )
}

func durationPercentile(
  _ percentile: Double,
  sortedSamples sorted: [Double]
) -> Double {
  guard !sorted.isEmpty else { return 0 }
  let boundedPercentile = min(max(percentile, 0), 1)
  let index = Int(
    (Double(sorted.count - 1) * boundedPercentile).rounded(.up)
  )
  return sorted[index]
}

func recordDurationSample(
  _ durationMS: Double,
  in samples: inout [Double],
  limit: Int = 120
) {
  samples.append(durationMS)
  if samples.count > limit {
    samples.removeFirst(samples.count - limit)
  }
}

func applicationWindowListRefreshIsRequired(
  hasCachedWindows: Bool,
  refreshesAllWindowLists: Bool,
  topologyProcessWasInvalidated: Bool
) -> Bool {
  !hasCachedWindows
    || refreshesAllWindowLists
    || topologyProcessWasInvalidated
}

func freshWindowObservationIDs(
  windows: [Window],
  retainedWindowIDs: Set<WindowID>,
  cachedWindowIDs: Set<WindowID> = []
) -> Set<WindowID> {
  Set(windows.lazy.map(\.id))
    .subtracting(retainedWindowIDs)
    .subtracting(cachedWindowIDs)
}

func retainedWindowIDsForCachedWindows(
  _ windows: [Window],
  previousRetainedWindowIDs: Set<WindowID>
) -> Set<WindowID> {
  previousRetainedWindowIDs.intersection(windows.lazy.map(\.id))
}

func retainedWindowRefreshProcessIDs(
  retainedWindowIDs: Set<WindowID>,
  processIDs: [WindowID: pid_t],
  deadlines: [WindowID: TimeInterval] = [:],
  deferringUntil: TimeInterval? = nil
) -> Set<pid_t> {
  Set(retainedWindowIDs.compactMap { windowID in
    if let deferringUntil, let deadline = deadlines[windowID], deadline > deferringUntil {
      return nil
    }
    return processIDs[windowID]
  })
}

func windowHasExternalFrameChange(
  _ windowID: WindowID,
  pendingFrameWindowIDs: Set<WindowID>,
  matchesRecentInternalWrite: Bool = false
) -> Bool {
  pendingFrameWindowIDs.contains(windowID) && !matchesRecentInternalWrite
}

func windowIsMouseResizeGestureCandidate(
  _ windowID: WindowID,
  mouseGestureWindowID: WindowID?,
  mouseResizeGestureObserved: Bool
) -> Bool {
  mouseResizeGestureObserved
    && mouseGestureWindowID == windowID
}

func retainedFrameEventWindowIDs(
  observedFrameEventWindowIDs: Set<WindowID>,
  retainedWindowIDs: Set<WindowID>
) -> Set<WindowID> {
  observedFrameEventWindowIDs.intersection(retainedWindowIDs)
}

/// Windows of a desktop that shows again, held back until each one WindowServer shows is listed.
struct DesktopWindowsReturn: Equatable, Sendable {
  /// A hung app must not hold the others back for longer, give or take the idle timer's 0.3 s.
  static let patience: TimeInterval = 1
  static let retryDelay: TimeInterval = 0.05

  let deadline: TimeInterval
  let retryAt: TimeInterval
  let processIDs: Set<pid_t>
}

func desktopWindowsReturn(
  previous: DesktopWindowsReturn?, expected: Set<WindowID>, listed: [Window],
  cgWindows: [CGWindowRecord], now: TimeInterval
) -> (pending: DesktopWindowsReturn?, withheldWindowIDs: Set<WindowID>, returnedWindowIDs: Set<WindowID>) {
  let returning = listed.filter { expected.contains($0.id) }
  let returningIDs = Set(returning.map(\.id))
  let awaited = cgWindows.filter {
    let id = WindowID(rawValue: UInt64($0.id))
    return $0.isOnscreen && expected.contains(id) && !returningIDs.contains(id)
  }
  guard !awaited.isEmpty, previous != nil || !returning.isEmpty else { return (nil, [], returningIDs) }
  let deadline = previous?.deadline ?? now + DesktopWindowsReturn.patience
  guard now < deadline else {
    return (nil, [], returningIDs.union(awaited.map { WindowID(rawValue: UInt64($0.id)) }))
  }
  return (
    DesktopWindowsReturn(
      deadline: deadline, retryAt: min(now + DesktopWindowsReturn.retryDelay, deadline),
      processIDs: Set(returning.compactMap(\.processID)).union(awaited.map(\.processID))),
    returningIDs, []
  )
}
