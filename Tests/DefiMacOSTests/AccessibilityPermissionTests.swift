import Testing
@testable import DefiMacOS

struct AccessibilityPermissionTests {
  @Test
  func fullControlIsGranted() {
    #expect(
      AccessibilityPermission.resolve(processTrusted: true, allApplicationsTrusted: true)
        == .granted
    )
  }

  @Test
  func scopedChooseAppsAccessIsLimited() {
    #expect(
      AccessibilityPermission.resolve(processTrusted: true, allApplicationsTrusted: false)
        == .limited
    )
  }

  @Test
  func missingAccessIsDenied() {
    #expect(
      AccessibilityPermission.resolve(processTrusted: false, allApplicationsTrusted: false)
        == .denied
    )
  }

  @Test
  func resolvesMacOS273TrustOptionsAtRuntime() {
    if #available(macOS 27.3, *) {
      #expect(AccessibilityPermission.hasScopedPermissionOptions)
    }
  }
}
