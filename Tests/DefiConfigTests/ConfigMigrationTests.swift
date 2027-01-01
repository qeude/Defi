import Foundation
import Testing

@testable import DefiConfig

struct ConfigMigrationTests {
  @Test
  func `Legacy rule keys become window placements and keep comments`() {
    let source = """
      # my rules
      [[rules]]
      app_id = "float" # keep
      floating = true

      [[rules]]
      app_id = "both"
      floating = true
      force_tiling = true

      [[rules]]
      app_id = "off"
      floating = false
      workspace = "dev"

      [[rules]]
      app_id = "untouched"
      window = "force-tiled"

      """
    #expect(migratingLegacyRuleKeys(in: source) == """
      # my rules
      [[rules]]
      app_id = "float" # keep
      window = "force-floating"

      [[rules]]
      app_id = "both"
      window = "force-tiled"

      [[rules]]
      app_id = "off"
      workspace = "dev"

      [[rules]]
      app_id = "untouched"
      window = "force-tiled"

      """)
    #expect(migratingLegacyRuleKeys(in: "[[rules]]\napp_id = \"a\"\nwindow = \"floating\"\n") == nil)
  }

  @Test
  func `Default modifier and aliases become mod and keep comments`() {
    let source = """
      default_key_modifier = "hyper" # my prefix
      disabled_keys = ["hyper-left", "ctrl-alt-x"]

      [workspaces]
      names = ["dev"]

      # aliases
      [modifier_combinations]
      hyper = "Alt + Cmd + Ctrl"
      meh = "Ctrl + Alt + Shift"

      [keys]
      "hyper-d" = "diagnostic-mark" # mark
      "meh-k" = "toggle-cheatsheet"
      "cmd-j" = "center-column"

      """
    #expect(migratingLegacyModifierKeys(in: source) == """
      mod = "ctrl+alt+cmd" # my prefix
      disabled_keys = ["mod-left", "ctrl-alt-x"]

      [workspaces]
      names = ["dev"]

      [keys]
      "mod-d" = "diagnostic-mark" # mark
      "ctrl-alt-shift-k" = "toggle-cheatsheet"
      "cmd-j" = "center-column"

      """)
  }

  @Test
  func `A default modifier written out keeps the default mod`() throws {
    #expect(migratingLegacyModifierKeys(in: "default_key_modifier = \"ctrl-alt\"\n") == "\n")
    #expect(migratingLegacyModifierKeys(in: "default_key_modifier = \"cmd-shift\"\n") == "mod = \"shift+cmd\"\n")
    #expect(migratingLegacyModifierKeys(in: "mod = \"alt\"\n") == nil)
    #expect(migratingLegacyModifierKeys(in: "mod = \"alt\"\ndefault_key_modifier = \"cmd\"\n") == "mod = \"alt\"\n")
    let migrated = try #require(migratingLegacyModifierKeys(in: "default_key_modifier = \"cmd-shift\"\n"))
    #expect(try Config.decode(Data(migrated.utf8)).keys["mod-left"] == "focus-column left")
  }

  @Test
  func `An alias never becomes a mod that also needs one side of the keyboard`() throws {
    let source = """
      mod = "lctrl+alt"

      [modifier_combinations]
      opt = "alt"

      [keys]
      "opt-d" = "diagnostic-mark"

      """
    let migrated = try #require(migratingLegacyModifierKeys(in: source))
    #expect(try Config.decode(Data(migrated.utf8)).keyOverrides == ["alt-d": "diagnostic-mark"])
  }

  @Test
  func `A renamed shortcut never takes the place of one still to rename`() throws {
    let source = """
      default_key_modifier = "hyper"

      [modifier_combinations]
      hyper = "ctrl+alt+cmd"
      mod = "cmd"

      [keys]
      "hyper-d" = "diagnostic-mark"
      "mod-d" = "center-column"

      """
    let migrated = try #require(migratingLegacyModifierKeys(in: source))
    let keys = try Config.decode(Data(migrated.utf8)).keyOverrides
    #expect(keys["mod-d"] == "diagnostic-mark")
    #expect(keys["cmd-d"] == "center-column")
  }

  @Test
  func `A file from an older version loads with its settings and keeps a copy`() throws {
    let source = """
      default_key_modifier = "hyper"

      [modifier_combinations]
      hyper = "Alt + Cmd + Ctrl"

      [keys]
      "hyper-d" = "diagnostic-mark"

      [[rules]]
      app_id = "calculator" # small
      floating = true

      """
    let url = try temporaryFile(source)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    let copy = try #require(try Config.migrateFile(at: url))

    let config = try Config.load(from: url)
    #expect(config.mod == "ctrl+alt+cmd")
    #expect(config.keys["mod-d"] == "diagnostic-mark")
    #expect(config.rules.first?.window == .forceFloating)
    #expect(try String(contentsOf: copy, encoding: .utf8) == source)
    #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(try Config.migrateFile(at: url) == nil)
  }

  @Test(arguments: [
    "mod = \"alt\"\n[[rules]]\napp_id = \"a\"\nwindow = \"force-tiled\"\n",
    "rules = [{ app_id = \"a\", floating = true }]\n",
    "default_key_modifier = \"hyper\"\n",
  ])
  func `A current file, or one Defi cannot convert, stays as the user wrote it`(source: String) throws {
    let url = try temporaryFile(source)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    #expect(try Config.migrateFile(at: url) == nil)
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 1)
  }

  @Test
  func `A read-only file stays as the user wrote it`() throws {
    let source = "default_key_modifier = \"cmd-shift\"\n"
    let url = try temporaryFile(source)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)

    #expect(try Config.migrateFile(at: url) == nil)
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 1)
  }

  @Test
  func `A linked file is rewritten where it lives and an earlier copy is kept`() throws {
    let url = try temporaryFile("default_key_modifier = \"cmd-shift\"\n")
    let directory = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("mine".utf8).write(to: url.appendingPathExtension("bak"))
    let link = directory.appending(path: "link.toml")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)

    #expect(try Config.migrateFile(at: link)?.lastPathComponent == "config.toml.bak2")

    #expect(try String(contentsOf: url, encoding: .utf8) == "mod = \"shift+cmd\"\n")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == url.path)
    #expect(try String(contentsOf: url.appendingPathExtension("bak"), encoding: .utf8) == "mine")
  }

  private func temporaryFile(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.toml")
    try Data(source.utf8).write(to: url)
    return url
  }
}
