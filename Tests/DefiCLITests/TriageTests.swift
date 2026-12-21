import Foundation
import Testing

@testable import DefiCLI

struct TriageTests {
  @Test
  func parsesTriageWithoutAnAgent() throws {
    let options = try Options(arguments: ["triage"])

    #expect(options.triage)
    #expect(options.triageAgent == nil)
    #expect(options.command.isEmpty)
  }

  @Test(arguments: ["codex", "gemini", "/opt/bin/agent"])
  func parsesTriageWithAnyAgentAndSocket(agent: String) throws {
    let options = try Options(arguments: ["--socket", "/tmp/x.sock", "triage", "--agent", agent])

    #expect(options.triage)
    #expect(options.triageAgent == agent)
    #expect(options.socketURL.path == "/tmp/x.sock")
  }

  @Test(arguments: [
    ["triage", "--agent", ""],
    ["triage", "--agent", "--help"],
    ["triage", "--agent"],
    ["triage", "extra"],
    ["triage", "--agent", "claude", "extra"],
  ])
  func rejectsInvalidTriageForms(arguments: [String]) {
    #expect(throws: CLIError.usage) {
      try Options(arguments: arguments)
    }
  }

  @Test(arguments: [
    // A requested agent is used only when installed.
    ("codex", ["claude", "codex"], false, TriageAgentChoice.use("codex")),
    ("codex", ["claude"], true, .requestedMissing("codex")),
    ("claude", [], true, .requestedMissing("claude")),
    // A single installed agent is used without asking; none falls back to pasting.
    (nil, ["codex"], false, .use("codex")),
    (nil, [], false, .noneInstalled),
    // A terminal always asks, so another agent can be named.
    (nil, [], true, .ask([])),
    (nil, ["codex"], true, .ask(["codex"])),
    (nil, ["claude", "codex"], true, .ask(["claude", "codex"])),
    // Without a terminal, two installed agents fail.
    (nil, ["claude", "codex"], false, .needsTerminal),
  ] as [(String?, [String], Bool, TriageAgentChoice)])
  func selectsTheTriageAgent(
    requested: String?, installed: [String], isInteractive: Bool, expected: TriageAgentChoice
  ) {
    #expect(selectTriageAgent(requested: requested, installed: installed, isInteractive: isInteractive) == expected)
  }

  @Test
  func rendersContextForARunningDaemon() {
    let text = renderTriageContext(context(daemon: .running(status: "running session=active version=0.6.0+12")))

    #expect(text.contains("- CLI version: 0.6.0+12"))
    #expect(text.contains("- macOS: Version 26.0 (Build 25A1)"))
    #expect(text.contains("- Architecture: arm64"))
    #expect(text.contains("only the version of the `defi` that ran `defi triage`"))
    #expect(text.contains("Running. `defi status` printed:"))
    #expect(text.contains("running session=active version=0.6.0+12"))
    #expect(text.contains("- Config: `/Users/me/.config/defi/config.toml`"))
    #expect(text.contains(
      """
      `defi doctor` printed:

      ```
      ok   daemon         Defi is running
      fail accessibility  denied
                          remedy: System Settings
      ```
      """))
  }

  @Test
  func rendersContextForAStoppedDaemon() {
    let text = renderTriageContext(context(daemon: .stopped(reason: "connect failed: 2")))

    #expect(text.contains("Not running or not reachable: connect failed: 2"))
    #expect(!text.contains("`defi status` printed"))
  }

  @Test
  func promptPointsAtContextThenCarriesThePlaybook() {
    let bundled = renderTriagePrompt(contextPath: "/s/context.md", playbook: "# Playbook body")
    #expect(bundled.contains("`/s/context.md`"))
    #expect(bundled.hasSuffix("# Playbook body\n"))

    let remote = renderTriagePrompt(contextPath: "/s/context.md", playbook: nil)
    #expect(remote.contains(Triage.playbookURL))
  }

  private func context(daemon: DaemonState) -> TriageContext {
    TriageContext(
      generatedAt: Date(timeIntervalSince1970: 0),
      cliVersion: "0.6.0+12",
      cliPath: "/Applications/Defi.app/Contents/MacOS/defi",
      daemon: daemon,
      doctor: Doctor.report([
        Doctor.Check(name: "daemon", status: "ok", detail: "Defi is running"),
        Doctor.Check(name: "accessibility", status: "fail", detail: "denied", remedy: "System Settings"),
      ]),
      macOS: "Version 26.0 (Build 25A1)",
      architecture: "arm64",
      paths: [("Config", "/Users/me/.config/defi/config.toml")])
  }
}
