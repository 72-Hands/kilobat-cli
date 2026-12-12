import Darwin
import Foundation

struct CLIOptions {
    var format: CLIFormat?
    var jsonShorthand = false
    var nonInteractive = false
    var timeout: Double?
    var profile: String?
    var quiet = false
    var verbosity = 0
    var noColor = false
    var help = false
    var version = false
    var yes = false
    var requestID: String?
    var jsonBody = false
    var cursor: String?
    var page = false
    var watch = false
    var listKey: String?
    var pageScope = ""

    static func parse(_ arguments: [String], environment: [String: String]) throws -> (Self, [String]) {
        func enabled(_ name: String) -> Bool {
            ["1", "true", "yes", "on"].contains(environment["KILOBAT_" + name]?.lowercased() ?? "")
        }
        func duration(_ value: String) throws -> Double {
            guard let seconds = TraceCLI.seconds(value), seconds.isFinite, seconds <= 86_400 else {
                throw CLIError("Use a timeout such as 500ms, 30s, 2m or 1h (up to 24h).")
            }
            return seconds
        }
        func format(_ value: String) throws -> CLIFormat {
            guard let result = CLIFormat(rawValue: value.lowercased()), result != .legacy else {
                throw CLIError("--output takes human, json or jsonl.")
            }
            return result
        }
        var options = Self()
        options.nonInteractive = enabled("NON_INTERACTIVE")
        options.noColor = enabled("NO_COLOR")
        options.quiet = enabled("QUIET")
        options.verbosity = min(100, max(0, Int(environment["KILOBAT_VERBOSE"] ?? "") ?? (enabled("VERBOSE") ? 1 : 0)))
        options.profile = environment["KILOBAT_PROFILE"]
        options.help = enabled("HELP")
        options.version = enabled("VERSION")
        let envFormat = environment["KILOBAT_OUTPUT"] ?? (enabled("JSON") ? "json" : nil)
        var output = envFormat, timeout = environment["KILOBAT_TIMEOUT"]
        var result: [String] = [], index = 0, explicit = false
        let commandWords = arguments.prefix(while: { $0 != "--" })
        while index < arguments.count {
            let word = arguments[index]
            if word == "--" { result += arguments[index...]; break }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let flag = String(parts.first ?? "")
            func value() throws -> String {
                if parts.count == 2, !parts[1].isEmpty { return String(parts[1]) }
                guard parts.count == 1, index + 1 < arguments.count,
                      !arguments[index + 1].hasPrefix("-") else { throw CLIError("\(flag) needs a value.") }
                index += 1
                return arguments[index]
            }
            switch flag {
            case let legacyOutput where ["-o", "--output"].contains(legacyOutput) && result.first == "support-report" &&
                (parts.count == 1 && index + 1 < arguments.count && CLIFormat(rawValue: arguments[index + 1]) == nil):
                // Before global --output, this command used the spelling for a filename.
                result += [word, try value()]
            case "-o", "--output": output = try value(); explicit = true; options.jsonShorthand = false
            case "--json":
                output = "json"
                options.jsonShorthand = !explicit
            case "--timeout": timeout = try value()
            case "--profile": options.profile = try value()
            case "--non-interactive": options.nonInteractive = true
            case "--no-color": options.noColor = true
            case "--quiet" where commandWords.contains("awake") && index + 1 < arguments.count && Int(arguments[index + 1]) != nil:
                result += [word, arguments[index + 1]]; index += 1
            case "-q", "--quiet": options.quiet = true
            case "-v", "--verbose": options.verbosity += 1
            case let compact where compact.hasPrefix("-v") && compact.dropFirst().allSatisfy({ $0 == "v" }):
                options.verbosity += compact.count - 1
            case "-h", "--help": options.help = true
            case "-V", "--version": options.version = true
            case "--yes": options.yes = true
            case "--request-id": options.requestID = try value()
            case "--cursor": options.cursor = try value()
            case "--stdin-json" where !commandWords.contains("agent-event") && !commandWords.starts(with: ["agents", "record"]):
                options.jsonBody = true
            default: result.append(word)
            }
            index += 1
        }
        options.format = try output.map(format)
        options.timeout = try timeout.map(duration)
        options.nonInteractive = options.nonInteractive || isatty(STDIN_FILENO) == 0
        return (options, result)
    }
}

struct CLIInvocation {
    let route: CLIRoute?
    let original: String?
    let rest: [String]
    let name: String
    var isAlias: Bool { original != nil }

    static func resolve(_ words: [String]) -> Self {
        guard let head = words.first else { return Self(route: nil, original: nil, rest: [], name: "") }
        if head == "doctor", words.count > 1 {
            let route = CLICommands.routes.first { $0.name == "connection check" }
            return Self(route: route, original: head, rest: words, name: "connection check")
        }
        if let route = CLICommands.routes.first(where: { words.starts(with: $0.words) }) {
            let rest = Array(words.dropFirst(route.words.count))
            let watchable: Set<String> = ["traffic show", "radar show", "agents list", "route run"]
            if watchable.contains(route.name), rest.contains("--watch"),
               let watch = CLICommands.routes.first(where: { $0.name == route.words[0] + " watch" }) {
                return Self(route: watch, original: nil, rest: rest.filter { $0 != "--watch" }, name: watch.name)
            }
            return Self(route: route, original: nil, rest: rest, name: route.name)
        }
        let tail = Array(words.dropFirst())
        let next = tail.first
        let name: String?
        switch head {
        case "watch": name = "traffic watch"
        case "dns" where next == nil: name = "dns show"
        case "dns" where !["auto", "exclude", "include", "fallback", "fastest"].contains(next ?? ""): name = "dns update"
        case "wifi" where next == nil: name = "wifi show"
        case "wifi" where ["on", "off", "restart", "disconnect"].contains(next ?? ""): name = "wifi update"
        case "airdrop" where next == nil: name = "airdrop show"
        case "airdrop" where ["everyone", "contacts", "off"].contains(next ?? ""): name = "airdrop update"
        case "profile": name = tail.isEmpty ? "profiles list" : "profiles update"
        case "limit": name = tail.isEmpty ? "budget show" : "budget update"
        case "quota" where tail.contains("--remove"): name = "quotas delete"
        case "quota" where tail.isEmpty: name = "quotas list"
        case "quota" where !tail.contains("--list"): name = "quotas update"
        case "pack" where next == nil: name = "packs list"
        case "protect" where next == nil: name = "protection show"
        case "stream" where next == nil || next?.hasPrefix("-") == true: name = "stream show"
        case "cloud-gaming" where next == nil: name = "cloud-gaming show"
        case "settings": name = tail.isEmpty ? "settings list" : tail.count == 1 ? "settings show" : "settings update"
        case "updaters" where next != nil: name = "updaters update"
        case "local" where next == nil || next == "--quick": name = "local run"
        default: name = nil
        }
        if let name, let route = CLICommands.routes.first(where: { $0.name == name }) {
            return Self(route: route, original: head, rest: words, name: name)
        }
        // Legacy options can occur before a positional argument, such as trace <host> --watch.
        let routes = CLICommands.routes.filter { $0.handler.first == head }.sorted { $0.handler.count > $1.handler.count }
        let route = routes.first { route in
            route.handler.dropFirst().allSatisfy { part in
                part.hasPrefix("--") ? tail.contains(part) : words.starts(with: route.handler.prefix(while: { !$0.hasPrefix("--") }))
            }
        }
        if let route {
            let spelling = route.handler.prefix(while: { !$0.hasPrefix("--") }).joined(separator: " ")
            return Self(route: route, original: spelling, rest: words, name: route.name)
        }
        return Self(route: nil, original: nil, rest: words, name: head)
    }

    func selectedFormat(_ options: CLIOptions, versionFlag: Bool = false) -> CLIFormat {
        let args = rest.prefix(while: { $0 != "--" })
        if versionFlag && options.format == nil { return .human }
        if name == "mcp" || (name == "awake run" && rest.contains("--")) || (name == "agents record" && isAlias && options.format == nil) {
            return .legacy
        }
        if (args.contains("--csv") && options.format == nil) || (name == "roams list" && args.contains("--text")) { return .legacy }
        if (name == "completion" || name == "dns export") && options.format == nil { return .human }
        if options.jsonShorthand, (isAlias || Self.sharedLegacyPaths.contains(name)), route?.acceptsJSON == true {
            return .legacy
        }
        if let format = options.format {
            return format == .json && route?.streams == true ? .jsonl : format
        }
        // Keep previously published output contracts only on their historical spellings.
        if isAlias && Self.oldPipeOutput.contains(rest.first ?? "") { return .legacy }
        if Self.sharedLegacyPaths.contains(name) && Terminal.piped { return .legacy }
        if route?.streams == true && Terminal.piped { return .jsonl }
        return Terminal.piped ? .json : .human
    }

    func handlerArguments(options: CLIOptions, format: CLIFormat, body: [String]? = nil) throws -> [String] {
        guard let route else { return rest }
        var args = rest
        if !isAlias {
            let parameters = body ?? rest
            try validate(parameters, for: route)
            args = route.handler + parameters
            if name == "quotas delete" { args += ["--remove"] }
            if name == "support-report create",
               let index = args.firstIndex(of: "--file") { args[index] = "--output" }
        }
        if name == "agents record", options.verbosity > 0 { args.insert("--verbose", at: 1) }
        if let profile = options.profile, ["rules", "allow", "block", "reset"].contains(args.first ?? "") {
            args += ["--profile", profile]
        }
        let machine = format == .json || format == .jsonl
        if machine && (args.contains("--csv") || args.contains("--text")) {
            throw CLIError("Choose the export flag or the JSON output format.")
        }
        let legacyJSON = format == .legacy && (options.jsonShorthand || options.format == .json ||
            (Terminal.piped && Self.oldPipeJSON.contains(args.first ?? "")) ||
            (Terminal.piped && name.hasPrefix("history ")))
        if route.acceptsJSON && (machine || legacyJSON), !args.contains("--csv"), !args.contains("--text") {
            let boundary = args.firstIndex(of: "--") ?? args.endIndex
            args.insert("--json", at: boundary)
        }
        if name == "usage list", !args.contains("--csv"), !options.jsonShorthand,
           options.format == nil, Terminal.piped, !args.contains("--summary"), isAlias {
            args += ["--summary"]
        }
        return args
    }

    /// A canonical read cannot fall through to a different action of a legacy handler.
    private func validate(_ args: [String], for route: CLIRoute) throws {
        let invalid: Bool
        switch route.name {
        case "rules list": invalid = !args.isEmpty
        case "settings show", "profiles update", "dns update": invalid = args.count != 1
        case "settings update": invalid = args.count != 2
        case "wifi update": invalid = args.count != 1 || !["on", "off", "restart", "disconnect"].contains(args.first ?? "")
        case "airdrop update": invalid = args.count != 1 || !["everyone", "contacts", "off"].contains(args.first ?? "")
        case "updaters update": invalid = args.count != 1 || !["on", "off"].contains(args.first ?? "")
        case "budget update": invalid = args.isEmpty
        case "quotas update": invalid = args.contains("--remove") || args.contains("--list")
        case "games list": invalid = !args.isEmpty
        default: invalid = route.parameters.isEmpty && !args.isEmpty
        }
        if invalid { throw CLIError("Use kilobat \(route.usage).") }
    }

    // These unchanged routes already had a raw --json contract.
    static let sharedLegacyPaths: Set<String> = ["history forget", "blocklists update"]

    // Compatibility for scripts using pre-standard spellings. All new routes negotiate output
    // through selectedFormat, including commands without a native JSON payload.
    private static let oldPipeJSON: Set<String> = [
        "status", "watch", "bandwidth", "access-policy", "approvals", "diagnose", "scan", "radar", "speedtest", "rules",
        "destinations", "devices", "interfaces", "http-check", "wifi", "channels", "networks", "health-history", "wakes",
        "settings", "sessions", "agent-log", "why", "conditions", "stutter", "airdrop", "bluetooth", "updaters", "uploads",
        "ip", "speed-compare", "lan-test", "plan", "router", "service-speed", "week", "games", "starlink", "credit", "household",
        "down", "restrictions", "protect", "stream", "pack", "hotspot", "verdict", "local", "explain", "cloud-gaming", "smarthome",
        "wired", "shares", "macos", "path", "blocklists", "connections", "new-apps", "calls", "remote", "report", "dns", "portal"
    ]
    private static let oldPipeOutput = oldPipeJSON.union([
        "scope", "remember-network", "domain-exception", "blocklist", "ask-destinations", "block-host", "unblock-host",
        "approve", "deny", "remove-connection-rule", "blocked-history", "router-counters", "connection-rule", "connection-rules",
        "signature", "discover", "bonjour", "capture", "wake", "trace", "dns-benchmark", "dns-profile", "outages", "speed-history",
        "spots", "scan-history", "route-history", "awake", "quota", "limit", "history", "overlay", "proxy", "vpn", "support-report",
        "low-latency", "quit", "profile", "allow", "block", "reset"
    ])
}
