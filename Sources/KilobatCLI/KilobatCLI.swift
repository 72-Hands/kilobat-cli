import Foundation
import Darwin
import KilobatCore

@main
struct KilobatCLI {
    @MainActor static func main() async {
        LocalFiles.movesUnreadableAside = false
        // Use English for the shared core, regardless of the Mac's language.
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain(defaults.volatileDomain(forName: UserDefaults.argumentDomain).merging(["AppleLanguages": ["en"]]) { $1 }, forName: UserDefaults.argumentDomain)
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        exit(await invoke(Array(CommandLine.arguments.dropFirst())))
    }

    @MainActor static func invoke(_ arguments: [String]) async -> Int32 {
        let options: CLIOptions, words: [String]
        do { (options, words) = try CLIOptions.parse(arguments, environment: Terminal.environment) }
        catch {
            let explicitHuman = arguments.contains("--output=human") || arguments.contains("-o=human") ||
                zip(arguments, arguments.dropFirst()).contains { ["-o", "--output"].contains($0.0) && $0.1 == "human" } ||
                Terminal.environment["KILOBAT_OUTPUT"] == "human"
            let command = arguments.first(where: { !$0.hasPrefix("-") }) ?? ""
            let output = CLIOutput(format: Terminal.piped && !explicitHuman ? .json : .human, command: command, options: CLIOptions())
            return CLIOutput.$active.withValue(output) { output.finish(CLIError.typed(error)) }
        }

        let bare = words.isEmpty && !options.help && !options.version
        // Preserve the published bare overview, including when piped. Only a
        // requested machine format turns the bare command into a traffic read.
        let overview = bare && (options.format == nil || options.format == .human)
        let invocation = CLIInvocation.resolve(options.version ? ["version"] : bare && !overview ? ["traffic", "show"] : words)
        let format: CLIFormat = overview ? .human : invocation.selectedFormat(options, versionFlag: options.version)
        let showingHelp = options.help || invocation.name == "help"
        let name = showingHelp ? "help" : invocation.name
        var settings = options
        settings.page = !showingHelp && (format == .json || format == .jsonl) &&
            (invocation.route?.listKey != nil || name.hasSuffix(" list"))
        settings.listKey = invocation.route?.listKey
        settings.watch = !showingHelp && invocation.route?.streams == true
        settings.pageScope = (try? digest([invocation.name] + invocation.rest + [options.profile ?? ""])) ?? invocation.name
        let output = CLIOutput(format: format, command: name, options: settings)

        return await CLIOutput.$active.withValue(output) {
            var request: CLIRequest?
            let deadline = options.timeout.map { seconds in
                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + seconds)
                // The main actor can be blocked reading stdin. The deadline
                // must be able to report the error on the timer's own queue.
                timer.setEventHandler { @Sendable in
                    Terminal.leave()
                    exit(CLIOutput.$active.withValue(output) {
                        output.finish(CLIError("The command timed out. Its outcome may be unknown.", status: .deadline))
                    })
                }
                timer.resume()
                return timer
            }
            let localSignalHandlers = ["awake run", "route watch", "agents watch", "low-latency run", "mcp"]
            let cancellation = localSignalHandlers.contains(invocation.name) ? nil : signalSource(SIGINT, output: output)
            defer { deadline?.cancel(); cancellation?.cancel() }

            do {
                if showingHelp {
                    let topic = options.help ? words : Array(words.dropFirst())
                    let full = topic == ["--all"]
                    if CLIOutput.machine {
                        try CLIOutput.object(["text": CLICommands.help(topic: full ? [] : topic)])
                    } else if topic.isEmpty {
                        CLIOutput.text(quickHelp())
                    } else {
                        CLIOutput.text(try CLICommands.renderHelp(topic: full ? [] : topic))
                    }
                    return output.finish()
                }
                if overview {
                    if Terminal.interactive { await menu(showMark: true) }
                    else { CLIOutput.text(Terminal.output.wordmark + "\n\n" + quickHelp(includeHeading: false)) }
                    return output.finish()
                }
                if words.first == "menu" && words.count == 1 {
                    CLIOutput.diagnostic("kilobat: 'menu' is deprecated. Run 'kilobat' to open the menu.", essential: true)
                    if Terminal.interactive && !CLIOutput.machine { await menu() }
                    else if CLIOutput.machine { try CLIOutput.object(["text": CLICommands.help(topic: [])]) }
                    else { CLIOutput.text(quickHelp()) }
                    return output.finish()
                }
                guard let route = invocation.route else {
                    throw CLIError("Unknown command '\(words.joined(separator: " "))'.", hint: "kilobat --help")
                }
                if let alias = invocation.original {
                    CLIOutput.diagnostic("kilobat: '\(alias)' is deprecated. Use 'kilobat \(route.name)'.", essential: true)
                }
                if options.verbosity > 0 && route.name != "agents record" {
                    CLIOutput.diagnostic("kilobat: \(route.name) · \(format.rawValue) output")
                    if options.verbosity > 1 {
                        let limit = options.timeout.map { "\($0) s" } ?? "none"
                        CLIOutput.diagnostic("kilobat: Interactive input \(options.nonInteractive ? "off" : "on") · deadline \(limit)")
                    }
                }
                if options.cursor != nil && !settings.page {
                    throw CLIError("--cursor requires a list command and JSON output.")
                }
                if options.nonInteractive && route.needsYes && !options.yes {
                    throw CLIError("This command \(route.summary.prefix(1).lowercased() + route.summary.dropFirst()). Pass --yes to proceed.",
                                   code: "confirmation_required", hint: "kilobat \(route.name) --help")
                }
                if options.nonInteractive && ["wifi password", "wifi share"].contains(route.name) {
                    throw CLIError("Saved Wi-Fi credentials require macOS confirmation in a terminal.", status: .permission)
                }
                let body = try options.jsonBody ? inputBody(for: invocation) : nil
                let args = try invocation.handlerArguments(options: options, format: format, body: body)
                if options.nonInteractive && ["packets record", "dns update"].contains(route.name) {
                    throw CLIError("macOS administrator confirmation requires an interactive terminal.", status: .permission)
                }
                let report = args.first == "support-report" ? try WiFiCLI.parseSupportReport(args) : nil
                if let key = options.requestID {
                    guard route.writes, !route.streams, !args.contains("--"), !args.contains("--password-stdin"),
                          !args.contains("--stdin-json"), !args.contains("--json-arg"), route.name != "awake run" else {
                        throw CLIError("--request-id requires a bounded write with no separate stdin or child process.")
                    }
                    let intent = args.filter { $0 != "--json" }
                    let pending = try CLIRequest(id: key, command: route.name, args: intent, report: report)
                    if let saved = pending.replay {
                        try output.replay(saved["result"])
                        let status = (saved["status"] as? NSNumber).flatMap { CLIExit(rawValue: $0.int32Value) } ?? .internalFailure
                        if status == .success { return output.finish() }
                        let fields = saved["error"] as? [String: Any]
                        return output.finish(CLIError(fields?["message"] as? String ?? "The previous request failed.",
                                                      status: status, code: fields?["code"] as? String,
                                                      hint: fields?["try"] as? String,
                                                      retryAfter: fields?["retry_after"] as? Int))
                    }
                    request = pending
                }
                let progress = route.streams || ["awake run", "mcp"].contains(route.name) ? nil : output.progress()
                defer { progress?.cancel() }
                if let report { try await WiFiCLI.supportReport(report) }
                else { try await run(args) }
                if route.name != "mcp", LocalFiles.refusedWrites > 0 {
                    throw preferencesWriteRefused
                }
                try request?.complete(result: output.result(), failure: nil)
                return output.finish()
            } catch {
                let failure = CLIError.typed(error)
                do { try request?.complete(result: output.result(), failure: failure) }
                catch { return output.finish(CLIError("Could not save the request receipt. The outcome may be unknown.", status: .localIO)) }
                let predicate = ["connection_failed", "blocked_by_protection", "vpn_leak_detected"].contains(failure.code)
                return output.finish(failure, legacyStatus: invocation.isAlias && predicate ? 1 : nil)
            }
        }
    }

    static var preferencesWriteRefused: CLIError {
        CLIError("Preferences were saved by a newer Kilobat. Update the CLI before writing.",
                 status: .incompatible, hint: "kilobat update")
    }

    private static func signalSource(_ signalNumber: Int32, output: CLIOutput) -> DispatchSourceSignal {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
        source.setEventHandler {
            Terminal.leave()
            exit(CLIOutput.$active.withValue(output) {
                output.finish(CLIError("Cancelled.", status: .cancelled))
            })
        }
        source.resume()
        return source
    }

    private static func inputBody(for invocation: CLIInvocation) throws -> [String] {
        guard invocation.route?.writes == true, !invocation.isAlias, invocation.rest.isEmpty, isatty(STDIN_FILENO) == 0 else {
            throw CLIError("--stdin-json takes one JSON body on stdin for a write. Leave out positional command arguments.")
        }
        struct Body: Decodable { let args: [String] }
        var data = Data()
        while data.count <= 65_536 {
            guard let part = try FileHandle.standardInput.read(upToCount: 65_537 - data.count), !part.isEmpty else { break }
            data.append(part)
        }
        guard data.count <= 65_536, let body = try? JSONDecoder().decode(Body.self, from: data),
              !body.args.contains(where: { ["--", "--stdin-json", "--password-stdin", "--json-arg"].contains($0) || $0.contains("\0") }) else {
            throw CLIError("Provide a JSON object with an args array of strings, up to 64 KiB.")
        }
        return body.args
    }

    @MainActor static func run(_ args: [String]) async throws {
        guard let command = args.first else { throw CLIError("Choose a command.", hint: "kilobat --help") }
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
        case "completion" where args.dropFirst().first == "--man":
            try allow(args, ["--man"])
            CLIOutput.text(CLICommands.manPage())
        case "completion":
            guard args.count <= 2 else { throw CLIError("Use completion <zsh|bash|fish|--man>.") }
            let shell = args.count == 2 ? args[1] : URL(fileURLWithPath: Terminal.environment["SHELL"] ?? "zsh").lastPathComponent
            CLIOutput.text(try CLICommands.completion(shell))
        case "schema":
            try CLIOutput.object(try CLICommands.schema(Array(args.dropFirst()).filter { $0 != "--json" }))
        case "update":
            try allow(args, [])
            let path = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
            if var steps = TerminalSteps("Update Kilobat") {
                switch CommandLineTool.source(resolved: path) {
                case .app:
                    steps.step(.done, "This copy updates with Kilobat.app")
                    steps.group()
                    steps.step(.waiting, "Check for updates in the app")
                    steps.action(1, "Open the Kilobat menu")
                    steps.action(2, "Choose Check for updates…")
                case .homebrew:
                    steps.step(.done, "Installed with Homebrew")
                    steps.group()
                    steps.step(.waiting, "Upgrade with Homebrew")
                    steps.action(1, "Run brew upgrade seifip/kilobat/kilobat")
                case .other:
                    steps.step(.done, "Standalone command-line tool detected")
                    steps.group()
                    steps.step(.waiting, "Download the latest signed CLI")
                    steps.action(1, "Open", url: "https://kilobat.app")
                }
                steps.group()
                steps.close("kilobat --version", "Check the installed version")
                return
            }
            switch CommandLineTool.source(resolved: path) {
            case .app: CLIOutput.text("This copy updates with Kilobat.app. Open its menu and choose Check for updates…")
            case .homebrew: CLIOutput.text("Update with: brew upgrade seifip/kilobat/kilobat")
            case .other: CLIOutput.text("Download the latest signed CLI at https://kilobat.app.")
            }
        case "version":
            try allow(args, ["--json"])
            let build = await CLIBuildVersion.load()
            if args.contains("--json") { try CLIOutput.object(build.fields) }
            else { CLIOutput.text("kilobat \(version) (\(build.commit) \(build.date))") }
        case "login", "logout", "auth":
            let status = command == "auth"
            if status { guard args.filter({ $0 != "--json" }) == ["auth", "status"] else { throw CLIError("Use auth status.") } }
            else { try allow(args, []) }
            if args.contains("--json") { try CLIOutput.object(["mode": "local", "account_required": false]) }
            else { CLIOutput.text("Kilobat works on this Mac without signing in.") }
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
                if CLIOutput.machine {
                    try CLIOutput.object(NetworkProfile.allCases.map { profile in
                        ["name": profile.cliName, "active": store.preferences.profile == profile,
                         "summary": store.preferences.behaviourSummary(for: profile)] as [String: Any]
                    })
                    return
                }
                for profile in NetworkProfile.allCases {
                    CLIOutput.text("\(store.preferences.profile == profile ? Terminal.live : Terminal.pending) \(profile.cliName)  \(store.preferences.behaviourSummary(for: profile))")
                }
            } else {
                let profile = try selectProfile(args[1], in: store)
                CLIOutput.text("\(Terminal.done) \(profile.title) profile selected. UI updates on the next sample.")
                CLIOutput.text("  Rules are saved; enforcement requires the open app and its active signed filter.")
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
                CLIOutput.text(store.removeRule(id, in: profile)
                    ? "\(Terminal.done) Removed the rule for \(id) in \(profile.title). It now follows the default: \(store.preferences.newAppsMode(for: profile).rawValue)."
                    : "No rule for \(id) in \(profile.title).")
                return
            }
            try saveAppRule(id, allowed: command == "allow", minutes: options.minutes, profile: profile, in: store)
            CLIOutput.text("\(Terminal.done) Saved \(command) rule for \(id) in \(profile.title)\(options.minutes.map { " for \($0) minutes" } ?? "").")
            CLIOutput.text("  Enforcement requires the open app and its active signed filter.")
        case "rules" where args.count > 1 && ["add", "remove"].contains(args[1]):
            try FirewallCLI.rules(args)
        case "rules":
            let store = TrafficStore(startMonitoring: false)
            let options = try ruleOptions(args, command: command)
            guard options.id == nil, options.minutes == nil else { throw CLIError("Use rules [--profile name] [--json].") }
            let profile = options.profile ?? store.preferences.profile
            if args.contains("--json") { CLIOutput.json(try rulesJSON(store, profile: profile, app: await WiFiCLI.connection())); return }
            CLIOutput.text("\(profile.rawValue)\(profile == store.preferences.profile ? " (active)" : "") · saved access rules")
            if profile == .unrestricted { CLIOutput.text("Unrestricted allows every app; its rules apply only after switching to Essentials or Work."); return }
            let rules = store.preferences.rules[profile.rawValue] ?? [:]
            CLIOutput.text("Apps without a rule: \(store.preferences.newAppsMode(for: profile).rawValue)")
            for (id, allowed) in rules.sorted(by: { $0.key < $1.key }) { CLIOutput.text("\(allowed ? "allow" : "block")  \(id)") }
            for (key, rule) in (store.preferences.temporaryRules ?? [:]).filter({ $0.key.hasPrefix(profile.rawValue + "|") && $0.value.expires > Date() }).sorted(by: { $0.key < $1.key }) {
                CLIOutput.text("\(rule.allowed ? "allow" : "block")  \(key.dropFirst(profile.rawValue.count + 1)) · until \(rule.expires.formatted(date: .omitted, time: .shortened))")
            }
            CLIOutput.text("Saved rules · check the app for live filter status")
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
                if args.contains("--json") { CLIOutput.json(try DiagnosticsCLI.encode(summary)); return }
                CLIOutput.text("Kilobat · last \(days) days · Internet ↓ \(TrafficFormat.bytes(summary.downloadBytes))  ↑ \(TrafficFormat.bytes(summary.uploadBytes))")
                for app in summary.topApps { CLIOutput.text("  \(pad(app.name, 30))\(TrafficFormat.bytes(app.bytes))") }
                if summary.localBytes > 0 { CLIOutput.text("  Local network: \(TrafficFormat.bytes(summary.localBytes)), not counted") }
                if summary.localBytes > 0 { CLIOutput.text("Local network and AirDrop: \(TrafficFormat.bytes(summary.localBytes)), not counted above") }
                return
            }
            if args.contains("--json") {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
                CLIOutput.json(try encoder.encode(usage))
            } else if args.contains("--csv") {
                // One row per app per sample, so a spreadsheet can pivot by app; the totals row has an empty app.
                CLIOutput.text("timestamp,app,download_bytes,upload_bytes,bytes")
                for entry in usage {
                    let time = ISO8601DateFormatter().string(from: entry.date)
                    CLIOutput.text("\(time),,\(entry.received),\(entry.sent),\(entry.total)")
                    for (app, bytes) in entry.apps.sorted(by: { $0.key < $1.key }) where bytes > 0 { CLIOutput.text("\(time),\(csv(app)),,,\(bytes)") }
                }
            } else {
                CLIOutput.text("Kilobat · last \(days) days (recorded while the app is running)")
                CLIOutput.text("↓ \(TrafficFormat.bytes(usage.reduce(0) { $0 + $1.received }))  ↑ \(TrafficFormat.bytes(usage.reduce(0) { $0 + $1.sent }))")
                CLIOutput.text("\(usage.count) samples · data stays on this Mac · --summary for top apps")
            }
        case "open":
            try allow(args, [])
            let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            let candidates = [URL(fileURLWithPath: "/Applications/Kilobat.app"), executable.deletingLastPathComponent().appendingPathComponent("Kilobat.app"), executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("dist/Kilobat.app")]
            guard let app = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw CLIError("App bundle not found. Run script/build_and_run.sh first.") }
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/open"); process.arguments = [app.path]; try process.run(); process.waitUntilExit()
            if process.terminationStatus != 0 { throw CLIError("Could not open the app.") }
        case "doctor" where args.dropFirst().contains(where: { $0 != "--json" }):
            // kilobat doctor <host>: the connection check, the same as kilobat why <host>.
            try await AwakeCLI.run(["why"] + args.dropFirst())
        case "doctor":
            try allow(args, ["--json"])
            if args.contains("--json") {
                let app = await WiFiCLI.connection()
                try CLIOutput.object([
                    "macos": ProcessInfo.processInfo.operatingSystemVersionString,
                    "nettop": FileManager.default.isExecutableFile(atPath: "/usr/bin/nettop"),
                    "app_running": app != nil,
                    "filter_active": app?["filteringActive"] ?? NSNull(),
                    "pro": app?["pro"] ?? NSNull(),
                    "config_directory": CLIPaths.config.path,
                    "state_directory": CLIPaths.state.path,
                    "cache_directory": CLIPaths.cache.path
                ])
                return
            }
            if var steps = TerminalSteps("Check Kilobat setup") {
                steps.step(.done, "macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
                let available = FileManager.default.isExecutableFile(atPath: "/usr/bin/nettop")
                steps.step(available ? .done : .failed, available ? "Apple nettop available" : "Apple nettop unavailable")
                steps.step(.done, "Shared local preferences and usage history")
                steps.group()
                steps.step(.running, "Checking the Kilobat app")
                guard let app = await WiFiCLI.connection() else {
                    steps.step(.skipped, "The Kilobat app is not running")
                    steps.detail("History, Wi-Fi names and blocking need the app.")
                    steps.group()
                    steps.close("kilobat open", "Open the app")
                    return
                }
                steps.step(.done, "Kilobat app running")
                if let ssid = app["ssid"] as? String { steps.detail("Wi-Fi: " + ssid) }
                switch app["filteringActive"] as? Bool {
                case true?: steps.step(.done, "Network filter active")
                case false?:
                    steps.step(.skipped, "Network filter off")
                    steps.detail("Rules are saved but not enforced. Turn on the filter in Kilobat › Profiles.")
                default: steps.step(.skipped, "Filter status unavailable")
                }
                let pro = app["pro"] as? Bool == true
                steps.step(pro ? .done : .skipped, pro ? "Kilobat Pro" : "Kilobat Free")
                if !pro { steps.detail("Blocking, budgets and history need Pro in the app.") }
                steps.group()
                steps.close("kilobat traffic show", "Check live traffic")
                return
            }
            CLIOutput.text("\(Terminal.done) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
            CLIOutput.text("\(FileManager.default.isExecutableFile(atPath: "/usr/bin/nettop") ? Terminal.done : Terminal.failed) Apple nettop traffic monitoring")
            CLIOutput.text("\(Terminal.done) Shared local preferences and usage history")
            guard let app = await WiFiCLI.connection() else {
                CLIOutput.text("\(Terminal.pending) The Kilobat app is not running. History, Wi-Fi names and blocking need it: kilobat open")
                return
            }
            CLIOutput.text("\(Terminal.done) Kilobat app running\((app["ssid"] as? String).map { " · on \($0)" } ?? "")")
            switch app["filteringActive"] as? Bool {
            case true?: CLIOutput.text("\(Terminal.done) Network filter active: rules and blocking budgets can stop new connections")
            case false?: CLIOutput.text("\(Terminal.pending) Network filter off: rules are saved but not enforced. Turn it on in Kilobat › Profiles.")
            default: CLIOutput.text("\(Terminal.pending) Filter status unavailable")
            }
            CLIOutput.text((app["pro"] as? Bool) == true ? "\(Terminal.done) Kilobat Pro" : "\(Terminal.pending) Kilobat Free: blocking, budgets and history need Pro in the app")
        default: throw CLIError("Unknown command '\(command)'. Run kilobat --help.")
        }
    }

    static let version = "0.55.6"

    /// Rejects arguments a command doesn't know instead of silently ignoring them. `valued` flags take the next argument.
    static func allow(_ args: [String], _ flags: Set<String>, valued: Set<String> = []) throws {
        var index = 1
        while index < args.count {
            let flag = args[index]
            guard flags.contains(flag) else { throw CLIError("Unexpected '\(flag)'. Run kilobat \(args[0]) --help.") }
            guard !valued.contains(flag) || index + 1 < args.count else { throw CLIError("\(flag) needs a value.") }
            index += valued.contains(flag) ? 2 : 1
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
        if let error = store.error { throw CLIError("Traffic monitoring failed: \(error)", status: .internalFailure) }
        // The app's network usage and filter state change slowly; refresh them every 10 s.
        var app = await WiFiCLI.connection(), fetched = Date()
        if watch && !json && Terminal.interactive { await liveMonitor(store, app: app) }
        else if watch {
            while true {
                if Date().timeIntervalSince(fetched) >= 10 { app = await WiFiCLI.connection(); fetched = Date() }
                if json { CLIOutput.json(try statusJSON(store, app: app)) } else { CLIOutput.text(dashboard(store, app: app).joined(separator: "\n") + "\n") }
                fflush(stdout)
                try? await Task.sleep(for: .seconds(1))
            }
        } else if json { CLIOutput.json(try statusJSON(store, app: app)) }
        else { CLIOutput.text(dashboard(store, app: app).joined(separator: "\n")) }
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
                lines.append("  " + Terminal.accent("/") + " " + store.search + Terminal.accent("▏") + Terminal.dim("   Enter keep · Esc clear"))
            } else {
                let search = store.search.isEmpty ? "" : " “\(store.search)”"
                lines.append(Terminal.dim("  q quit · s sort: \(bySession ? "session" : "live") · f filter: \(store.filter.lowercased()) · / search\(search)"))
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
        var lines = ["", Terminal.bold("  Live traffic"), "  \(store.networkKind)\(via.map { " · via \($0)" } ?? "") · \(app?["metered"] as? Bool ?? store.metered ? "Metered" : "Unmetered") · \(store.preferences.profile.title) · Filtering status: see app", ""]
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
        guard Terminal.interactive else { return }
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
            do { try await run(command) } catch {
                let failure = CLIError.typed(error)
                CLIOutput.diagnostic(failure.diagnostic(command: command.first ?? "", status: failure.status.rawValue), essential: true)
            }
            // Live screens return straight to the menu; one-shot output stays until a keypress.
            if !command.contains("--watch") {
                CLIOutput.text(Terminal.dim("\n  Press any key to return to the menu"))
                Terminal.enter(screen: false); _ = await Terminal.waitForKey(3600); Terminal.leave()
            }
        }
    }

}
