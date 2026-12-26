import Foundation
import Testing
import TOMLDecoder

@testable import DefiConfig

struct LosslessTOMLDocumentTests {
  @Test
  func replacingAOneLineMultilineStringKeepsOnlyTheNewValue() {
    var document = LosslessTOMLDocument("[[rules]]\ntitle = '''it's #1'''\n")
    document.set(table: "rules", key: "title", value: "\"new\"", occurrence: 0)
    #expect(document.render() == "[[rules]]\ntitle = \"new\"\n")

    let following = "app_id = \"example\"\n[layout]\ngaps = 8\n"
    var quoted = LosslessTOMLDocument("[[rules]]\ntitle = '''don't'''' # keep\n" + following)
    quoted.set(table: "rules", key: "title", value: "\"new\"", occurrence: 0)
    #expect(
      quoted.render() == "[[rules]]\ntitle = \"new\" # keep\n" + following,
      "a quote may touch the closing delimiter")

    var continued = LosslessTOMLDocument("[[rules]]\ntitle = \"\"\"it \\\n\"\"\"\n" + following)
    continued.set(table: "rules", key: "title", value: "\"new\"", occurrence: 0)
    #expect(
      continued.render() == "[[rules]]\ntitle = \"new\"\n" + following,
      "a backslash that ends a line escapes nothing on the next one")
  }

  @Test
  func targetedUpdatesKeepCommentsAndUnknownTables() {
    let source =
      "# config comment\n[layout]\ngaps = 8 # keep this\nunknown_option = 4\n[custom]\nvalue = \"keep\"\n[[rules]]\napp_id = \"example\"\n"
    var document = LosslessTOMLDocument(source)
    document.set(table: "", key: "disabled_keys", value: "[\"alt-left\"]")
    document.set(table: "layout", key: "gaps", value: "12")
    document.set(table: "input", key: "focus_follows_mouse", value: "true")
    let result = document.render()

    #expect(result.contains("gaps = 12 # keep this"))
    #expect(result.contains("unknown_option = 4\n[custom]\nvalue = \"keep\""))
    #expect(result.hasSuffix("[input]\nfocus_follows_mouse = true\n"))
  }

  @Test
  func valueKeepsHashesInsideMultilineStrings() {
    let document = LosslessTOMLDocument("[[rules]]\ntitle = '''\nfoo#bar\n'''\nrole = \"x\" # note\n")
    #expect(document.value(table: "rules", key: "title") == "'''\nfoo#bar\n'''")
    #expect(document.value(table: "rules", key: "role") == "\"x\"")
  }

  @Test(arguments: ["layout.monitors.LG", "layout.monitors.\"LG\"", " layout . monitors . 'LG' "])
  func dottedTableEditsTheHeaderHoweverTheFileSpellsIt(header: String) throws {
    var document = LosslessTOMLDocument(
      "[layout]\ndefault_column_width = 0.7\n\n[\(header)]\ndefault_column_width = 0.6\n")
    document.set(table: "layout.monitors.LG", key: "preset_column_widths", value: "[0.3, 0.6]")
    #expect(try Config.decode(Data(document.render().utf8)).layout.monitors == [
      "LG": MonitorLayoutConfig(defaultColumnWidth: 0.6, presetColumnWidths: [0.3, 0.6]),
    ])
    document.set(table: "layout.monitors.LG", key: "default_column_width", value: nil)
    #expect(try Config.decode(Data(document.render().utf8)).layout.monitors == [
      "LG": MonitorLayoutConfig(presetColumnWidths: [0.3, 0.6]),
    ])
    document.removeTable("layout.monitors.LG")
    #expect(document.render() == "[layout]\ndefault_column_width = 0.7\n\n")
  }

  @Test
  func removingAnOverrideKeepsItsInlineComment() {
    var document = LosslessTOMLDocument(
      "[keys]\n\"alt-left\" = \"focus-column left\" # keep note\n")
    document.set(table: "keys", key: "alt-left", value: nil)
    #expect(document.render() == "[keys]\n # keep note\n")
  }

  @Test
  func updatesOnlyTopLevelAssignmentsAfterMultilineValues() {
    var document = LosslessTOMLDocument(
      "[custom]\ntext = \"\"\"\ngaps = 99\n\"\"\"\ngaps = 8\n")

    document.set(table: "custom", key: "gaps", value: "12")

    #expect(document.render() == "[custom]\ntext = \"\"\"\ngaps = 99\n\"\"\"\ngaps = 12\n")
  }

  @Test
  func tableHeaderCommentsAndLiteralKeysRemainParseable() {
    var document = LosslessTOMLDocument(
      "[\"custom#name\"] # keep header comment\n'alt#key' = \"old\" # keep value comment\n")

    document.set(table: "custom#name", key: "alt#key", value: "\"new\"")

    #expect(
      document.render()
        == "[\"custom#name\"] # keep header comment\n'alt#key' = \"new\" # keep value comment\n"
    )
  }

  @Test
  func arrayTableOperationsKeepLeadingCommentsWithTheirRules() {
    var document = LosslessTOMLDocument(
      """
      # first rule
      [[rules]]
      app_id = "first"

      # second rule
      [[rules]] # header note
      app_id = "second"
      title = "before" # inline note
      """)

    document.set(table: "rules", key: "title", value: "\"updated # title\"", occurrence: 1)
    document.moveArrayTable("rules", from: 1, to: 0)
    document.appendArrayTable("rules", values: [("app_id", "\"third\"")])
    document.removeArrayTable("rules", occurrence: 1)
    let result = document.render()

    #expect(
      result.contains(
        "# second rule\n[[rules]] # header note\napp_id = \"second\"\ntitle = \"updated # title\" # inline note\n"
      )
    )
    #expect(result.contains("# first rule") == false)
    #expect(result.contains("[[rules]]\napp_id = \"third\""))
  }

  @Test
  func removingRuleKeepsCommentsBeforeFollowingTable() {
    var document = LosslessTOMLDocument(
      "[[rules]]\napp_id = \"example\"\n\n# layout note\n[layout]\ngaps = 8\n")

    document.removeArrayTable("rules", occurrence: 0)

    #expect(document.render() == "# layout note\n[layout]\ngaps = 8\n")
  }

  @Test
  func missingKeysAreInsertedBeforeCommentsForFollowingTables() {
    var tableDocument = LosslessTOMLDocument(
      "[workspaces]\ndefault = \"main\"\n\n# layout note\n[layout]\ngaps = 8\n")
    tableDocument.set(table: "workspaces", key: "names", value: "[\"main\"]")
    #expect(
      tableDocument.render()
        == "[workspaces]\ndefault = \"main\"\nnames = [\"main\"]\n\n# layout note\n[layout]\ngaps = 8\n"
    )

    var rootDocument = LosslessTOMLDocument("# layout note\n[layout]\ngaps = 8\n")
    rootDocument.set(table: "", key: "disabled_keys", value: "[]")
    #expect(
      rootDocument.render() == "disabled_keys = []\n# layout note\n[layout]\ngaps = 8\n"
    )
  }

  @Test
  func editingAFileWithMixedLineEndingsKeepsTheNextKey() {
    var document = LosslessTOMLDocument("[layout]\r\ngaps = 8\nreserved_top = 10\r\n")
    document.set(table: "layout", key: "gaps", value: "12")
    #expect(document.render() == "[layout]\r\ngaps = 12\r\nreserved_top = 10\r\n")
  }
}
