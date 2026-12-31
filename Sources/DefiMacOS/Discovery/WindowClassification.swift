import ApplicationServices
import DefiConfig
import DefiModel
import Foundation

/// What classification reads from one window. The fixtures in `Tests/Fixtures/WindowClassification`
/// replay it.
struct WindowClassificationInput: Codable, Equatable, Sendable {
  var appID: String
  var role: String?
  var subrole: String?
  var title = ""
  /// Each button is nil when the window has none, else whether it is enabled.
  var closeButton: Bool?
  var zoomButton: Bool?
  var fullScreenButton: Bool?
  var resizable = false
  var fixedHeight: Bool?
  var modal = false
}

enum WindowButtonRead: Equatable, Sendable {
  case absent
  case present(enabled: Bool)
  case unavailable

  var value: Bool? {
    switch self {
    case .absent, .unavailable: nil
    case .present(let enabled): enabled
    }
  }
}

/// True when WindowServer constraints prevent a window from filling vertical space: either
/// vertical height is locked (`min == max`, such as Finder copy progress) or width is locked
/// and height is also capped (such as Finder Get Info at open). Fixed-width windows with
/// unbounded height like System Settings still tile vertically.
func windowHasNonTilingSizeConstraints(
  minimumWidth: Double?,
  maximumWidth: Double?,
  minimumHeight: Double?,
  maximumHeight: Double?
) -> Bool {
  let fixedHeight = minimumHeight != nil && maximumHeight != nil && (maximumHeight! - minimumHeight!) <= 1
  let fixedWidth = minimumWidth != nil && maximumWidth != nil && (maximumWidth! - minimumWidth!) <= 1
  return fixedHeight || (fixedWidth && maximumHeight != nil)
}

struct WindowClassification: Codable, Equatable, Sendable {
  var disposition: WindowDisposition
  var reason: String
}

private let ignoredWindowApplicationIDs: Set<String> = [
  "com.apple.controlcenter",
  "com.apple.dock",
  "com.apple.notificationcenterui",
  "com.apple.osduihelper",
  "com.apple.pipagent",
  "com.apple.screencaptureui",
  "com.apple.spotlight",
  "com.apple.systemuiserver",
  "com.raycast.macos",
  "com.runningwithcrayons.alfred",
]

let automaticFloatingWindowSubroles: Set<String> = [
  "AXDialog",
  "AXFloatingWindow",
  "AXSystemDialog",
  "AXSystemFloatingWindow",
]

private let automaticFloatingWindowApplicationIDs: Set<String> = [
  "com.apple.archiveutility",
  "com.apple.quicklook.quicklookuiservice",
]

func isIgnoredWindowApplication(_ appID: String) -> Bool {
  ignoredWindowApplicationIDs.contains(appID.lowercased())
}

/// Windows above the normal level are menus, panels, and overlays unless they float by nature or by rule.
func windowLayerIsEligible(_ layer: Int, role: String?, subrole: String?, allowsConfiguredNonzeroLayer: Bool) -> Bool {
  layer == 0
    || (layer > 0
      && (allowsConfiguredNonzeroLayer || role == kAXSheetRole || subrole == kAXSheetRole
        || subrole.map(automaticFloatingWindowSubroles.contains) == true))
}

/// App-drawn menus and palettes, such as Yab's action menu. A modal one is a real dialog.
func isAppDrawnPopup(subrole: String?, isModal: Bool) -> Bool {
  !isModal && (subrole == "AXSystemDialog" || subrole == "AXSystemFloatingWindow")
}

/// A text accessory: a dialog without a close button that is not modal, such as the remote view
/// TextEdit shows each time its text settles or Mail's titled search suggestions. It animates its
/// own size, so managing it played open and close animations on the overlay as it crossed 80x60.
func isSystemTextAccessory(hasCloseButton: Bool, isModal: Bool) -> Bool {
  !hasCloseButton && !isModal
}

/// A new window that is a system text accessory, such as an input method's candidate list,
/// read with a short timeout; false when the app does not answer in time.
func isTextInputAccessory(_ element: AXUIElement) -> Bool {
  AXMessagingTimeoutAccess.shared.withTimeout(accessibilityReadTimeoutSeconds, elements: [element]) {
    var values: CFArray?
    AXUIElementCopyMultipleAttributeValues(element,
      [kAXSubroleAttribute, kAXCloseButtonAttribute, kAXModalAttribute] as CFArray,
      [], &values)
    let read = values as? [AnyObject] ?? []
    // A missing attribute reads back as an AXValue error, not as the attribute's type.
    guard read.count == 3, read[0] as? String == kAXDialogSubrole else { return false }
    return isSystemTextAccessory(
      hasCloseButton: CFGetTypeID(read[1]) == AXUIElementGetTypeID(), isModal: read[2] as? Bool ?? false)
  }
}

func resolvedWindowButtonState(
  attributeError: AXError,
  hasButton: Bool,
  enabledError: AXError = .success,
  enabledValue: Bool? = nil
) -> WindowButtonRead {
  switch attributeError {
  case .noValue, .attributeUnsupported, .notImplemented:
    return .absent
  case .success:
    guard hasButton else { return .absent }
  default:
    return .unavailable
  }
  switch enabledError {
  case .success:
    return .present(enabled: enabledValue ?? true)
  case .noValue, .attributeUnsupported, .notImplemented:
    return .present(enabled: true)
  default:
    return .unavailable
  }
}

/// Distinguishes a missing button from a transient AX failure so a slow app never caches a bogus enabled state.
func windowButtonState(_ element: AXUIElement, _ attribute: String) -> WindowButtonRead {
  var button: CFTypeRef?
  let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &button)
  let hasButton = error == .success && button != nil && CFGetTypeID(button!) == AXUIElementGetTypeID()
  guard hasButton else {
    return resolvedWindowButtonState(attributeError: error, hasButton: false)
  }
  var enabled: CFTypeRef?
  let enabledError = AXUIElementCopyAttributeValue(
    (button as! AXUIElement), kAXEnabledAttribute as CFString, &enabled)
  return resolvedWindowButtonState(
    attributeError: .success, hasButton: true, enabledError: enabledError, enabledValue: enabled as? Bool)
}

func classifyWindow(_ window: WindowClassificationInput, rule: RuleWindow?) -> WindowClassification {
  func outcome(_ disposition: WindowDisposition, _ reason: String) -> WindowClassification {
    WindowClassification(disposition: disposition, reason: reason)
  }
  let appID = window.appID.lowercased()
  // Finder lists its desktop as a window. While an icon is dragged, a rule would match it to the drag surface.
  if window.role == kAXScrollAreaRole { return outcome(.ignored, "desktop") }
  switch rule {
  case .forceTiled: return outcome(.tiled, "rule:force-tiled")
  case .forceFloating: return outcome(.floating, "rule:force-floating")
  case nil: break
  }
  if window.subrole == kAXDialogSubrole,
    isSystemTextAccessory(hasCloseButton: window.closeButton != nil, isModal: window.modal)
  {
    return outcome(.ignored, "text-accessory")
  }
  if ignoredWindowApplicationIDs.contains(appID) { return outcome(.ignored, applicationPolicyIgnoreReason) }
  if window.role == kAXSheetRole || window.subrole == kAXSheetRole { return outcome(.floating, "sheet") }
  guard let role = window.role else { return outcome(.unavailable, "role-unavailable") }
  guard role == kAXWindowRole else { return outcome(.ignored, "unsupported-role:\(role)") }
  // Only standard windows and app-drawn popups are read for modality.
  if window.modal,
    window.subrole == kAXStandardWindowSubrole || isAppDrawnPopup(subrole: window.subrole, isModal: false)
  {
    return outcome(.floating, "modal")
  }
  if automaticFloatingWindowApplicationIDs.contains(appID) { return outcome(.floating, "floating-application") }
  guard let subrole = window.subrole else { return outcome(.unavailable, "subrole-unavailable") }
  if isAppDrawnPopup(subrole: subrole, isModal: false) { return outcome(.ignored, "app-drawn-popup") }
  if subrole == kAXStandardWindowSubrole {
    guard window.closeButton != nil else { return outcome(.floating, "no-close-button") }
    guard window.resizable else { return outcome(.floating, "fixed-size") }
    guard window.fixedHeight != true else { return outcome(.floating, "fixed-height") }
    // A window without an enabled full-screen or zoom button is not designed to be big, such as Finder copy progress.
    guard window.fullScreenButton == true || window.zoomButton == true else { return outcome(.floating, "cannot-grow") }
    return outcome(.tiled, "standard-window")
  }
  if automaticFloatingWindowSubroles.contains(subrole) { return outcome(.floating, "floating-subrole:\(subrole)") }
  return outcome(.ignored, "unsupported-subrole:\(subrole)")
}

extension RuleDecision {
  var window: RuleWindow? {
    if forceTiling { return .forceTiled }
    return floating ? .forceFloating : nil
  }
}

/// One `defi trace` line per outcome. It never holds the title, as the diagnostics logs must not,
/// and lists title bar controls only where discovery reads them.
func windowClassificationTrace(_ id: WindowID, _ window: WindowClassificationInput, rule: RuleWindow?,
  _ outcome: WindowClassification) -> String {
  func button(_ state: Bool?) -> String { state.map { $0 ? "enabled" : "disabled" } ?? "none" }
  var fields = ["window-classified id=\(id.rawValue)", "app=\(window.appID)", "role=\(window.role ?? "-")",
    "subrole=\(window.subrole ?? "-")", "titled=\(!window.title.isEmpty)"]
  if rule == nil, window.role == kAXWindowRole, window.subrole == kAXStandardWindowSubrole {
    fields += ["close=\(button(window.closeButton))", "resizable=\(window.resizable)", "modal=\(window.modal)"]
    if window.fixedHeight == true { fields.append("fixed-height=true") }
    if window.closeButton != nil, window.resizable, window.fixedHeight != true {
      fields.append("fullscreen=\(button(window.fullScreenButton))")
      if window.fullScreenButton != true { fields.append("zoom=\(button(window.zoomButton))") }
    }
  }
  return (fields + ["class=\(outcome.disposition.rawValue)", "reason=\(outcome.reason)"]).joined(separator: " ")
}
