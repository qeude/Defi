import DefiModel
import Foundation

/// Why a vertical stack cannot honour its windows' verified minimum heights.
public struct StackRejection: Error, Equatable, CustomStringConvertible, Sendable {
  public let requiredHeight: Double
  public let availableHeight: Double

  public init(requiredHeight: Double, availableHeight: Double) {
    self.requiredHeight = requiredHeight
    self.availableHeight = availableHeight
  }

  public var description: String {
    // Formatted as Double: a finite minimum read from an app may exceed Int's range.
    "stack needs \(requiredHeight.rounded(.up).formatted(.number.grouping(.never)))pt but only "
      + "\(availableHeight.rounded(.down).formatted(.number.grouping(.never)))pt is available"
  }
}

public enum StackFit: Equatable, Sendable {
  case fits
  case rejected(StackRejection)
}

/// Decides whether `windowIDs` can share one column. A single window always fits:
/// one oversized window keeps the whole viewport and is reported by
/// `oversizedStackWindowIDs` instead of being rejected or split.
public func stackFit(
  _ windowIDs: [WindowID],
  windowsByID: [WindowID: Window],
  viewport: Rect,
  settings: LayoutSettings
) -> StackFit {
  guard windowIDs.count > 1 else { return .fits }
  let required = stackBounds(windowIDs, windowsByID: windowsByID, settings: settings)
    .reduce(0) { $0 + $1.lower }
  return required <= viewport.height + 0.001
    ? .fits
    : .rejected(StackRejection(requiredHeight: required, availableHeight: viewport.height))
}

/// Single-window columns whose verified minimum height exceeds the viewport.
public func oversizedStackWindowIDs(
  in workspace: Workspace,
  windowsByID: [WindowID: Window],
  viewport: Rect,
  settings: LayoutSettings
) -> [WindowID] {
  workspace.columns.compactMap { column in
    guard column.windows.count == 1,
      let bounds = stackBounds(column.windows, windowsByID: windowsByID, settings: settings).first,
      bounds.lower > viewport.height + 0.001
    else { return nil }
    return column.windows[0]
  }
}

/// Slot heights, top to bottom, that sum to `viewport.height`.
///
/// Water-filling: every slot gets the same level times its weight from
/// `proportions`, clamped into its window's `[minimum + gaps, maximum + gaps]`; the
/// clamped slots hand their surplus or shortfall to the rest. Without constraints or
/// proportions this is exactly `height / count`.
/// When every slot is capped, the surplus is spread evenly (the window is
/// centred in its slot). An infeasible stack falls back to slots proportional
/// to the required heights.
public func stackSlotHeights(
  _ windowIDs: [WindowID],
  windowsByID: [WindowID: Window],
  viewport: Rect,
  settings: LayoutSettings,
  proportions: [WindowID: Double]? = nil
) -> [Double] {
  let count = windowIDs.count
  guard count > 1 else { return [viewport.height] }
  let bounds = stackBounds(windowIDs, windowsByID: windowsByID, settings: settings)
  let weights = stackWeights(windowIDs, proportions: proportions)
  let totalLower = bounds.reduce(0) { $0 + $1.lower }
  if totalLower > viewport.height {
    let weights = bounds.map { max($0.lower, 1) }
    let total = weights.reduce(0, +)
    return weights.map { viewport.height * $0 / total }
  }

  var heights = [Double?](repeating: nil, count: count)
  var remaining = viewport.height
  while true {
    let free = heights.indices.filter { heights[$0] == nil }
    guard !free.isEmpty else { break }
    let level = remaining / free.reduce(0) { $0 + weights[$1] }
    let tooSmall = free.filter { bounds[$0].lower > level * weights[$0] }
    let tooLarge = free.filter { bounds[$0].upper < level * weights[$0] }
    if tooSmall.isEmpty, tooLarge.isEmpty {
      free.forEach { heights[$0] = level * weights[$0] }
      break
    }
    let shortfall = tooSmall.reduce(0) { $0 + bounds[$1].lower - level * weights[$1] }
    let excess = tooLarge.reduce(0) { $0 + level * weights[$1] - bounds[$1].upper }
    for index in shortfall > excess ? tooSmall : tooLarge {
      heights[index] = shortfall > excess ? bounds[index].lower : bounds[index].upper
      remaining -= heights[index] ?? 0
    }
  }
  let slots = heights.map { $0 ?? 0 }
  let surplus = (viewport.height - slots.reduce(0, +)) / Double(count)
  return surplus > 0.001 ? slots.map { $0 + surplus } : slots
}

/// Smallest share of its column a height command or a native resize leaves a stacked window.
public let minimumStackWindowShare = 0.05

/// Positive weights, top to bottom; a window without a valid proportion takes the
/// mean of the others, so a window joining a resized stack gets an average slot.
func stackWeights(_ windowIDs: [WindowID], proportions: [WindowID: Double]?) -> [Double] {
  let known = windowIDs.map { proportions?[$0].flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
  let values = known.compactMap { $0 }
  let mean = values.isEmpty ? 1 : values.reduce(0, +) / Double(values.count)
  return known.map { $0 ?? mean }
}

/// Shares of the column height, top to bottom, that the stack currently shows. Without
/// a viewport, the stored proportions alone.
public func stackWindowShares(
  _ windowIDs: [WindowID],
  proportions: [WindowID: Double]?,
  windowsByID: [WindowID: Window],
  viewport: Rect?,
  settings: LayoutSettings
) -> [Double] {
  guard let viewport, viewport.height > 0 else {
    let weights = stackWeights(windowIDs, proportions: proportions)
    let total = weights.reduce(0, +)
    return weights.map { $0 / total }
  }
  return stackSlotHeights(
    windowIDs, windowsByID: windowsByID, viewport: viewport, settings: settings,
    proportions: proportions
  ).map { $0 / viewport.height }
}

/// Share of `viewportHeight` whose slot holds a window `height` points tall at `index`.
public func stackWindowShare(
  height: Double, index: Int, count: Int, viewportHeight: Double, settings: LayoutSettings
) -> Double {
  let edges = stackVerticalEdgeGaps(windowIndex: index, windowCount: count, settings: settings)
  return (height + edges.top + edges.bottom) / viewportHeight
}

/// Shares after giving the window at `index` `share` of the column, at least
/// `minimumStackWindowShare` for every window. With `absorber` (a dragged edge) only
/// that neighbour gives or takes the difference; otherwise the others keep their
/// relative heights.
public func stackShares(
  _ current: [Double], setting index: Int, to share: Double, absorber: Int? = nil
) -> [Double] {
  let total = current.reduce(0, +)
  guard current.count > 1, current.indices.contains(index), total > 0, share.isFinite else {
    return current
  }
  var shares = current.map { $0 / total }
  if let absorber, absorber != index, shares.indices.contains(absorber) {
    let pair = shares[index] + shares[absorber]
    guard pair >= 2 * minimumStackWindowShare else { return shares }
    shares[index] = min(max(share, minimumStackWindowShare), pair - minimumStackWindowShare)
    shares[absorber] = pair - shares[index]
    return shares
  }
  let target = clampedStackWindowShare(share, count: shares.count)
  // Each other window keeps the minimum; the rest follows what it had above it.
  let spare = 1 - target - minimumStackWindowShare * Double(shares.count - 1)
  let excess = shares.indices.map { $0 == index ? 0 : max(shares[$0] - minimumStackWindowShare, 0) }
  let totalExcess = excess.reduce(0, +)
  return shares.indices.map { position in
    if position == index { return target }
    guard totalExcess > 0 else { return (1 - target) / Double(shares.count - 1) }
    return minimumStackWindowShare + spare * excess[position] / totalExcess
  }
}

/// The share a window of a `count`-window stack can take while every other window
/// keeps `minimumStackWindowShare`.
public func clampedStackWindowShare(_ share: Double, count: Int) -> Double {
  min(max(share, minimumStackWindowShare), 1 - minimumStackWindowShare * Double(count - 1))
}

/// Height a non-intrinsic window occupies in its slot: capped at its verified
/// maximum (centred in the surplus) and raised to its verified minimum (top-aligned
/// overflow), so the target matches what the app accepts instead of being retried.
func constrainedStackWindowHeight(
  slotHeight: Double,
  window: Window?,
  windowIndex: Int,
  windowCount: Int,
  settings: LayoutSettings
) -> Double {
  guard let window, !window.intrinsicSize else { return slotHeight }
  let edges = stackVerticalEdgeGaps(
    windowIndex: windowIndex, windowCount: windowCount, settings: settings
  )
  let gaps = edges.top + edges.bottom
  let capped = window.maximumTiledHeight.map { min(slotHeight, $0 + gaps) } ?? slotHeight
  return window.minimumTiledHeight.map { max(capped, $0 + gaps) } ?? capped
}

/// `applyGaps` shrinks gaps that exceed half a frame, so the gapped frame can
/// outgrow the slot-level cap; enforce the verified maximum on the final frame.
func cappedStackFrame(_ frame: Rect, window: Window?) -> Rect {
  guard let window, !window.intrinsicSize, let maximum = window.maximumTiledHeight,
    frame.height > maximum
  else { return frame }
  var capped = frame
  capped.y += (frame.height - maximum) / 2
  capped.height = maximum
  return capped
}

/// Discovery treats a shorter window as transient and stops managing it, so a stack
/// never shrinks a window below this height.
public let minimumManagedWindowHeight = 60.0

private func stackBounds(
  _ windowIDs: [WindowID],
  windowsByID: [WindowID: Window],
  settings: LayoutSettings
) -> [(lower: Double, upper: Double)] {
  windowIDs.enumerated().map { index, windowID in
    let edges = stackVerticalEdgeGaps(
      windowIndex: index, windowCount: windowIDs.count, settings: settings)
    let gaps = edges.top + edges.bottom
    let floor = minimumManagedWindowHeight + gaps
    guard let window = windowsByID[windowID], !window.intrinsicSize else {
      return (floor, .infinity)
    }
    let lower = window.minimumTiledHeight.map { max($0 + gaps, floor) } ?? floor
    let upper = window.maximumTiledHeight.map { max($0 + gaps, lower) } ?? .infinity
    return (lower, upper)
  }
}

/// Gap space `applyGaps` removes from a slot of this position, edge by edge.
func stackVerticalEdgeGaps(
  windowIndex: Int, windowCount: Int, settings: LayoutSettings
) -> (top: Double, bottom: Double) {
  let inner = max(settings.innerVerticalGap, 0)
  return (
    windowIndex == 0 ? max(settings.outerTopGap, 0) : inner,
    windowIndex + 1 == windowCount ? max(settings.outerBottomGap, 0) : inner
  )
}

/// Splits columns whose windows can no longer share the viewport height.
///
/// Policy: walk each column top to bottom, keep the longest prefix that fits and
/// move the rest, order preserved, into a new column inserted directly to its
/// right; repeat on that column. Greedy contiguous runs give the fewest columns
/// and keep reading order. New columns copy the source width. Focus follows the
/// focused window. When columns are inserted left of the focused column,
/// `scrollOffset` and `targetScrollOffset` grow by their width so visible
/// content stays put. Stacks are never merged back, so growth cannot oscillate,
/// and single windows are never split. Columns holding `excludingWindowIDs`
/// (native fullscreen) are skipped. Callers recompute the scroll target.
@discardableResult
public func separateInfeasibleStacks(
  in workspace: inout Workspace,
  viewport: Rect,
  windowsByID: [WindowID: Window],
  settings: LayoutSettings,
  excludingWindowIDs: Set<WindowID> = []
) -> Bool {
  func fits(_ windowIDs: ArraySlice<WindowID>) -> Bool {
    stackFit(Array(windowIDs), windowsByID: windowsByID, viewport: viewport, settings: settings)
      == .fits
  }

  var insertedLeftOfFocus: [Int] = []
  var changed = false
  var columnIndex = 0
  while columnIndex < workspace.columns.count {
    defer { columnIndex += 1 }
    var column = workspace.columns[columnIndex]
    guard column.windows.count > 1,
      !column.isTabbed,
      excludingWindowIDs.isDisjoint(with: column.windows),
      !fits(column.windows[...])
    else { continue }

    var runLength = 1
    while runLength < column.windows.count, fits(column.windows[...runLength]) {
      runLength += 1
    }
    var rest = column
    rest.windows.removeFirst(runLength)
    rest.focusedWindow = max(column.focusedWindow - runLength, 0)
    column.windows.removeLast(rest.windows.count)
    column.focusedWindow = min(column.focusedWindow, runLength - 1)

    if columnIndex < workspace.focusedColumn {
      workspace.focusedColumn += 1
      // Later insertions land right of this one, so the index stays final.
      insertedLeftOfFocus.append(columnIndex + 1)
    } else if columnIndex == workspace.focusedColumn,
      workspace.columns[columnIndex].focusedWindow >= runLength
    {
      workspace.focusedColumn += 1
    }
    workspace.columns[columnIndex] = column
    workspace.columns.insert(rest, at: columnIndex + 1)
    changed = true
  }
  guard changed else { return false }

  let widths = columnLayoutWidths(
    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings
  )
  let stripWidth = stripViewport(viewport, settings: settings).width
  let shift = insertedLeftOfFocus.reduce(0.0) { total, index in
    total + widths[index] / stripWidth
  }
  workspace.scrollOffset += shift
  workspace.targetScrollOffset += shift
  return true
}
