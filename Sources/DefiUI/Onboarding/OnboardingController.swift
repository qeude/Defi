import AppKit
import DefiMacOS
import Foundation
import SwiftUI

@MainActor
public final class OnboardingController: NSObject, NSWindowDelegate {
  private static var shared: OnboardingController?
  public static var onVisibilityChanged: ((Bool) -> Void)?

  private let state: OnboardingState
  private let onDismiss: (() -> Void)?
  private var window: NSWindow?
  private var permissionTimer: Timer?
  private var accessibilityObserver: NSObjectProtocol?
  private var activeObserver: NSObjectProtocol?
  private var localFlagsMonitor: Any?
  private var globalFlagsMonitor: Any?
  private var localKeyDownMonitor: Any?

  @discardableResult
  public static func showOnFirstLaunchIfNeeded(onDismiss: (() -> Void)? = nil) -> Bool {
    guard OnboardingState.shouldShowOnFirstLaunch() else { return false }
    show(onDismiss: onDismiss)
    return true
  }

  public static func show(onDismiss: (() -> Void)? = nil) {
    if let existing = shared {
      existing.state.refreshPermissions()
      existing.window?.makeKeyAndOrderFront(nil)
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
    }
    let controller = OnboardingController(onDismiss: onDismiss)
    shared = controller
    controller.present()
  }

  init(state: OnboardingState = OnboardingState(), onDismiss: (() -> Void)?) {
    self.state = state
    self.onDismiss = onDismiss
    super.init()
  }

  private func present() {
    let root = OnboardingView(
      state: state,
      onOpenSettings: { [weak self] page in
        self?.finishAndClose()
        if let page {
          openDefiSettings(at: .page(page))
        } else {
          openDefiSettings()
        }
      },
      onFinish: { [weak self] in
        self?.finishAndClose()
      }
    )
    let hosting = NSHostingView(rootView: root)
    // The hidden title bar reserves no space above the content.
    hosting.safeAreaRegions = []
    let size = hosting.fittingSize
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = String(localized: "Welcome to Defi")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isOpaque = false
    window.backgroundColor = .clear
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.standardWindowButton(.closeButton)?.isHidden = true
    window.standardWindowButton(.miniaturizeButton)?.isHidden = true
    window.standardWindowButton(.zoomButton)?.isHidden = true
    window.collectionBehavior = [.moveToActiveSpace]
    window.contentView = hosting
    window.delegate = self
    window.center()
    self.window = window

    state.onAccessibilityBecameGranted = { [weak self] in
      guard let self, let window = self.window else { return }
      NSApplication.shared.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
    }

    startMonitors()
    OnboardingController.onVisibilityChanged?(true)
    NSApplication.shared.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    // Also granted from the start: macOS restarts Defi to grant it.
    let number = CGWindowID(window.windowNumber)
    state.onScreenRecordingUsable = {
      Task.detached(priority: .utility) { askForDirectScreenAccess(below: number) }
    }
  }

  private func startMonitors() {
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.state.refreshPermissions() }
    }
    RunLoop.main.add(timer, forMode: .common)
    permissionTimer = timer

    accessibilityObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.accessibility.api"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.state.refreshPermissions() }
    }

    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.state.refreshPermissions() }
    }

    localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      MainActor.assumeIsolated {
        self?.state.updateModifiers(event.modifierFlags)
      }
      return event
    }

    globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      MainActor.assumeIsolated {
        self?.state.updateModifiers(event.modifierFlags)
      }
    }

    localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let handled = MainActor.assumeIsolated {
        self?.state.handlePlaygroundKeyDown(
          keyCode: event.keyCode,
          charactersIgnoringModifiers: event.charactersIgnoringModifiers,
          modifiers: event.modifierFlags
        ) ?? false
      }
      return handled ? nil : event
    }
  }

  private func stopMonitors() {
    permissionTimer?.invalidate()
    permissionTimer = nil
    if let accessibilityObserver {
      DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
      self.accessibilityObserver = nil
    }
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
    if let localFlagsMonitor {
      NSEvent.removeMonitor(localFlagsMonitor)
      self.localFlagsMonitor = nil
    }
    if let globalFlagsMonitor {
      NSEvent.removeMonitor(globalFlagsMonitor)
      self.globalFlagsMonitor = nil
    }
    if let localKeyDownMonitor {
      NSEvent.removeMonitor(localKeyDownMonitor)
      self.localKeyDownMonitor = nil
    }
    state.stopTasks()
  }

  func finishAndClose() {
    state.markCompleted()
    window?.close()
  }

  public func windowWillClose(_ notification: Notification) {
    // Quitting closes the window too, and macOS restarts Defi before the walkthrough ends: only its buttons end it.
    stopMonitors()
    window = nil
    if OnboardingController.shared === self {
      OnboardingController.shared = nil
    }
    OnboardingController.onVisibilityChanged?(false)
    onDismiss?()
  }
}
