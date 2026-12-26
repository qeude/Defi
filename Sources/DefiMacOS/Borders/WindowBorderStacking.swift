import AppKit
import ApplicationServices
import CoreGraphics
import DefiModel
struct WindowBorderStackingRefreshRequest: Equatable, Sendable {
  let generation: UInt64
  let windowID: WindowID
}

struct WindowBorderStackingRefreshState {
  private var generation: UInt64 = 0

  mutating func request(
    for windowID: WindowID?
  ) -> WindowBorderStackingRefreshRequest? {
    generation &+= 1
    return windowID.map {
      WindowBorderStackingRefreshRequest(
        generation: generation,
        windowID: $0
      )
    }
  }

  func shouldApply(
    _ request: WindowBorderStackingRefreshRequest,
    activeWindowID: WindowID?
  ) -> Bool {
    request.generation == generation && request.windowID == activeWindowID
  }
}

struct WindowStackEntry: Equatable, Sendable {
  let windowID: WindowID
  let processID: pid_t
  let layer: Int
  let frame: Rect
}

func windowBorderStackEntries(
  inventory: [CGWindowRecord], targetWindowID: WindowID,
  targetProcessID: pid_t?, targetFrame: Rect?
) -> [WindowStackEntry]? {
  guard let index = inventory.firstIndex(where: { UInt64($0.id) == targetWindowID.rawValue }),
    inventory[index].isOnscreen, inventory[index].processID == targetProcessID,
    inventory[index].layer == NSWindow.Level.normal.rawValue,
    inventory[index].frame == targetFrame
  else { return nil }
  return inventory[...index].compactMap { record in
    guard record.isOnscreen else { return nil }
    return WindowStackEntry(
      windowID: WindowID(rawValue: UInt64(record.id)), processID: record.processID,
      layer: record.layer, frame: record.frame
    )
  }
}

struct WindowBorderStacking: Equatable, Sendable {
  let targetWindowID: WindowID?
  let activeWindowIsFrontmost: Bool
  let upperBoundWindowID: WindowID?
  let upperBoundLevel: Int?

  static func frontmost(_ windowID: WindowID) -> Self {
    Self(targetWindowID: windowID, activeWindowIsFrontmost: true, upperBoundWindowID: nil, upperBoundLevel: nil)
  }

  static func inactive(for targetWindowID: WindowID?) -> Self {
    Self(
      targetWindowID: targetWindowID,
      activeWindowIsFrontmost: false,
      upperBoundWindowID: nil,
      upperBoundLevel: nil
    )
  }
}

func windowBorderStackingIsReadyForReveal(
  _ stacking: WindowBorderStacking,
  selectedWindowID: WindowID?,
  activeWindowID: WindowID?,
  nativeFocusedWindowID: WindowID?
) -> Bool {
  guard let selectedWindowID else { return false }
  return selectedWindowID == activeWindowID
    && selectedWindowID == nativeFocusedWindowID
    && stacking.targetWindowID == selectedWindowID
}

private let minimumBorderOccludingWindowArea = 2_048.0

func windowBorderStacking(
  targetWindowID: WindowID?,
  ownProcessID: pid_t,
  floatingLevel: Int,
  entries: [WindowStackEntry],
  monitorFrames: [Rect] = [],
  knownWindowIDs: Set<WindowID> = [],
  hiddenWindowIDs: Set<WindowID> = []
) -> WindowBorderStacking {
  // Defi's surfaces never occlude; its tiled Settings window can still be the target.
  let externalEntries = entries.filter { $0.processID != ownProcessID || $0.windowID == targetWindowID }
  let targetMonitorFrames: [Rect]
  if let targetWindowID,
    let targetFrame = externalEntries.first(where: {
      $0.windowID == targetWindowID
    })?.frame
  {
    targetMonitorFrames = monitorFrames.filter {
      targetIntersects($0, monitor: targetFrame)
    }
  } else {
    targetMonitorFrames = monitorFrames
  }
  let relevantEntries = externalEntries.filter { entry in
    targetMonitorFrames.isEmpty
      || targetMonitorFrames.contains { targetIntersects($0, monitor: entry.frame) }
  }
  let targetProcessID = relevantEntries.first(where: {
    $0.windowID == targetWindowID
  })?.processID
  let targetEntryFrame = externalEntries.first(where: {
    $0.windowID == targetWindowID
  })?.frame
  // Untracked same-process helpers can appear during mouse-down. Known windows remain
  // occluders so a selected window's border cannot cover its app's dialogs — but only
  // windows physically overlapping the target can hide it: same-app siblings share the
  // monitor without covering the target, and keyboard focus does not raise z-order.
  let frontmostNormalWindowID = relevantEntries.first { entry in
    guard entry.layer == NSWindow.Level.normal.rawValue,
      entry.frame.width * entry.frame.height >= minimumBorderOccludingWindowArea,
      !hiddenWindowIDs.contains(entry.windowID)
    else { return false }
    if entry.windowID == targetWindowID { return true }
    if let targetEntryFrame,
      !targetIntersects(entry.frame, monitor: targetEntryFrame)
    {
      return false
    }
    return entry.processID != targetProcessID
      || knownWindowIDs.contains(entry.windowID)
  }?.windowID
  guard let targetWindowID,
    frontmostNormalWindowID == targetWindowID,
    let targetIndex = relevantEntries.firstIndex(where: {
      $0.windowID == targetWindowID
    })
  else {
    return .inactive(for: targetWindowID)
  }
  let upperBound = relevantEntries[..<targetIndex].last { entry in
    entry.layer > NSWindow.Level.normal.rawValue
      && entry.layer <= floatingLevel
  }
  return WindowBorderStacking(
    targetWindowID: targetWindowID,
    activeWindowIsFrontmost: true,
    upperBoundWindowID: upperBound?.windowID,
    upperBoundLevel: upperBound?.layer
  )
}

/// Just above every normal window: an app brought forward cannot cover a dim there, and
/// floating windows and the motion overlay stay above it.
let elevatedWindowDimLevel = NSWindow.Level.normal.rawValue + 1

/// The dimmed windows no other window overlaps, parked ones aside, whose dim can sit at `elevatedWindowDimLevel`.
/// An overlapped one keeps its dim just above its own window. A `pinned` window stays above the
/// strip windows passing under it, so only what covers it counts.
func windowDimElevations(
  dimmed: Set<WindowID>,
  pinned: Set<WindowID> = [],
  entries: [WindowStackEntry],
  ownProcessID: pid_t,
  knownWindowIDs: Set<WindowID>,
  hiddenWindowIDs: Set<WindowID>
) -> Set<WindowID> {
  let windows = entries.filter {
    (NSWindow.Level.normal.rawValue...elevatedWindowDimLevel).contains($0.layer)
      && ($0.processID != ownProcessID || knownWindowIDs.contains($0.windowID))
      && (dimmed.contains($0.windowID) || !hiddenWindowIDs.contains($0.windowID))
  }
  return dimmed.filter { windowID in
    guard let index = windows.firstIndex(where: { $0.windowID == windowID }),
      case let target = windows[index], target.layer == NSWindow.Level.normal.rawValue
    else { return false }
    return !(pinned.contains(windowID) ? windows[..<index] : windows[...]).contains {
      $0.windowID != windowID
        && $0.frame.width * $0.frame.height >= minimumBorderOccludingWindowArea
        && targetIntersects($0.frame, monitor: target.frame)
    }
  }
}

/// After a reorder or front-app change WindowServer z-order settles over a few
/// frames; re-resolve stacking at fixed delays after the latest trigger.
@MainActor
final class WindowBorderStackingSettle {
  static let delaysMS = [16, 40, 80]
  private let schedule: (Int, @escaping @MainActor () -> Void) -> () -> Void
  private var cancels: [() -> Void] = []
  var onPass: () -> Void = {}

  init(schedule: @escaping (Int, @escaping @MainActor () -> Void) -> () -> Void) {
    self.schedule = schedule
  }

  /// A newer trigger replaces pending passes, so at most three are ever queued.
  func trigger() {
    for cancel in cancels { cancel() }
    cancels = Self.delaysMS.map { schedule($0) { [weak self] in self?.onPass() } }
  }
}
