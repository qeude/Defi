import Foundation
import DefiMacOS

enum AccessibilityPermissionCopy {
  static var displayName: LocalizedStringResource {
    AccessibilityPermission.requiresManualGrant
      ? "System & App Protection Override" : "Accessibility"
  }

  static func onboardingDetail(for state: AccessibilityPermissionState) -> LocalizedStringResource {
    switch state {
    case .granted:
      "Moves, focuses, and arranges windows. Picks up automatically with no restart needed."
    case .denied:
      if AccessibilityPermission.requiresManualGrant {
        "macOS 27.3+ needs you to add Defi by hand. Click Grant…, then in System Settings click +, choose Choose App…, pick Defi, choose Override System Protections, and confirm the warnings."
      } else {
        "Moves, focuses, and arranges windows. Picks up automatically with no restart needed."
      }
    case .limited:
      "Choose Apps limits Defi to selected apps. Open System Settings, remove Defi with −, add it again with +, and pick Override System Protections."
    }
  }

  static func settingsNote(for state: AccessibilityPermissionState) -> LocalizedStringResource? {
    guard AccessibilityPermission.requiresManualGrant, state != .granted else { return nil }
    return switch state {
    case .denied:
      "macOS 27.3+ no longer shows a grant prompt. Open System & App Protection Override, click +, choose Choose App…, pick Defi, click Override System Protections, confirm every warning, then enter your Mac password."
    case .limited:
      "Defi can currently control only selected apps. Open System & App Protection Override, remove Defi with −, add it again with +, and click Override System Protections."
    case .granted:
      nil
    }
  }

  static func menuActionTitle(for state: AccessibilityPermissionState) -> LocalizedStringResource? {
    switch state {
    case .granted:
      nil
    case .limited:
      "Allow Defi to Control All Apps…"
    case .denied:
      AccessibilityPermission.requiresManualGrant
        ? "Set Up System & App Protection Override…"
        : "Grant Accessibility Permission…"
    }
  }
}
