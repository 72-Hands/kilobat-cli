import Foundation

extension CLICommands {
    static let globals: [(String, String, String)] = [
        ("-o, --output <human|json|jsonl>", "KILOBAT_OUTPUT", "Choose an output format"),
        ("--json", "KILOBAT_JSON", "Shorthand for JSON"),
        ("--non-interactive", "KILOBAT_NON_INTERACTIVE", "Never prompt"),
        ("--timeout <duration>", "KILOBAT_TIMEOUT", "Set a deadline, such as 30s or 2m"),
        ("--profile <name>", "KILOBAT_PROFILE", "Select the saved profile for rule commands"),
        ("-q, --quiet", "KILOBAT_QUIET", "Suppress progress and optional diagnostics"),
        ("-v, --verbose", "KILOBAT_VERBOSE", "Show diagnostics. Repeat for more detail"),
        ("--no-color", "KILOBAT_NO_COLOR", "Disable colour"),
        ("-h, --help", "KILOBAT_HELP", "Show help"),
        ("-V, --version", "KILOBAT_VERSION", "Print the version")
    ]

    static func help(topic: [String]) throws -> String {
        if !topic.isEmpty {
            let invocation = CLIInvocation.resolve(topic)
            let children = routes.filter { $0.words.count > topic.count && $0.words.starts(with: topic) }
            if invocation.isAlias && !children.isEmpty {
                return (["Usage: kilobat " + topic.joined(separator: " ") + " <command>", ""] + commandLines(children)).joined(separator: "\n")
            }
            if let route = invocation.route {
                var sections = ["Usage: kilobat " + route.usage, "", route.summary]
                if route.needsYes { sections += ["", "Pass --yes to confirm in non-interactive mode."] }
                if route.writes { sections += ["", "Write options", "  --request-id <id>   Replay a saved receipt for this write",
                                               "  --stdin-json       Read a JSON object with an args array from stdin"] }
                if route.name.hasSuffix(" list") || route.listKey != nil {
                    sections += ["", "List options", "  --cursor <cursor>  Continue from data.next_cursor in JSON"]
                }
                sections += ["", "Use kilobat --help for global options."]
                return sections.joined(separator: "\n")
            }
            guard !children.isEmpty else { throw CLIError("No help for '\(topic.joined(separator: " "))'.", hint: "kilobat --help") }
            return (["Usage: kilobat " + topic.joined(separator: " ") + " <command>", ""] + commandLines(children)).joined(separator: "\n")
        }
        var sections = ["kilobat · Network monitoring and diagnostics for macOS", "",
                        "Usage: kilobat [global options] <command> [arguments]",
                        "       kb [global options] <command> [arguments]",
                        "       kilobat <command> --help", "",
                        "Run kilobat without arguments to open the interactive menu."]
        var group = ""
        for route in routes {
            if route.group != group { group = route.group; sections += ["", group] }
            sections += commandLines([route])
        }
        sections += ["", "Global options"]
        for (flags, env, description) in globals {
            sections += ["  " + flags, "    \(description) (\(env))"]
        }
        sections += ["", "Examples", "  kilobat traffic watch", "  kilobat connection diagnose --output json",
                     "  kilobat usage list --summary --days 7", "",
                     "Piped output defaults to JSON. Watches stream JSONL."]
        return sections.joined(separator: "\n")
    }

    private static func commandLines(_ routes: [CLIRoute]) -> [String] {
        routes.map { route in
            let label = "  " + route.name
            return label + String(repeating: " ", count: max(2, 27 - label.count)) + route.summary
        }
    }

    static func renderHelp(topic: [String]) throws -> String {
        let text = try help(topic: topic)
        let lines = text.components(separatedBy: "\n")
        if topic.isEmpty {
            return ([Terminal.output.heading] + lines.dropFirst().map(KilobatCLI.referenceLine)).joined(separator: "\n")
        }
        return lines.map(KilobatCLI.referenceLine).joined(separator: "\n")
    }

    static func schema(_ topic: [String]) throws -> [String: Any] {
        let commands = routes.filter { $0.words.starts(with: topic) }
        guard !commands.isEmpty else { throw CLIError("No schema for '\(topic.joined(separator: " "))'.", hint: "kilobat schema") }
        return [
            "schema_version": 1,
            "global_options": globals.map { ["usage": $0.0, "environment": $0.1, "description": $0.2] },
            "exit_codes": CLIExit.allCases.map { ["status": $0.rawValue, "code": $0.code] },
            "commands": commands.map { route -> [String: Any] in
                let list = route.name.hasSuffix(" list") || route.listKey != nil
                var data: [String: Any] = ["type": "object"]
                var properties = fields(for: route.name)
                if route.acceptsJSON || route.flags.contains("u") {
                    data["additionalProperties"] = true
                } else {
                    properties["text"] = ["type": "string"]
                }
                if list {
                    properties["next_cursor"] = ["type": ["string", "null"]]
                    if let key = route.listKey {
                        properties[key.isEmpty ? "items" : key] = ["type": "array", "items": [:] as [String: Any]]
                    }
                    if route.flags.contains("a") {
                        properties["items"] = ["type": "array", "items": [:] as [String: Any]]
                    }
                }
                data["properties"] = properties
                return ["command": route.name, "arguments": route.parameters, "description": route.summary,
                        "data": data, "watch": route.streams, "cursor": list, "requires_yes": route.needsYes,
                        "request_id": route.writes && !route.streams && route.name != "awake run",
                        "stdin": route.writes ? ["type": "object", "properties": ["args": ["type": "array", "items": ["type": "string"]]]] as Any : NSNull(),
                        "stdio_protocol": route.name == "mcp" ? "MCP" as Any : NSNull()]
            }
        ]
    }

    /// Stable fields of the standard's product commands and representative network payloads.
    /// Individual report models may add keys, all of which remain available under data.
    private static func fields(for command: String) -> [String: [String: Any]] {
        let description: [String: String]
        switch command {
        case "auth status": description = ["mode": "string", "account_required": "boolean"]
        case "version": description = ["version": "string", "commit": "string", "date": "string"]
        case "doctor":
            description = ["macos": "string", "nettop": "boolean", "app_running": "boolean",
                           "filter_active": "boolean?", "pro": "boolean?", "config_directory": "string",
                           "state_directory": "string", "cache_directory": "string"]
        case "schema": description = ["schema_version": "integer", "commands": "array", "global_options": "array", "exit_codes": "array"]
        case "traffic show", "traffic watch":
            description = ["timestamp": "string", "sampleSeconds": "number", "connected": "boolean", "profile": "string",
                           "downloadBytesPerSecond": "number", "uploadBytesPerSecond": "number", "apps": "array",
                           "budget": "object", "filteringActive": "boolean?"]
        case "radar show", "radar watch":
            description = ["radio": "object", "ssid": "string?", "score": "integer?", "signalNoiseRatio": "integer?"]
        case "history delete", "history forget":
            description = ["action": "string", "host": "string?", "total": "integer", "byApp": "boolean", "removed": "object"]
        case "settings show": description = ["value": "string"]
        case "support-report create": description = ["path": "string", "format": "string"]
        default: description = [:]
        }
        return description.mapValues { kind in
            if kind.hasSuffix("?") { return ["type": [String(kind.dropLast()), "null"]] }
            return ["type": kind]
        }
    }

    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func completion(_ shell: String) throws -> String {
        let roots = Set(routes.compactMap { $0.words.first }).sorted()
        let children = Dictionary(grouping: routes.filter { $0.words.count > 1 }, by: { $0.words[0] })
        let options = globals.flatMap { $0.0.components(separatedBy: ", ").map { String($0.split(separator: " ")[0]) } }
        let groups = roots.joined(separator: " ")
        switch shell {
        case "zsh":
            let cases = children.keys.sorted().map { root in
                "    \(root)) _values 'command' " + children[root, default: []].map { quote($0.words[1]) }.joined(separator: " ") + " ;;"
            }.joined(separator: "\n")
            return """
            #compdef kilobat kb
            _kilobat() {
              if [[ $words[CURRENT] == -* ]]; then
                _values 'option' \(options.map(quote).joined(separator: " "))
              elif (( CURRENT == 2 )); then
                _values 'command' \(groups)
              elif [[ $words[2] == completion ]]; then
                _values 'shell' zsh bash fish
              elif (( CURRENT == 3 )); then
                case $words[2] in
            \(cases)
                esac
              else
                _files
              fi
            }
            compdef _kilobat kilobat kb
            """
        case "bash":
            let cases = (children.map { ($0.key, $0.value.map { $0.words[1] }) } + [("completion", ["zsh", "bash", "fish"])]).sorted { $0.0 < $1.0 }
                .map { "    \($0.0)) COMPREPLY=($(compgen -W \(quote($0.1.joined(separator: " "))) -- \"$cur\")) ;;" }
                .joined(separator: "\n")
            return """
            _kilobat() {
              local cur=${COMP_WORDS[COMP_CWORD]}
              if [[ $cur == -* ]]; then
                COMPREPLY=($(compgen -W '\(options.joined(separator: " "))' -- "$cur")); return
              elif [[ $COMP_CWORD -eq 1 ]]; then
                COMPREPLY=($(compgen -W '\(groups)' -- "$cur")); return
              elif [[ $COMP_CWORD -ne 2 ]]; then
                COMPREPLY=($(compgen -f -- "$cur")); return
              fi
              case ${COMP_WORDS[1]} in
            \(cases)
              esac
            }
            complete -F _kilobat kilobat kb
            """
        case "fish":
            let top = "complete -c kilobat -f -n __fish_use_subcommand -a " + quote(groups)
            let subcommands = children.keys.sorted().flatMap { root in
                children[root, default: []].map {
                    let summary = "'" + $0.summary.replacingOccurrences(of: "'", with: "\\'") + "'"
                    return "complete -c kilobat -f -n '__fish_seen_subcommand_from \(root)' -a \($0.words[1]) -d \(summary)"
                }
            }
            return ([top] + subcommands + ["complete -c kilobat -f -n '__fish_seen_subcommand_from completion' -a 'zsh bash fish'",
                                           "complete -c kb -w kilobat"]).joined(separator: "\n")
        default: throw CLIError("Unsupported shell '\(shell)'. Choose zsh, bash or fish.", hint: "kilobat completion --help")
        }
    }

    static func manPage() -> String {
        let commands = routes.map { ".TP\n\\fB\($0.usage.replacingOccurrences(of: "-", with: "\\-"))\\fR\n\($0.summary)" }.joined(separator: "\n")
        let options = globals.map { ".TP\n\\fB\($0.0.replacingOccurrences(of: "-", with: "\\-"))\\fR\n\($0.2) (\($0.1))." }.joined(separator: "\n")
        return """
        .TH KILOBAT 1
        .SH NAME
        kilobat \\- network monitoring and diagnostics for macOS
        .SH SYNOPSIS
        .B kilobat
        [global options] command [arguments]
        .SH COMMANDS
        \(commands)
        .SH GLOBAL OPTIONS
        \(options)
        .SH OUTPUT
        Piped output defaults to JSON. Watches stream JSONL.
        """
    }
}
