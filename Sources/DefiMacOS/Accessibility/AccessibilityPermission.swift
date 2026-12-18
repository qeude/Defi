import ApplicationServices
import CoreFoundation
import Foundation

/// macOS 27.3 splits Accessibility into assistive-technology Accessibility and
/// System & App Protection Override, where Defi may be allowed only selected apps.
public enum AccessibilityPermissionState: UInt8, Equatable, Sendable {
  case denied
  case limited
  case granted

  public var statusName: String {
    switch self {
    case .denied: "denied"
    case .limited: "limited"
    case .granted: "granted"
    }
  }
}

public enum AccessibilityPermission {
  public static var displayName: String {
    if #available(macOS 27.3, *) {
      "System & App Protection Override"
    } else {
      "Accessibility"
    }
  }

  /// Whether macOS 27.3+ requires granting access by hand in System Settings.
  public static var requiresManualGrant: Bool {
    if #available(macOS 27.3, *) { true } else { false }
  }

  public static func state() -> AccessibilityPermissionState {
    resolve(
      processTrusted: AXIsProcessTrusted(),
      allApplicationsTrusted: trustedForAllApplications(prompt: false)
    )
  }

  /// Defi manages every app and posts system-wide input, so scoped Choose Apps access is not enough.
  public static func isTrusted(prompt: Bool = false) -> Bool {
    trustedForAllApplications(prompt: prompt)
  }

  static func resolve(
    processTrusted: Bool, allApplicationsTrusted: Bool
  ) -> AccessibilityPermissionState {
    if allApplicationsTrusted { return .granted }
    return processTrusted ? .limited : .denied
  }

  static var hasScopedPermissionOptions: Bool { scopedOptions != nil }

  private static let scopedOptions: (target: String, allApplications: String)? = {
    guard
      let bundle = CFBundleGetBundleWithIdentifier("com.apple.ApplicationServices" as CFString)
    else { return nil }
    func string(_ name: String) -> String? {
      guard let address = CFBundleGetDataPointerForName(bundle, name as CFString) else {
        return nil
      }
      return address.load(as: CFString?.self) as String?
    }
    guard let target = string("kAXTrustedCheckOptionTargetBundleIdentifier"),
      let allApplications = string("kAXTrustedCheckTargetAllApplications")
    else { return nil }
    return (target, allApplications)
  }()

  private static func trustedForAllApplications(prompt: Bool) -> Bool {
    if #available(macOS 27.3, *), let options = scopedOptions {
      var dictionary: [String: Any] = [
        options.target: options.allApplications
      ]
      if prompt { dictionary["AXTrustedCheckOptionPrompt"] = true }
      return AXIsProcessTrustedWithOptions(dictionary as CFDictionary)
    }
    if prompt {
      return AXIsProcessTrustedWithOptions(
        ["AXTrustedCheckOptionPrompt": true] as CFDictionary
      )
    }
    return AXIsProcessTrusted()
  }
}
