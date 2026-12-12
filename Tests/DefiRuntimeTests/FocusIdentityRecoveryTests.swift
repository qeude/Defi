import DefiModel
import Testing

@testable import DefiRuntime

struct DaemonPointerFocusRecoveryTests {
  @Test(
    "Native tab replacement keeps displaced command-focus recovery current",
    .bug("https://github.com/qeude/Defi/pull/40#discussion_r3857044752")
  )
  func nativeTabReplacementRebindsDisplacedCommandFocusRecovery() {
    let request = PendingAnimatedFocus(
      windowID: wid(10), previousSelectedWindowID: wid(20), monitorID: mid(1),
      sourceWorkspaceID: WorkspaceID(rawValue: "dev"), commandGeneration: 2,
      focusInputTimestamp: 3, cursorWarpInputTimestamp: nil)
    let recovery = reboundDisplacedPointerFocusRecovery(
      .command(request, timestamp: 4), using: [wid(10): wid(11), wid(20): wid(21)])
    guard case .command(let rebound, _) = recovery else {
      Issue.record("Expected command-focus recovery"); return
    }
    #expect(rebound.windowID == wid(11) && rebound.previousSelectedWindowID == wid(21))
  }
}
