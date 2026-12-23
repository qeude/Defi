import Darwin
import DefiConfig
import DefiMacOS
import DefiModel
import DefiRuntime
import Foundation
import DefiUI

let windowCloseRefreshDelays = [50, 150, 350, 700, 1_200, 2_000]

func windowCloseTargetProcessID(
  eventTargetProcessID: pid_t?,
  selectedProcessID: pid_t?
) -> pid_t? {
  eventTargetProcessID ?? selectedProcessID
}

func windowCloseRetryIsCurrent(
  intentTimestamp: TimeInterval,
  latestInputTimestamp: TimeInterval,
  latestCloseIntentTimestamp: TimeInterval
) -> Bool {
  latestCloseIntentTimestamp == intentTimestamp
    && latestInputTimestamp <= intentTimestamp
}

final class ConfigFileWatcher: @unchecked Sendable {
  private let configURL: URL
  private let debounceInterval: TimeInterval
  private let changeHandler: @Sendable () -> Void
  private let queue = DispatchQueue(label: "com.defi.config-watcher", qos: .utility)
  private var directorySource: DispatchSourceFileSystemObject?
  private var fileSource: DispatchSourceFileSystemObject?
  private var reloadGeneration: UInt64 = 0

  init(
    configURL: URL,
    debounceInterval: TimeInterval = 0.2,
    changeHandler: @escaping @Sendable () -> Void
  ) {
    self.configURL = configURL
    self.debounceInterval = debounceInterval
    self.changeHandler = changeHandler
  }

  func start() throws {
    try queue.sync {
      guard directorySource == nil else { return }
      let directoryURL = configURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true
      )
      let descriptor = open(directoryURL.path, O_EVTONLY)
      guard descriptor >= 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: [.write, .rename, .delete],
        queue: queue
      )
      source.setEventHandler { [weak self] in
        self?.scheduleReload()
      }
      // Re-read once observation is installed: a save can happen between loading
      // the configuration and the kernel registering this source.
      source.setRegistrationHandler { [weak self] in
        self?.scheduleReload()
      }
      source.setCancelHandler {
        close(descriptor)
      }
      directorySource = source
      source.resume()
      replaceFileSource()
    }
  }

  func stop() {
    queue.sync {
      reloadGeneration &+= 1
      fileSource?.cancel()
      fileSource = nil
      directorySource?.cancel()
      directorySource = nil
    }
  }

  private func scheduleReload() {
    guard directorySource != nil else { return }
    reloadGeneration &+= 1
    let generation = reloadGeneration
    queue.asyncAfter(deadline: .now() + debounceInterval) { [weak self] in
      guard let self, generation == self.reloadGeneration else { return }
      self.replaceFileSource()
      self.changeHandler()
    }
  }

  private func replaceFileSource() {
    fileSource?.cancel()
    fileSource = nil
    let descriptor = open(configURL.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .rename, .delete],
      queue: queue
    )
    source.setEventHandler { [weak self] in
      self?.scheduleReload()
    }
    source.setCancelHandler {
      close(descriptor)
    }
    fileSource = source
    source.resume()
  }
}

@NavigationActor
extension Daemon {
  func startConfigWatcher() {
    let watcher = ConfigFileWatcher(configURL: configURL) { [weak self] in
      NavigationActor.enqueue { self?.reloadConfiguration() }
    }
    do {
      try watcher.start()
      configWatcher = watcher
    } catch {
      log("config watcher unavailable for \(configURL.path): \(error)")
    }
  }

  func reloadConfiguration() {
    configReloadTask?.cancel()
    let url = configURL
    configReloadTask = Task { [weak self] in
      do {
        let (nextConfig, unknownKeys) = try await Task.detached {
          (try Config.load(from: url), Config.unknownKeys(at: url))
        }.value
        guard !Task.isCancelled, let self, !shouldShutdown else { return }
        noteUnknownConfigKeys(unknownKeys)
        let recovered = configError != nil
        configError = nil
        guard nextConfig != config || recovered else { return }
        if nextConfig != config { applyConfiguration(nextConfig) }
        publishConfigReload(error: nil)
        log("config reloaded")
      } catch {
        guard !Task.isCancelled, let self else { return }
        configError = String(describing: error)
        publishConfigReload(error: configError)
        log("config reload failed; keeping previous configuration: \(error)")
      }
    }
  }

  /// Tells once per change of the list: every save reloads the file.
  func noteUnknownConfigKeys(_ keys: [String]) {
    guard keys != configUnknownKeys else { return }
    configUnknownKeys = keys
    log(Config.unknownKeysNotice(keys) ?? "every config key is known again")
  }

  private func applyConfiguration(_ nextConfig: Config) {
    let previousConfig = config
    let previousViewports = viewportsByMonitor
    let previousFloatingMonitorIDs = Dictionary(
      uniqueKeysWithValues: floatingWindowFrames.keys.compactMap { windowID in
        state.monitorID(containing: windowID).map { (windowID, $0) }
      }
    )
    let requiresLayout = state.applyConfiguration(nextConfig)
    config = nextConfig
    Task { @MainActor in
      DefiSettingsRuntimeStatus.shared.updateConfiguration(nextConfig)
    }
    configGeneration &+= 1
    cancelPendingCommandFrameRead()

    handleCheatsheetInput(.dismiss)
    closeRecentWindows()
    DispatchQueue.main.async { [self] in
      cheatsheetController = nil
      if !nextConfig.workspaces.showNameOnSwitch { workspaceNameController?.close() }
    }
    if hotKeyConfigurationChanged(from: previousConfig, to: nextConfig) {
      let holdsModDrag = hotKeys?.holdsModDrag == true
      hotKeys?.stop()
      hotKeys = nil
      pendingHotKeyCommands.removeAll(keepingCapacity: true)
      installHotKeys()
      if holdsModDrag { hotKeys?.swallowHeldPress() }
      hotKeys?.overviewModeSetter(overviewState.isOpen)
    }
    if previousConfig.menuBar != nextConfig.menuBar {
      updateMenuBarAvailability()
    }
    if windowManagementStarted, previousConfig.layout.hideParkedEdges != nextConfig.layout.hideParkedEdges {
      let hideParkedEdges = nextConfig.layout.hideParkedEdges
      platform.enqueuePresentation { $0.presentParkingEdgeLines(hideParkedEdges) }
    }

    let nextViewports = viewportsByMonitor
    let viewportsChanged = previousViewports != nextViewports
    let bordersChanged =
      previousConfig.decorations.borders
      != nextConfig.decorations.borders
    if requiresLayout || viewportsChanged || bordersChanged {
      rebaseFloatingWindowFrames(
        previousViewports: previousViewports,
        nextViewports: nextViewports,
        previousMonitorIDs: previousFloatingMonitorIDs
      )
      synchronizeScrollOffsets(state: &state, viewports: nextViewports)
      var animated = false
      if !bordersChanged, !viewportsChanged,
        configurationOnlyRecenters(from: previousConfig, to: nextConfig)
      {
        animated = startScrollAnimationsIfNeeded()
        if animated {
          dispatchScrollAnimation()
        }
      }
      if !animated {
        snapScrollOffsetsToTargets()
        applyCurrentLayout(
          asynchronousPositions: true,
          updateVisibility: true,
          positionTimeoutSeconds: 0.05,
          forceFloatingFrameWrites: viewportsChanged,
          source: "config-reload"
        )
      }
    }

    updateOverviewIfOpen()
    updateMenuBar()
    persistTopology()
    if previousConfig.rules != nextConfig.rules {
      synchronizeDesktop(
        forceFullWindowRefresh: true,
        forceWindowListRefresh: true,
        forceApplicationInventoryRefresh: true
      )
    }
  }

  private func hotKeyConfigurationChanged(from previous: Config, to next: Config) -> Bool {
    previous.keys != next.keys
      || previous.mod != next.mod
      || previous.showCheatsheetOnModifierHold != next.showCheatsheetOnModifierHold
      || previous.input.focusFollowsMouse != next.input.focusFollowsMouse
      || previous.input.mouseFollowsFocus != next.input.mouseFollowsFocus
      || previous.input.modDragMovesWindows != next.input.modDragMovesWindows
      || previous.input.scrollGestures != next.input.scrollGestures
      || previous.scrollGestureModifier != next.scrollGestureModifier
      || previous.input.scrollGestureFingers != next.input.scrollGestureFingers
      || previous.input.scrollGestureSpeed != next.input.scrollGestureSpeed
      || previous.input.overviewGestureActive != next.input.overviewGestureActive
      || previous.input.overviewGestureFingers != next.input.overviewGestureFingers
      || previous.overview.pinchZoom != next.overview.pinchZoom
  }

  func installHotKeys(retryDelays: ArraySlice<Duration> = [.seconds(1), .seconds(3), .seconds(10)]) {
    hotKeyRetryTask?.cancel()
    guard windowManagementStarted, !shouldShutdown else { return }
    // The new tap starts without the running gesture.
    cancelScrollPan()
    cancelModDrag()
    let generation = hotKeyGeneration.withLock { value in
      value &+= 1
      return value
    }
    let manager = HotKeyManager(
      config: config,
      followsKeyboardLayout: true,
      userInputTracker: platform.userInputTracker,
      pointerMotionTracker: platform.pointerMotionTracker,
      pointerMotionHandler: { [weak self] invocation in
        guard self?.desktopSessionActive == true else { return }
        self?.handlePointerMotion(invocation)
      },
      displayPointerRouter: displayPointerRouter,
      tapReenabledHandler: { [weak self] timestamp in
        self?.handleEventTapReenabled(at: timestamp)
      },
      closeIntentHandler: { [weak self] timestamp, targetProcessID in
        guard let self, desktopSessionActive else { return }
        let selectedWindowID = activeMonitorID
          .flatMap { state.selectedWindowID(on: $0) }
        let selectedProcessID = selectedWindowID
          .flatMap { state.windows[$0]?.processID }
        guard let processID = windowCloseTargetProcessID(
          eventTargetProcessID: targetProcessID,
          selectedProcessID: selectedProcessID
        )
        else { return }
        refreshAfterWindowClose(
          processID: processID, timestamp: timestamp,
          trackedWindowID: selectedProcessID == processID ? selectedWindowID : nil)
      },
      overviewHandler: { [weak self] action in
        NavigationActor.enqueue { [weak self] in self?.handleCheatsheetInput(.dismiss) }
        DispatchQueue.main.async { [weak self] in
          self?.cheatsheetController?.close()
          self?.overviewController?.handleKey(action)
          self?.publishOverviewState()
        }
      },
      overviewSwipeHandler: { [weak self] swipe in
        DispatchQueue.main.async { [weak self] in
          self?.handleOverviewSwipe(swipe)
        }
      },
      cheatsheetHandler: { [weak self] input in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        self.handleCheatsheetInput(input)
      },
      scrollGestureHandler: { [weak self] action in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        self.handleScrollGesture(action)
      },
      modDragHandler: { [weak self] event in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        self.handleModDrag(event)
      },
      registrationHandler: { [weak self] enabled, error, held in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        let message = error.map { String(localized: "Keyboard shortcuts unavailable: \(String(describing: $0))") }
          ?? (enabled ? nil : String(localized: "Keyboard shortcuts suspended"))
          ?? (held.isEmpty ? nil : String(localized: "Held by another app: \(held.joined(separator: ", "))"))
        Task { @MainActor [weak self] in
          guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
          DefiSettingsRuntimeStatus.shared.updateKeyboardStatus(message)
          DefiSettingsRuntimeStatus.shared.updateHeldShortcuts(held)
          if let error { presentDefiConfigurationError(error) }
        }
        if let error {
          self.log("hotkeys unavailable: \(error); input observation remains enabled")
        }
      }
    ) { [weak self] invocation in
      self?.enqueueHotKey(invocation)
    }
    do {
      if onboardingVisible {
        manager.setShortcutsSuspended(true)
      }
      try startHotKeys(manager)
      hotKeys = manager
      // Registration finishes asynchronously and reports through registrationHandler; saying
      // "unavailable" before then flashes a false alarm on every reload.
      let keyboardMessage = manager.bindingError.map {
        String(localized: "Keyboard shortcuts unavailable: \($0.description)")
      }
      Task { @MainActor [weak self] in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        DefiSettingsRuntimeStatus.shared.updateKeyboardStatus(keyboardMessage)
      }
      let setOverviewMode = manager.overviewModeSetter
      DispatchQueue.main.async { [self] in
        overviewInputMode = setOverviewMode
        overviewInputMode(overviewController?.isOpen == true)
      }
      if let bindingError = manager.bindingError {
        DispatchQueue.main.async { [weak self] in
          guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
          presentDefiConfigurationError(bindingError)
        }
        if manager.tracksPointerMotion {
          log("hotkeys unavailable: \(bindingError); pointer tracking remains enabled")
        } else {
          log("hotkeys unavailable: \(bindingError)")
        }
      }
    } catch {
      log("input event tap unavailable: \(error)")
      let keyboardMessage = String(localized: "Keyboard shortcuts unavailable: \(String(describing: error))")
      Task { @MainActor [weak self] in
        guard let self, self.hotKeyGeneration.withLock({ $0 == generation }) else { return }
        DefiSettingsRuntimeStatus.shared.updateKeyboardStatus(keyboardMessage)
      }
      guard desktopSessionActive, let delay = retryDelays.first else { return }
      hotKeyRetryTask = Task { [weak self, hotKeyRetrySleep] in
        await hotKeyRetrySleep(delay)
        guard !Task.isCancelled, let self else { return }
        installHotKeys(retryDelays: retryDelays.dropFirst())
        guard hotKeys != nil else { return }
        // Display reconciliation waits for the tap.
        needsDesktopSync = true
        scheduleTick()
      }
    }
  }

  func updateMenuBarAvailability() {
    let enabled = config.menuBar.enabled
    DispatchQueue.main.async { [menuBar] in menuBar.isInserted = enabled }
  }

  func handleMenuCommand(_ command: String) {
    if command == "quit" {
      requestShutdown()
    } else {
      _ = handle(command)
    }
  }
}

/// A centering change moves only the scroll offset, so it can use the scroll animation.
func configurationOnlyRecenters(from previous: Config, to next: Config) -> Bool {
  var layout = previous.layout
  layout.centerFocusedColumn = next.layout.centerFocusedColumn
  layout.alwaysCenterSingleColumn = next.layout.alwaysCenterSingleColumn
  return layout == next.layout && layout != previous.layout
    && previous.workspaces == next.workspaces
}
