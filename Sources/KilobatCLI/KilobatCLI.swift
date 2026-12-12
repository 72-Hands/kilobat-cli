import Foundation
import Darwin
import KilobatCore

@main
struct KilobatCLI {
    @MainActor static func main() async {
        LocalFiles.movesUnreadableAside = false
        // English whatever the Mac's language: scripts and agents parse what the CLI and MCP server print from KilobatCore.
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain(defaults.volatileDomain(forName: UserDefaults.argumentDomain).merging(["AppleLanguages": ["en"]]) { $1 }, forName: UserDefaults.argumentDomain)
        let raw = CommandLine.arguments.dropFirst()
        let options = raw.prefix { $0 != "--" }
        let args = options.filter { $0 != "--no-color" } + Array(raw.dropFirst(options.count))
        do {
            try await run(args)
            if LocalFiles.refusedWrites > 0 {
                throw CLIError("Nothing was changed. A newer Kilobat saved preferences.json.",
                               title: "Update required", code: "newer_preferences", suggestion: "kilobat update")
            }
        } catch {
            let status: Int32 = 1
            let text = errorText(error, command: args.first, style: Terminal.diagnostic, status: status)
            FileHandle.standardError.write(Data((text + "\n").utf8))
            exit(status)
        }
    }

    static func errorText(_ error: Error, command: String?, style: TerminalStyle, status: Int32) -> String {
        let detail = error as? CLIError
        let known = commands.first { $0.name == command }?.name
        let hint = known.map { "kilobat \($0) --help" } ?? "kilobat --help"
        return style.error(title: detail?.title ?? "Command failed", message: error.localizedDescription,
                           suggestion: detail?.suggestion ?? hint, code: detail?.code ?? "command_failed", status: status)
    }

    @MainActor static func run(_ arguments: [String]) async throws {
        var args = arguments
        guard let command = args.first else {
            if Terminal.interactive { await menu(showMark: true) }
            else { print(Terminal.output.wordmark + "\n\n" + quickHelp(includeHeading: false)) }
            return
        }
        // Flags after the delimiter belong to the command that awake runs.
        let flags = args.prefix { $0 != "--" }
        if command == "help" || command == "--help" || command == "-h" {
            if flags.contains("--all") { print(referenceHelp()) }
            else if command == "help", let topic = flags.dropFirst().first, !["--help", "-h"].contains(topic) {
                print(try commandHelp(topic))
            } else { print(quickHelp()) }
            return
        }
        if flags.dropFirst().contains(where: { ["--help", "-h"].contains($0) }) {
            print(try commandHelp(command))
            return
        }
        // Like `mo status | jq`: piped output switches to JSON so scripts never parse the human layout.
        if Terminal.piped, ["status", "watch", "bandwidth", "access-policy", "approvals", "diagnose", "scan", "radar", "speedtest", "rules", "destinations", "devices", "interfaces", "http-check", "wifi", "channels", "networks", "health-history", "wakes", "settings", "sessions", "agent-log", "why", "conditions", "stutter", "airdrop", "bluetooth", "updaters", "uploads", "ip", "speed-compare", "lan-test", "plan", "router", "service-speed", "week", "games", "starlink", "credit", "household", "down", "restrictions", "protect", "stream", "pack", "hotspot", "verdict", "local", "explain", "cloud-gaming", "smarthome", "wired", "shares", "macos", "path", "blocklists", "connections", "new-apps", "calls", "remote"].contains(command), !args.contains("--json"), !args.contains("--csv") {
            args.append("--json")
        }
        if Terminal.piped, !args.contains("--json"), (command == "portal" && args.count == 1) || (command == "dns" && args.dropFirst().first == "fastest") { args.append("--json") }
        // A piped report gets the compact JSON summary unless a format was chosen; raw samples can run to megabytes.
        if Terminal.piped, command == "report", !args.contains("--json"), !args.contains("--csv") { args += args.dropFirst().first == "compare" ? ["--json"] : ["--summary", "--json"] }
        switch command {
        case "blocklist", "domain-exception", "remember-network", "scope": try await PolicyCLI.run(args)
        case "blocklists", "ask-destinations", "connections", "new-apps": try await FirewallMoreCLI.run(args)
        case "bandwidth", "access-policy", "block-host", "unblock-host", "approvals", "approve", "deny": try await FirewallCLI.run(args)
        case "remove-connection-rule", "blocked-history", "http-check", "router-counters", "connection-rule", "connection-rules", "signature", "discover", "bonjour", "capture", "wake", "destinations", "devices", "interfaces", "trace", "dns-benchmark", "dns-profile", "lan-test", "outages", "speed-history", "spots", "scan-history", "route-history", "ip", "speed-compare": try await ExpertCLI.run(args)
        case "diagnose", "scan", "radar", "speedtest", "dns": try await DiagnosticsCLI.run(args)
        case "awake", "sessions", "why", "conditions", "path": try await AwakeCLI.run(args)
        case "limit", "quota": try await QuotaCLI.run(args)
        case "pack": try await PackCLI.run(args)
        case "updaters": try await UpdatersCLI.run(args)
        case "uploads": try await UploadsCLI.run(args)
        case "agent-event": await AgentCLI.run(args)
        case "agent-log": try await AgentLogCLI.run(args)
        case "history": try await HistoryCLI.run(Array(args.dropFirst()))
        case "protect": try await ProtectCLI.run(args)
        case "verdict": try await VerdictCLI.run(args)
        case "overlay": try await OverlayCLI.run(args)
        case "games": try await GamesCLI.run(args)
        case "proxy", "vpn": try await ProxyCLI.run(args)
        case "calls": try CallsCLI.run(args)
        case "remote": try RemoteCLI.run(args)
        case "stream": try await StreamCLI.run(args)
        case "cloud-gaming": try await CloudGamingCLI.run(args)
        case "household": try await HouseholdCLI.run(args)
        case "smarthome": try await SmartHomeCLI.run(args)
        case "down": try await DownCLI.run(args)
        case "restrictions": try RestrictionsCLI.run(args)
        case "explain": try await ExplainCLI.run(args)
        case "portal": try await PortalCLI.run(args)
        case "plan": try PlanCLI.run(args)
        case "router": try await RouterCLI.run(args)
        case "service-speed": try await ServiceSpeedCLI.run(args)
        case "hotspot": try await HotspotCLI.run(args)
        case "week": try WeekCLI.run(args)
        case "credit": try CreditCLI.run(args)
        case "wifi", "channels", "networks", "health-history", "wakes", "support-report", "settings", "low-latency", "quit": try await WiFiCLI.run(args)
        case "stutter", "airdrop", "bluetooth": try await NearbyCLI.run(args)
        case "local": try await LocalCLI.run(args)
        case "wired", "shares", "macos": try await MacCLI.run(args)
        case "starlink": try await StarlinkCLI.run(args)
        case "completion":
            guard args.count <= 2 else { throw CLIError("Use completion [zsh|bash|fish].") }
            let shell = args.count == 2 ? args[1] : URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "zsh").lastPathComponent
            print(try completionScript(shell))
            if isatty(STDOUT_FILENO) == 1 {
                let setup = ["zsh": "echo 'source <(kilobat completion zsh)' >> ~/.zshrc", "bash": "echo 'source <(kilobat completion bash)' >> ~/.bashrc", "fish": "kilobat completion fish > ~/.config/fish/completions/kilobat.fish"][shell] ?? ""
                FileHandle.standardError.write(Data("\n# Enable it with:\n#   \(setup)\n".utf8))
            }
        case "update":
            try allow(args, [])
            let current = await CommandLineTool.installed()
            if let app = CommandLineTool.appCopy() {
                // The app's copy updates with every app update, so linking it is the lasting fix.
                if current?.source == .app { print("kilobat comes with Kilobat.app and updates with it. This is version \(version)."); return }
                let folder = try await CommandLineTool.link(to: app, replacing: current)
                let linked = await CommandLineTool.version(of: app) ?? "unknown"
                print("kilobat and kb in \(folder) now use Kilobat.app's copy (version \(linked)), which updates with the app.")
                return
            }
            let path = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
            guard path.contains("/Cellar/") else {
                print("This copy was not installed with Homebrew.")
                print("Download the latest CLI from https://kilobat.app, or install with: brew install seifip/kilobat/kilobat")
                return
            }
            let brew = Process(); brew.executableURL = URL(fileURLWithPath: "/usr/bin/env"); brew.arguments = ["brew", "upgrade", "kilobat"]
            try brew.run(); brew.waitUntilExit()
            if brew.terminationStatus != 0 { throw CLIError("brew upgrade kilobat failed.") }
        case "--version", "version": try allow(args, []); print("Kilobat \(version)")
        case "mcp":
            guard args.count == 1 else { throw CLIError("Use mcp with no arguments. It speaks the Model Context Protocol on stdin/stdout.") }
            await MCPCLI.serve()
        case "menu": try allow(args, []); await menu()
        case "status", "watch":
            let valid = Set(["--watch", "--json"])
            guard args.dropFirst().allSatisfy({ valid.contains($0) }) else { throw CLIError("Use status [--watch] [--json].") }
            try await status(watch: command == "watch" || args.contains("--watch"), json: args.contains("--json"))
        case "profile":
            let store = TrafficStore(startMonitoring: false)
            guard args.count <= 2 else { throw CLIError("Use profile [essentials|work|unrestricted|<your profile>].") }
            if args.count == 1 {
                for profile in NetworkProfile.allCases {
                    print("\(store.preferences.profile == profile ? Terminal.live : Terminal.pending) \(profile.cliName)  \(store.preferences.behaviourSummary(for: profile))")
                }
            } else {
                let profile = try selectProfile(args[1], in: store)
                print("\(Terminal.done) \(profile.title) profile selected. UI updates on the next sample.")
                print("  Rules are saved; enforcement requires the open app and its active signed filter.")
            }
        case "allow", "block", "reset":
            // --developer: the rule covers everything signed by the app's Team ID, helpers that appear later included.
            let developer = args.contains("--developer")
            let store = TrafficStore(startMonitoring: false)
            let options = try ruleOptions(args.filter { $0 != "--developer" }, command: command)
            guard var id = options.id else { throw CLIError("Use \(command) <bundle-id|process:name|team:<Team ID>> [--developer] [--profile name]\(command == "reset" ? "" : " [--minutes 1…1440]").") }
            if developer, DeveloperRule.team(id) == nil { id = try FirewallCLI.developerKey(for: id) }
            let profile = options.profile ?? store.preferences.profile
            if command == "reset" {
                guard options.minutes == nil else { throw CLIError("reset takes no --minutes.") }
                print(store.removeRule(id, in: profile)
                    ? "\(Terminal.done) Removed the rule for \(id) in \(profile.title). It now follows the default: \(store.preferences.newAppsMode(for: profile).rawValue)."
                    : "No rule for \(id) in \(profile.title).")
                return
            }
            try saveAppRule(id, allowed: command == "allow", minutes: options.minutes, profile: profile, in: store)
            print("\(Terminal.done) Saved \(command) rule for \(id) in \(profile.title)\(options.minutes.map { " for \($0) minutes" } ?? "").")
            print("  Enforcement requires the open app and its active signed filter.")
        case "rules" where args.count > 1 && ["add", "remove"].contains(args[1]):
            try FirewallCLI.rules(args)
        case "rules":
            let store = TrafficStore(startMonitoring: false)
            let options = try ruleOptions(args, command: command)
            guard options.id == nil, options.minutes == nil else { throw CLIError("Use rules [--profile name] [--json].") }
            let profile = options.profile ?? store.preferences.profile
            if args.contains("--json") { print(String(decoding: try rulesJSON(store, profile: profile, app: await WiFiCLI.connection()), as: UTF8.self)); return }
            print("\(profile.rawValue)\(profile == store.preferences.profile ? " (active)" : "") \(Terminal.dot) saved access rules")
            if profile == .unrestricted { print("Unrestricted allows every app; its rules apply only after switching to Essentials or Work."); return }
            let rules = store.preferences.rules[profile.rawValue] ?? [:]
            print("Apps without a rule: \(store.preferences.newAppsMode(for: profile).rawValue)")
            for (id, allowed) in rules.sorted(by: { $0.key < $1.key }) { print("\(allowed ? "allow" : "block")  \(id)") }
            for (key, rule) in (store.preferences.temporaryRules ?? [:]).filter({ $0.key.hasPrefix(profile.rawValue + "|") && $0.value.expires > Date() }).sorted(by: { $0.key < $1.key }) {
                print("\(rule.allowed ? "allow" : "block")  \(key.dropFirst(profile.rawValue.count + 1)) \(Terminal.dot) until \(rule.expires.formatted(date: .omitted, time: .shortened))")
            }
            print("Saved rules \(Terminal.dot) check the app for live filter status")
        case "report":
            if args.dropFirst().first == "compare" { try ReportCLI.compare(args); return }
            var days = 30, index = 1
            while index < args.count {
                if ["--json", "--csv", "--summary"].contains(args[index]) { index += 1; continue }
                guard args[index] == "--days", index + 1 < args.count, let value = Int(args[index + 1]), (1...365).contains(value) else { throw CLIError("Use report [--json|--csv] [--summary] [--days 1…365].") }
                days = value; index += 2
            }
            let store = TrafficStore(startMonitoring: false)
            let since = Calendar.current.date(byAdding: .day, value: 1 - days, to: Calendar.current.startOfDay(for: Date())) ?? .distantPast
            let usage = store.usage.filter { $0.date >= since }
            if args.contains("--summary") {
                let summary = UsageSummary(store.usage, days: days)
                if args.contains("--json") { print(String(decoding: try DiagnosticsCLI.encode(summary), as: UTF8.self)); return }
                print("Kilobat \(Terminal.dot) last \(days) days \(Terminal.dot) Internet ↓ \(TrafficFormat.bytes(summary.downloadBytes))  ↑ \(TrafficFormat.bytes(summary.uploadBytes))")
                for app in summary.topApps { print("  \(pad(app.name, 30))\(TrafficFormat.bytes(app.bytes))") }
                if summary.localBytes > 0 { print("  Local network: \(TrafficFormat.bytes(summary.localBytes)), not counted") }
                if summary.localBytes > 0 { print("Local network and AirDrop: \(TrafficFormat.bytes(summary.localBytes)), not counted above") }
                return
            }
            if args.contains("--json") {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
                print(String(decoding: try encoder.encode(usage), as: UTF8.self))
            } else if args.contains("--csv") {
                // One row per app per sample, so a spreadsheet can pivot by app; the totals row has an empty app.
                print("timestamp,app,download_bytes,upload_bytes,bytes")
                for entry in usage {
                    let time = ISO8601DateFormatter().string(from: entry.date)
                    print("\(time),,\(entry.received),\(entry.sent),\(entry.total)")
                    for (app, bytes) in entry.apps.sorted(by: { $0.key < $1.key }) where bytes > 0 { print("\(time),\(csv(app)),,,\(bytes)") }
                }
            } else {
                print("Kilobat \(Terminal.dot) last \(days) days (recorded while the app is running)")
                print("↓ \(TrafficFormat.bytes(usage.reduce(0) { $0 + $1.received }))  ↑ \(TrafficFormat.bytes(usage.reduce(0) { $0 + $1.sent }))")
                print("\(usage.count) samples \(Terminal.dot) data stays on this Mac \(Terminal.dot) --summary for top apps")
            }
        case "open":
            try allow(args, [])
            let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let candidates = [URL(fileURLWithPath: "/Applications/Kilobat.app"), executable.deletingLastPathComponent().appendingPathComponent("Kilobat.app"), executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("dist/Kilobat.app")]
            guard let app = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw CLIError("App bundle not found. Run script/build_and_run.sh first.") }
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/open"); process.arguments = [app.path]; try process.run(); process.waitUntilExit()
            if process.terminationStatus != 0 { throw CLIError("Could not open the app.") }
        case "doctor" where args.count > 1:
            // kilobat doctor <host>: the connection check, the same as kilobat why <host>.
            try await AwakeCLI.run(["why"] + args.dropFirst())
        case "doctor":
            try allow(args, [])
            print("\(Terminal.done) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
            print("\(FileManager.default.isExecutableFile(atPath: "/usr/bin/nettop") ? Terminal.done : Terminal.failed) Apple nettop traffic monitoring")
            print("\(Terminal.done) Shared local preferences and usage history")
            guard let app = await WiFiCLI.connection() else {
                print("\(Terminal.pending) The Kilobat app is not running. History, Wi-Fi names and blocking need it: kilobat open")
                return
            }
            print("\(Terminal.done) Kilobat app running\((app["ssid"] as? String).map { " \(Terminal.dot) on \($0)" } ?? "")")
            switch app["filteringActive"] as? Bool {
            case true?: print("\(Terminal.done) Network filter active: rules and blocking budgets can stop new connections")
            case false?: print("\(Terminal.pending) Network filter off: rules are saved but not enforced. Turn it on in Kilobat › Profiles.")
            default: print("\(Terminal.pending) Filter status unavailable")
            }
            print((app["pro"] as? Bool) == true ? "\(Terminal.done) Kilobat Pro" : "\(Terminal.pending) Kilobat Free: blocking, budgets and history need Pro in the app")
        default: throw CLIError("There is no command named '\(command)'.", title: "Unknown command",
                                code: "unknown_command", suggestion: "kilobat --help")
        }
    }

    static let version = "0.54.4"

    /// Rejects arguments a command doesn't know instead of silently ignoring them. `valued` flags take the next argument.
    static func allow(_ args: [String], _ flags: Set<String>, valued: Set<String> = []) throws {
        var index = 1
        while index < args.count {
            guard flags.contains(args[index]) else { throw CLIError("Unexpected '\(args[index])'. Run kilobat \(args[0]) --help.") }
            index += valued.contains(args[index]) ? 2 : 1
        }
    }

    /// Starts monitoring and waits up to 8 s for the first per-app sample.
    @MainActor static func sampledStore() async -> TrafficStore {
        // Traffic to a local proxy is the app's, and the proxy core's own is not counted twice.
        ProxyRouting.shared.update(await ProxyEnvironment.current())
        let store = TrafficStore(recordHistory: false)
        for _ in 0..<40 {
            if store.ready && !store.apps.isEmpty { break }
            if store.error != nil { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return store
    }

    /// What carries the traffic, read once per status command: "mihomo (Kumo)", or nil when direct.
    nonisolated(unsafe) static var statusVia: String?
    @MainActor static func status(watch: Bool, json: Bool) async throws {
        statusVia = await ExitPath.current().via
        let store = await sampledStore()
        defer { store.shutdown() }
        if let error = store.error { throw CLIError("Traffic monitoring failed: \(error)") }
        // The app's network usage and filter state change slowly; refresh them every 10 s.
        var app = await WiFiCLI.connection(), fetched = Date()
        if watch && !json && Terminal.interactive { await liveMonitor(store, app: app) }
        else if watch {
            while true {
                if Date().timeIntervalSince(fetched) >= 10 { app = await WiFiCLI.connection(); fetched = Date() }
                if json { outputJSON(store, app: app) } else { print(dashboard(store, app: app).joined(separator: "\n") + "\n") }
                fflush(stdout)
                try? await Task.sleep(for: .seconds(1))
            }
        } else if json { outputJSON(store, app: app) }
        else { print(dashboard(store, app: app).joined(separator: "\n")) }
    }

    /// Full-screen live monitor with single-key controls, in the style of `mo status`.
    @MainActor static func liveMonitor(_ store: TrafficStore, app: [String: Any]?) async {
        Terminal.enter()
        defer { Terminal.leave() }
        let filters = ["All apps", "Active", "Allowed", "Blocked"]
        var bySession = false, searching = false, app = app, fetched = Date()
        while true {
            if Date().timeIntervalSince(fetched) >= 10 { app = await WiFiCLI.connection(); fetched = Date() }
            // Everything but the app rows takes 18 lines; the rows shrink to fit the window.
            var lines = dashboard(store, app: app, bySession: bySession, rows: max(1, Terminal.height - 18))
            lines.append("")
            if searching {
                lines.append("  " + Terminal.accent("/") + " " + store.search + Terminal.accent("▏") + Terminal.dim("   Enter keep \(Terminal.dot) Esc clear"))
            } else {
                let search = store.search.isEmpty ? "" : " “\(store.search)”"
                lines.append(Terminal.dim("  q quit \(Terminal.dot) s sort: \(bySession ? "session" : "live") \(Terminal.dot) f filter: \(store.filter.lowercased()) \(Terminal.dot) / search\(search)"))
            }
            Terminal.draw(lines)
            guard let key = await Terminal.waitForKey(1) else { continue }
            if searching {
                switch key {
                case .enter: searching = false
                case .escape: searching = false; store.search = ""
                case .backspace: if !store.search.isEmpty { store.search.removeLast() }
                case .char(let character): store.search.append(character)
                default: break
                }
                continue
            }
            switch key {
            case .char("q"), .escape: return
            case .char("s"): bySession.toggle()
            case .char("f"): store.filter = filters[((filters.firstIndex(of: store.filter) ?? 0) + 1) % filters.count]
            case .char("/"): searching = true
            default: break
            }
        }
    }

    /// `app` is the running app's relay answer; without it the session line shows only what this command sampled.
    @MainActor static func dashboard(_ store: TrafficStore, app: [String: Any]? = nil, bySession: Bool = false, rows: Int = 12) -> [String] {
        let accent = Terminal.accent
        let via = (app?["via"] as? String) ?? statusVia
        var lines = ["", "  " + Terminal.live + "  kilobat", "  \(store.networkKind)\(via.map { " \(Terminal.dot) via \($0)" } ?? "") \(Terminal.dot) \(app?["metered"] as? Bool ?? store.metered ? "Metered" : "Unmetered") \(Terminal.dot) \(store.preferences.profile.title) \(Terminal.dot) Filtering status: see app", ""]
        lines.append(Terminal.dim("  ↓ DOWNLOAD                         ↑ UPLOAD"))
        lines.append("  \(accent(pad(TrafficFormat.rate(store.download), 35)))\(accent(TrafficFormat.rate(store.upload)))")
        lines.append("  \(accent(pad(spark(store.downloadHistory), 35)))\(accent(spark(store.uploadHistory)))")
        lines.append("")
        if let bytes = (app?["sessionBytes"] as? NSNumber)?.uint64Value, app?["budgetMode"] as? String == "off" {
            lines.append("  SESSION  \(TrafficFormat.bytes(bytes)) used")
        } else if let bytes = (app?["sessionBytes"] as? NSNumber)?.uint64Value, let used = (app?["budgetUsed"] as? NSNumber)?.doubleValue {
            let budget = (app?["budgetGB"] as? NSNumber)?.doubleValue ?? store.preferences.limitGB
            lines.append("  SESSION  \(TrafficFormat.bytes(bytes)) / \(budget.formatted()) GB")
            let progress = Int(min(1, max(0, used)) * 42)
            lines.append("  " + accent(String(repeating: "━", count: progress)) + Terminal.dim(String(repeating: "─", count: 42 - progress)))
        } else {
            lines.append("  SAMPLED  \(TrafficFormat.bytes(store.total)) since this command started")
            lines.append(Terminal.dim("  Open Kilobat to see this network’s session usage"))
        }
        lines.append("")
        lines.append(Terminal.dim("  \(pad("APPLICATION", 29))\(pad(bySession ? "LIVE" : "LIVE ↓", 14))\(pad(bySession ? "SESSION ↓" : "SESSION", 12))RULE"))
        lines.append(Terminal.dim("  " + String(repeating: "─", count: 65)))
        let apps = bySession ? store.filteredApps.sorted { $0.total > $1.total } : store.filteredApps
        for app in apps.prefix(rows) {
            lines.append("  \(pad(app.name, 29))\(pad(TrafficFormat.rate(app.rate), 14))\(pad(TrafficFormat.bytes(app.total), 12))\(store.isAllowed(app.id) ? Terminal.success("allow") : Terminal.warning("block"))")
        }
        if !store.ready { lines.append("  Listening for connections…") }
        else if apps.isEmpty { lines.append(Terminal.dim("  No apps match.")) }
        lines.append("")
        lines.append(Terminal.dim("  Rules are saved locally. Filtering requires the network extension."))
        return lines
    }
    /// The Mac app's preferences domain, where it keeps settings the CLI shares (device names, alerts, menu bar).
    static var appDefaults: UserDefaults { UserDefaults(suiteName: "co.seifi.kilobat") ?? .standard }
    static func csv(_ value: String) -> String { value.contains(where: { ",\"\n".contains($0) }) ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value }
    static func pad(_ text: String, _ length: Int) -> String {
        let clipped = text.count > length - 1 ? String(text.prefix(length - 2)) + "…" : text
        return clipped + String(repeating: " ", count: max(1, length - clipped.count))
    }
    static func spark(_ values: [Double]) -> String {
        let bars = Array("▁▂▃▄▅▆▇█")
        let values = Array(values.suffix(26))
        let maximum = max(1, values.max() ?? 1)
        return String(values.map { bars[min(7, Int($0 / maximum * 7))] })
    }
    @MainActor static func outputJSON(_ store: TrafficStore, app: [String: Any]?) {
        if let encoded = try? statusJSON(store, app: app) { print(String(decoding: encoded, as: UTF8.self)) }
    }
    @MainActor static func statusJSON(_ store: TrafficStore, app: [String: Any]? = nil) throws -> Data {
        // sessionBytes counts only this command's sampling window (sampleSeconds); networkSessionBytes is the app's figure. Both count
        // Internet bytes only, from the Wi-Fi and Ethernet counters when `countsInterfaces`. An app's sessionBytes is everything it moved, split into internetBytes and localBytes (LAN, AirDrop), with tunnelBytes inside a VPN.
        // A system download service's onBehalfOf lists the apps the filter saw it download for; null without the filter.
        let downloadsFor = (app?["downloadsFor"] as? [String: [String]]) ?? [:], filtered = app?["filteringActive"] as? Bool == true
        let groups = Dictionary(AppTrafficGroup.make(store.filteredApps, grouped: true).flatMap { group in group.members.map { ($0.id, group) } }) { first, _ in first }
        var data: [String: Any] = ["timestamp": ISO8601DateFormatter().string(from: Date()), "sampleSeconds": WiFiCLI.tenths(Date().timeIntervalSince(store.startedAt)), "mode": "observer", "filteringActive": NSNull(), "connected": store.connected, "network": store.networkKind, "metered": store.metered, "osMetered": store.osExpensive, "meteredSource": "macOS", "profile": store.preferences.profile.rawValue.lowercased(), "downloadBytesPerSecond": store.download, "uploadBytesPerSecond": store.upload, "sessionBytes": store.total, 
                                   "localBytes": store.local, "tunnelBytes": store.tunnel, "unattributedBytes": store.unattributedBytes, "countsInterfaces": store.countsInterfaces,
                                   "apps": store.filteredApps.map { traffic in
            var row: [String: Any] = ["id": traffic.id, "name": traffic.name, "downloadBytesPerSecond": traffic.downloadRate, "uploadBytesPerSecond": traffic.uploadRate, "sessionBytes": traffic.total,
                                      "internetBytes": traffic.internet, "localBytes": traffic.local, "tunnelBytes": traffic.tunnel, "allowedRule": store.isAllowed(traffic.id), "processIDs": traffic.processIDs]
            if let path = traffic.executablePath { row["executablePath"] = path }
            if let path = traffic.bundlePath { row["bundlePath"] = path }
            // The app it belongs to, grouped as the app's list groups helpers under their owner.
            if let group = groups[traffic.id] {
                row["groupID"] = group.id; row["groupName"] = group.summary.name
                if let path = group.summary.bundlePath { row["groupPath"] = path }
            }
            if let service = SystemDownloads.service(for: traffic) {
                row["systemDownload"] = service.detail
                row["onBehalfOf"] = filtered ? (downloadsFor[service.process] ?? []) : NSNull()
            }
            return row
        }]
        data["via"] = statusVia ?? NSNull()
        if let app { data.merge(appFields(app)) { _, new in new } }
        data["budget"] = QuotaCLI.budgetJSON(store, app: app); data["quotas"] = QuotaCLI.quotasJSON(store, app: app)
        return try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    /// What only the running app knows: filter state, Wi-Fi name and this network's budget use.
    static func appFields(_ app: [String: Any]) -> [String: Any] {
        var fields: [String: Any] = ["filteringActive": app["filteringActive"] ?? NSNull(), "ssid": app["ssid"] ?? NSNull()]
        if let mode = app["budgetMode"] { fields["budgetMode"] = mode }
        if let budget = app["budgetGB"] { fields["sessionBudgetGB"] = budget }
        if let used = app["budgetUsed"] { fields["budgetUsed"] = used }
        if let bytes = app["sessionBytes"] { fields["networkSessionBytes"] = bytes }
        for key in ["metered", "osMetered", "meteredSource", "vpn", "vpnInterface", "vpnName", "via", "proxy"] { if let value = app[key] { fields[key] = value } }
        if let bytes = app["localBytes"] { fields["networkLocalBytes"] = bytes }
        if let bytes = app["unattributedBytes"] { fields["networkUnattributedBytes"] = bytes }
        return fields
    }
    @MainActor static func rulesJSON(_ store: TrafficStore, profile selected: NetworkProfile? = nil, app: [String: Any]? = nil) throws -> Data {
        let selected = selected ?? store.preferences.profile, profile = selected.rawValue
        let rules = (store.preferences.rules[profile] ?? [:]).sorted { $0.key < $1.key }.map { ["id": $0.key, "allowed": $0.value] as [String: Any] }
        let temporary = (store.preferences.temporaryRules ?? [:]).filter { $0.key.hasPrefix(profile + "|") && $0.value.expires > Date() }.sorted { $0.key < $1.key }
            .map { ["id": String($0.key.dropFirst(profile.count + 1)), "allowed": $0.value.allowed, "expires": ISO8601DateFormatter().string(from: $0.value.expires),
                    "untilQuit": $0.value.pid != nil] as [String: Any] }
        let connections = (store.preferences.connectionRules ?? []).filter { $0.profile == profile }.map {
            ["id": $0.id.uuidString, "app": $0.app, "host": $0.host, "port": $0.port.isEmpty ? NSNull() : $0.port, "direction": $0.direction, "allowed": $0.allowed,
             "protocol": $0.transport ?? "any", "subdomains": !$0.isAddressRule && $0.exact != true, "range": $0.host.contains("/"),
             "expires": $0.expires.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull()] as [String: Any]
        }
        let newApps = selected == .unrestricted ? "allow" : store.preferences.newAppsMode(for: selected).rawValue
        let data: [String: Any] = ["profile": profile.lowercased(), "active": selected == store.preferences.profile, "defaultAllow": selected == .unrestricted || [.allow, .alert].contains(store.preferences.newAppsMode(for: selected)),
                                   "newApps": newApps, "allowApple": store.preferences.allowsApple(in: selected), "rules": rules, "temporaryRules": temporary,
                                   "askDestinations": (store.preferences.askDestinations ?? []).sorted(),
                                   "ruleHits": FirewallMoreCLI.ruleHits(store).filter { ($0["profile"] as? String).map { $0 == profile } ?? true },
                                   "connectionRules": connections, "blockedHosts": store.preferences.blockedHosts ?? [], "blocklistEntries": store.preferences.blockedDomains?.count ?? 0,
                                   "sessionBudgetGB": store.preferences.limitGB, "filteringActive": app?["filteringActive"] ?? NSNull(),
                                   "budget": QuotaCLI.budgetJSON(store, app: app), "quotas": QuotaCLI.quotasJSON(store, app: app)]
        return try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    @MainActor @discardableResult static func selectProfile(_ name: String, in store: TrafficStore) throws -> NetworkProfile {
        guard let profile = NetworkProfile.named(name) else {
            throw CLIError("Choose " + NetworkProfile.allCases.map(\.cliName).formatted(.list(type: .or)) + ".")
        }
        store.preferences.profile = profile
        return profile
    }
    @MainActor static func saveAppRule(_ id: String, allowed: Bool, minutes: Int?, profile: NetworkProfile? = nil, in store: TrafficStore) throws {
        guard RuleBackup.validAppRule(id), !id.contains(" ") else { throw CLIError("Use a bundle ID such as com.example.App, process:<name> for a process rule, or team:<Team ID> for a developer.") }
        guard minutes == nil || DeveloperRule.team(id) == nil else { throw CLIError("A rule for a whole developer can't be temporary; leave out --minutes.") }
        let profile = profile ?? store.preferences.profile
        guard profile != .unrestricted else { throw CLIError("Unrestricted allows every app. Pass --profile essentials or work, or select one first.") }
        if let minutes {
            guard (1...1440).contains(minutes) else { throw CLIError("Temporary rule duration must be 1…1440 minutes.") }
            store.setTemporary(id, allowed: allowed, minutes: minutes, in: profile)
        } else { store.setAllowed(id, allowed, in: profile) }
    }
    /// Shared parsing for allow, block, reset and rules: an optional app ID, --profile and --minutes.
    static func ruleOptions(_ args: [String], command: String) throws -> (id: String?, profile: NetworkProfile?, minutes: Int?) {
        var id: String?, profile: NetworkProfile?, minutes: Int?, index = 1
        while index < args.count {
            switch args[index] {
            case "--json": index += 1
            case "--profile":
                guard index + 1 < args.count, let value = NetworkProfile.named(args[index + 1]) else { throw CLIError("--profile takes " + NetworkProfile.allCases.map(\.cliName).formatted(.list(type: .or)) + ".") }
                profile = value; index += 2
            case "--minutes":
                guard index + 1 < args.count, let value = Int(args[index + 1]) else { throw CLIError("--minutes takes a number from 1 to 1440.") }
                minutes = value; index += 2
            case let value where id == nil && !value.hasPrefix("-"):
                guard RuleBackup.validAppRule(value), !value.contains(" ") else { throw CLIError("Use a bundle ID such as com.example.App, process:<name> for a process rule, or team:<Team ID> for a developer.") }
                id = value; index += 1
            default: throw CLIError("Unexpected '\(args[index])'. Run kilobat \(command) --help.")
            }
        }
        return (id, profile, minutes)
    }

    static let menuItems: [(key: Character, title: String, detail: String, command: [String])] = [
        ("1", "Live monitor", "See every app's traffic", ["status", "--watch"]),
        ("2", "Speed test", "Download, upload and latency", ["speedtest"]),
        ("3", "Diagnose", "Signal, router, internet, DNS", ["diagnose"]),
        ("4", "Signal radar", "Find a stronger spot", ["radar", "--watch"]),
        ("5", "Nearby networks", "Scan Wi-Fi channels", ["scan"]),
        ("6", "Profiles", "Essentials, Work, Unrestricted", ["profile"]),
        ("7", "Access rules", "Review your saved rules", ["rules"]),
        ("8", "Usage report", "Your last 30 days", ["report"]),
        ("9", "Doctor", "Check your setup", ["doctor"]),
        ("0", "Open app", "Native dashboard", ["open"]),
    ]

    /// Arrow-key menu: ↑↓ or j/k to move, Enter to open, a digit to jump, q to quit.
    @MainActor static func menu(showMark: Bool = false) async {
        guard Terminal.interactive else { print(quickHelp()); return }
        var index = 0
        while true {
            Terminal.enter()
            var choice: [String]?
            while choice == nil {
                let header = showMark ? Terminal.output.wordmark : Terminal.output.heading
                var lines = header.components(separatedBy: "\n") + [""]
                for (position, item) in menuItems.enumerated() {
                    let selected = position == index
                    let row = "\(item.key)  \(item.title)"
                    let detail = Terminal.output.width >= 25 + item.detail.count ? pad(row, 21) : row
                    let suffix = detail == row ? "" : Terminal.dim(item.detail)
                    lines.append((selected ? "  " + Terminal.next + " " + Terminal.bold(detail) : "    " + detail) + suffix)
                }
                lines += ["", Terminal.muted(Terminal.output.width < 42 ? "  j/k move \(Terminal.dot) Enter open \(Terminal.dot) q quit" : "  ↑↓ move \(Terminal.dot) Enter open \(Terminal.dot) 0–9 jump \(Terminal.dot) q quit")]
                Terminal.draw(lines)
                switch await Terminal.waitForKey(60) {
                case .up?, .char("k")?: index = (index + menuItems.count - 1) % menuItems.count
                case .down?, .char("j")?, .tab?: index = (index + 1) % menuItems.count
                case .enter?: choice = menuItems[index].command
                case .char("q")?, .escape?: Terminal.leave(); return
                case .char(let digit)?:
                    if let position = menuItems.firstIndex(where: { $0.key == digit }) { index = position; choice = menuItems[position].command }
                default: break
                }
            }
            Terminal.leave()
            guard let command = choice else { continue }
            do { try await run(command) } catch { print(errorText(error, command: command.first, style: Terminal.output, status: 1)) }
            // Live screens return straight to the menu; one-shot output stays until a keypress.
            if !command.contains("--watch") {
                print(Terminal.dim("\n  Press any key to return to the menu"))
                Terminal.enter(screen: false); _ = await Terminal.waitForKey(3600); Terminal.leave()
            }
        }
    }

    static let commands: [(name: String, detail: String)] = [
        ("status", "Live per-app traffic"), ("profile", "List or select a profile"), ("allow", "Save an allow rule"),
        ("block", "Save a block rule"), ("rules", "Review saved rules; rules add or remove a destination rule (domain, IP or CIDR, port, TCP or UDP)"), ("limit", "Read or set the data budget and its cycle"), ("quota", "Per-app data quotas"), ("pack", "Data packs such as a travel eSIM, and when each runs out"), ("updaters", "Pause updaters on metered networks"), ("uploads", "Big uploads, held for a better network"),
        ("report", "Usage history, or compare it with a router or provider"), ("open", "Open the Mac app"), ("doctor", "Check your setup"),
        ("mcp", "MCP server for AI agents (stdio)"),
        ("diagnose", "Wi-Fi, router, internet and DNS checks"), ("radar", "Signal score and best-spot finder"),
        ("scan", "Nearby networks"), ("speedtest", "Speed and loaded-latency test"), ("dns", "Read or set DNS, and the fastest one here"),
        ("awake", "Keep the Mac awake, network-aware"), ("sessions", "Awake sessions and AI agent runs"),
        ("agent-event", "Report an agent's state from its hooks"), ("history", "Clear or forget sites in host histories"), ("agent-log", "Hosts an AI agent and its commands contacted"), ("why", "Find what stops a connection"), ("path", "Other filters, VPNs and DNS in this Mac's network path"), ("conditions", "Metered, VPN, battery: fit for a long run?"), ("ip", "Where traffic leaves: interface, VPN, public IP"),
        ("wired", "Ethernet ports and adapters: speed, chip, driver, service"), ("shares", "Mounted network shares and whether their servers answer"), ("macos", "Before and after the last macOS upgrade"),
        ("completion", "Shell completion script"), ("update", "Update the CLI"), ("help", "Show help"),
        ("blocked-history", "Blocked-flow metadata"), ("connection-rules", "List destination rules"),
        ("connection-rule", "Save a destination rule"), ("remove-connection-rule", "Remove a destination rule"),
        ("destinations", "Observed process sockets"), ("devices", "Local devices and services"),
        ("interfaces", "Physical and VPN counters"), ("trace", "Route probe: once, several times, or watched over time"), ("dns-benchmark", "Resolver timings"),
        ("dns-profile", "Export an encrypted-DNS profile"), ("lan-test", "iperf3 LAN test"), ("blocklist", "Manage a domain list"),
        ("domain-exception", "Save a domain exception"), ("remember-network", "Remember profile and budget"),
        ("scope", "Set monitoring scope"), ("http-check", "HTTP timing breakdown"), ("router-counters", "UPnP router counters"),
        ("signature", "Inspect process signing"), ("bonjour", "Browse Bonjour services"), ("discover", "Host discovery"),
        ("capture", "Bounded packet capture"), ("wake", "Wake-on-LAN"), ("spots", "Saved Wi-Fi spots"),
        ("scan-history", "Saved scans"), ("route-history", "Saved routes, hop by hop over time"), ("outages", "Outage records"),
        ("speed-history", "Speed test records"), ("speed-compare", "What differed between two speed tests"), ("reset", "Remove an app rule"), ("wifi", "Wi-Fi status and control"),
        ("channels", "Least crowded channel"), ("networks", "Networks and remembered settings"), ("health-history", "Connection checks over time"), ("wakes", "How long the connection took to come back after each wake"), ("support-report", "Report for your ISP or IT desk"), ("plan", "Speed tests against the plan you pay for"), ("router", "Router check-up, and device traffic from your router"), ("service-speed", "Real speed to GitHub, iCloud, Steam and more"), ("hotspot", "Is the carrier capping your phone hotspot?"), ("week", "Last week: outages, calls, data and blocks"), ("credit", "Outages your provider may credit, and a drafted claim"), ("overlay", "Live ping overlay for streaming"), ("proxy", "Proxy apps and routes"), ("vpn", "VPN leak checks, leak test and the kill switch"), ("calls", "Report cards after calls"), ("remote", "Reports after SSH, Mosh and remote desktop sessions"), ("stream", "OBS stream reports and the Go live check"), ("cloud-gaming", "GeForce NOW, Xbox Cloud Gaming and others: live and after"), ("smarthome", "Matter, Thread and HomeKit: networks, devices, readiness"), ("household", "Paired Macs and what each is doing"), ("down", "Is it them or me? Service status pages"), ("restrictions", "What public reports expect in a country"), ("portal", "Hotel and café Wi-Fi sign-in pages"),
        ("settings", "Read or change settings"), ("low-latency", "Pause AWDL for calls and games"), ("stutter", "Find periodic latency spikes"), ("games", "Ping game data centers or your current match"), ("starlink", "Starlink dish: status, obstructions, outages"),
        ("airdrop", "AirDrop link, its users and visibility"), ("bluetooth", "Bluetooth devices, and what makes headphones crackle"), ("local", "Can I cast or print here? TVs, AirPlay, printers"), ("quit", "Quit a process"),
        ("bandwidth", "One app's sent and received over time"), ("access-policy", "Connections an app declares"),
        ("approvals", "Apps waiting for approval"), ("approve", "Allow a waiting app"), ("deny", "Block a waiting app"),
        ("block-host", "Block a domain or IP"), ("unblock-host", "Unblock a domain or IP"),
        ("blocklists", "Blocklists by URL, refreshed daily"), ("ask-destinations", "Ask before an app reaches a new destination"),
        ("connections", "This session's connection log and rule hits"), ("new-apps", "Apps alert mode let through, to review"),
        ("protect", "Block known threats, trackers in apps, the agent guard"),
        ("verdict", "Every rule that matches a connection, and the one that decides"),
        ("explain", "What a process or host is, and what breaks if you block it"),
    ]
    static let commandValues: [String: [String]] = [
        "status": ["--watch", "--json"], "profile": ["essentials", "work", "unrestricted"], "report": ["compare", "--csv", "--json", "--summary", "--days", "--total", "--unit", "--direction", "--from", "--to", "--period", "--network"],
        "rules": ["add", "remove", "--json", "--profile", "--port", "--protocol", "--direction", "--exact", "--minutes"], "limit": ["--cycle", "--reset-day", "--alert"], "quota": ["--list", "--json", "--upload", "--all-networks", "--remove"], "pack": ["status", "add", "correct", "end", "--network", "--name", "--start", "--pack", "--json"],"updaters": ["on", "off", "--json"], "uploads": ["hold", "resume", "--until", "unmetered", "fast", "manual", "--json"], "awake": ["--for", "--until-quiet", "--app", "--quiet", "--display", "--lid-closed", "--while-frontmost", "--json"],
        "sessions": ["--days", "--json"], "agent-log": ["--all", "--since", "--agent", "--flagged", "--watch", "--json"], "history": ["forget", "clear", "--subdomains", "--hour", "--today", "--all", "--json"], "agent-event": ["start", "working", "waiting", "done", "failed", "--agent", "--session", "--cwd", "--message", "--stdin-json", "--json-arg", "--verbose"], "why": ["--app", "--proxy", "--context", "--failed-at", "--error", "--json"], "conditions": ["--json"], "wired": ["--json"], "shares": ["--json"], "macos": ["--json"], "path": ["--json"], "allow": ["--minutes", "--profile", "--developer"], "block": ["--minutes", "--profile", "--developer"], "reset": ["--profile", "--developer"],
        "diagnose": ["--json"], "radar": ["--watch", "--json"], "scan": ["--json", "--details", "--csv"], "channels": ["--json"], "speedtest": ["--json", "--budget-mb", "--parallel", "--single", "--progress"], "ip": ["--public", "--json"], "speed-compare": ["--json"], "trace": ["--rounds", "--json", "--protocol", "udp", "icmp", "--max-hops", "--size", "--watch", "--interval", "--for", "--alert", "--csv"], "route-history": ["--host", "--json", "--watches", "--watch", "--csv"],
        "dns": ["automatic", "cloudflare", "google", "quad9", "flush", "fastest", "auto", "exclude", "include", "fallback", "on", "off", "--network", "--all", "--json"], "completion": ["zsh", "bash", "fish"],
        "wifi": ["status", "scan", "watch", "steering", "on", "off", "restart", "disconnect", "join", "known", "password", "share", "nodes", "name", "reconnect", "roams", "--hours", "--csv", "--text", "--json", "--password-stdin", "--details", "--for", "--every"],
        "wakes": ["--days", "--json"],
        "networks": ["cost", "forget", "metered", "unmetered", "automatic", "--json"], "health-history": ["--hours", "--json"], "support-report": ["--hours", "--host", "--route", "--include-sites", "--markdown", "--html", "--output", "--json"], "overlay": ["--port", "--target"], "proxy": ["routes", "test", "--app", "--json"], "vpn": ["leaks", "--json"], "calls": ["--limit", "--json"], "remote": ["--limit", "--kind", "ssh", "mosh", "desktop", "--json"], "stream": ["status", "check", "reports", "--bitrate", "--measure", "--no-measure", "--limit", "--port", "--password-stdin", "--json"], "cloud-gaming": ["status", "reports", "--limit", "--json"], "router": ["--all", "connect", "devices", "disconnect", "fritzbox", "unifi", "mikrotik", "openwrt", "--json"], "service-speed": ["--all", "--test", "--budget-mb", "--list", "--json"], "hotspot": ["carriers", "--all", "--carrier", "--detect", "--json"], "week": ["--weeks-ago", "--json"], "household": ["--json"], "smarthome": ["--json"], "down": ["--all", "--list", "--json"], "restrictions": ["--country", "--json"], "explain": ["--process", "--host", "--json"], "portal": ["open", "--json"], "plan": ["--days", "--json"], "credit": ["providers", "--provider", "--country", "--price", "--month", "this", "last", "--draft", "--json"], "games": ["--game", "--all", "--match", "--json"], "low-latency": ["on", "off", "--for", "--until-quit"],
        "stutter": ["--seconds", "--target", "router", "internet", "--json"], "starlink": ["--hours", "--json"], "airdrop": ["status", "everyone", "contacts", "off", "--json"], "bluetooth": ["audio", "--json"], "local": ["check", "--quick", "--json"], "quit": ["--force"],
        "settings": ["new-apps", "auto-travel", "pause-updaters", "kill-switch", "kill-switch-lan", "scope", "alerts", "router-alerts", "node-alerts", "digest", "bluetooth-audio-alerts", "outage-trace", "public-ip", "speed-streams", "check-interval", "speed-schedule", "plan-mbps", "plan-check", "menu-bar", "units", "group-helpers", "awake-on-power", "keep-screen-on", "on", "off"],
        "destinations": ["--pid", "--json"], "bandwidth": ["hour", "day", "week", "month", "--back", "--json"], "access-policy": ["--json"],
        "blocklists": ["add", "remove", "on", "off", "update", "--name", "--json"], "connections": ["--log", "--hits", "--json"], "ask-destinations": ["on", "off", "--json"], "new-apps": ["reviewed", "clear", "--json"], "approvals": ["--json"], "approve": ["--minutes", "--duration"], "deny": ["--minutes", "--duration"], "block-host": ["--app"], "unblock-host": ["--app"], "devices": ["name", "mark", "type", "mine", "unknown", "ignored", "auto", "--all", "--bonjour", "--json"], "interfaces": ["--json"], "lan-test": ["--reverse", "--json"],
        "spots": ["save", "remove"], "outages": ["--days"], "speed-history": ["--days"], "http-check": ["--json"], "scan-history": ["--json", "--csv"],
        "blocklist": ["status", "import", "clear"], "protect": ["status", "on", "off", "update", "check", "allow", "unallow", "--threats", "--trackers", "--agents", "--list", "--json"], "scope": ["external", "wifi", "wired"], "connection-rule": ["allow", "block"],
        "verdict": ["--app", "--port", "--incoming", "--blocked", "--json"],
    ]

    static func completionScript(_ shell: String) throws -> String {
        let names = commands.map(\.name).joined(separator: " ")
        switch shell {
        case "zsh":
            let described = commands.map { "'\($0.name):\($0.detail.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
            let cases = commandValues.sorted { $0.key < $1.key }.map { "    \($0.key)) _values '\($0.key)' \($0.value.joined(separator: " ")) ;;" }.joined(separator: "\n")
            return """
            #compdef kilobat
            _kilobat() {
              if (( CURRENT == 2 )); then
                local -a commands=(\(described))
                _describe 'command' commands
              else
                case $words[2] in
            \(cases)
                  *) _files ;;
                esac
              fi
            }
            compdef _kilobat kilobat kb
            """
        case "bash":
            let cases = commandValues.sorted { $0.key < $1.key }.map { "    \($0.key)) COMPREPLY=($(compgen -W \"\($0.value.joined(separator: " "))\" -- \"$cur\")) ;;" }.joined(separator: "\n")
            return """
            _kilobat() {
              local cur=${COMP_WORDS[COMP_CWORD]}
              if [[ $COMP_CWORD -eq 1 ]]; then
                COMPREPLY=($(compgen -W "\(names)" -- "$cur")); return
              fi
              case ${COMP_WORDS[1]} in
            \(cases)
                *) COMPREPLY=($(compgen -f -- "$cur")) ;;
              esac
            }
            complete -F _kilobat kilobat kb
            """
        case "fish":
            let top = commands.map { "complete -c kilobat -f -n __fish_use_subcommand -a \($0.name) -d '\($0.detail.replacingOccurrences(of: "'", with: "\\'"))'" }
            let values = commandValues.sorted { $0.key < $1.key }.map { "complete -c kilobat -f -n '__fish_seen_subcommand_from \($0.key)' -a '\($0.value.joined(separator: " "))'" }
            return (top + values + ["complete -c kb -w kilobat"]).joined(separator: "\n")
        default: throw CLIError("Unsupported shell '\(shell)'. Use zsh, bash or fish.")
        }
    }

    /// Help for one command: its usage lines from the full help, plus continuation lines.
    static func commandHelp(_ topic: String) throws -> String {
        var matched: [String] = [], capturing = false
        for line in reference.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // "spots / scan-history / route-history  …" documents three commands; "allow|block <app>" two.
            let usage = trimmed.components(separatedBy: "  ").first ?? ""
            let heads = usage.components(separatedBy: " / ").compactMap { $0.split(separator: " ").first }.flatMap { $0.split(separator: "|") }
            if line.hasPrefix("  "), heads.contains(where: { $0 == topic }) {
                matched.append(line); capturing = true
            } else if capturing, line.hasPrefix("    "), !trimmed.isEmpty { matched.append(line) }
            else { capturing = false }
        }
        guard !matched.isEmpty else { throw CLIError("No help for '\(topic)'. Run kilobat --help.") }
        return Terminal.muted("Usage:") + "\n" + matched.map(referenceLine).joined(separator: "\n")
    }

    static let reference = """
      menu                  Interactive menu, also with no command: ↑↓ move, Enter open, q quit

    Monitor
      status [--watch]      Live per-app traffic and session budget
             [--json]       Snapshot, or a JSONL stream with --watch
      watch [--json]        Same as status --watch
      report [--csv|--json]  Export locally recorded usage history
        [--summary]         Daily totals and top apps instead of raw samples
        [--days 1…365]      Limit the window (30 days default; the app keeps up to a year)
      report compare --total 40GB  Set a router's or provider's figure beside Kilobat's for the same period
        [--unit GB|GiB|MB|…]  The figure's unit, if --total has none; GB is decimal, GiB binary
        [--direction both|download|upload]  What the figure counts (both by default)
        [--from DATE --to DATE]  2026-10-01, 2026-10-01 18:00 or ISO 8601; a date-only --to includes that day
        [--period last-month]  Or this-month, last-7-days, yesterday, today, last-24-hours
        [--network NAME]    Count only this network; repeat for more (all by default)
        [--json|--csv]      Export with the scope, recorded hours and every gap, to share
      bandwidth [app] [hour|day|week|month]  Sent and received for one app or all, with the peak
        [--back N]          An earlier period: --back 1 is the previous hour, day, week or month
        [--json]            Totals and per-bucket bytes
      access-policy <bundle-id> [--json]  The connections an app's developer declares, and why
      health-history [--hours 1…720] [--json]  Router, internet and DNS checks over time
      overlay [--port 7171] [--target internet|router]  Live ping overlay for OBS at localhost, until Ctrl-C
        [--target <game>:<region>]  A game's data center, such as cs2:fra; kilobat games finds yours
        [--target match]    The server of the match you're playing, found again every 30 s
      proxy [--json]        Proxy apps (Clash, Surge, sing-box…), the system proxy and what's wrong with them
      proxy routes [--app <name>]  Which rule and proxy node each app's connections took
      proxy test            How fast each proxy group's current node answers
      vpn [--json]          The VPN, and whether DNS or IPv6 skip it
      vpn leaks [--json]    Check whether DNS, IPv6 or UDP go around the VPN, and what to change
      calls [--limit 1…200] [--json]  After each call: whether it froze and what caused it (written by the app)
      remote [--limit 1…200] [--kind ssh|mosh|desktop] [--json]  After each SSH, Mosh or remote desktop
                            session: why typing lagged or the screen froze, and when Mosh would help
      stream [status] [--json]  OBS as the app sees it: connected, streaming, frames dropped so far
      stream check [--bitrate <kbps>] [--measure|--no-measure] [--json]  Can your upload carry OBS's bitrate +30%?
                            An 8-second upload test (≤16 MB); on metered networks the last speed test, unless --measure
      stream reports [--limit 1…200] [--json]  After each OBS stream: dropped frames, network vs encoder vs GPU
                            (written by the app)
      cloud-gaming [status] [--json]  The cloud gaming session now: ping, jitter, loss, bitrate, data, what's in the way
      cloud-gaming reports [--limit 1…200] [--json]  After each GeForce NOW, Xbox Cloud Gaming, Boosteroid, Luna or
                            Shadow session: when it stuttered and why (written by the app)
      household [--json]    Macs paired in the app and what each moves now (live usage needs Pro); pair in the app
      smarthome [--json]    Thread networks and border routers, Matter and HomeKit devices, and Matter readiness
      support-report [--hours 1…168] [--host <host>]  A report for your ISP or IT desk, without
        [--markdown|--html] [--output <file>]  your network's name or local addresses; text by default
        [--include-sites]   Keep the checked site's and a slow service's names (left out by default)
        [--route <watch-id>]  Add a watched route: its hop table and where delay starts (route-history --watches)
      plan [--days 7…90] [--json]  Speed tests against the plan you pay for: median, evenings, under half
      router [--all] [--json]  Router check-up: the router against its own normal, and whether restarts helped
      router connect [fritzbox|unifi|mikrotik|openwrt]  How to connect your router in the app; never takes a password
      router devices [--json]  Device traffic now and today, from your connected router (through the app, Pro)
      router disconnect     Forget the connected router and its Keychain password
      service-speed [--all] [--json]  Your downloads from GitHub, iCloud, Steam, npm and more against the line
      service-speed --test <service> [--budget-mb 5…25]  Download up to 25 MB from one now; --list shows which
      hotspot [--all] [--json]  On a phone hotspot: does the carrier cap it? The evidence and its hotspot rules
        [--carrier <id>]    Name the carrier for this run (`hotspot carriers` lists them)
        [--detect]          Ask Cloudflare and RIPE NCC whose network the public address is in
      week [--weeks-ago 0…12] [--json]  Last week's digest: outages, frozen calls, blocks and data, against the week before
      credit [--json]       This month's outages beyond your router against your provider's credit rule
        [--provider <id>] [--price <monthly>]  For this run only; the app's History › Outage credit sets them
        [--country <code>]  A provider Kilobat doesn't know: the country's law, where one covers everyone
        [--month this|last|YYYY-MM]  Another month (this month by default)
        [--draft]           The claim to send your provider, with your outages and the rule; never sent
      credit providers [--country <code>] [--json]  The providers and outage-credit rules Kilobat knows
      networks [--json]    Networks seen, with remembered profile, budget and data cost
      networks cost <metered|unmetered|automatic> [name]  Set a network's data cost (this one by default)
      networks forget <name>  Drop a network's remembered profile, budget and data cost

    Diagnose
      diagnose [--json]     Wi-Fi, router, internet, DNS and portal checks
      portal [--json]       Hotel or café Wi-Fi sign-in page: in the way now, time left, sign-in lengths per network
      portal open           Open the Wi-Fi's sign-in page in your browser
      radar [--watch]       Signal score and best-spot finder (4 Hz)
            [--json]        Machine-readable samples
      scan [--json]         Nearby networks and channel widths
        [--details|--csv]   Each access point's beacon: generation, rates, 802.11k/v/r, security, multi-link
      channels [--json]     Congestion per channel and the least crowded one
      speedtest [--json]    Speed, loaded latency, call and streaming verdicts
        [--budget-mb 1…80]  Maximum data use (80 MB default)
        [--single|--parallel]  Override the saved mode (four connections by default)
        [--progress]        A JSON line per update on stderr: phase, fraction, live Mbps
      speed-compare [<test> <test>] [--json]  What differed between two saved tests: network, time, server,
                            connections, Wi-Fi band and signal, VPN, other traffic; the newest two by default
      ip [--json]           Where traffic leaves: the default route's interface and any VPN, read on this Mac
        [--public]          Also ask Cloudflare for the public IP, with its registry country
      wired [--json]        Each Ethernet port and adapter: negotiated speed and duplex, the fastest it can do,
                            maker, chip, driver and network service, and what holds a slow link back
      shares [--json]       Mounted SMB, AFP, NFS and WebDAV shares, and whether each server still answers;
                            knocks on the server's port only, never opens the share
      macos [--json]        The last macOS upgrade: speed, latency, DNS and drops on one network, the week
                            before against the days since (from what the app recorded)
      stutter [--json]     Ping every 50 ms to find latency spikes and how regular they are
        [--seconds 10…60]   Test length (20 s default)
        [--target router|internet|<host>]  What to ping (the router by default)
      starlink [--json]     A Starlink dish on this network: state, ground-station ping, alerts, sky map, outages
        [--hours 1…720]     Outages over this window (24 h default), split into your setup and Starlink's network
      games [--json]        The games Kilobat pings (CS2, Dota 2, Fortnite, Apex, Siege, Age of Empires and more),
                            and the ones it can't, with the reason
        [--game <game>]     Ping each of that game's data centers 5 times and name the closest
        [--all]             Every game in turn (about 5 s each)
        [--match]           The server of the match you're playing: any game, found from its connections
      dns [provider]        Read DNS, set automatic/cloudflare/google/quad9 or an IP, or flush
      dns fastest [--all] [--json]  The fastest DNS on this network (every network with --all):
                            its own against Cloudflare, Quad9 and Google, timed quietly by the app;
                            who runs each and where, and each one's answered lookups over 14 days
      dns auto on|off [--network <name>]  Pro: use the fastest DNS on each network, or one, from joining;
                            back to the network's own for a VPN, a sign-in page, failing lookups or quit
      dns exclude|include <cloudflare|quad9|google|IP>  Never time or pick a resolver, or add your own
      dns fallback <cloudflare|quad9|google|IP|off>  When lookups fail through the fastest, use this one
                            if it answers, before the network's own

    Wi-Fi
      wifi [status] [--json]  Current network, signal, channel and link rate
      wifi on|off|restart   Turn Wi-Fi on or off, or restart it
      wifi disconnect       Leave the current network; Wi-Fi stays on
      wifi join <name>      Join a saved network, or a new one
        [--password-stdin]  Read the password from standard input
      wifi known [--json]   Saved networks in order of preference
      wifi password <name>  Show a saved password (macOS asks first)
      wifi share <name>     Password and a QR code to scan with a phone
      wifi nodes [--json]   Mesh nodes or access points of this network, and whether a closer one is in range
      wifi nodes name <node> <name>  Name a node, such as Office (an empty name clears it)
      wifi reconnect [--json]  Move to the closer node: join it, or turn Wi-Fi off and on
      wifi roams [--hours N] [--json]  Each stay on an access point: how long, signal at roam, a better one ignored
        [--csv|--text]      Every stay as CSV, or a report to paste for an IT desk
      wifi scan [--details] [--json|--csv]  Nearby access points with everything their beacons say
      wifi watch [--for 2m] [--every 15s]  Each access point's signal over a few minutes (up to 10m;
        [--json|--csv]      each scan takes Wi-Fi off its channel for a moment)
      wifi steering [--json]  On 2.4 GHz while 5 GHz is better, or on a weak access point while a stronger one is in range
      wakes [--days N] [--json]  After each wake: when the link, address, DNS and the first web request came back,
                            and whether a VPN passed web traffic
      low-latency on        Pause AirDrop/AWDL for calls and games while this runs (15 min default)
        [--for 15m|1h|2h]   Pause for longer, up to 4h
        [--until-quit <app>]  Restore when that app quits
      low-latency off       Restore AWDL, also for a pause started elsewhere
      airdrop [status] [--json]  AirDrop visibility, the AirDrop link and what uses it
      airdrop everyone|contacts|off  Open AirDrop settings to change visibility (only macOS can)
      bluetooth [--json]    Bluetooth devices and whether they share 2.4 GHz with Wi-Fi
      bluetooth audio [--json]  While AirPods or other Bluetooth headphones play: what can make them crackle, and what to change
      local [check] [--json]  Can I cast or print here? Chromecast, AirPlay and printers on this network, whether it keeps devices apart, a device's own Wi-Fi, and what makes a cast stutter
        [--quick]             Bonjour and the neighbour cache only, without the sweep or pings

    Awake & agents
      awake                 Keep the Mac awake until Ctrl-C; closing the lid sleeps it unless --lid-closed
        [--for 90m|2h|45s]  Stop after a while
        [--until-quiet]     Stop once the Mac stays below 16 KB/s
        [--app <id>]        With --until-quiet, watch one app only
        [--quiet 1…60]      Quiet minutes that end it (3 default)
        [--display]         Keep the display on too
        [--lid-closed]      Keep running with the lid closed, 8h at most; needs the app's power helper
        [--json]            JSON summary at the end
      awake [--display] [--lid-closed] -- <command> [args]  Stay awake while a command runs
        [--json]            Summary on stderr with the bytes its processes moved; exits with its status
      awake --while-frontmost <app>  Stay awake only while that app (Keynote, or a bundle ID) is in front
        [--display]         Keep the screen on too; otherwise only the Mac stays awake and the screen may dim
        [--for 90m|2h]      End after a while, even with the app in front
        [--json]            JSON summary; switching away lets the Mac sleep, it ends when the app quits or at 20% battery
      settings awake-on-power on|off  The app stays awake while plugged in and lets go when unplugged
      settings keep-screen-on on|off  Keep the screen on too, for everything the app keeps awake
      sessions [--days 1…365] [--json]  Awake sessions and AI agent runs the app recorded
      agent-log [--json]    Every host an AI agent and the commands it started (npm, pip, curl) contacted, with bytes; the latest session, or this agent's own
        [--all]             Every session in the log (kept 30 days; the app records it with Pro)
        [--since 2h|3d|2026-10-30]  Sessions since then
        [--agent claude]    One agent: claude, codex, cursor, gemini, aider…
        [--flagged]         Only first-time hosts, plain HTTP, uploads over 10 MB, bare addresses, paste, file-share and tunnel sites
        [--watch]           Record live in this terminal instead, without the app; nothing is saved
      history forget <host> [--subdomains] [--json]  Remove a site from every history that names hosts: blocked
        [--subdomains]      attempts, the agent network log, agent runs and Protection's notices; also www. and the rest
      history clear --hour|--today|--all [--json]  Clear those histories for the last hour, today or everything
      agent-event <kind>    For an agent's hooks: start, working, waiting, done or failed
        [--agent name]      claude, codex, gemini…; found from the hook's process if left out
        [--session id]      Tells runs in one folder apart
        [--cwd path]        The project folder; the current one by default
        [--message text]    Shown in the notification, up to 200 characters
        [--stdin-json]      Read the hook's JSON from stdin (Claude Code, Codex, Gemini CLI)
        [--json-arg]        Read it from the last argument (Codex notify)
        [--verbose]         Say what happened; otherwise prints nothing and always exits 0
      why <url|host> [--json]  The layer that stops a connection; exits 1 if one failed
                            The full URL is requested, query included; output hides query values
        [--app <id>]        Also check that app's rules, the proxy in its environment and its open connections
        [--proxy <url>]     Test through the proxy address the app uses by its own setting
        [--failed-at <time>]  When the app failed (14:05 or ISO 8601), kept beside the check's own time
        [--context container|vm|remote|provider]  Where the failing code runs; provider: a hosted service's own servers
        [--error <text>]    The error the app got, to recognise a service's own "not available in your region"
                            A failure is also checked for a block on this network: one DNS-over-HTTPS question to
                            Cloudflare (or Quad9, settings block-check-resolver), only while it's diagnosed
      down [service|host…] [--json]  Is it them or me? Public status pages of Slack, Zoom, GitHub and more,
                            and whether each connects from here: blocked on this network, or not offered in your region
        [--all]             Every page Kilobat knows; with no service, those of the apps running now
        [--list]            The services, their pages and endpoints, without asking any
      restrictions --country XX [--json]  What public reports expect in a country. A guide, not a live probe.
      explain <process|host…> [--json]  What a process or host is, how much is normal, what breaks if you block it
        [--process <name> --host <name>]  Ask about one connection: its process and its host together
      path [--json]         Show filters, VPNs and DNS on this Mac’s network path
      conditions [--json]   Metered, Low Data Mode, VPN, latency, battery and heat, with advice

    Control
      profile [name]        List or select essentials, work, unrestricted
      allow|block <bundle-id>  Save an allow or block rule
        [--minutes 1…1440]  Make the rule temporary
        [--profile name]    Use another profile than the active one
        [--developer]       Everything signed by the app's Team ID instead, helpers that appear later too (never Apple's)
      reset <bundle-id>     Remove an app's rule [--profile name]
      rules [--json]        Review a profile's rules [--profile name]
      rules add allow|block <app> <domain|IP|CIDR>  One app's destination rule; a domain covers its subdomains
        [--port N]          Only this port
        [--protocol any|tcp|udp]  Only TCP or only UDP
        [--direction any|outgoing|incoming]
        [--exact]           This host name only, not its subdomains
        [--profile name]    Use another profile than the active one
        [--minutes 1…1440]  Make the rule temporary
      rules remove <rule-id>  Remove a destination rule (ids are in rules --json)
      blocklists [--json]   Blocklist subscriptions: entries, last update, errors
      blocklists add <https-url> [--name <name>]  Subscribe to a hosts file or domain list; checked daily, blocks every app
      blocklists remove|on|off <id>  Remove, or turn one off and on
      blocklists update     Download the subscribed lists now
      connections [--log] [--json]  This session's connection log: allowed and blocked, last hour, in the app's memory only
      connections --hits [--json]  How often each rule decided a connection, today and in all
      ask-destinations [--json]  Apps that ask before reaching a new destination
      ask-destinations on|off <app>  Ask before this app reaches a site its rules don't cover (answer with approve|deny --scope)
      new-apps [--json]     Apps alert mode let through without a rule, to review (settings new-apps alert)
      new-apps reviewed <app-id> | clear  Take one off the list, or empty it
      limit [GB]            Read or set this network's data budget; approximate, as usage is sampled
        [--mode off|alert|block]  New budgets default to alert
        [--cycle session|daily|weekly|monthly]  When it starts over (session: only when reset)
        [--reset-day N]     Day it starts: 1–31 monthly, 1 (Monday) to 7 weekly
        [--alert 50,80,100]  Notify at these percentages once per cycle, or none
      quota <bundle-id> <GB>  Limit one app's data per budget cycle
        [--upload]          Count uploads only
        [--all-networks]    Count every network, not just this one
      quota <bundle-id> --remove  Remove an app's quota
      quota --list [--json]  Quotas with use in the current cycle
      pack [status] [--json]  Data packs such as a travel eSIM: what's left and when it runs out at the last 3 days' pace
      pack add <GB> <days|YYYY-MM-DD>  Add a pack that starts now, on this network unless --network says otherwise
        [--network <name>]  A network Kilobat has seen, or text the names contain, such as iPhone; repeat for more
        [--name <label>]    What to call it, such as "Japan eSIM"
        [--start YYYY-MM-DD]  When it started, if not now
      pack correct <GB-left>  Set what your carrier's app says is left; Kilobat counts this Mac only [--pack <name>]
      pack end [--pack <name>]  End the pack now; it stays in the history
      updaters [--json]     Updaters paused on metered networks, update bytes that got through, apps that update inside
      updaters on|off       Pause updater helpers while the network is metered (on by default); the apps keep working
      uploads [--json]      Apps uploading a lot now: rate, sent so far, time left when the total is known; and held ones
      uploads hold <app> [--until unmetered|fast|fast:<Mbps>|2h|manual]  Hold an app's upload for a better network (Pro)
      uploads resume <app>  Let a held upload go now
      settings [name [value]]  Read or change Kilobat's settings; new-apps allow|ask|block
      approvals [--json]    Apps waiting for approval while new-apps is ask
      approve|deny <app-id>  deny blocks a waiting app at once; approve asks you to confirm in the app
        [--minutes 1…1440]  Decide for a while instead
        [--duration once|until-quit|hour|forever]  once: only what's waiting; until-quit: until that process exits
        [--scope host|domain|anywhere]  For a new-destination prompt (pass its approval id): the hosts shown, the site, or the whole app
      block-host|unblock-host <domain|IP|CIDR>  Block for every app, *.example.com style
        [--app <id>]        Only for one app, as a connection rule
      verdict <host> [--json]  Every rule that matches, in the filter's order, the one that decides, and how to change each
        [--app <id>]        For this app (alone: the app's own rules)
        [--port N]          The destination port
        [--incoming]        An incoming connection
      verdict --blocked [1…50]  The rules behind the latest blocked attempts, as the filter recorded them
      protect [status] [--json]  Protection: known threats, trackers in apps and the agent guard, with list status
      protect on|off        Turn threat blocking on or off (Pro; on by default with Pro)
        [--threats]         Malware, phishing and scam destinations, in every app
        [--trackers]        Tracker and ad hosts in apps (off by default)
        [--agents]          The agent guard: agents and what they start also skip paste sites, tunnels, raw IPs, big uploads to new hosts
        [--list <id>]       The tracker list: hagezi-light (default), hagezi-normal, oisd-small or stevenblack
      protect update [--json]  Download the lists now, keeping the last good copy of any that fails
      protect check <host> [--json]  Whether a host is listed, by which list and why; exits 1 if Kilobat blocks it
      protect allow|unallow <host>  Allow a site and its subdomains past every Protection list, or undo it
      quit <PID> [--force]  Quit a process, e.g. one using the network

    Setup
      open                  Open the native Mac app
      doctor                Check the app, filter and monitoring
      doctor <url|host>     The same connection check as why
      completion [shell]    Print a zsh, bash or fish completion script
      mcp                   MCP server for AI agents over stdio
      update                Use Kilobat.app's copy, which updates with the app (or brew upgrade without the app)
      version|--version     Print version
      help [command|--all]  Show an overview, one command or the full reference

    Expert tools
      blocked-history                     Archived blocked-flow metadata (JSON)
      connection-rules                    List destination rules (JSON)
      connection-rule allow|block <app> <host> [port] [direction]
      remove-connection-rule <UUID>       Remove a destination rule
      destinations [--pid PID] [--json]   Observed process sockets
      devices [--all] [--bonjour] [--json]  Local neighbor cache: new, known or unknown on this network
      devices name <MAC> <name>           Name a device; an empty name removes it
      devices mark <MAC> mine|unknown|ignored  Answer for a new device, as the app's alert does
      devices type <MAC> <type>|auto      Set a device's type (camera, tv, speaker, printer, …); auto goes back to Kilobat's reading
      interfaces [--json]                 Separate physical / VPN counters
      trace <host>                        Route probe, up to 30 hops; stops after 5 silent hops in a row
        [--rounds 2…10]                   Trace several times, 3 probes a hop, and show each hop's loss and delay
        [--protocol udp|icmp]             UDP (default) or ICMP echo, which more routers and servers answer; TCP needs root
        [--max-hops 1…64] [--size 60…1500]  Highest hop probed (30) and probe size in bytes
        [--watch]                         Re-trace on an interval, one probe a hop, like mtr; Ctrl-C stops early
        [--interval 5s] [--for 15m]       Watch every 1–60 s, for up to 4h; stops if the Mac sleeps or the network changes
        [--alert]                         During a watch, beep when the destination loses 5%+ or answers in 150 ms+ for 30 s
        [--json] [--csv]                  The hop-by-hop summary as JSON; a watch as CSV, one line per hop per round
      dns-benchmark                       Resolver timings as JSON
      dns-profile <https-endpoint>        Export encrypted-DNS profile XML
      lan-test <server> [--reverse]       Five-second iperf3 test to a device running iperf3 -s
        [--json]                          Mbps, bytes and retransmissions; needs iperf3 installed by you
      blocklist status|import <path>|clear  Manage a domain list
      domain-exception <app> <domain>     Save a domain exception
      remember-network                    Remember current profile and budget
      scope external|wifi|wired           Set process monitoring scope
      http-check <URL> [--json]           DNS/connect/TLS/first-byte timing
      router-counters <control-URL>       Read whole-router UPnP counters
      signature <PID>                     Inspect process signing
      bonjour <_service._tcp>             Browse service instances
      discover <private-IP-or-subnet>     Explicit host discovery (requires nmap)
      capture <interface> <file.pcap>     Explicit bounded packet capture
      wake <MAC-address>                  Send a local Wake-on-LAN packet
      spots [save <name>|remove <id>]     Saved Wi-Fi spots (JSON)
      scan-history / route-history        Saved scans and routes (JSON; scan-history --csv for a spreadsheet)
        [--host <host>]                   One host's traces and watches hop by hop: loss, best, average, worst, route changes
        [--watches]                       Watched routes: id, host, rounds and how each ended
        [--watch <id>] [--json|--csv]     One watch: its hop table, destination and route changes, or every sample
      outages / speed-history [--days N]  Persisted records (JSON)

    Live screens: q quit · s sort · f filter · / search.
    Data commands switch to JSON when piped. NO_COLOR or --no-color disables colour.
    Wi-Fi names and filter status come from the running app, which has
    the Location permission macOS requires.
    Monitor mode: live traffic works without root. Access rules are saved
    but require a signed, activated Network Extension to block traffic.
    CLI and UI share profiles and rules. History is recorded by the UI.
    No telemetry or accounts.
    """
}
struct CLIError: LocalizedError {
    let message: String
    let title: String
    let code: String
    let suggestion: String?
    init(_ message: String, title: String = "Command failed", code: String = "command_failed", suggestion: String? = nil) {
        self.message = message
        self.title = title
        self.code = code
        self.suggestion = suggestion
    }
    var errorDescription: String? { message }
}
