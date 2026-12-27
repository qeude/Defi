import DefiModel
import DefiRuntime
import Foundation

struct ActiveWidthRetry {
  let id: UInt64
  let retry: WidthRetry
  let answer: @NavigationActor (_ accepted: Bool) -> Void
}

/// Asks an app again for a width it once refused. The layout keeps the refused width until
/// the app takes a narrower one, so a refusal moves no window.
@NavigationActor
extension Daemon {
  /// Longer than the gap between two repeats of a held key, so a hold asks once, at its end.
  static let widthRetryDelay: TimeInterval = 0.3
  /// Longer than macOS's default 0.5 s before a held key first repeats.
  /// shortcut: a longer pause set in System Settings asks twice, pass the autorepeat flag if it shows.
  static let heldKeyPause: TimeInterval = 0.6

  /// Asks once the command's own motion has landed. A newer command replaces it.
  func scheduleWidthRetry(_ retry: WidthRetry) {
    cancelWidthRetry()
    scheduledWidthRetry = retry
    widthRetryTask = Task { [weak self] in
      for _ in 0..<10 {
        try? await Task.sleep(for: .seconds(Self.widthRetryDelay))
        guard !Task.isCancelled, let self else { return }
        if runScheduledWidthRetry() { return }
      }
      self?.scheduledWidthRetry = nil
    }
  }

  /// Asks once more when the window has finished opening: an app still loading may refuse a
  /// width it takes a moment later.
  func scheduleOpeningWidthRetry(for windowID: WindowID, after delay: TimeInterval) {
    guard let refused = state.windows[windowID]?.minimumTiledWidth else { return }
    openingWidthWaits += 1
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      self?.openingWidthWaits -= 1
      self?.openingWidthQuestions[windowID] = refused
      self?.askOpeningWidths()
    }
  }

  /// Asks the windows on screen that still wait for their question; every desktop sync tries again,
  /// as one may be on another workspace, or a command may call its question off.
  func askOpeningWidths() {
    openingWidthQuestions = openingWidthQuestions.filter { state.windows[$0.key]?.minimumTiledWidth == $0.value }
    guard openingWidthTask == nil, openingWidthsAreDue else { return }
    openingWidthTask = Task { [weak self] in
      for _ in 0..<10 {
        guard let self, openingWidthsAreDue else { break }
        for windowID in openingWidthQuestions.keys where askOpeningWidth(of: windowID) { break }
        try? await Task.sleep(for: .seconds(Self.widthRetryDelay))
      }
      self?.openingWidthTask = nil
    }
  }

  private var openingWidthsAreDue: Bool {
    !overviewState.isOpen && openingWidthQuestions.keys.contains {
      !platform.isWindowHidden($0) && openingWidthRetry(for: $0, state: state, viewports: viewportsByMonitor) != nil
    }
  }

  /// Returns false when there is nothing to ask, or while the desktop still moves or another question waits.
  func askOpeningWidth(of windowID: WindowID) -> Bool {
    guard scheduledWidthRetry == nil, activeWidthRetry == nil, !overviewState.isOpen,
      let retry = openingWidthRetry(for: windowID, state: state, viewports: viewportsByMonitor), canAskWidth(retry)
    else { return false }
    startWidthRetry(retry)
    return true
  }

  /// Returns false while the desktop still moves.
  func runScheduledWidthRetry() -> Bool {
    guard let retry = scheduledWidthRetry, widthRetryIsCurrent(retry, state: state), !overviewState.isOpen
    else {
      scheduledWidthRetry = nil
      return true
    }
    guard canAskWidth(retry) else { return false }
    startWidthRetry(retry)
    return true
  }

  /// Answers a width command that changed nothing: true when the app is asked, and `answer`
  /// then reports what it said. False means refuse now.
  func retriesRefusedWidth(
    _ retry: WidthRetry, for command: Command, at now: TimeInterval,
    answer: @escaping @NavigationActor (Bool) -> Void
  ) -> Bool {
    let repeats = lastWidthCommand.map { $0.command == command && now - $0.at < Self.heldKeyPause } ?? false
    lastWidthCommand = (command, now)
    if scheduledWidthRetry == nil {
      guard !repeats, activeWidthRetry?.retry != retry else { return false }
      cancelWidthRetry()
      if canAskWidth(retry) {
        startWidthRetry(retry, answer: answer)
        return true
      }
    }
    // Windows may move for longer than `defi` waits, so it does not claim a refusal.
    scheduleWidthRetry(retry)
    answer(true)
    return true
  }

  func cancelWidthRetry() {
    widthRetryTask?.cancel()
    widthRetryTask = nil
    scheduledWidthRetry = nil
    guard let active = activeWidthRetry else { return }
    activeWidthRetry = nil
    active.answer(false)
  }

  private func canAskWidth(_ retry: WidthRetry) -> Bool {
    // A snapshot being read or a search for a window's owner is fine: neither moves a window, and the
    // asked one sits out its layout. So is a size another app refused, once its writes are done.
    let writesDone = !platform.hasPendingFrameWrites && platform.pendingFrameWindowIDs.isEmpty
    return pendingWork.allSatisfy {
      ["width-retry", "desktop-sync", "transient-windows"].contains($0) || $0 == "frame-writes" && writesDone
    }
      && activelyResizedWindowID == nil
      && !platform.isWindowHidden(retry.windowID)
      && state.windows[retry.windowID].map { abs($0.frame.width - retry.refusedWidth) < 1 } == true
  }

  private func startWidthRetry(
    _ retry: WidthRetry, answer: @escaping @NavigationActor (Bool) -> Void = { _ in }
  ) {
    cancelWidthRetry()
    widthRetryCount &+= 1
    let id = widthRetryCount
    activeWidthRetry = ActiveWidthRetry(id: id, retry: retry, answer: answer)
    platform.recordPerformanceTrace("width-retry window=\(retry.windowID.rawValue) width=\(Int(retry.width))")
    platform.askWidth(
      retry.width, refusedWidth: retry.refusedWidth, for: retry.windowID, holdsDisplay: retry.followsCommand
    ) { [weak self] frame in
      self?.finishWidthRetry(retry, id: id, frame: frame)
    }
  }

  private func finishWidthRetry(_ retry: WidthRetry, id: UInt64, frame: Rect?) {
    let active = activeWidthRetry?.id == id ? activeWidthRetry : nil
    if active != nil {
      activeWidthRetry = nil
      openingWidthQuestions[retry.windowID] = nil
    }
    platform.recordPerformanceTrace(
      "width-retry-answer window=\(retry.windowID.rawValue) width=\(frame.map { Int($0.width) } ?? -1) current=\(active != nil)")
    guard !shouldShutdown, !restorationInFlight, desktopSessionActive else {
      active?.answer(false)
      return
    }
    guard let frame, frame.width < retry.refusedWidth - 0.5 else {
      // A question called off says nothing about the app.
      if active != nil, retry.followsCommand { platform.showResizeRefusal(on: retry.windowID) }
      active?.answer(false)
      return
    }
    let accepted = active != nil && !overviewState.isOpen && activelyResizedWindowID == nil
      && acceptWidthRetry(retry, actualWidth: frame.width, state: &state, viewports: viewportsByMonitor)
    if accepted {
      let monitorIDs = state.monitorID(containing: retry.windowID).map { Set([$0]) }
      commandGeneration &+= 1
      state.updateWindowFrame(frame, for: retry.windowID)
      platform.startNextMotion(of: retry.windowID, at: frame)
      if !dispatchManagedLayoutAnimation(monitorIDs: monitorIDs) {
        snapScrollOffsetsToTargets()
        applyCurrentLayout(monitorIDs: monitorIDs, asynchronousPositions: true, updateVisibility: true,
          source: "width-retry")
      }
      persistTopology()
      updateMenuBar()
      scheduleTick()
    } else {
      // Taken, but the user moved on: the window returns to its column's width.
      applyCurrentLayout()
    }
    active?.answer(accepted)
  }
}
