import AppKit
import ApplicationServices
import Darwin
import DefiConfig
import DefiCore
import DefiModel
import OSLog

package struct CGWindowRecord: Sendable {
  let id: CGWindowID
  let processID: pid_t
  let ownerName: String
  let layer: Int
  let title: String
  let frame: Rect
  let isOnscreen: Bool
  let memoryUsage: Int?
  let alpha: Double

  init(
    id: CGWindowID,
    processID: pid_t,
    ownerName: String = "",
    layer: Int,
    title: String,
    frame: Rect,
    isOnscreen: Bool = true,
    memoryUsage: Int? = nil,
    alpha: Double = 1
  ) {
    self.id = id
    self.processID = processID
    self.ownerName = ownerName
    self.layer = layer
    self.title = title
    self.frame = frame
    self.isOnscreen = isOnscreen
    self.memoryUsage = memoryUsage
    self.alpha = alpha
  }
}

struct CGWindowInventory: Sendable {
  let records: [CGWindowRecord]
  let generation: UInt64
  let capturedAt: TimeInterval

  func recordsForBorderStacking(generation: UInt64, now: TimeInterval) -> [CGWindowRecord]? {
    // Only share a recent snapshot pass; native order events still force a read.
    guard self.generation == generation, now >= capturedAt,
      now - capturedAt <= 0.05
    else { return nil }
    return records
  }
}

func cgWindowInfoList(
  options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements],
  relativeTo windowID: CGWindowID = kCGNullWindowID
) -> [NSDictionary]? {
  // NSDictionary rows: bridging every entry to [String: Any] costs more than the copy.
  CGWindowListCopyWindowInfo(options, windowID) as? [NSDictionary]
}

/// A window WindowServer shows.
struct ScreenWindow: Equatable, Sendable {
  let id: CGWindowID, processID: pid_t, layer: Int, alpha: Double, bounds: CGRect
  var windowID: WindowID { WindowID(rawValue: UInt64(id)) }
  var frame: Rect { Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height) }

  init(id: CGWindowID, processID: pid_t, layer: Int, alpha: Double, bounds: CGRect) {
    (self.id, self.processID, self.layer, self.alpha, self.bounds) = (id, processID, layer, alpha, bounds)
  }

  init?(_ info: NSDictionary) {
    guard let id = info.cgWindowID, let processID = info.cgWindowOwnerPID, let layer = info.cgWindowLayer,
      let bounds = info.cgWindowBounds else { return nil }
    self.init(id: id, processID: processID, layer: layer, alpha: info.cgWindowAlpha, bounds: bounds)
  }
}

private let listWindowNumbers: (@convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?)? =
  dlsym(dlopen(nil, RTLD_LAZY), "CGWindowListCreate").map { unsafeBitCast($0, to: (@convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?).self) }

private func readScreenWindows(_ options: CGWindowListOption) -> [ScreenWindow]? {
  guard let list = listWindowNumbers?(options.rawValue, kCGNullWindowID)?.takeRetainedValue() else { return nil }
  // Raw window numbers, not boxed objects.
  return SkyLight.windows((0..<CFArrayGetCount(list)).map { UInt32(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(list, $0))) })
}

/// Whether the private read says what the public list does: a macOS update may change what it returns.
func screenWindowsAgree(_ windows: [ScreenWindow], _ described: [ScreenWindow]) -> Bool {
  let read = Dictionary(windows.map { ($0.id, $0) }) { first, _ in first }
  // One window may close, open or move between both reads.
  let pairs = described.compactMap { window in read[window.id].map { ($0, window) } }.filter { $0.0.processID != 0 }
  let order = windows.map(\.id).filter(Set(pairs.map(\.0.id)).contains)
  return !pairs.isEmpty && order == pairs.map(\.0.id) && pairs.count + 3 >= described.filter { $0.layer == 0 }.count
    && pairs.allSatisfy { $0.processID == $1.processID && $0.layer == $1.layer }
    && pairs.count { $0.bounds == $1.bounds && abs($0.alpha - $1.alpha) < 0.01 } * 2 > pairs.count
}

private let readsScreenWindowsPrivately: Bool = {
  let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
  guard let read = readScreenWindows(options), let described = cgWindowInfoList(options: options) else { return false }
  return screenWindowsAgree(read, described.compactMap(ScreenWindow.init))
}()

/// The windows on screen, front to back.
func screenWindows(includingDesktop: Bool = false) -> [ScreenWindow] {
  let options: CGWindowListOption = includingDesktop ? .optionOnScreenOnly : [.optionOnScreenOnly, .excludeDesktopElements]
  if readsScreenWindowsPrivately, let windows = readScreenWindows(options) { return windows }
  return (cgWindowInfoList(options: options) ?? []).compactMap(ScreenWindow.init)
}

func cgWindowDescriptions(_ windowIDs: [CGWindowID]) -> [NSDictionary]? {
  guard !windowIDs.isEmpty else { return [] }
  // Raw window numbers, not boxed objects: bridging `as CFArray` matches no window.
  let pointers = windowIDs.map { UnsafeRawPointer(bitPattern: Int($0)) }
  return pointers.withUnsafeBufferPointer { buffer in
    guard let baseAddress = buffer.baseAddress,
      let array = CFArrayCreate(
        nil, UnsafeMutablePointer(mutating: baseAddress), buffer.count, nil
      )
    else { return nil }
    return CGWindowListCreateDescriptionFromArray(array) as? [NSDictionary]
  }
}

extension NSDictionary {
  /// A window list holds hundreds of rows: a `String` key is bridged and hashed again for each read.
  func cgWindowValue(_ key: CFString) -> AnyObject? {
    CFDictionaryGetValue(self, Unmanaged.passUnretained(key).toOpaque())
      .map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
  }
  var cgWindowID: CGWindowID? { (cgWindowValue(kCGWindowNumber) as? NSNumber)?.uint32Value }
  var cgWindowNumber: WindowID? { (cgWindowValue(kCGWindowNumber) as? NSNumber).map { WindowID(rawValue: $0.uint64Value) } }
  var cgWindowOwnerPID: pid_t? { (cgWindowValue(kCGWindowOwnerPID) as? NSNumber)?.int32Value }
  var cgWindowLayer: Int? { (cgWindowValue(kCGWindowLayer) as? NSNumber)?.intValue }
  var cgWindowAlpha: Double { (cgWindowValue(kCGWindowAlpha) as? NSNumber)?.doubleValue ?? 1 }
  var cgWindowIsOnscreen: Bool { (cgWindowValue(kCGWindowIsOnscreen) as? NSNumber)?.boolValue ?? false }
  var cgWindowBounds: CGRect? {
    (cgWindowValue(kCGWindowBounds) as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:))
  }
  var cgWindowRect: Rect? {
    cgWindowBounds.map { Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
  }
}

func srgbCGColor(argb: UInt32, alpha: CGFloat? = nil) -> CGColor {
  CGColor(
    srgbRed: CGFloat((argb >> 16) & 0xff) / 255,
    green: CGFloat((argb >> 8) & 0xff) / 255,
    blue: CGFloat(argb & 0xff) / 255,
    alpha: alpha ?? CGFloat((argb >> 24) & 0xff) / 255
  )
}

func srgbNSColor(argb: UInt32, alpha: CGFloat? = nil) -> NSColor {
  NSColor(
    srgbRed: CGFloat((argb >> 16) & 0xff) / 255,
    green: CGFloat((argb >> 8) & 0xff) / 255,
    blue: CGFloat(argb & 0xff) / 255,
    alpha: alpha ?? CGFloat((argb >> 24) & 0xff) / 255
  )
}

func copyAXAttribute(_ element: AXUIElement, name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

@MainActor
func makeOverlayPanel(
  frame: CGRect = .zero,
  styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
  level: NSWindow.Level = .normal,
  ignoresMouseEvents: Bool = true,
  sharingType: NSWindow.SharingType = .readOnly,
  collectionBehavior: NSWindow.CollectionBehavior = [.ignoresCycle, .stationary, .transient]
) -> NSPanel {
  let panel = NSPanel(contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
  panel.isOpaque = false
  panel.backgroundColor = .clear
  panel.hasShadow = false
  panel.ignoresMouseEvents = ignoresMouseEvents
  panel.level = level
  panel.sharingType = sharingType
  panel.collectionBehavior = collectionBehavior
  panel.animationBehavior = .none
  panel.hidesOnDeactivate = false
  panel.isReleasedWhenClosed = false
  panel.isExcludedFromWindowsMenu = true
  return panel
}

func copyCGWindows(
  options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
) -> [CGWindowRecord] {
  copyCGWindowsIfAvailable(options: options) ?? []
}

func copyCGWindowsIfAvailable(
  options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
) -> [CGWindowRecord]? {
  cgWindowInfoList(options: options)?.compactMap(cgWindowRecord)
}

func copyCGWindowsByID(_ windowIDs: [CGWindowID]) -> [CGWindowRecord]? {
  cgWindowDescriptions(windowIDs)?.compactMap(cgWindowRecord)
}

/// Fetches onscreen windows (fast) plus any known offscreen/fullscreen windows by ID,
/// avoiding WindowServer's full-system `.optionAll` dump on incremental snapshots.
/// A tracked fullscreen window on another Space needs the full copy: its companion
/// surface is not in the known set, and fullscreen detection reads the whole display.
func copyOnScreenAndKnownCGWindows(
  knownWindowIDs: Set<WindowID>,
  trackedFullscreenWindowIDs: Set<WindowID> = []
) -> [CGWindowRecord]? {
  guard var records = copyCGWindowsIfAvailable(
    options: [.optionOnScreenOnly, .excludeDesktopElements]
  ) else { return nil }
  let onscreenIDs = Set(records.lazy.map(\.id))
  if cgInventoryNeedsFullCopy(
    trackedFullscreenWindowIDs: trackedFullscreenWindowIDs, onscreenWindowIDs: records.map(\.id)
  ) {
    return copyCGWindowsIfAvailable()
  }
  guard !knownWindowIDs.isEmpty else { return records }
  let missingIDs = knownWindowIDs.compactMap { id -> CGWindowID? in
    guard let cgID = CGWindowID(exactly: id.rawValue), !onscreenIDs.contains(cgID) else {
      return nil
    }
    return cgID
  }
  guard !missingIDs.isEmpty else { return records }
  // A description read costs with the number of IDs; one full copy stays cheaper than many.
  guard missingIDs.count <= 64 else { return copyCGWindowsIfAvailable() }
  guard let extra = copyCGWindowsByID(missingIDs) else {
    return copyCGWindowsIfAvailable()
  }
  records.append(contentsOf: extra)
  return records
}

/// A fullscreen window on another Space keeps its own surface off screen while a
/// companion surface covers the display; only the full copy carries that companion.
func cgInventoryNeedsFullCopy(
  trackedFullscreenWindowIDs: Set<WindowID>, onscreenWindowIDs: [CGWindowID]
) -> Bool {
  guard !trackedFullscreenWindowIDs.isEmpty else { return false }
  let onscreen = Set(onscreenWindowIDs)
  return trackedFullscreenWindowIDs.contains { id in
    CGWindowID(exactly: id.rawValue).map { !onscreen.contains($0) } ?? false
  }
}

func cgWindowRecord(_ item: NSDictionary) -> CGWindowRecord? {
  guard let layer = item.cgWindowLayer,
    let id = item.cgWindowID,
    let ownerPID = item.cgWindowOwnerPID,
    let frame = item.cgWindowRect
  else { return nil }
  return CGWindowRecord(
    id: id,
    processID: ownerPID,
    ownerName: item.cgWindowValue(kCGWindowOwnerName) as? String ?? "",
    layer: layer,
    title: item.cgWindowValue(kCGWindowName) as? String ?? "",
    frame: frame,
    isOnscreen: item.cgWindowIsOnscreen,
    memoryUsage: (item.cgWindowValue(kCGWindowMemoryUsage) as? NSNumber)?.intValue,
    alpha: (item.cgWindowValue(kCGWindowAlpha) as? NSNumber)?.doubleValue ?? 1
  )
}

func eligibleCGWindowRecords(
  role: String?,
  for subrole: String?,
  allowsConfiguredNonzeroLayer: Bool = false,
  in records: [CGWindowRecord]
) -> [CGWindowRecord] {
  records.filter {
    windowLayerIsEligible($0.layer, role: role, subrole: subrole, allowsConfiguredNonzeroLayer: allowsConfiguredNonzeroLayer)
  }
}

func cgWindowRecordForDiscovery(
  axWindowID: CGWindowID? = nil,
  preferredWindowID: WindowID?,
  processID: pid_t,
  title: String,
  frame: Rect,
  records: [CGWindowRecord],
  excluding usedWindowIDs: Set<CGWindowID>
) -> CGWindowRecord? {
  let exactWindowID = axWindowID.map { WindowID(rawValue: UInt64($0)) }
    ?? preferredWindowID
  if let exactWindowID {
    guard let windowID = CGWindowID(exactly: exactWindowID.rawValue),
      !usedWindowIDs.contains(windowID)
    else {
      return nil
    }
    return records.first {
      $0.id == windowID && $0.processID == processID
    }
  }
  return bestCGWindow(
    processID: processID,
    title: title,
    frame: frame,
    records: records,
    excluding: usedWindowIDs
  )
}

package func nativeFullscreenWindowIDs(
  windows: [Window],
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot],
  lastFocusedWindowByProcess: [pid_t: WindowID]
) -> Set<WindowID> {
  let physicalFrames = monitors.map(\.physicalFrame)
  guard !physicalFrames.isEmpty else { return [] }
  let windowsByID = Dictionary(windows.map { ($0.id, $0) }) { current, _ in current }
  let windowsByProcess = Dictionary(
    grouping: windowsByID.values.compactMap { window in
      window.processID.map { ($0, window) }
    },
    by: \.0
  ).mapValues { $0.map(\.1) }
  let layerZeroSurfaces = cgWindows.filter { $0.layer == 0 }
  let exactFullscreenSurfaceIDs = Set(
    layerZeroSurfaces.compactMap { surface in
      physicalFrames.contains(where: { fullscreenFrameMatches(surface.frame, $0) })
        ? WindowID(rawValue: UInt64(surface.id))
        : nil
    })
  var result = Set<WindowID>(
    windows.compactMap { window in
      guard
        physicalFrames.contains(where: {
          fullscreenFrameMatches(window.frame, $0)
        })
      else { return nil }
      if exactFullscreenSurfaceIDs.contains(window.id) {
        return window.id
      }
      return window.processID.flatMap { lastFocusedWindowByProcess[$0] }
        ?? window.id
    })

  let fullscreenProcessIDs = nativeFullscreenProcessIDs(
    cgWindows: cgWindows,
    monitors: monitors
  )
  for processID in fullscreenProcessIDs {
    let candidates = windowsByProcess[processID] ?? []
    let exactCandidates = candidates.filter {
      exactFullscreenSurfaceIDs.contains($0.id)
    }
    if !exactCandidates.isEmpty {
      result.formUnion(exactCandidates.map(\.id))
    } else if let lastFocusedID = lastFocusedWindowByProcess[processID] {
      result.insert(lastFocusedID)
    } else if candidates.count == 1 {
      result.insert(candidates[0].id)
    }
  }
  return result
}

/// Binds each active HTML5 fullscreen companion window to its originating host browser window,
/// preserving existing bindings so focusing another window of the same browser (or returning an
/// unrelated native-fullscreen window of that browser) never moves or blocks the wrong window.
func resolvedCompanionFullscreenHosts(
  activeCompanionIDs: Set<WindowID>,
  previous: [WindowID: WindowID],
  cgWindows: [CGWindowRecord],
  windows: [Window],
  lastFocusedWindowByProcess: [pid_t: WindowID]
) -> [WindowID: WindowID] {
  guard !activeCompanionIDs.isEmpty else { return [:] }
  let liveWindowIDs = Set(windows.map(\.id))
  var result: [WindowID: WindowID] = [:]
  for (companionID, hostID) in previous
  where activeCompanionIDs.contains(companionID) && liveWindowIDs.contains(hostID) {
    result[companionID] = hostID
  }
  let processByCGID = Dictionary(
    cgWindows.map { (WindowID(rawValue: UInt64($0.id)), $0.processID) },
    uniquingKeysWith: { first, _ in first }
  )
  let windowsByProcess = Dictionary(grouping: windows) { $0.processID ?? -1 }
  for companionID in activeCompanionIDs where result[companionID] == nil {
    guard let processID = processByCGID[companionID] else { continue }
    let processWindows = windowsByProcess[processID] ?? []
    if let focusedID = lastFocusedWindowByProcess[processID], liveWindowIDs.contains(focusedID) {
      result[companionID] = focusedID
    } else if processWindows.count == 1 {
      result[companionID] = processWindows[0].id
    }
  }
  return result
}

/// Untitled fullscreen companion windows (such as WebKit's `WKFullScreenWindow` for HTML5 video)
/// spawned directly in native fullscreen while their process already owns another managed window.
func elementFullscreenCompanionWindowIDs(
  windows: [Window],
  previousWindowIDs: Set<WindowID>,
  lastFocusedWindowByProcess: [pid_t: WindowID],
  monitors: [MonitorSnapshot],
  fullscreenSpaceWindowIDs: Set<WindowID> = []
) -> Set<WindowID> {
  // On startup or restart every window is unseen; do not drop ordinary untitled fullscreen windows.
  guard !previousWindowIDs.isEmpty else { return [] }
  let physicalFrames = monitors.map(\.physicalFrame)
  let windowsByProcess = Dictionary(grouping: windows) { $0.processID ?? -1 }
  return Set(windows.compactMap { window in
    guard !previousWindowIDs.contains(window.id),
      window.title.isEmpty,
      let processID = window.processID
    else { return nil }
    let hasSibling = (windowsByProcess[processID]?.contains { $0.id != window.id } ?? false)
      || lastFocusedWindowByProcess[processID].map { $0 != window.id } == true
    guard hasSibling else { return nil }
    let matchesFullscreen = fullscreenSpaceWindowIDs.contains(window.id)
      || physicalFrames.contains { fullscreenFrameMatches(window.frame, $0) }
      // Below a notch, a tiled window has the same frame, but WebKit's video window is a dialog.
      || window.subrole == kAXDialogSubrole && monitors.contains { $0.hasFullscreenVideoFrame(window.frame) }
    return matchesFullscreen ? window.id : nil
  })
}

/// Processes and window IDs for untitled full-display layer-0 windows inside a native fullscreen
/// Space (such as WebKit's `WKFullScreenWindow` for HTML5 video while the host browser window stays
/// visible on the desktop Space showing "Click to Exit Full Screen").
func elementFullscreenCompanions(
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot],
  spaceObserver: SkyLightSpaceObserver = .live
) -> (processIDs: Set<pid_t>, windowIDs: Set<WindowID>) {
  let physicalFrames = monitors.map(\.physicalFrame)
  guard !physicalFrames.isEmpty else { return ([], []) }
  let candidates = cgWindows.filter { record in
    record.layer == 0 && record.title.isEmpty
      && monitors.contains { $0.hasFullscreenVideoFrame(record.frame) }
  }
  guard !candidates.isEmpty else { return ([], []) }
  let candidateIDs = Set(candidates.map { WindowID(rawValue: UInt64($0.id)) })
  let inFullscreenSpace: Set<WindowID>
  if let spaceWindows = spaceObserver.fullscreenWindowIDs(among: candidateIDs) {
    inFullscreenSpace = spaceWindows
  } else {
    // Public fallback when SkyLight Space metadata is unavailable: an off-Space untitled
    // full-display layer-0 window whose process also owns another layer-0 window.
    // Below a notch, a tiled window looks the same: only a window covering the whole display counts.
    let processesWithSiblingWindow = Set(
      cgWindows
        .filter { $0.layer == 0 && !candidateIDs.contains(WindowID(rawValue: UInt64($0.id))) }
        .map(\.processID)
    )
    inFullscreenSpace = Set(
      candidates
        .filter { record in
          !record.isOnscreen && processesWithSiblingWindow.contains(record.processID)
            && physicalFrames.contains { fullscreenFrameMatches(record.frame, $0) }
        }
        .map { WindowID(rawValue: UInt64($0.id)) }
    )
  }
  var processIDs: Set<pid_t> = []
  var windowIDs: Set<WindowID> = []
  for record in candidates {
    let windowID = WindowID(rawValue: UInt64(record.id))
    guard inFullscreenSpace.contains(windowID) else { continue }
    processIDs.insert(record.processID)
    windowIDs.insert(windowID)
  }
  return (processIDs, windowIDs)
}

/// The window WebKit plays a fullscreen video in outlasts its Space for a few frames: it still covers the
/// display, but the desktop is back and its browser is no longer fullscreen. Seen from the desktop while
/// the video goes on, that window is off screen, in its own Space.
func returnedCompanionWindowIDs(
  among companionIDs: Set<WindowID>,
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot],
  spaceObserver: SkyLightSpaceObserver = .live
) -> Set<WindowID> {
  guard !companionIDs.isEmpty,
    let fullscreenDisplays = spaceObserver.fullscreenDisplayIDs(among: Set(monitors.map(\.id)))
  else { return [] }
  return Set(cgWindows.filter { record in
    record.isOnscreen && monitors.contains {
      !fullscreenDisplays.contains($0.id) && $0.hasFullscreenVideoFrame(record.frame)
    }
  }.map { WindowID(rawValue: UInt64($0.id)) }).intersection(companionIDs)
}

func nativeFullscreenProcessIDs(
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot]
) -> Set<pid_t> {
  let physicalFrames = monitors.map(\.physicalFrame)
  guard !physicalFrames.isEmpty else { return [] }
  return Set(
    Dictionary(grouping: cgWindows.filter { $0.layer == 0 }, by: \.processID)
      .compactMap { processID, surfaces in
        physicalFrames.contains { physicalFrame in
          fullscreenSurfaceGroupMatches(
            surfaces,
            physicalFrame
          )
        } ? processID : nil
      }
  )
}

func activeNativeFullscreenWindowIDs(
  processIDsByWindowID: [WindowID: pid_t],
  companionHosts: [WindowID: WindowID] = [:],
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot]
) -> Set<WindowID> {
  let onscreenSurfaces = cgWindows.filter(\.isOnscreen)
  let activeProcessIDs = nativeFullscreenProcessIDs(
    cgWindows: onscreenSurfaces,
    monitors: monitors
  )
  let playingHosts = Set(onscreenSurfaces.compactMap { companionHosts[WindowID(rawValue: UInt64($0.id))] })
  return Set(processIDsByWindowID.compactMap { windowID, processID in
    if activeProcessIDs.contains(processID) || playingHosts.contains(windowID) { return windowID }
    guard let surfaceID = CGWindowID(exactly: windowID.rawValue),
      let surface = onscreenSurfaces.first(where: {
        $0.id == surfaceID && $0.processID == processID && $0.layer == 0
      }),
      monitors.contains(where: {
        activeFullscreenSurfaceMatches(surface.frame, $0.physicalFrame)
    })
    else { return nil }
    return windowID
  })
}

/// Mission Control scales every window in place, on screen or not. Its Spaces bar, a
/// WindowManager window across the top of the display, shows before the first window
/// shrinks and leaves after the last one is back.
func missionControlIsShown(cgWindows: [CGWindowRecord], monitors: [MonitorSnapshot]) -> Bool {
  cgWindows.contains { record in
    record.isOnscreen && record.layer > 0 && record.ownerName == "WindowManager"
      && monitors.contains {
        abs(record.frame.x - $0.physicalFrame.x) <= 2 && abs(record.frame.y - $0.physicalFrame.y) <= 2
          && abs(record.frame.width - $0.physicalFrame.width) <= 2
          && record.frame.height < $0.physicalFrame.height / 2
      }
  }
}

func retainedNativeFullscreenProcessIDsByWindowID(
  detectedWindowIDs: Set<WindowID>,
  previous: [WindowID: pid_t],
  observedProcessIDs: [WindowID: pid_t],
  fullscreenProcessIDs: Set<pid_t>,
  fullscreenSurfaceProcessIDs: [WindowID: pid_t] = [:],
  confirmedFullscreenWindowIDs: Set<WindowID> = [],
  explicitlyRemovedWindowIDs: Set<WindowID>
) -> [WindowID: pid_t] {
  let detectedProcessIDs = Set(detectedWindowIDs.compactMap { observedProcessIDs[$0] })
  var retained = previous.filter {
    !detectedProcessIDs.contains($0.value) || fullscreenSurfaceProcessIDs[$0.key] == $0.value
      || confirmedFullscreenWindowIDs.contains($0.key)
  }
  for windowID in detectedWindowIDs {
    if let processID = observedProcessIDs[windowID] {
      retained[windowID] = processID
    }
  }
  // The window's own surface still covering a display holds it even while another
  // window of its app shows on the desktop.
  return retained.filter {
    (fullscreenProcessIDs.contains($0.value)
      || fullscreenSurfaceProcessIDs[$0.key] == $0.value
      || confirmedFullscreenWindowIDs.contains($0.key))
      && !explicitlyRemovedWindowIDs.contains($0.key)
  }
}

/// Layer-0 surfaces exactly covering a display, by window: a fullscreen window keeps
/// its display-sized surface while its Space is hidden.
func nativeFullscreenSurfaceProcessIDs(
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot]
) -> [WindowID: pid_t] {
  Dictionary(
    cgWindows.compactMap { record in
      guard record.layer == 0,
        monitors.contains(where: { fullscreenFrameMatches(record.frame, $0.physicalFrame) })
      else { return nil }
      return (WindowID(rawValue: UInt64(record.id)), record.processID)
    }
  ) { first, _ in first }
}

func fullscreenMaskedWindowIDs(
  previousWindowIDs: Set<WindowID>,
  nativeFullscreenWindowIDs: Set<WindowID>,
  explicitlyRemovedWindowIDs: Set<WindowID>,
  desktopIsReturning: Bool = false
) -> Set<WindowID> {
  guard !nativeFullscreenWindowIDs.isEmpty || desktopIsReturning else { return [] }
  return previousWindowIDs.subtracting(explicitlyRemovedWindowIDs)
}

let nativeFullscreenExitGrace: TimeInterval = 0.75

/// A fullscreen window that closes, as when its app quits, leaves at once, but Accessibility lists
/// the desktop's windows only once its Space has slid back: until then they are hidden, not closed.
func desktopReturnDeadline(
  previous: TimeInterval,
  previousFullscreenWindowIDs: Set<WindowID>,
  closedWindowIDs: Set<WindowID>,
  now: TimeInterval
) -> TimeInterval {
  previousFullscreenWindowIDs.isDisjoint(with: closedWindowIDs) ? previous : now + nativeFullscreenExitGrace
}

func stabilizedNativeFullscreenWindowIDs(
  detectedWindowIDs: Set<WindowID>,
  previousExitDeadlines: [WindowID: TimeInterval],
  explicitlyRemovedWindowIDs: Set<WindowID>,
  restoredWindowIDs: Set<WindowID> = [],
  now: TimeInterval,
  exitGrace: TimeInterval = nativeFullscreenExitGrace
) -> (windowIDs: Set<WindowID>, exitDeadlines: [WindowID: TimeInterval]) {
  // A window back on the desktop at its own size has finished exiting: the grace
  // only held its layout, focus ring and placeholder about a second longer.
  var deadlines = previousExitDeadlines.filter {
    $0.value > now && !explicitlyRemovedWindowIDs.contains($0.key)
      && !restoredWindowIDs.contains($0.key)
  }
  // The grace runs from the first snapshot that misses the window: an idle fullscreen
  // Space takes no snapshots, and one taken mid Space switch must not end it at once.
  for (windowID, deadline) in deadlines where deadline == .infinity && !detectedWindowIDs.contains(windowID) {
    deadlines[windowID] = now + exitGrace
  }
  for windowID in detectedWindowIDs {
    deadlines[windowID] = .infinity
  }
  return (Set(deadlines.keys), deadlines)
}

private func fullscreenSurfaceGroupMatches(
  _ surfaces: [CGWindowRecord],
  _ physicalFrame: Rect,
  tolerance: Double = 2
) -> Bool {
  let hasOnscreenSurface = surfaces.contains(where: \.isOnscreen)
  if surfaces.contains(where: {
    fullscreenFrameMatches($0.frame, physicalFrame, tolerance: tolerance)
      && ($0.isOnscreen || !hasOnscreenSurface)
  }) {
    return true
  }

  // Split-surface fullscreen (menu bar visible) only matches onscreen surfaces: apps also own
  // offscreen menu-bar strips that would otherwise combine with an edge-to-edge tiled window.
  // Offscreen split-surface fullscreen on a hidden Space relies on SkyLight Space metadata.
  let onscreenFullWidthSurfaces = surfaces.filter { surface in
    surface.isOnscreen
      && abs(surface.frame.x - physicalFrame.x) <= tolerance
      && abs(surface.frame.width - physicalFrame.width) <= tolerance
      && surface.frame.y >= physicalFrame.y - tolerance
      && surface.frame.y + surface.frame.height
        <= physicalFrame.y + physicalFrame.height + tolerance
  }
  guard
    onscreenFullWidthSurfaces.contains(where: {
      $0.frame.height >= physicalFrame.height * 0.8
    })
  else { return false }

  var coveredThrough = physicalFrame.y
  for surface in onscreenFullWidthSurfaces.sorted(by: { $0.frame.y < $1.frame.y }) {
    guard surface.frame.y <= coveredThrough + tolerance else { break }
    coveredThrough = max(
      coveredThrough,
      surface.frame.y + surface.frame.height
    )
  }
  return coveredThrough >= physicalFrame.y + physicalFrame.height - tolerance
}

func fullscreenFrameMatches(
  _ candidate: Rect,
  _ physicalFrame: Rect,
  tolerance: Double = 2
) -> Bool {
  abs(candidate.x - physicalFrame.x) <= tolerance
    && abs(candidate.y - physicalFrame.y) <= tolerance
    && abs(candidate.width - physicalFrame.width) <= tolerance
    && abs(candidate.height - physicalFrame.height) <= tolerance
}

/// Windows whose own surface is on screen without covering a display.
func restoredNativeFullscreenWindowIDs(
  cgWindows: [CGWindowRecord],
  monitors: [MonitorSnapshot]
) -> Set<WindowID> {
  Set(cgWindows.compactMap { record in
    // A Space switch slides the fullscreen surface sideways at full size: not a restored window.
    guard record.isOnscreen, record.layer == 0,
      !monitors.contains(where: { activeFullscreenSurfaceMatches(record.frame, $0.physicalFrame, anyX: true) })
    else { return nil }
    return WindowID(rawValue: UInt64(record.id))
  })
}

private func activeFullscreenSurfaceMatches(
  _ candidate: Rect,
  _ physicalFrame: Rect,
  tolerance: Double = 2,
  anyX: Bool = false
) -> Bool {
  (anyX || abs(candidate.x - physicalFrame.x) <= tolerance)
    && abs(candidate.width - physicalFrame.width) <= tolerance
    && abs(candidate.y + candidate.height - physicalFrame.y - physicalFrame.height)
      <= tolerance
    && candidate.height >= physicalFrame.height * 0.8
}

func targetWindowFocusIsConfirmed(
  _ focusedAttribute: Bool?,
  applicationFocusedWindowMatches: () -> Bool
) -> Bool {
  if focusedAttribute == true { return true }
  return applicationFocusedWindowMatches()
}

func requiredTopologyWindows(
  applicationWindows: [pid_t: [AXUIElement]],
  managedWindows: [pid_t: [AXUIElement]],
  previouslyManagedWindows: [pid_t: [AXUIElement]],
  minimizedWindows: [pid_t: [AXUIElement]] = [:]
) -> [pid_t: [AXUIElement]] {
  Dictionary(
    uniqueKeysWithValues: applicationWindows.map { processID, windows in
      let candidates =
        (managedWindows[processID] ?? [])
        + (previouslyManagedWindows[processID] ?? [])
        + (minimizedWindows[processID] ?? [])
      let required = windows.filter { window in
        candidates.contains(where: { CFEqual($0, window) })
      }
      return (processID, required)
    }
  )
}

func topologyWindowsRequiringCoverage(
  requested: [AXUIElement],
  previouslyRequired: [AXUIElement],
  observed: [AXUIElement],
  applicationWindows: [AXUIElement]
) -> [AXUIElement] {
  let windows = Set(applicationWindows), observed = Set(observed)
  var required = requested.filter { windows.contains($0) }
  var requiredSet = Set(required)
  for candidate in previouslyRequired
  where windows.contains(candidate) && !observed.contains(candidate) && requiredSet.insert(candidate).inserted {
    required.append(candidate)
  }
  return required
}

func frameWindowsRequiringCoverage(
  requested: [AXUIElement],
  transientGeometry: [AXUIElement],
  applicationWindows: [AXUIElement]
) -> [AXUIElement] {
  let windows = Set(applicationWindows)
  var required = requested.filter { windows.contains($0) }
  var requiredSet = Set(required)
  for candidate in transientGeometry where windows.contains(candidate) && requiredSet.insert(candidate).inserted {
    required.append(candidate)
  }
  return required
}

func windowStackEntries(_ info: [NSDictionary]) -> [WindowStackEntry] {
  info.compactMap { item in
    guard let layer = item.cgWindowLayer, let processID = item.cgWindowOwnerPID,
      let windowID = item.cgWindowNumber, let frame = item.cgWindowRect
    else { return nil }
    return WindowStackEntry(windowID: windowID, processID: processID, layer: layer, frame: frame)
  }
}

func copyOnScreenWindowStackEntries() -> [WindowStackEntry] {
  screenWindows().map {
    WindowStackEntry(windowID: $0.windowID, processID: $0.processID, layer: $0.layer, frame: $0.frame)
  }
}

func copyWindowBorderStacking(
  targetWindowID: WindowID?,
  targetProcessID: pid_t?,
  targetFrame: Rect?,
  monitorFrames: [Rect],
  knownWindowIDs: Set<WindowID>,
  hiddenWindowIDs: Set<WindowID> = [],
  onScreen: [WindowStackEntry]? = nil
) -> WindowBorderStacking {
  let canQueryAboveTarget = targetWindowID != nil && targetProcessID != nil && targetFrame != nil
  // A list already read front to back holds the windows above the target: no second read.
  let above = canQueryAboveTarget
    ? onScreen.flatMap { list in list.firstIndex { $0.windowID == targetWindowID }.map { Array(list[..<$0]) } }
    : nil
  guard let info = above != nil ? [] : cgWindowInfoList(
    options: canQueryAboveTarget
      ? [.optionOnScreenAboveWindow, .excludeDesktopElements]
      : [.optionOnScreenOnly, .excludeDesktopElements],
    relativeTo: canQueryAboveTarget ? CGWindowID(targetWindowID!.rawValue) : kCGNullWindowID
  ) else { return .inactive(for: targetWindowID) }
  let ownProcessID = ProcessInfo.processInfo.processIdentifier
  var entries = above ?? windowStackEntries(info)
  if let targetWindowID, let targetProcessID, let targetFrame {
    entries.append(WindowStackEntry(
      windowID: targetWindowID,
      processID: targetProcessID,
      layer: NSWindow.Level.normal.rawValue,
      frame: targetFrame
    ))
  }
  return windowBorderStacking(
    targetWindowID: targetWindowID,
    ownProcessID: ownProcessID,
    floatingLevel: NSWindow.Level.floating.rawValue,
    entries: entries,
    monitorFrames: monitorFrames,
    knownWindowIDs: knownWindowIDs,
    hiddenWindowIDs: hiddenWindowIDs
  )
}

func bestCGWindow(
  processID: pid_t,
  title: String,
  frame: Rect,
  records: [CGWindowRecord],
  excluding usedWindowIDs: Set<CGWindowID> = [],
  maximumDistance: Double = 80
) -> CGWindowRecord? {
  let candidates = records.filter {
    $0.processID == processID && !usedWindowIDs.contains($0.id)
  }
  guard
    let closest = candidates.min(by: { lhs, rhs in
      let lhsDistance = frameDistance(lhs.frame, frame)
      let rhsDistance = frameDistance(rhs.frame, frame)
      if abs(lhsDistance - rhsDistance) > 0.5 {
        return lhsDistance < rhsDistance
      }
      // An ordered-out native tab shares its visible sibling's frame and often its title.
      if lhs.isOnscreen != rhs.isOnscreen { return lhs.isOnscreen }
      return windowTitleMatchRank(lhs.title, title) < windowTitleMatchRank(rhs.title, title)
    }),
    frameDistance(closest.frame, frame) <= maximumDistance
  else {
    return nil
  }
  return closest
}

func cgWindowDiscoveryNeedsExactID(
  preferredWindowID: WindowID? = nil,
  processID: pid_t,
  title: String,
  frame: Rect,
  records: [CGWindowRecord],
  excluding usedWindowIDs: Set<CGWindowID>,
  maximumDistance: Double = 80
) -> Bool {
  guard let closest = bestCGWindow(
    processID: processID,
    title: title,
    frame: frame,
    records: records,
    excluding: usedWindowIDs,
    maximumDistance: maximumDistance
  ) else { return false }
  if let preferredWindowID, preferredWindowID.rawValue != UInt64(closest.id) {
    return true
  }
  // A hidden tab shares its group's title and frame: a new tab, not yet listed on
  // screen, would otherwise take its identity.
  if preferredWindowID == nil, !closest.isOnscreen { return true }
  let closestDistance = frameDistance(closest.frame, frame)
  let closestTitleRank = windowTitleMatchRank(closest.title, title)
  return records.contains { candidate in
    candidate.id != closest.id
      && candidate.processID == processID
      && !usedWindowIDs.contains(candidate.id)
      && abs(frameDistance(candidate.frame, frame) - closestDistance) <= 0.5
      && candidate.isOnscreen == closest.isOnscreen
      && windowTitleMatchRank(candidate.title, title) == closestTitleRank
  }
}

func closestFocusRecoveryWindowIndex(
  target: (frame: Rect, title: String),
  candidates: [(frame: Rect, title: String)],
  maximumDistance: Double = 80
) -> Int? {
  guard let index = candidates.indices.min(by: {
    let lhsDistance = frameDistance(candidates[$0].frame, target.frame)
    let rhsDistance = frameDistance(candidates[$1].frame, target.frame)
    if abs(lhsDistance - rhsDistance) > 0.5 {
      return lhsDistance < rhsDistance
    }
    return windowTitleMatchRank(candidates[$0].title, target.title)
      < windowTitleMatchRank(candidates[$1].title, target.title)
  }),
    frameDistance(candidates[index].frame, target.frame) <= maximumDistance
  else {
    return nil
  }
  return index
}

private func windowTitleMatchRank(_ cgTitle: String, _ accessibilityTitle: String) -> Int {
  guard !cgTitle.isEmpty, !accessibilityTitle.isEmpty else { return 1 }
  return cgTitle == accessibilityTitle ? 0 : 2
}

enum WindowDisposition: String, Codable, Equatable, Sendable {
  case tiled
  case floating
  case ignored
  case unavailable
}

func floatingOrigin(
  for disposition: WindowDisposition,
  configuredFloating: Bool
) -> FloatingOrigin? {
  guard disposition == .floating else { return nil }
  return configuredFloating ? .configured : .automatic
}

/// The frame of a titled document window outside a native tab group, read with a short
/// timeout; `.some(nil)` for other windows, nil when the app does not answer in time.
func ownWindowFrame(_ element: AXUIElement) -> Rect?? {
  AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [element]) {
    var values: CFArray?
    AXUIElementCopyMultipleAttributeValues(element,
      [kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray,
      [], &values)
    let read = values as? [AnyObject] ?? []
    guard read.count == 4, let subrole = read[0] as? String else { return nil }
    guard subrole == kAXStandardWindowSubrole else { return .some(nil) }
    let tabbed = (read[3] as? [AXUIElement] ?? []).contains { child in
      var role: CFTypeRef?, tabs: CFTypeRef?
      AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
      guard role as? String == kAXTabGroupRole else { return false }
      AXUIElementCopyAttributeValue(child, kAXTabsAttribute as CFString, &tabs)
      return ((tabs as? [AXUIElement])?.count ?? 0) > 1
    }
    return .some(tabbed ? nil : frameFromAXValues(positionValue: read[1], sizeValue: read[2]))
  }
}

func windowCanResize(
  sizeSettableError: AXError,
  isSettable: Bool
) -> Bool {
  switch sizeSettableError {
  case .success:
    isSettable
  case .attributeUnsupported, .noValue:
    false
  default:
    true
  }
}

func resolvedWindowModalState(
  error: AXError,
  observedValue: Bool?,
  cachedValue: Bool?
) -> Bool? {
  switch error {
  case .success:
    observedValue ?? false
  case .attributeUnsupported, .noValue:
    false
  default:
    cachedValue
  }
}

func axMetadataErrorIsTransient(_ error: AXError) -> Bool {
  switch error {
  case .success, .attributeUnsupported, .noValue:
    false
  default:
    true
  }
}

func shouldSelectSpecificWindow(
  activatesApplication: Bool,
  hasUnmanagedAuxiliaryWindows: Bool,
  hasMultipleManagedWindows: Bool,
  focusWritePending: Bool,
  targetWasLastFocused: Bool
) -> Bool {
  (activatesApplication && hasUnmanagedAuxiliaryWindows)
    || (hasMultipleManagedWindows && (focusWritePending || !targetWasLastFocused))
}

func monitor(
  containing frame: Rect,
  monitors: [MonitorSnapshot]
) -> MonitorSnapshot? {
  let centerX = frame.x + frame.width / 2
  let centerY = frame.y + frame.height / 2
  return monitors.first {
    centerX >= $0.frame.x
      && centerX < $0.frame.x + $0.frame.width
      && centerY >= $0.frame.y
      && centerY < $0.frame.y + $0.frame.height
  }
}

func frameDistance(_ lhs: Rect, _ rhs: Rect) -> Double {
  abs(lhs.x - rhs.x)
    + abs(lhs.y - rhs.y)
    + abs(lhs.width - rhs.width)
    + abs(lhs.height - rhs.height)
}

func targetIntersectsAnyMonitor(
  _ frame: Rect,
  monitors: [MonitorSnapshot]
) -> Bool {
  monitors.contains { targetIntersects(frame, monitor: $0.frame) }
}

public func targetIntersects(_ frame: Rect, monitor: Rect) -> Bool {
  frame.x + frame.width > monitor.x
    && frame.x < monitor.x + monitor.width
    && frame.y + frame.height > monitor.y
    && frame.y < monitor.y + monitor.height
}

func approximatelyEqual(_ lhs: Rect, _ rhs: Rect) -> Bool {
  frameDistance(lhs, rhs) < 2
}

/// WindowServer lists windows on every Space, so one missing from it closed.
func missingWindowIDs(_ windowIDs: Set<WindowID>, cgWindows: [CGWindowRecord]?) -> Set<WindowID> {
  guard let cgWindows else { return [] }
  return windowIDs.subtracting(cgWindows.map { WindowID(rawValue: UInt64($0.id)) })
}
