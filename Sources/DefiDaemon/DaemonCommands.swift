import AppKit
import DefiConfig
import DefiCore
import DefiIPC
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import OSLog
import DefiUI

/// How many commands each queue accepts before it drops input, and how many hot keys one
/// tick runs so a held shortcut cannot starve the run loop.
enum CommandQueueLimit {
  static let acceptsPerEventLoop = 16
  static let pendingHotKeys = 64
  static let hotKeysPerTick = 8
  static let deferredAfterFrameRead = 64
}

/// Lets an IPC client wait for a deferred command without occupying navigation.
final class DeferredCommandReply: @unchecked Sendable {
  private let lock = NSLock()
  private let ready = DispatchSemaphore(value: 0)
  private var deferred = false
  private var executing = false
  private var response: CommandResponse?

  var wasDeferred: Bool { lock.withLock { deferred } }
  func deferResponse() { lock.withLock { deferred = true } }

  @NavigationActor func perform(_ command: () -> CommandResponse) {
    let canRun = lock.withLock {
      guard response == nil, !executing else { return false }
      executing = true
      return true
    }
    guard canRun else { return }
    let result = command()
    lock.withLock {
      response = result
      executing = false
    }
    ready.signal()
  }

  func fail(_ message: String, code: String = "failed") {
    let failed = lock.withLock {
      guard response == nil, !executing else { return false }
      response = .failure(message, code: code)
      return true
    }
    if failed { ready.signal() }
  }

  /// Answers before the client's socket read gives up, so a deferred command reports its
  /// own timeout instead of the socket's.
  func wait(timeout: DispatchTime = .now() + ipcResponseTimeoutSeconds - 0.5) -> CommandResponse {
    if ready.wait(timeout: timeout) == .timedOut {
      fail("Defi did not answer in time; the command was not applied", code: "timeout")
      if lock.withLock({ executing }) { ready.wait() }
    }
    return lock.withLock { response ?? .failure("window geometry response unavailable") }
  }
}

private func ipcEventHandler(
  server: UnixSocketServer, clientQueue: DispatchQueue, daemon: Daemon,
  readResponseCache: DaemonReadResponseCache, eventStreamHub: EventStreamHub
) -> @Sendable () -> Void {
  { [weak daemon] in
    do {
      for _ in 0..<CommandQueueLimit.acceptsPerEventLoop {
        let handled = try server.poll(
          on: clientQueue,
          handler: { request in
            if !verbIsAllowedOverIPC(request.command) {
              return .failure("spawn-sh runs only from a shortcut in config.toml")
            }
            let cacheKey = verbCacheKey(request.command)
            if let cacheKey,
              let cached = readResponseCache.response(for: cacheKey, now: ProcessInfo.processInfo.systemUptime)
            {
              return cached
            }
            let receivedAt = ProcessInfo.processInfo.systemUptime
            let deferred = DeferredCommandReply()
            switch try? parseVerb(request.command) {
            case .layout, .daemon(.onWindow), .daemon(.placeWindow): WindowCaptureCache.awaitPicturesForCommand()
            default: break
            }
            let response = NavigationActor.shared.queue.sync {
              NavigationActor.assumeIsolated {
                guard let daemon else { return CommandResponse.failure("daemon unavailable") }
                let response = daemon.handle(
                  request.command, monitorIndex: request.monitorIndex,
                  receivedAt: receivedAt, deferredResponse: deferred
                )
                if let cacheKey, response.ok {
                  readResponseCache.store(
                    message: response.message, for: cacheKey, now: ProcessInfo.processInfo.systemUptime
                  )
                }
                return response
              }
            }
            return deferred.wasDeferred
              ? deferred.wait(timeout: .now() + replyTimeoutSeconds(for: request.command) - 0.5) : response
          },
          completion: { [weak daemon] request in
            guard case .daemon(.stop) = (try? parseVerb(request.command)) else { return }
            NavigationActor.enqueue {
              guard let daemon, daemon.shouldShutdown else { return }
              daemon.shutdown()
            }
          },
          subscriber: { [weak daemon] descriptor in
            eventStreamHub.subscribe(descriptor)
            NavigationActor.enqueue { daemon?.publishEventStream() }
          }
        )
        if !handled { break }
      }
    } catch {
      let message = "IPC error: \(error)"
      NavigationActor.enqueue { [weak daemon] in daemon?.log(message) }
    }
  }
}

func workspaceTargetID(
  for command: Command,
  on monitorID: MonitorID?,
  state: RuntimeState
) -> WorkspaceID? {
  guard
    let monitorIndex = monitorID.flatMap({ id in
      state.monitors.firstIndex(where: { $0.id == id })
    }) ?? state.monitors.indices.first
  else { return nil }
  switch command {
  case .switchWorkspace(let id), .moveWindowToWorkspace(let id):
    return id
  case .focusWorkspace(let target),
    .moveColumnToWorkspace(let target, follow: true),
    .moveWindowToWorkspaceTarget(let target, follow: true):
    return state.resolveWorkspaceTarget(target, on: monitorIndex).map {
      state.monitors[$0.monitorIndex].workspaces[$0.workspaceIndex].id
    }
  case .moveWorkspaceToMonitor:
    return state.monitors[monitorIndex].activeWorkspace
  case .focusWindowPrevious:
    return state.previousFocusedWindowTarget.flatMap { state.location(containing: $0)?.workspaceID }
  case .focusWindowID(let windowID):
    return state.windowLocationMap()[windowID]?.workspaceID
  default:
    return nil
  }
}

/// Strip navigation only selects a native fullscreen window; a request naming the window also enters its Space.
func nativeFullscreenActivationTarget(
  for command: Command, selectedWindowID: WindowID?, state: RuntimeState,
  placeholderWindowID: WindowID? = nil
) -> WindowID? {
  if command == .activateWindow, let placeholderWindowID {
    guard state.nativeFullscreenWindowIDs.contains(placeholderWindowID),
      let location = state.location(containing: placeholderWindowID),
      state.monitors.first(where: { $0.id == location.monitorID })?.activeWorkspace == location.workspaceID
    else { return nil }
    return placeholderWindowID
  }
  return switch command {
  case .focusWindowID(let windowID): windowID
  case .focusWindowPrevious: state.previousFocusedWindowTarget
  case .activateWindow: selectedWindowID
  default: nil
  }
}

/// From a fullscreen Space, `activate-window` goes back to the placeholder of the window shown
/// there. An app's fullscreen windows all read as shown, so the selection wins.
func nativeFullscreenReturnTarget(
  on monitorID: MonitorID, shownWindowIDs: Set<WindowID>, state: RuntimeState
) -> WindowID? {
  guard let monitor = state.monitors.first(where: { $0.id == monitorID }) else { return nil }
  let candidates = shownWindowIDs.intersection(state.nativeFullscreenWindowIDs).filter {
    state.location(containing: $0).map {
      $0.monitorID == monitorID && $0.workspaceID == monitor.activeWorkspace
    } == true
  }
  if let selected = state.selectedWindowID(on: monitorID), candidates.contains(selected) { return selected }
  return candidates.min { $0.rawValue < $1.rawValue }
}

/// Focusing a window leaves a fullscreen Space; after a switch to a workspace with none to focus,
/// the display showing one must leave it by itself.
func leavesNativeFullscreenSpace(
  on monitorID: MonitorID, focusesWindow: Bool, shownWindowIDs: Set<WindowID>, state: RuntimeState
) -> Bool {
  !focusesWindow && shownWindowIDs.contains { state.monitorID(containing: $0) == monitorID }
}

/// Focusing a given window switches workspaces only when the window's workspace is inactive;
/// otherwise it scrolls like any focus command.
func commandActivatesWorkspace(_ command: Command, state: RuntimeState) -> Bool {
  let target: WindowID?
  switch command {
  case .focusWindowPrevious: target = state.previousFocusedWindowTarget
  case .focusWindowID(let windowID): target = windowID
  default: return command.activatesWorkspace
  }
  guard let location = target.flatMap({ state.location(containing: $0) }) else { return false }
  return state.monitors.contains { $0.id == location.monitorID && $0.activeWorkspace != location.workspaceID }
}

func workspaceTransitionIntent(
  targetWorkspaceID: WorkspaceID?,
  state: RuntimeState
) -> WorkspaceTransitionIntent? {
  guard let targetWorkspaceID,
    let target = state.workspaceLocation(for: targetWorkspaceID),
    let sourceIndex = state.monitors[target.monitorIndex].workspaces.firstIndex(where: {
      $0.id == state.monitors[target.monitorIndex].activeWorkspace
    }),
    sourceIndex != target.workspaceIndex
  else { return nil }
  return WorkspaceTransitionIntent(
    monitorID: state.monitors[target.monitorIndex].id,
    outgoingWorkspaceID: state.monitors[target.monitorIndex].activeWorkspace,
    incomingWorkspaceID: targetWorkspaceID,
    direction: target.workspaceIndex > sourceIndex ? 1 : -1
  )
}

func commandDiagnosticMetadata(
  command: String, generation: UInt64, inputTimestamp: TimeInterval,
  monitorID: MonitorID?, selectedWindowID: WindowID?, state: RuntimeState,
  commandStartedAt: TimeInterval? = nil
) -> CommandDiagnosticMetadata {
  let monitor = monitorID.flatMap { id in state.monitors.first(where: { $0.id == id }) }
  let window = selectedWindowID.flatMap { state.windows[$0] }
  return CommandDiagnosticMetadata(
    timestamp: Date(), inputTimestamp: inputTimestamp, command: command, generation: generation,
    monitorID: monitorID, workspaceID: monitor?.activeWorkspace, windowID: selectedWindowID,
    applicationID: window?.appID, processID: window?.processID,
    queueWaitMS: commandStartedAt.map { max($0 - inputTimestamp, 0) * 1_000 }
  )
}

@NavigationActor
extension Daemon {
  func installIPCSource() {
    let clientQueue = DispatchQueue(label: "com.qeude.defi.ipc.clients", qos: .userInitiated, attributes: .concurrent)
    let source = DispatchSource.makeReadSource(
      fileDescriptor: server.listeningFileDescriptor,
      queue: DispatchQueue(label: "com.qeude.defi.ipc.accept", qos: .userInitiated)
    )
    source.setEventHandler(handler: ipcEventHandler(
      server: server, clientQueue: clientQueue, daemon: self,
      readResponseCache: readResponseCache, eventStreamHub: eventStreamHub
    ))
    source.resume()
    ipcSource = source
  }

  func scheduleTick() {
    guard !tickScheduled else { return }
    tickScheduled = true
    NavigationActor.enqueue { [weak self] in
      guard let self else { return }
      self.tickScheduled = false
      self.tick()
    }
  }

  func enqueueHotKey(_ invocation: HotKeyInvocation) {
    guard desktopSessionActive, !shouldShutdown, !restorationInFlight else { return }
    guard pendingHotKeyCommands.count < CommandQueueLimit.pendingHotKeys else { return }
    if (try? parseCommand(invocation.command)) != .toggleCheatsheet {
      handleCheatsheetInput(.dismiss)
    }
    pendingHotKeyCommands.append(invocation)
    processPendingHotKeys()
  }

  func processPendingHotKeys() {
    guard !processingHotKeyCommands, !shouldShutdown, !restorationInFlight else { return }
    processingHotKeyCommands = true
    defer { processingHotKeyCommands = false }
    for _ in 0..<min(pendingHotKeyCommands.count, CommandQueueLimit.hotKeysPerTick) {
      let invocation = pendingHotKeyCommands.removeFirst()
      platform.recordPerformanceTrace(
        "hotkey command=\(invocation.command) sourcePID=\(invocation.sourceProcessID.map(String.init) ?? "unknown")"
      )
      _ = handle(
        invocation.command,
        inputTimestamp: invocation.timestamp
      )
      processedHotKeyCount += 1
    }
    if !pendingHotKeyCommands.isEmpty { scheduleTick() }
  }

  @discardableResult
  func handle(
    _ rawCommand: String,
    monitorIndex: Int? = nil,
    inputTimestamp: TimeInterval? = nil,
    receivedAt: TimeInterval? = nil,
    floatingFramesRefreshed: Bool = false,
    deferredResponse: DeferredCommandReply? = nil,
    placeholderWindowID: WindowID? = nil,
    fromGesture: Bool = false
  ) -> CommandResponse {
    let parsedVerb = Result { try parseVerb(rawCommand) }
    if case .success(.daemon(let daemonVerb)) = parsedVerb,
      let response = handleDaemonVerb(
        daemonVerb, monitorIndex: monitorIndex, deferredResponse: deferredResponse)
    {
      return response
    }
    guard !shouldShutdown, !restorationInFlight else { return .failure("window restoration in progress") }
    if commandFrameReadTask != nil {
      if case .failure(let error) = parsedVerb { return .failure(String(describing: error)) }
      if let monitorIndex, monitorID(atAppKitIndex: monitorIndex) == nil {
        return .failure("unknown monitor index: \(monitorIndex)")
      }
      guard commandsAfterFrameRead.count < CommandQueueLimit.deferredAfterFrameRead else {
        return .failure("command queue full")
      }
      deferredResponse?.deferResponse()
      if let deferredResponse { deferredFrameReplies.append(deferredResponse) }
      commandsAfterFrameRead.append { [weak self] in
        let command = {
          self?.handle(rawCommand, monitorIndex: monitorIndex,
            inputTimestamp: inputTimestamp ?? receivedAt,
            receivedAt: receivedAt, floatingFramesRefreshed: true,
            placeholderWindowID: placeholderWindowID, fromGesture: fromGesture)
            ?? .failure("daemon unavailable")
        }
        if let deferredResponse { deferredResponse.perform(command) }
        else { _ = command() }
      }
      return .success("queued for current window geometry")
    }
    let parsedCommand: Command
    switch parsedVerb {
    case .success(.layout(let command)):
      parsedCommand = command
    case .failure(let error):
      return .failure(String(describing: error))
    case .success(.daemon):
      return .failure("command unavailable")
    }
    do {
      let commandStartedAt = ProcessInfo.processInfo.systemUptime
      platform.nativeFullscreenActivationWindowID = nil
      if parsedCommand == .toggleCheatsheet {
        guard desktopSessionActive, !state.monitors.isEmpty else {
          return .failure("cheatsheet unavailable before monitor discovery or during an inactive session")
        }
        let targetMonitorID = monitorIndex.flatMap { monitorID(atAppKitIndex: $0) }
        if let monitorIndex, targetMonitorID == nil {
          return .failure("unknown monitor index: \(monitorIndex)")
        }
        handleCheatsheetInput(.toggle, monitorID: targetMonitorID)
        return .success()
      }
      handleCheatsheetInput(.dismiss)
      if case .recentWindows(let action) = parsedCommand {
        return handleRecentWindows(action, inputTimestamp: inputTimestamp, receivedAt: receivedAt)
      }
      closeRecentWindows()
      if parsedCommand == .toggleOverview {
        return toggleOverview()
      }
      if parsedCommand == .openSettings {
        DispatchQueue.main.async { openDefiSettings() }
        return .success()
      }
      if case .spawnShell(let script) = parsedCommand {
        return spawnShell(script)
      }
      if case .closeWindow(let windowID) = parsedCommand,
        windowID != nil || monitorIndex != nil || !overviewState.isOpen
      {
        let monitorID = monitorIndex.map { self.monitorID(atAppKitIndex: $0) } ?? activeMonitorID
        return closeWindow(windowID ?? monitorID.flatMap { state.selectedWindowID(on: $0) })
      }
      if overviewState.isOpen, parsedCommand == .activateWindow || parsedCommand == .activateFloating {
        return .failure("the overview is open; choose a window there instead")
      }
      if overviewState.isOpen, parsedCommand == .toggleScratchpad || parsedCommand == .toggleScratchpadWindow {
        return .failure("the overview is open; close it to use the scratchpad")
      }
      if overviewState.isOpen, parsedCommand.editsSelectedLayout || parsedCommand == .closeWindow(nil),
        monitorIndex == nil
      {
        if platform.simulatedBackend != nil {
          guard let monitorID = activeMonitorID,
            let windowID = state.selectedWindowID(on: monitorID),
            let location = state.location(containing: windowID),
            let window = state.windows[windowID]
          else {
            return .failure("overview selection cannot apply this layout command")
          }
          return editLayoutFromOverview(parsedCommand, intent: OverviewWindowIntent(
            windowID: windowID, expectedAppID: window.appID,
            sourceMonitorID: location.monitorID, sourceWorkspaceID: location.workspaceID))
        }
        let originatingSession = overviewToggleState.snapshot().sessionGeneration
        deferredResponse?.deferResponse()
        DispatchQueue.main.async { [weak self] in
          guard let self else { deferredResponse?.fail("daemon unavailable"); return }
          if let controller = overviewController,
            overviewToggleState.isCurrentSession(originatingSession),
            controller.sessionGeneration == originatingSession
          {
            guard let target = controller.layoutCommandTarget(parsedCommand) else {
              deferredResponse?.fail("overview selection cannot apply this layout command")
              return
            }
            let generation = controller.sessionGeneration
            NavigationActor.enqueue { [weak self] in
              let operation = {
                guard let self else { return CommandResponse.failure("daemon unavailable") }
                guard self.overviewToggleState.isCurrentSession(generation) else {
                  return CommandResponse.failure("overview session changed; command was not applied")
                }
                return self.editLayoutFromOverview(parsedCommand, intent: OverviewWindowIntent(
                  windowID: target.windowID, expectedAppID: target.appID,
                  sourceMonitorID: target.monitorID, sourceWorkspaceID: target.workspaceID))
              }
              if let deferredResponse { deferredResponse.perform(operation) }
              else { _ = operation() }
            }
          } else {
            deferredResponse?.fail("overview session changed; command was not applied")
          }
        }
        return .success("queued for overview selection")
      }
      let commandMonitorID: MonitorID?
      if let monitorIndex {
        guard let monitorID = monitorID(atAppKitIndex: monitorIndex) else {
          return .failure("unknown monitor index: \(monitorIndex)")
        }
        commandMonitorID = monitorID
      } else {
        commandMonitorID = activeMonitorID ?? state.monitors.first?.id
      }
      if let commandMonitorID,
        state.selectedWindowID(on: commandMonitorID).map({ state.windows[$0]?.floating == true }) != false
      {
        adoptFloatingTargets(
          floatingWindowIDsForWorkspaceMutation(monitors: state.monitors, monitorID: commandMonitorID))
      }
      let command = resolvedCommand(
        parsedCommand, on: commandMonitorID, state: state, monitorFrames: routingMonitorFrames)
      if !floatingFramesRefreshed, platform.hasPendingMouseResizeGesture,
        commandActivatesWorkspace(command, state: state) || command.movesWindowBetweenWorkspaces
          || command.movesWindowsAcrossMonitors,
        commandMonitorID != nil
      {
        let windowIDs = commandMonitorID.map {
          floatingWindowIDsForWorkspaceMutation(monitors: state.monitors, monitorID: $0)
        } ?? []
        if !windowIDs.isEmpty {
          deferredResponse?.deferResponse()
          if let deferredResponse { deferredFrameReplies.append(deferredResponse) }
          commandFrameReadTask = Task { [weak self] in
            guard let self else { return }
            let frames = await platform.userAdjustedFrames(for: windowIDs)
            guard !Task.isCancelled else { return }
            commandFrameReadTask = nil
            guard !shouldShutdown, !restorationInFlight else {
              cancelPendingCommandFrameRead()
              return
            }
            for (windowID, frame) in frames where state.windows[windowID]?.floating == true {
              floatingWindowFrames[windowID] = frame
              platform.acceptObservedFrame(frame, for: windowID)
            }
            let queued = commandsAfterFrameRead
            commandsAfterFrameRead.removeAll(keepingCapacity: true)
            deferredFrameReplies.removeAll(keepingCapacity: true)
            let command = {
              self.handle(rawCommand, monitorIndex: monitorIndex,
                inputTimestamp: inputTimestamp ?? receivedAt,
                receivedAt: receivedAt, floatingFramesRefreshed: true, fromGesture: fromGesture)
            }
            if let deferredResponse { deferredResponse.perform(command) }
            else { _ = command() }
            for command in queued { command() }
          }
          return .success("queued for current window geometry")
        }
      }
      let commandInputTimestamp = inputTimestamp ?? receivedAt ?? commandStartedAt
      platform.userInputTracker.recordCapturedCommand(at: commandInputTimestamp)
      if command == .activateWindow, placeholderWindowID == nil, let commandMonitorID,
        let windowID = nativeFullscreenReturnTarget(
          on: commandMonitorID,
          shownWindowIDs: platform.activeNativeFullscreenWindowIDs
            .subtracting(platform.returnedNativeFullscreenWindowIDs),
          state: state)
      {
        if state.selectedWindowID(on: commandMonitorID) != windowID { focusClickedWindow(windowID) }
        platform.returnToNativeFullscreenPlaceholder(windowID)
        return .success()
      }
      platform.nativeFullscreenActivationWindowID = nativeFullscreenActivationTarget(
        for: command, selectedWindowID: commandMonitorID.flatMap { state.selectedWindowID(on: $0) },
        state: state, placeholderWindowID: placeholderWindowID)
      if command == .activateWindow {
        if let windowID = platform.nativeFullscreenActivationWindowID {
          _ = platform.focus(windowID, unlessUserInputAfter: commandInputTimestamp)
        }
        return .success()
      }
      let routingMonitorFrames = self.routingMonitorFrames
      let commandViewports = viewportsByMonitor
      // Only `defi` commands carry receivedAt; a replayed one also has an input timestamp.
      let cursorWarpInputTimestamp = keyboardCursorWarpTimestamp(
        mouseFollowsFocus: config.input.mouseFollowsFocus,
        capturedInputTimestamp: receivedAt == nil && !fromGesture ? inputTimestamp : nil
      )
      if case .focusMonitor(let direction) = command {
        guard let sourceMonitorID = commandMonitorID,
          let targetMonitorID = spatialMonitor(from: sourceMonitorID, toward: direction, frames: routingMonitorFrames)
        else { return .success() }
        commandGeneration &+= 1
        latestCommandInputTimestamp = max(latestCommandInputTimestamp, commandInputTimestamp)
        suppressNativeFocusUntil = commandStartedAt + 0.25
        invalidatePointerFocusIntent(recoveringTo: state.selectedWindowID(on: targetMonitorID))
        focus.queueCommand(nil)
        invalidateSubmittedCommandFocus()
        invalidateSubmittedWorkspaceFocus()
        focus.queueWorkspace(nil)
        preemptMouseGesture()
        activeMonitorID = targetMonitorID
        // After the switch: a glide started before it would light the border it leaves.
        returnScrollPan()
        let generation = commandGeneration
        // The warp takes the pointer out of the last hovered window; going back there must focus it.
        if cursorWarpInputTimestamp != nil { rearmPointerFocusTransition() }
        if let windowID = state.selectedWindowID(on: targetMonitorID) {
          _ = platform.focus(
            windowID, unlessUserInputAfter: commandInputTimestamp,
            cursorWarpUnlessPointerMovedAfter: cursorWarpInputTimestamp,
            cursorWarpIsCurrent: { [weak self] in self?.commandGeneration == generation })
        } else if let cursorWarpInputTimestamp, let viewport = commandViewports[targetMonitorID] {
          platform.warpCursor(toEmptyDisplay: viewport, unlessUserInputAfter: cursorWarpInputTimestamp)
        }
        updateMenuBar()
        return .success()
      }
      let intendedWorkspaceID = workspaceTargetID(for: command, on: commandMonitorID, state: state)
      let verticalTransitionIntent = workspaceTransitionIntent(targetWorkspaceID: intendedWorkspaceID, state: state)
      let validationState = try changedState(
        after: command, on: commandMonitorID, from: state,
        monitorFrames: routingMonitorFrames, viewports: commandViewports, displays: physicalMonitorFrames
      )
      let workspaceFocusMonitorID = intendedWorkspaceID.flatMap { id in
        state.workspaceLocation(for: id).map { state.monitors[$0.monitorIndex].id }
      }
      if commandValidationIsNoOp(
        hasValidationState: validationState != nil,
        command: command,
        workspaceFocusMonitorID: workspaceFocusMonitorID,
        activeMonitorID: activeMonitorID,
        selectedWindowIsNativelyFocused: workspaceFocusMonitorID
          .flatMap { state.selectedWindowID(on: $0) }
          .map { platform.isWindowNativelyFocused($0) }
      ) {
        preserveFocusIntentAfterNoOp(at: commandInputTimestamp)
        let refusal = resizeRefusal(command, on: commandMonitorID, state: state, viewports: commandViewports)
        if refusal != nil,
          let retry = widthRetry(
            after: command, on: commandMonitorID, from: state, to: state, viewports: commandViewports),
          retriesRefusedWidth(retry, for: command, at: commandStartedAt, answer: { accepted in
            deferredResponse?.perform { .success(accepted ? "ok" : refusal?.rawValue ?? "ok") }
          })
        {
          deferredResponse?.deferResponse()
          return .success("queued for the app's answer")
        }
        if refusal != nil, let windowID = commandMonitorID.flatMap({ state.selectedWindowID(on: $0) }) {
          platform.showResizeRefusal(on: windowID)
        }
        lastCommandDurationMS = (ProcessInfo.processInfo.systemUptime - commandStartedAt) * 1_000
        diagnostics.recordNoOp(
          commandDiagnosticMetadata(
            command: rawCommand, generation: commandGeneration, inputTimestamp: commandInputTimestamp,
            monitorID: commandMonitorID, selectedWindowID: commandMonitorID.flatMap { state.selectedWindowID(on: $0) },
            state: state, commandStartedAt: commandStartedAt
          ),
          durationMS: lastCommandDurationMS, refusal: refusal?.rawValue
        )
        platform.recordPerformanceTrace(
          "command-no-op command=\(rawCommand) ms=\(String(format: "%.2f", lastCommandDurationMS))"
        )
        updateOverviewIfOpen()
        return .success(refusal?.rawValue ?? "ok")
      }
      let previouslySelectedWindowID = commandMonitorID.flatMap { state.selectedWindowID(on: $0) }
      let releasedPanMonitorID = releaseScrollPan()
      commandGeneration &+= 1
      let currentCommandGeneration = commandGeneration
      let validationMS = (ProcessInfo.processInfo.systemUptime - commandStartedAt) * 1_000
      platform.recordPerformanceTrace(
        "command-start cg=\(currentCommandGeneration) command=\(rawCommand) source=\(receivedAt != nil ? "ipc" : inputTimestamp != nil ? "hotkey" : "internal") validationMs=\(String(format: "%.2f", validationMS))"
      )
      focus.discardDisplacedFocus()
      if isSpeculativeRibbonNavigation(command) { platform.supersedeFocusRecovery() }
      invalidatePointerFocusIntent(recoveringTo: previouslySelectedWindowID)
      let focusInputTimestamp = commandFocusInputTimestamp(
        capturedInputTimestamp: inputTimestamp, commandHandledAt: commandStartedAt
      )
      let commandPerformance = CommandPerformanceContext(
        generation: currentCommandGeneration, inputTimestamp: focusInputTimestamp
      )
      platform.beginCommandPerformance(commandPerformance)
      latestCommandInputTimestamp = resolvedLatestCommandInputTimestamp(
        previousTimestamp: latestCommandInputTimestamp, capturedInputTimestamp: inputTimestamp,
        commandHandledAt: commandStartedAt
      )
      pendingWindowRemovalFocusGuard = nil
      let switchesWorkspace = commandActivatesWorkspace(command, state: state)
      let mutatesWorkspaceWindows = command.movesWindowBetweenWorkspaces
      let movesAcrossMonitors = command.movesWindowsAcrossMonitors
      // A floating window the command moved in place; one that changed display moves with the display rules.
      let steppedFloatingWindowIDs = Set(state.windows.compactMap { id, window in
        validationState?.windows[id].flatMap { next in
          window.floating && next.floating && next.frame != window.frame ? id : nil
        }
      })
      let animatesManagedLayout = command.animatesManagedLayout || !steppedFloatingWindowIDs.isEmpty
      let speculativeRibbonNavigation = isSpeculativeRibbonNavigation(command)
      if switchesWorkspace || mutatesWorkspaceWindows || movesAcrossMonitors
        || animatesManagedLayout || speculativeRibbonNavigation
      {
        rearmPointerFocusTransition()
        preemptMouseGesture()
      }
      let animatedManagedLayout = animatesManagedLayout && animationsEnabled
      let previousWorkspaceID = commandMonitorID.flatMap { monitorID in
        let activationMonitorID = intendedWorkspaceID.flatMap {
          state.workspaceLocation(for: $0).map { state.monitors[$0.monitorIndex].id }
        } ?? monitorID
        return state.monitors.first(where: { $0.id == activationMonitorID })?.activeWorkspace
      }
      let preCommandWindowMonitorIDs = state.windowLocationMap()
      let preCommandScratchpadWindowIDs = Set(state.scratchpadWindowIDs)
      let preCommandFloatingWindowIDs = Set(state.windows.filter(\.value.floating).keys)
      if switchesWorkspace {
        suppressNativeFocusUntil = commandStartedAt + 0.25
        focus.queueCommand(nil)
        invalidateSubmittedCommandFocus()
        invalidateSubmittedWorkspaceFocus()
        focus.queueWorkspace(nil)
      }
      let previousWindowMonitorIDs = movesAcrossMonitors ? preCommandWindowMonitorIDs.mapValues(\.monitorID) : [:]
      cancelWidthRetry()
      let retry = validationState.flatMap {
        widthRetry(after: command, on: commandMonitorID, from: state, to: $0, viewports: commandViewports)
      }
      if let validationState { state = validationState }
      if let retry {
        lastWidthCommand = (command, commandStartedAt)
        scheduleWidthRetry(retry)
      }
      let toggledToTiledWindowIDs = preCommandFloatingWindowIDs.subtracting(
        Set(state.windows.filter(\.value.floating).keys))
      for windowID in toggledToTiledWindowIDs {
        if let frame = floatingWindowFrames[windowID] ?? state.windows[windowID]?.frame {
          state.lastFloatingFrames[windowID] = frame
        }
      }
      let nextWindowMonitorIDsMap = state.windowLocationMap()
      if mutatesWorkspaceWindows, !switchesWorkspace {
        proxySentWindows = sentWindowTravel(from: preCommandWindowMonitorIDs, monitors: state.monitors,
          heights: physicalMonitorFrames.mapValues(\.height))
      }
      let resultMonitorID =
        intendedWorkspaceID.flatMap {
          state.workspaceLocation(for: $0).map { state.monitors[$0.monitorIndex].id }
        }
        ?? (movesAcrossMonitors && command.followsWindowMove
          ? previouslySelectedWindowID.flatMap { nextWindowMonitorIDsMap[$0]?.monitorID } ?? commandMonitorID
          : commandMonitorID)
      let nextWindowMonitorIDs = movesAcrossMonitors ? nextWindowMonitorIDsMap.mapValues(\.monitorID) : [:]
      let movedBetweenMonitors = previousWindowMonitorIDs.contains { nextWindowMonitorIDs[$0.key] != $0.value }
      let focusBearingMonitorMove = movedBetweenMonitors && command.followsWindowMove
      let movedFloatingWindowIDs = floatingWindowIDsMovedBetweenMonitors(
        previousWindowMonitorIDs: previousWindowMonitorIDs,
        nextWindowMonitorIDs: nextWindowMonitorIDs,
        windows: state.windows
      )
      if movesAcrossMonitors {
        rebaseFloatingWindowFrames(
          previousViewports: commandViewports, nextViewports: commandViewports,
          previousMonitorIDs: previousWindowMonitorIDs, windowIDs: movedFloatingWindowIDs
        )
        for (windowID, window) in state.windows where window.floating {
          guard let nextMonitorID = nextWindowMonitorIDsMap[windowID]?.monitorID,
            previousWindowMonitorIDs[windowID] != nextMonitorID
          else { continue }
          if let frame = floatingWindowFrames[windowID] {
            state.updateWindowFrame(frame, for: windowID)
          } else {
            floatingWindowFrames[windowID] = window.frame
          }
        }
      }
      let joinedScratchpadWindowIDs = Set(state.scratchpadWindowIDs).subtracting(preCommandScratchpadWindowIDs)
        .subtracting(preCommandFloatingWindowIDs)
      for windowID in joinedScratchpadWindowIDs {
        floatingWindowFrames[windowID] = nextWindowMonitorIDsMap[windowID]
          .flatMap { commandViewports[$0.monitorID] }
          .map { scratchpadFloatingFrame(in: $0, cascade: state.scratchpadWindowIDs.count - 1) }
          ?? state.windows[windowID]?.frame
      }
      let newlyFloatingWindowIDs = Set(state.windows.filter(\.value.floating).keys)
        .subtracting(preCommandFloatingWindowIDs)
        .subtracting(joinedScratchpadWindowIDs)
      for windowID in newlyFloatingWindowIDs {
        guard let currentFrame = state.windows[windowID]?.frame else { continue }
        let viewport = nextWindowMonitorIDsMap[windowID].flatMap {
          commandViewports[$0.monitorID]
        }
        let frame = viewport.map { constrainedFloatingFrame(currentFrame, to: $0) } ?? currentFrame
        floatingWindowFrames[windowID] = frame
        if frame != currentFrame {
          state.updateWindowFrame(frame, for: windowID)
        }
      }
      for windowID in steppedFloatingWindowIDs { floatingWindowFrames[windowID] = state.windows[windowID]?.frame }
      if command.resizesFloatingWindow { displayMovedFloatingWindowIDs.subtract(steppedFloatingWindowIDs) }
      if overviewState.isOpen {
        overviewFloatingFrameWriteIDs.formUnion(steppedFloatingWindowIDs)
        if let commandMonitorID, !steppedFloatingWindowIDs.isEmpty { overviewEditedMonitorIDs.insert(commandMonitorID) }
      }
      let joinedDialogIDs = mutatesWorkspaceWindows || movesAcrossMonitors
        ? dialogsJoiningOwners(from: preCommandWindowMonitorIDs, to: nextWindowMonitorIDsMap, windows: state.windows) : []
      let forcedFloatingWindowIDs = movedFloatingWindowIDs
        .union(joinedDialogIDs)
        .union(steppedFloatingWindowIDs)
        .union(joinedScratchpadWindowIDs)
        .union(newlyFloatingWindowIDs)
      let commandTransfersFocus: Bool
      if switchesWorkspace {
        commandTransfersFocus = true
      } else if let resultMonitorID, let selectedWindowID = state.selectedWindowID(on: resultMonitorID) {
        commandTransfersFocus = commandShouldFocusWindow(
          command, previousSelectedWindowID: previouslySelectedWindowID, selectedWindowID: selectedWindowID,
          selectedFloatingWindowID: state.selectedFloatingWindowID(on: resultMonitorID),
          movesAcrossMonitors: focusBearingMonitorMove
        )
      } else {
        commandTransfersFocus = false
      }
      platform.recordCommandFocusExpectation(commandPerformance, expectsFocus: commandTransfersFocus)
      let diagnosticMonitorID = resultMonitorID ?? commandMonitorID
      diagnostics.beginCommand(commandDiagnosticMetadata(
        command: rawCommand, generation: currentCommandGeneration, inputTimestamp: commandInputTimestamp,
        monitorID: diagnosticMonitorID,
        selectedWindowID: diagnosticMonitorID.flatMap { state.selectedWindowID(on: $0) } ?? previouslySelectedWindowID,
        state: state, commandStartedAt: commandStartedAt
      ))
      let activatesOtherMonitor = resultMonitorID != activeMonitorID
      if commandTransfersFocus { activeMonitorID = resultMonitorID }
      if !switchesWorkspace,
        let submittedCommandFocus = focus.submittedCommandFocus,
        let resultMonitorID,
        let selectedWindowID = state.selectedWindowID(on: resultMonitorID),
        !commandFocusIsPreserved(
          pendingWindowID: nil,
          submittedWindowID: submittedCommandFocus.windowID,
          selectedWindowID: selectedWindowID
        )
      {
        invalidateSubmittedCommandFocus()
      }
      let stateReadyAt = ProcessInfo.processInfo.systemUptime
      synchronizeScrollOffsets(state: &state, viewports: commandViewports)
      placeDialogsOverOwners(joinedDialogIDs, viewports: commandViewports)
      let scrolls: Bool
      if switchesWorkspace {
        snapScrollOffsetsToTargets()
        scrolls = false
      } else {
        scrolls = startScrollAnimationsIfNeeded()
      }
      let animationReadyAt = ProcessInfo.processInfo.systemUptime
      platform.recordPerformanceTrace(
        "command-ready cg=\(currentCommandGeneration) stateMs=\(String(format: "%.2f", (stateReadyAt - commandStartedAt) * 1_000)) scrollMs=\(String(format: "%.2f", (animationReadyAt - stateReadyAt) * 1_000))"
      )
      let affectedMonitorIDs =
        affectedMonitorIDsForWindowMove(
          commandMonitorID: commandMonitorID,
          resultMonitorID: resultMonitorID,
          previousWindowMonitorIDs: previousWindowMonitorIDs,
          nextWindowMonitorIDs: nextWindowMonitorIDs
        ).union([releasedPanMonitorID].compactMap { $0 })
      let dispatchedAnimation: Bool
      if animatedManagedLayout {
        dispatchedAnimation = dispatchManagedLayoutAnimation(
          monitorIDs: affectedMonitorIDs,
          forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
          commandPerformance: commandPerformance
        )
      } else {
        dispatchedAnimation = scrolls
        if scrolls {
          dispatchScrollAnimation(
            monitorIDs: affectedMonitorIDs,
            forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
            commandPerformance: commandPerformance
          )
        }
      }
      let workspaceFocusRequest: PendingWorkspaceFocus?
      if switchesWorkspace,
        let focusMonitorID = resultMonitorID,
        let requestedWorkspaceID = state.monitors.first(where: {
          $0.id == focusMonitorID
        })?.activeWorkspace,
        let requestedWindowID = state.selectedWindowID(on: focusMonitorID)
      {
        let restoresPreviousWorkspaceOnCancellation: Bool
        if case .switchWorkspace = command {
          restoresPreviousWorkspaceOnCancellation = true
        } else {
          restoresPreviousWorkspaceOnCancellation = false
        }
        workspaceFocusRequest = PendingWorkspaceFocus(
          monitorID: focusMonitorID,
          requestedWorkspaceID: requestedWorkspaceID,
          previousWorkspaceID: previousWorkspaceID,
          requestedWindowID: requestedWindowID,
          restoresPreviousWorkspaceOnCancellation:
            restoresPreviousWorkspaceOnCancellation,
          commandGeneration: currentCommandGeneration,
          focusInputTimestamp: focusInputTimestamp,
          cursorWarpInputTimestamp: cursorWarpInputTimestamp
        )
      } else if let pending = focus.pendingWorkspaceFocus,
        pendingWorkspaceFocusIsPreserved(
          pendingMonitorID: pending.monitorID,
          commandMonitorID: commandMonitorID,
          requestedWorkspaceID: pending.requestedWorkspaceID,
          activeWorkspaceID: state.monitors.first(where: {
            $0.id == pending.monitorID
          })?.activeWorkspace,
          requestedWindowID: pending.requestedWindowID,
          selectedWindowID: state.selectedWindowID(on: pending.monitorID)
        )
      {
        workspaceFocusRequest = PendingWorkspaceFocus(
          monitorID: pending.monitorID,
          requestedWorkspaceID: pending.requestedWorkspaceID,
          previousWorkspaceID: pending.previousWorkspaceID,
          requestedWindowID: pending.requestedWindowID,
          restoresPreviousWorkspaceOnCancellation:
            pending.restoresPreviousWorkspaceOnCancellation,
          commandGeneration: currentCommandGeneration,
          focusInputTimestamp: focusInputTimestamp,
          cursorWarpInputTimestamp: cursorWarpInputTimestamp
        )
      } else {
        workspaceFocusRequest = nil
      }
      invalidateSubmittedWorkspaceFocus()
      focus.queueWorkspace(workspaceFocusRequest)
      if switchesWorkspace, let resultMonitorID {
        platform.leaveNativeFullscreenSpace(on: resultMonitorID, leave: leavesNativeFullscreenSpace(
          on: resultMonitorID, focusesWindow: workspaceFocusRequest != nil,
          shownWindowIDs: platform.activeNativeFullscreenWindowIDs.subtracting(platform.returnedNativeFullscreenWindowIDs),
          state: state))
      }
      if switchesWorkspace || !dispatchedAnimation {
        let focusWindowIDAfterCommit = workspaceFocusRequest?.requestedWindowID
        let focusCompletionAfterCommit: (@NavigationActor @Sendable (NativeFocusResult) -> Void)?
        let cursorWarpIsCurrentAfterCommit: (@NavigationActor @Sendable () -> Bool)?
        let focusRequestIDAfterCommit: (@NavigationActor @Sendable (NativeFocusRequestID?) -> Void)?
        if let workspaceFocusRequest {
          let submission = focus.submitWorkspace(workspaceFocusRequest)
          focusCompletionAfterCommit = { [weak self] result in
            self?.commitWorkspaceCommandFocus(
              result: result,
              request: workspaceFocusRequest,
              submission: submission
            )
          }
          cursorWarpIsCurrentAfterCommit = { [weak self] in
            guard let self else { return false }
            return self.focus.workspaceCompletionIsCurrent(
              workspaceFocusRequest, submission: submission
            )
          }
          focusRequestIDAfterCommit = { [weak self] requestID in
            guard let self,
              self.focus.workspaceCompletionIsCurrent(workspaceFocusRequest, submission: submission)
            else { return }
            self.submittedWorkspaceFocusSlot.record(
              requestID, timestamp: workspaceFocusRequest.focusInputTimestamp
            )
          }
        } else {
          focusCompletionAfterCommit = nil
          cursorWarpIsCurrentAfterCommit = nil
          focusRequestIDAfterCommit = nil
        }
        let postCommitFocus = PostCommitFocus(
          windowID: focusWindowIDAfterCommit,
          inputTimestamp: workspaceFocusRequest?.focusInputTimestamp,
          cursorWarpInputTimestamp: workspaceFocusRequest?.cursorWarpInputTimestamp,
          isCursorWarpCurrent: cursorWarpIsCurrentAfterCommit,
          completion: focusCompletionAfterCommit,
          requestID: focusRequestIDAfterCommit
        )
        if switchesWorkspace, !movedBetweenMonitors,
          let verticalTransitionIntent,
          let transition = safeWorkspaceVerticalTransition(verticalTransitionIntent)
        {
          dispatchWorkspaceVerticalTransition(
            transition,
            affectedMonitorIDs: affectedMonitorIDs,
            forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
            postCommitFocus: postCommitFocus,
            commandPerformance: commandPerformance
          )
        } else {
          applyCurrentLayout(
            monitorIDs: affectedMonitorIDs,
            asynchronousPositions: true,
            updateVisibility: true,
            positionTimeoutSeconds: 0.05,
            animated: releasedPanMonitorID != nil,
            positionsOnly: speculativeRibbonNavigation,
            // A new tab lands over the old one before the old one parks, so the column never shows empty.
            stagesVisibleBeforeParking: switchesWorkspace,
            postCommitFocus: postCommitFocus,
            forcingFloatingFrameWritesFor: forcedFloatingWindowIDs,
            commandPerformance: commandPerformance,
            source: switchesWorkspace ? "workspace-command" : releasedPanMonitorID != nil ? "command-animation" : "command"
          )
        }
      }
      // An empty workspace has no window to bring the pointer to, only its display.
      // Asked for after the frames: submitting them cancels an earlier warp.
      if switchesWorkspace, let cursorWarpInputTimestamp, activatesOtherMonitor, let resultMonitorID,
        state.selectedWindowID(on: resultMonitorID) == nil, let viewport = commandViewports[resultMonitorID]
      {
        platform.warpCursor(toEmptyDisplay: viewport, unlessUserInputAfter: cursorWarpInputTimestamp)
      }
      if !switchesWorkspace,
        let monitorID = resultMonitorID ?? state.monitors.first?.id,
        let sourceWorkspaceID = previousWorkspaceID,
        let selected = state.selectedWindowID(on: monitorID),
        commandShouldFocusWindow(
          command,
          previousSelectedWindowID: previouslySelectedWindowID,
          selectedWindowID: selected,
          selectedFloatingWindowID: state.selectedFloatingWindowID(on: monitorID),
          movesAcrossMonitors: focusBearingMonitorMove
        )
      {
        if focusIsReady(selected) {
          commitCommandFocus(
            selected,
            previousSelectedWindowID: previouslySelectedWindowID,
            monitorID: monitorID,
            sourceWorkspaceID: sourceWorkspaceID,
            commandGeneration: currentCommandGeneration,
            focusInputTimestamp: focusInputTimestamp,
            cursorWarpInputTimestamp: cursorWarpInputTimestamp
          )
        } else {
          focus.queueCommand(
            PendingAnimatedFocus(
              windowID: selected,
              previousSelectedWindowID: previouslySelectedWindowID,
              monitorID: monitorID,
              sourceWorkspaceID: sourceWorkspaceID,
              commandGeneration: currentCommandGeneration,
              focusInputTimestamp: focusInputTimestamp,
              cursorWarpInputTimestamp: cursorWarpInputTimestamp
            ))
        }
      } else if !switchesWorkspace,
        let monitorID = resultMonitorID ?? state.monitors.first?.id,
        let sourceWorkspaceID = focus.pendingAnimatedFocus?.sourceWorkspaceID
          ?? focus.submittedCommandFocus?.sourceWorkspaceID
          ?? previousWorkspaceID,
        let selected = state.selectedWindowID(on: monitorID),
        commandFocusIsPreserved(
          pendingWindowID: focus.pendingAnimatedFocus?.windowID,
          submittedWindowID: focus.submittedCommandFocus?.windowID,
          selectedWindowID: selected
        )
      {
        let previousCommandFocus = focus.pendingAnimatedFocus ?? focus.submittedCommandFocus
        focus.queueCommand(
          PendingAnimatedFocus(
            windowID: selected,
            previousSelectedWindowID: previousCommandFocus?.previousSelectedWindowID,
            monitorID: monitorID,
            sourceWorkspaceID: sourceWorkspaceID,
            commandGeneration: currentCommandGeneration,
            focusInputTimestamp: focusInputTimestamp,
            cursorWarpInputTimestamp: cursorWarpInputTimestamp
          ))
      }
      if focusBearingMonitorMove,
        let selectedWindowID = resultMonitorID.flatMap({ state.selectedWindowID(on: $0) }),
        platform.isWindowNativelyFocused(selectedWindowID)
      {
        platform.recordCommandFocus(
          commandPerformance,
          result: .completedWithoutMutation
        )
      }
      persistTopology()
      updateMenuBar()
      if platform.hasPendingFrameWrites || focus.pendingAnimatedFocus != nil
        || focus.pendingWorkspaceFocus != nil
      {
        setTimerFrequency(60)
      }
      lastCommandDurationMS =
        (ProcessInfo.processInfo.systemUptime - commandStartedAt) * 1_000
      performanceLogger.debug(
        "command applied command=\(rawCommand, privacy: .public) duration_ms=\(self.lastCommandDurationMS, format: .fixed(precision: 2))"
      )
      updateOverviewIfOpen()
      return .success()
    } catch {
      return .failure(String(describing: error))
    }
  }
}

func commandValidationIsNoOp(
  hasValidationState: Bool,
  command: Command,
  workspaceFocusMonitorID: MonitorID? = nil,
  activeMonitorID: MonitorID? = nil,
  selectedWindowIsNativelyFocused: Bool? = nil
) -> Bool {
  guard !hasValidationState, !command.explicitlyFocusesFloating else {
    return false
  }
  switch command {
  case .switchWorkspace, .focusWorkspace, .focusWindowPrevious, .focusWindowID:
    // Logical monitor selection is optimistic. A repeated activation must retry
    // native focus when the selected window has not actually received it.
    return workspaceFocusMonitorID == nil
      || (workspaceFocusMonitorID == activeMonitorID && selectedWindowIsNativelyFocused != false)
  default:
    return true
  }
}

func affectedMonitorIDsForWindowMove(
  commandMonitorID: MonitorID?,
  resultMonitorID: MonitorID?,
  previousWindowMonitorIDs: [WindowID: MonitorID],
  nextWindowMonitorIDs: [WindowID: MonitorID]
) -> Set<MonitorID> {
  var monitorIDs = Set([commandMonitorID, resultMonitorID].compactMap { $0 })
  for (windowID, previousMonitorID) in previousWindowMonitorIDs {
    guard nextWindowMonitorIDs[windowID] != previousMonitorID else { continue }
    monitorIDs.insert(previousMonitorID)
    if let nextMonitorID = nextWindowMonitorIDs[windowID] {
      monitorIDs.insert(nextMonitorID)
    }
  }
  return monitorIDs
}

/// Floating dialogs a command moved to the workspace of an owner they were away from, with the
/// dialogs they opened.
func dialogsJoiningOwners(
  from previous: WindowLocationMap, to next: WindowLocationMap, windows: [WindowID: Window]
) -> Set<WindowID> {
  func joins(_ window: Window, _ remaining: Int) -> Bool {
    guard remaining > 0, window.floating, let ownerID = window.transientOwnerID, let owner = windows[ownerID],
      let before = previous[window.id]?.workspaceID, let after = next[window.id]?.workspaceID,
      before != after, next[ownerID]?.workspaceID == after
    else { return false }
    return previous[ownerID]?.workspaceID != before || joins(owner, remaining - 1)
  }
  return Set(windows.values.filter { joins($0, windows.count) }.map(\.id))
}

/// How many owners stand between a dialog and the window that opened the first one.
func dialogDepth(_ windowID: WindowID, windows: [WindowID: Window]) -> Int {
  var (depth, current) = (0, windowID)
  while depth < windows.count, let ownerID = windows[current]?.transientOwnerID { (depth, current) = (depth + 1, ownerID) }
  return depth
}

func floatingWindowIDsMovedBetweenMonitors(
  previousWindowMonitorIDs: [WindowID: MonitorID],
  nextWindowMonitorIDs: [WindowID: MonitorID],
  windows: [WindowID: Window]
) -> Set<WindowID> {
  Set(
    previousWindowMonitorIDs.compactMap { windowID, previousMonitorID in
      guard nextWindowMonitorIDs[windowID] != previousMonitorID,
        windows[windowID]?.floating == true
      else { return nil }
      return windowID
    })
}

@NavigationActor
extension Daemon {
  /// Presses the close button. The window stays managed until macOS destroys it, so a
  /// window that answers with a sheet keeps its place and focus.
  func closeWindow(_ windowID: WindowID?) -> CommandResponse {
    guard let windowID else { return .failure("no focused window to close") }
    guard let processID = state.windows[windowID]?.processID, platform.pressCloseButton(windowID) else {
      return .failure("unknown window: \(windowID.rawValue)")
    }
    let timestamp = ProcessInfo.processInfo.systemUptime
    platform.userInputTracker.record(timestamp: timestamp, closeIntent: true)
    refreshAfterWindowClose(processID: processID, timestamp: timestamp, trackedWindowID: windowID)
    return .success("closing \(windowID.rawValue)")
  }

  /// Apps report a closed window late or not at all; reread the process until it is gone.
  func refreshAfterWindowClose(processID: pid_t, timestamp: TimeInterval, trackedWindowID: WindowID?) {
    let previousWindowCount = state.windows.values.lazy.filter { $0.processID == processID }.count
    for delay in windowCloseRefreshDelays {
      NavigationActor.shared.queue.asyncAfter(deadline: .now() + .milliseconds(delay)) {
        NavigationActor.assumeIsolated {
          let input = self.platform.userInputTracker.snapshot
          guard self.desktopSessionActive,
            windowCloseRetryIsCurrent(
              intentTimestamp: timestamp,
              latestInputTimestamp: input.latestEventTimestamp,
              latestCloseIntentTimestamp: input.latestCloseIntent
            ),
            trackedWindowID.map({ self.state.windows[$0] != nil }) ?? true,
            self.state.windows.values.lazy.filter({ $0.processID == processID }).count >= previousWindowCount
          else { return }
          self.platform.recordPerformanceTrace("window-close-retry pid=\(processID) delay=\(delay)")
          self.platform.requestWindowTopologyRefresh(processID: processID, inputTimestamp: timestamp)
          self.needsDesktopSync = true
          self.scheduleTick()
        }
      }
    }
  }
}

/// Runs a `spawn-sh` command line without waiting for it, as Niri does.
func spawnShell(_ script: String) -> CommandResponse {
  let process = Process()
  process.executableURL = URL(filePath: "/bin/sh")
  process.arguments = ["-c", script]
  process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
  process.standardInput = FileHandle.nullDevice
  var environment = ProcessInfo.processInfo.environment
  environment["PATH"] = spawnSearchPath(inherited: environment["PATH"])
  process.environment = environment
  do {
    try process.run()
    return .success()
  } catch {
    return .failure("spawn-sh failed: \(error.localizedDescription)")
  }
}

/// launchd starts agents with a bare PATH, so put `defi` and Homebrew where scripts expect them.
func spawnSearchPath(inherited: String?, executableDirectory: String? = Bundle.main.executableURL?
  .deletingLastPathComponent().path) -> String {
  var entries = [executableDirectory, "/opt/homebrew/bin", "/usr/local/bin"].compactMap { $0 }
  for entry in (inherited ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
  where !entries.contains(entry) {
    entries.append(entry)
  }
  return entries.joined(separator: ":")
}
