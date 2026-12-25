import AppKit
import DefiConfig
import DefiMacOS
import SwiftUI

func recordedMouseAccelerator(buttonNumber: Int, modifiers: NSEvent.ModifierFlags, sided: Set<String> = []) -> String? {
  var parts = modifierNames(CGEventFlags(rawValue: UInt64(modifiers.rawValue)), sided: sided)
  guard let button = mouseButtonName(buttonNumber + 1) else { return nil }
  parts.append(button)
  return normalizedMouseAccelerator(parts.joined(separator: "-"), aliases: [:])
}

func mouseButtonLabel(_ accelerator: String, aliases: [String: String]) -> String {
  guard let normalized = normalizedMouseAccelerator(accelerator, aliases: aliases) else { return accelerator }
  let parts = normalized.split(separator: "-").map(String.init)
  guard let last = parts.last, let number = mouseButtonNumber(last) else { return accelerator }
  let modifiers = modifierSymbols(Set(parts.dropLast()))
  let name = switch last {
  case "mousemiddle": String(localized: "Mouse Middle")
  case "mouseback": String(localized: "Mouse Back")
  case "mouseforward": String(localized: "Mouse Forward")
  default: String(localized: "Button \(number)")
  }
  return modifiers + name
}

func swipeLabel(_ accelerator: String, aliases: [String: String]) -> String {
  guard let normalized = normalizedPointerAccelerator(accelerator, aliases: aliases),
    let swipe = TrackpadSwipe(name: acceleratorKey(normalized)) else { return accelerator }
  let arrow = switch swipe.direction {
  case .left: "←"
  case .right: "→"
  case .up: "↑"
  default: "↓"
  }
  return modifierSymbols(Set(normalized.split(separator: "-").dropLast().map(String.init)))
    + (swipe.fingers == 3 ? String(localized: "3 Fingers \(arrow)") : String(localized: "4 Fingers \(arrow)"))
}

struct SettingsMouseButtonRecorder: NSViewRepresentable {
  @Binding var accelerator: String
  let aliases: [String: String]

  func makeNSView(context: Context) -> MouseButtonRecorderButton { MouseButtonRecorderButton() }

  func updateNSView(_ button: MouseButtonRecorderButton, context: Context) {
    button.bindingLabel = accelerator.isEmpty ? String(localized: "Record Mouse Button…")
      : mouseButtonLabel(accelerator, aliases: aliases)
    button.onRecord = { accelerator = $0 }
    button.refreshTitle()
  }

  static func dismantleNSView(_ button: MouseButtonRecorderButton, coordinator: ()) {
    button.stopRecording()
  }
}

final class MouseButtonRecorderButton: NSButton {
  var bindingLabel = ""
  var onRecord: ((String) -> Void)?
  private var recordingID: UUID?
  private var eventMonitor: Any?

  init() {
    super.init(frame: .zero)
    bezelStyle = .rounded
    target = self
    action = #selector(beginRecording)
    setAccessibilityLabel(String(localized: "Record Mouse Button…"))
  }

  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self)
    if let window {
      NotificationCenter.default.addObserver(self, selector: #selector(stopRecording),
        name: NSWindow.didResignKeyNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(stopRecording),
        name: NSWindow.willCloseNotification, object: window)
    } else {
      stopRecording()
    }
  }

  @objc func beginRecording() {
    guard window?.makeFirstResponder(self) == true else { return }
    if recordingID != nil { stopRecording(); return }
    let id = UUID()
    recordingID = id
    ShortcutCapture.captureHandler.withLock { handler in
      handler = { [weak self] key, _, _ in
        guard key == 53 else { return }
        Task { @MainActor [weak self] in
          guard let self, self.recordingID == id else { return }
          self.stopRecording()
        }
      }
    }
    MouseButtonCapture.captureHandler.withLock { handler in
      handler = { [weak self] button, flags in
        Task { @MainActor [weak self] in
          guard let self, self.recordingID == id else { return }
          self.record(buttonNumber: button, modifiers: NSEvent.ModifierFlags(rawValue: UInt(flags)))
        }
      }
    }
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .keyDown]) { [weak self] event in
      guard let self, self.recordingID == id, event.window === self.window else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53 { self.stopRecording() }
      } else {
        self.record(buttonNumber: event.buttonNumber, modifiers: event.modifierFlags)
      }
      return nil
    }
    refreshTitle()
  }

  private func record(buttonNumber: Int, modifiers: NSEvent.ModifierFlags) {
    guard let accelerator = recordedMouseAccelerator(buttonNumber: buttonNumber, modifiers: modifiers, sided: modifiersModPinsToASide()) else { return }
    stopRecording()
    onRecord?(accelerator)
  }

  @objc func stopRecording() {
    guard recordingID != nil else { return }
    recordingID = nil
    ShortcutCapture.captureHandler.withLock { $0 = nil }
    MouseButtonCapture.captureHandler.withLock { $0 = nil }
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
    refreshTitle()
  }

  override func resignFirstResponder() -> Bool {
    stopRecording()
    return super.resignFirstResponder()
  }

  func refreshTitle() {
    title = recordingID == nil ? bindingLabel : String(localized: "Press mouse button…")
    setAccessibilityValue(title)
  }
}
