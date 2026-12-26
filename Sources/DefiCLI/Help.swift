import DefiModel
import Foundation

enum Help {
  static let overview = """
    usage: defi [options] <command> [arguments]

    Control a running Defi from the terminal. Every shortcut command also runs here.

    commands:
      <layout command>    focus-column right, workspace dev, set-column-width 50%...
      list-windows        managed windows; --json adds frames and visibility
      list-workspaces     workspaces per display; --json adds columns and geometry
      status              Defi's state; --json for a stable report
      wait-idle [s]       return once windows stop moving
      place-window        put a window in an exact column, stack, or floating frame
      subscribe           print one JSON event per line as Defi changes
      commands            list the commands you can bind or send (--json for the catalog)
      help <command>      describe one command
      version             CLI and daemon versions
      doctor              check permissions, versions, config, and conflicts
      config              read and change config.toml, workspaces included
      completions         print a zsh, bash, or fish completion script
      service             enable|disable|start|stop|restart|status
      triage              investigate a problem with an agent
      uninstall --purge   remove Defi's data from this Mac

    options (before the command):
      --monitor <n>       run on display n (1-based, as list-workspaces numbers them)
      --window <id>       run a layout edit on this window without moving focus; not with --monitor
      --json              print JSON on stdout, errors included
      --wait              after the command, wait until windows settle
      --timeout <s>       for --wait and wait-idle (default 5, at most 60)
      --socket <path>     the daemon's socket ($DEFI_SOCKET)
      -h, --help          this help, or help for the command that follows
      --version           print versions

    exit status: 0 done, 1 Defi refused or failed, 2 bad usage, 3 Defi not running, 4 timed out.

    examples:
      defi focus-column right --wait
      defi --window 1234 set-column-width 50%
      defi place-window focused column dev 1
      defi list-windows --json
      defi subscribe --event focus-changed
    """

  static func run(_ arguments: [String]) throws {
    guard let name = arguments.first else {
      print(overview)
      return
    }
    guard arguments.count == 1 else { throw CLIFailure.usage("expected help [<command>]") }
    guard let spec = verbSpec(named: name) else {
      if clientCommands.contains(name) {
        print(overview)
        return
      }
      var failure = CLIFailure(code: "unknown-command", message: "unknown command '\(name)'", remedy: "defi commands")
      failure.suggestions = verbSuggestions(for: name, among: verbSpecs.map(\.name) + clientCommands)
      throw failure
    }
    print("usage: defi \(spec.name)\(spec.usage.isEmpty ? "" : " \(spec.usage)")")
    print("")
    print(spec.summary)
    if case .keywords(let values) = spec.argument, spec.usage.hasPrefix("<") {
      print("")
      print("arguments: \(values.joined(separator: ", "))")
    }
    if !spec.isDaemonVerb {
      print("")
      print("A layout command: bind it in config.toml [keys], or run it with --monitor, --window, and --wait.")
    }
  }

  struct CatalogEntry: Encodable {
    let name: String
    let usage: String
    let summary: String
    let category: String
    let layout: Bool
    let bindable: Bool
    let json: Bool
    let values: [String]
  }

  static func catalog() -> [CatalogEntry] {
    verbSpecs.map { spec in
      var values: [String] = []
      if case .keywords(let keywords) = spec.argument { values = keywords }
      return CatalogEntry(
        name: spec.name, usage: spec.usage, summary: spec.summary, category: categoryName(spec.category),
        layout: !spec.isDaemonVerb, bindable: spec.isConfigurable, json: spec.acceptsJSON, values: values)
    }
  }

  static func listCommands(json: Bool) throws {
    if json {
      Output.printEncoded(catalog())
      return
    }
    for category in CommandCategory.allCases {
      let specs = verbSpecs.filter { $0.category == category }
      guard !specs.isEmpty else { continue }
      print(categoryTitle(category))
      let width = specs.map(\.name.count).max() ?? 0
      for spec in specs {
        print("  \(spec.name.padding(toLength: width, withPad: " ", startingAt: 0))  \(spec.summary)")
      }
      print("")
    }
    print("Run defi help <command> for its arguments.")
  }

  static func categoryName(_ category: CommandCategory) -> String {
    switch category {
    case .column: "column"
    case .window: "window"
    case .workspace: "workspace"
    case .monitor: "monitor"
    case .size: "size"
    case .floating: "floating"
    case .other: "other"
    }
  }

  private static func categoryTitle(_ category: CommandCategory) -> String {
    switch category {
    case .column: "Columns"
    case .window: "Windows"
    case .workspace: "Workspaces"
    case .monitor: "Displays"
    case .size: "Size"
    case .floating: "Floating"
    case .other: "Other"
    }
  }
}

enum Completions {
  static func script(for shell: String) throws -> String {
    let names = Set(verbSpecs.map(\.name) + clientCommands).sorted()
    let values = verbSpecs.compactMap { spec -> (String, [String])? in
      guard case .keywords(let keywords) = spec.argument else { return nil }
      return (spec.name, keywords)
    }
    switch shell {
    case "zsh":
      let cases = values.map { "    \($0.0)) compadd -- \($0.1.joined(separator: " ")) ;;" }.joined(separator: "\n")
      return """
        #compdef defi
        _defi() {
          if (( CURRENT == 2 )); then
            compadd -- \(names.joined(separator: " "))
            return
          fi
          case $words[2] in
        \(cases)
            help) compadd -- \(names.joined(separator: " ")) ;;
            completions) compadd -- zsh bash fish ;;
            config) compadd -- path check get set unset edit workspace ;;
            service) compadd -- enable disable start stop restart status ;;
          esac
        }
        compdef _defi defi
        """
    case "bash":
      let cases = values.map { "    \($0.0)) words=\"\($0.1.joined(separator: " "))\" ;;" }.joined(separator: "\n")
      return """
        _defi() {
          local current=${COMP_WORDS[COMP_CWORD]} words
          if (( COMP_CWORD == 1 )); then
            words="\(names.joined(separator: " "))"
          else
            case ${COMP_WORDS[1]} in
        \(cases)
            help) words="\(names.joined(separator: " "))" ;;
            completions) words="zsh bash fish" ;;
            config) words="path check get set unset edit workspace" ;;
            service) words="enable disable start stop restart status" ;;
            esac
          fi
          COMPREPLY=($(compgen -W "$words" -- "$current"))
        }
        complete -F _defi defi
        """
    case "fish":
      var lines = ["complete -c defi -f"]
      for spec in verbSpecs {
        let summary = spec.summary.replacingOccurrences(of: "'", with: "\\'")
        lines.append("complete -c defi -n __fish_use_subcommand -a \(spec.name) -d '\(summary)'")
      }
      for name in clientCommands {
        lines.append("complete -c defi -n __fish_use_subcommand -a \(name)")
      }
      for (name, keywords) in values {
        lines.append("complete -c defi -n '__fish_seen_subcommand_from \(name)' -a '\(keywords.joined(separator: " "))'")
      }
      lines.append("complete -c defi -n '__fish_seen_subcommand_from completions' -a 'zsh bash fish'")
      lines.append("complete -c defi -n '__fish_seen_subcommand_from config' -a 'path check get set unset edit workspace'")
      lines.append("complete -c defi -n '__fish_seen_subcommand_from service' -a 'enable disable start stop restart status'")
      return lines.joined(separator: "\n")
    default:
      throw CLIFailure.usage("expected completions zsh|bash|fish")
    }
  }
}
