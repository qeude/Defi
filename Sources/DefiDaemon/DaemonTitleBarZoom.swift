import CoreGraphics
import DefiCore
import DefiModel
import DefiRuntime
import Foundation

/// A double-click that may zoom its window. Only macOS knows whether it hit a title bar and what
/// the user set it to do, so the resize that follows is what tells a zoom.
struct TitleBarZoom {
  let windowID: WindowID
  let initialFrame: Rect
  /// The display is drawn still, so that macOS's own resize never shows.
  let holdsDisplay: Bool
  let commandGeneration: UInt64
  let expiresAt: TimeInterval
  /// Set once the app starts resizing the window, which it animates.
  var settlement: MouseGestureSettlement?
  /// Set once the resize turns out to be a video going full screen: it is no dragged width to learn
  /// either, until macOS reports the fullscreen Space.
  var fullscreenEntryDeadline: TimeInterval?
}

/// `resizing` is the window the app is resizing, to a size that is not its own; `started` on the first
/// resize, `finished` once its size came to rest.
typealias TitleBarZoomStep = (resizing: WindowID?, started: Bool, finished: Bool)

/// The tallest standard title bar, one unified with its toolbar.
private let titleBarZoomHeight = 52.0

@NavigationActor
extension Daemon {
  func beginTitleBarZoom(_ windowID: WindowID, at pointer: CGPoint) {
    cancelTitleBarZoom()
    guard !overviewState.isOpen, modDrag == nil, let window = state.windows[windowID], !window.floating,
      !state.nativeFullscreenWindowIDs.contains(windowID),
      // A double-click on an edge extends that edge only.
      CGRect(x: window.frame.x, y: window.frame.y, width: window.frame.width, height: window.frame.height)
        .insetBy(dx: 3, dy: 3).contains(pointer)
    else { return }
    let holdsDisplay = pointer.y - window.frame.y <= titleBarZoomHeight
    if holdsDisplay { platform.holdDisplay(around: windowID) }
    let expiresAt = ProcessInfo.processInfo.systemUptime + 1
    titleBarZoom = TitleBarZoom(windowID: windowID, initialFrame: window.frame, holdsDisplay: holdsDisplay,
      commandGeneration: commandGeneration, expiresAt: expiresAt)
    // An app animating its zoom answers no Accessibility read, so no snapshot sees it start in time.
    Task { @NavigationActor [weak self] in
      while let self, titleBarZoom?.expiresAt == expiresAt {
        applyTitleBarZoom(advanceTitleBarZoom(now: ProcessInfo.processInfo.systemUptime))
        try? await Task.sleep(for: .milliseconds(12))
      }
    }
  }

  /// macOS zooms on release: past this delay the double-click did something else, and the display
  /// must show it.
  func releaseTitleBarZoomHold() {
    guard let zoom = titleBarZoom, zoom.holdsDisplay, zoom.settlement == nil else { return }
    Task { @NavigationActor [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let current = self?.titleBarZoom, current.expiresAt == zoom.expiresAt, current.settlement == nil else { return }
      self?.platform.releaseDisplayHold()
    }
  }

  func cancelTitleBarZoom() {
    guard let zoom = titleBarZoom else { return }
    titleBarZoom = nil
    if zoom.settlement != nil { finishTitleBarZoom(zoom.windowID) } else if zoom.holdsDisplay { platform.releaseDisplayHold() }
  }

  func applyTitleBarZoom(_ step: TitleBarZoomStep) {
    guard let windowID = step.resizing else { return }
    if step.started { maximizeZoomedColumn(windowID) }
    if step.finished { finishTitleBarZoom(windowID) }
  }

  func advanceTitleBarZoom(now: TimeInterval) -> TitleBarZoomStep {
    guard var zoom = titleBarZoom else { return (nil, false, false) }
    guard zoom.settlement != nil || zoom.commandGeneration == commandGeneration, !platform.leftPressPointerDragged, !overviewState.isOpen,
      !state.nativeFullscreenWindowIDs.contains(zoom.windowID), state.windows[zoom.windowID]?.floating == false,
      let actual = platform.windowServerFrame(zoom.windowID)
    else {
      cancelTitleBarZoom()
      return (nil, false, false)
    }
    if let settlement = zoom.settlement {
      let update = advanceMouseGestureSettlement(settlement, actualFrame: actual, now: now)
      zoom.settlement = update.settlement
      titleBarZoom = update.shouldFinish ? nil : zoom
      return (zoom.windowID, false, update.shouldFinish)
    }
    guard now < zoom.fullscreenEntryDeadline ?? zoom.expiresAt else {
      cancelTitleBarZoom()
      return (nil, false, false)
    }
    guard zoom.fullscreenEntryDeadline == nil, mouseFrameWasResized(from: zoom.initialFrame, to: actual),
      !platform.frameMatchesPendingInternalWrite(windowID: zoom.windowID, actual: actual)
    else { return (nil, false, false) }
    guard !isEnteringFullscreen(zoom, frame: actual) else {
      zoom.fullscreenEntryDeadline = now + 1
      titleBarZoom = zoom
      if zoom.holdsDisplay { platform.releaseDisplayHold() }
      return (nil, false, false)
    }
    var settlement = MouseGestureSettlement(generation: mouseGestureGeneration, windowID: zoom.windowID,
      initialFrame: zoom.initialFrame, releasedFrame: actual, now: now, maximumDuration: 1)
    settlement.observedPostReleaseChange = true
    settlement.stableSince = now
    zoom.settlement = settlement
    titleBarZoom = zoom
    return (zoom.windowID, true, false)
  }

  /// A video sent to full screen resizes its window about half a second before macOS shows the fullscreen
  /// Space: over the display, or out of sight behind the app's own transition. A zoom can also fill the
  /// display, with the menu bar and the Dock hidden, but only from a title bar.
  private func isEnteringFullscreen(_ zoom: TitleBarZoom, frame: Rect) -> Bool {
    !platform.isWindowOnScreen(zoom.windowID)
      || !zoom.holdsDisplay && latestMonitors.contains { $0.hasFullscreenVideoFrame(frame) }
  }

  /// On the first resize, not the last: the overlay then covers macOS's own animation.
  func maximizeZoomedColumn(_ windowID: WindowID) {
    if activeMonitorID.flatMap({ state.selectedWindowID(on: $0) }) == windowID {
      proxyDroppedWindowID = windowID
      platform.distrustObservedFrame(of: windowID)
      _ = handle("maximize-column")
      proxyDroppedWindowID = nil
    }
    // Without a layout to take the hold over (a pinned column, another selection), nothing else lifts it.
    platform.releaseDisplayHold()
  }

  /// The app may have applied its own size after Defi's: the next sync writes the layout's back.
  func finishTitleBarZoom(_ windowID: WindowID) {
    platform.requestFrameRefresh(for: windowID)
    needsDesktopSync = true
    scheduleTick()
  }
}
