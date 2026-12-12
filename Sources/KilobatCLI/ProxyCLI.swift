import Foundation
import KilobatCore

/// `kilobat proxy` and `kilobat vpn`: what proxy apps and VPNs do with this Mac's traffic. Read-only.
enum ProxyCLI {
    static let usage = "Use proxy [routes [--app <name>] | test] [--controller host:port] [--secret-stdin] [--json], or vpn [leaks] [--json]."
    /// An API Kilobat didn't find on its own, such as a core started by hand.
    nonisolated(unsafe) static var manual: ClashAPI?

    static func run(_ args: [String]) async throws {
        var args = args
        var controller: String?
        var secret = Terminal.environment["KILOBAT_PROXY_SECRET"]
        var filtered: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "--controller" {
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { throw CLIError(usage) }
                controller = args[i + 1]; i += 2
            } else if args[i] == "--secret-stdin" {
                guard Terminal.inputPiped, let value = readLine(), !value.isEmpty else {
                    throw CLIError("Pipe the secret to --secret-stdin or set KILOBAT_PROXY_SECRET.")
                }
                secret = value; i += 1
            } else if args[i] == "--secret" || args[i].hasPrefix("--secret=") {
                throw CLIError("Use --secret-stdin or KILOBAT_PROXY_SECRET.", hint: "kilobat proxy show --help")
            } else {
                filtered.append(args[i]); i += 1
            }
        }
        args = filtered
        if let controller { manual = ClashAPI(controller: controller, secret: secret) }
        let json = args.contains("--json"), rest = args.filter { $0 != "--json" }
        if rest.first == "vpn" {
            switch rest.dropFirst().first {
            case nil: try await vpn(json: json)
            case "leaks": try await leaks(json: json)
            default: throw CLIError(usage)
            }
            return
        }
        switch rest.dropFirst().first {
        case nil: try await status(json: json)
        case "routes":
            var app: String?
            if let index = rest.firstIndex(of: "--app") {
                guard index + 1 < rest.count else { throw CLIError(usage) }
                app = rest[index + 1]
            }
            try await routes(app: app, json: json)
        case "test": try await test(json: json)
        default: throw CLIError(usage)
        }
    }

    // MARK: Status

    static func status(json: Bool) async throws {
        let check = await TunnelCheck.run()
        let env = check.proxy
        if json { CLIOutput.json(try DiagnosticsCLI.encode(statusObject(check))); return }
        let system = env.system
        CLIOutput.text(system.any ? "System proxy: " + [system.http.map { "HTTP \($0)" }, system.https.map { "HTTPS \($0)" }, system.socks.map { "SOCKS \($0)" }, system.pac.map { "PAC \($0)" }].compactMap { $0 }.joined(separator: " · ") + (system.dead ? "  (nothing answers there)" : "") : "System proxy: off")
        if env.clients.isEmpty { CLIOutput.text("No proxy apps found.") }
        for client in env.clients {
            var parts = [client.running ? "running" : "not running"]
            if let mode = client.mode { parts.append(mode + " mode") }
            if let tun = client.tun { parts.append(tun ? "TUN on" : "TUN off") }
            if !client.ports.isEmpty { parts.append("ports " + client.ports.joined(separator: ", ")) }
            if let api = client.controller { parts.append("API " + api) }
            if let version = client.version { parts.append(version) }
            CLIOutput.text("\(client.name): " + parts.joined(separator: " · "))
        }
        let carriers = env.carriers.map { "\($0.name) (\($0.kind))" }
        if !carriers.isEmpty { CLIOutput.text("Carries other apps’ traffic: " + Array(Set(carriers)).sorted().joined(separator: ", ")) }
        CLIOutput.text("")
        for finding in check.findings where finding.id != "ok" || check.findings.count == 1 { CLIOutput.text("\(mark(finding.level)) \(finding.title). \(finding.detail)") }
    }

    struct StatusOutput: Encodable {
        let system: ProxyEnvironment.SystemProxy
        let clients: [ProxyEnvironment.Client]
        let carriers: [ProxyEnvironment.Carrier]
        let findings: [TunnelCheck.Finding]
    }
    static func statusObject(_ check: TunnelCheck) -> StatusOutput {
        StatusOutput(system: check.proxy.system, clients: check.proxy.clients, carriers: check.proxy.carriers, findings: check.findings)
    }

    static func mark(_ level: TunnelCheck.Finding.Level) -> String { level == .problem ? Terminal.failed : level == .warning ? Terminal.warning("!") : Terminal.done }

    // MARK: Routes

    /// The running clients that have an API Kilobat can read, with their live mode and TUN.
    static func apis() async throws -> [(client: ProxyEnvironment.Client, api: ClashAPI)] {
        if let manual {
            let ports = (try? await manual.ports()) ?? []
            return [(ProxyEnvironment.Client(name: "Proxy at " + manual.controller, running: true, controller: manual.controller, ports: ports), manual)]
        }
        let env = await ProxyEnvironment.current()
        let found = env.running.compactMap { client in ClashAPI(client).map { (client, $0) } }
        if found.isEmpty {
            throw CLIError(env.running.isEmpty ? "No proxy app is running." : "\(env.running.map(\.name).joined(separator: ", ")) runs, but Kilobat can’t find its API. Clash-based apps set it as external-controller in their config.")
        }
        return found
    }

    static func makeRoutes(app filter: String? = nil) async throws -> [ProxyRoute] {
        var all: [ProxyRoute] = []
        for (client, api) in try await apis() {
            let connections = try await api.connections()
            let lsof = await CommandRunner.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:ESTABLISHED"], timeout: 6)
            let owners = ProxyRoute.owners(lsof.output, proxyPorts: Set(client.ports))
            all += ProxyRoute.routes(connections, owners: owners)
        }
        if let filter { all = all.filter { $0.app.localizedCaseInsensitiveContains(filter) } }
        return all
    }

    static func routes(app: String?, json: Bool) async throws {
        let routes = try await makeRoutes(app: app)
        if json { CLIOutput.json(try DiagnosticsCLI.encode(routes)); return }
        guard !routes.isEmpty else { CLIOutput.text(app == nil ? "No connections go through the proxy right now." : "No connections from \(app!) go through the proxy right now."); return }
        for (name, list) in Dictionary(grouping: routes, by: \.app).sorted(by: { $0.key < $1.key }) {
            CLIOutput.text(name)
            for route in list.sorted(by: { $0.download + $0.upload > $1.download + $1.upload }).prefix(12) {
                let via = route.node == "DIRECT" ? "Direct" : route.node.hasPrefix("REJECT") ? "Blocked" : route.node + (route.group.map { " (\($0))" } ?? "")
                CLIOutput.text("  \(KilobatCLI.pad(route.host, 34)) \(KilobatCLI.pad(via, 26)) \(route.rule)")
            }
        }
    }

    // MARK: Node test

    struct NodeDelay: Encodable { let client: String; let group: String; let node: String; let delayMs: Int? }

    static func test(json: Bool) async throws {
        var results: [NodeDelay] = []
        for (client, api) in try await apis() {
            for group in try await api.groups() {
                guard let node = group.now else { continue }
                results.append(NodeDelay(client: client.name, group: group.name, node: node, delayMs: await api.delay(node)))
            }
        }
        if json { CLIOutput.json(try DiagnosticsCLI.encode(results)); return }
        guard !results.isEmpty else { CLIOutput.text("No proxy groups to test."); return }
        for result in results {
            CLIOutput.text("\(KilobatCLI.pad(result.group, 22)) \(KilobatCLI.pad(result.node, 28)) \(result.delayMs.map { "\($0) ms" } ?? "no answer")")
        }
    }

    // MARK: VPN

    @MainActor static func vpn(json: Bool) async throws {
        let killSwitch = killSwitch(await WiFiCLI.connection())
        let check = await TunnelCheck.run()
        if json { try WiFiCLI.printObject(try vpnObject(check, killSwitch: killSwitch)); return }
        CLIOutput.text("VPN: \(check.vpnState)" + (check.vpn.map { " · \($0)" } ?? ""))
        CLIOutput.text("DNS: \(check.dnsServer ?? "unknown")" + (check.dnsInterface.map { " on \($0)" } ?? ""))
        CLIOutput.text("IPv6: " + (check.ipv6Interface.map { "leaves through \($0)" } ?? "no IPv6 route"))
        CLIOutput.text("Kill switch: " + killSwitchLine(killSwitch))
        CLIOutput.text("")
        for finding in check.findings { CLIOutput.text("\(mark(finding.level)) \(finding.title). \(finding.detail)") }
    }

    /// `kilobat vpn leaks`: DNS, IPv6 and UDP checked against the VPN, with what to change. Exits 1 when something leaks.
    @MainActor static func leaks(json: Bool) async throws {
        if !json { CLIOutput.diagnostic(Terminal.dim("Checking DNS, IPv6 and UDP against the VPN… (about ten seconds)")) }
        let result = await LeakTest.run()
        if json { try WiFiCLI.printObject(try leakObject(result)) }
        else {
            CLIOutput.text("Kilobat · VPN leak test · " + (result.vpn.map { "\(result.vpnState) · \($0)" } ?? result.vpnState))
            for check in result.checks {
                let mark = switch check.status { case .pass: Terminal.done; case .fail: Terminal.failed; case .warning: Terminal.warning("!"); case .skipped: Terminal.dim("–") }
                CLIOutput.text("  \(mark) \(KilobatCLI.pad(check.title, 16))\(check.detail)")
                if let fix = check.fix, check.status != .pass { CLIOutput.text("    \(Terminal.next) " + fix) }
            }
            CLIOutput.text("\n" + Terminal.bold(result.summary))
            if !result.services.isEmpty { CLIOutput.text(Terminal.dim("Asked: " + result.services.joined(separator: ", ") + ". " + LeakTest.servicesNote)) }
        }
        if !result.passed { throw CLIError("The VPN leak check failed.", status: .unavailable, code: "vpn_leak_detected") }
    }

    /// The leak test's JSON, with `passed` and `summary`, for the CLI and MCP `check_vpn_leaks`.
    static func leakObject(_ result: LeakTest) throws -> [String: Any] {
        var value = try JSONSerialization.jsonObject(with: try DiagnosticsCLI.encode(result)) as? [String: Any] ?? [:]
        value["passed"] = result.passed; value["summary"] = result.summary
        for key in ["vpn", "tunnel", "exitAddress"] where value[key] == nil { value[key] = NSNull() }
        return value
    }

    /// `kilobat vpn --json` and MCP `check_vpn`: the leak check with the kill switch beside it.
    static func vpnObject(_ check: TunnelCheck, killSwitch: [String: Any]) throws -> [String: Any] {
        var value = try JSONSerialization.jsonObject(with: try DiagnosticsCLI.encode(check)) as? [String: Any] ?? [:]
        value["killSwitch"] = killSwitch
        return value
    }

    /// The kill switch as the running app sees it; without the app, only the saved setting.
    @MainActor static func killSwitch(_ app: [String: Any]?) -> [String: Any] {
        if let state = app?["killSwitch"] as? [String: Any] { return state }
        return KillSwitchState.json(nil, preferences: TrafficStore(startMonitoring: false).preferences)
    }

    static func killSwitchLine(_ value: [String: Any]) -> String { KillSwitchState.line(value) }
}
