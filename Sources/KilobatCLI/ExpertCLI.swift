import Foundation
import KilobatCore

@MainActor enum ExpertCLI {
    static func run(_ args: [String]) async throws {
        let command = args.first ?? ""
        func allow(_ flags: Set<String>, valued: Set<String> = []) throws { try KilobatCLI.allow(args, flags, valued: valued) }
        func json<T: Encodable>(_ value: T) throws { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601; CLIOutput.json(try encoder.encode(value)) }
        switch command {
        case "blocked-history": try allow(["--json"]); try json(FilterEventJournal().events)
        case "destinations":
            try allow(["--pid", "--json"], valued: ["--pid"])
            let pid: Int32?
            if let index = args.firstIndex(of: "--pid") { guard index + 1 < args.count, let value = Int32(args[index + 1]), value > 0 else { throw CLIError("Use destinations [--pid PID] [--json].") }; pid = value } else { pid = nil }
            let rows = try await ExpertTools.destinations(pid: pid)
            if args.contains("--json") { try json(rows) } else { for row in rows { CLIOutput.text("\(row.pid)\t\(row.process)\t\(row.transport)\t\(row.endpoint)\t\(row.state)") } }
        case "devices":
            let parsed: DeviceCommand
            do { parsed = try DeviceCommand.parse(args) } catch let error as DiagnosticError { throw CLIError(error.message) }
            let registry = DeviceRegistry()
            switch parsed {
            case .name(let mac, let name):
                // Kept with the device on every network that has it, and in the names the app shared before devices were remembered per network.
                var names = KilobatCLI.appDefaults.dictionary(forKey: "deviceNames") as? [String: String] ?? [:]
                for key in names.keys where MACAddress.normalized(key) == mac { names[key] = nil }
                names[mac] = name.isEmpty ? nil : name
                KilobatCLI.appDefaults.set(names, forKey: "deviceNames")
                registry.rename(mac: mac, to: name)
                CLIOutput.text(name.isEmpty ? "Name removed for \(mac)." : "\(Terminal.done) \(mac) is now “\(name)”.")
            case .mark(let mac, let verdict):
                guard registry.setVerdict(verdict, mac: mac) else {
                    throw CLIError("Kilobat hasn't recorded \(mac) on any network yet. Open Kilobat › Tools › Devices and choose Discover, then try again.")
                }
                CLIOutput.text("\(Terminal.done) \(mac) marked as \(verdict == .mine ? "yours" : verdict == .unknown ? "unknown to you" : "ignored").")
            case .type(let mac, let type):
                guard registry.setType(type, mac: mac) else {
                    throw CLIError("Kilobat hasn't recorded \(mac) on any network yet. Open Kilobat › Tools › Devices and choose Discover, then try again.")
                }
                CLIOutput.text(type.map { "\(Terminal.done) \(mac) is now a \($0.name.lowercased())." } ?? "\(Terminal.done) \(mac) goes back to Kilobat's own reading of its type.")
            case .list(let all, let bonjour, let asJSON):
                let rows = try await deviceListing(all: all, registry: registry)
                let services = bonjour ? await ExpertTools.bonjour() : nil
                if asJSON {
                    struct Output: Encodable { let devices: [DeviceListing]; let bonjour: String? }
                    if let services { try json(Output(devices: rows, bonjour: services)) } else { try json(rows) }
                } else {
                    if rows.isEmpty { CLIOutput.text("No devices in the neighbor cache. Devices appear after this Mac talks to them.") }
                    for row in rows { CLIOutput.text("\(row.address)\t\(row.mac)\t\(row.present ? row.interface : "away")\t\(row.name)\t\(row.status?.rawValue ?? "-")\t\(row.type == .unknown ? "-" : row.typeLabel)") }
                    let fresh = rows.filter { $0.status == .new }.count
                    if fresh > 0 { CLIOutput.text("\n\(fresh) new since Kilobat began watching. Answer with kilobat devices mark <MAC> mine|unknown|ignored.") }
                    if let services { CLIOutput.text(services) }
                }
            }
        case "http-check":
            let url = args.dropFirst().filter { $0 != "--json" }
            guard url.count == 1, args.count <= 3 else { throw CLIError("Use http-check <http-or-https-URL> [--json].") }
            guard args.contains("--json") else { CLIOutput.text(try await DiagnosticHandoff.httpTiming(url: url[url.startIndex])); return }
            CLIOutput.json(try JSONSerialization.data(withJSONObject: try await httpTiming(url[url.startIndex]), options: [.sortedKeys, .withoutEscapingSlashes]))
        case "router-counters":
            guard args.count == 2 else { throw CLIError("Use router-counters <UPnP-control-URL>.") }; try json(await RouterCounters.read(controlURL: args[1]))
        case "connection-rules": try allow(["--json"]); try json(TrafficStore(startMonitoring: false).preferences.connectionRules ?? [])
        case "remove-connection-rule":
            guard args.count == 2, let id = UUID(uuidString: args[1]) else { throw CLIError("Use remove-connection-rule <rule-UUID>.") }
            let store = TrafficStore(startMonitoring: false)
            guard store.preferences.connectionRules?.contains(where: { $0.id == id }) == true else { throw CLIError("Rule not found.") }
            store.preferences.connectionRules?.removeAll { $0.id == id }
            CLIOutput.text("Rule removed. An open Kilobat app synchronizes the filter on its next sample.")
        case "connection-rule":
            guard (4...6).contains(args.count), ["allow", "block"].contains(args[1]), ExpertTools.validHost(args[3]) else { throw CLIError("Use connection-rule <allow|block> <bundle-id|process:name> <host> [port] [incoming|outgoing|any].") }
            let port = args.count > 4 ? args[4] : "", direction = args.count > 5 ? args[5] : "any"
            guard port.isEmpty || Int(port).map({ (1...65535).contains($0) }) == true, ["any", "incoming", "outgoing"].contains(direction) else { throw CLIError("Invalid port or direction.") }
            let store = TrafficStore(startMonitoring: false)
            guard store.preferences.profile != .unrestricted else { throw CLIError("Select Essentials or Work before saving a connection rule.") }
            var rules = store.preferences.connectionRules ?? []; rules.append(ConnectionRule(app: args[2], host: args[3], port: port, direction: direction, allowed: args[1] == "allow", profile: store.preferences.profile.rawValue)); store.preferences.connectionRules = rules
            CLIOutput.text("Rule saved. Requires an active signed filter; existing flows are unaffected.")
        case "signature":
            guard args.count == 2, let pid = Int32(args[1]) else { throw CLIError("Use signature <PID>.") }; CLIOutput.text(try await DiagnosticHandoff.signature(pid: pid))
        case "discover":
            guard args.count == 2 else { throw CLIError("Use discover <private-address-or-/24-subnet>.") }; CLIOutput.text(try await DiagnosticHandoff.discoverHosts(target: args[1]))
        case "bonjour":
            guard args.count == 2 else { throw CLIError("Use bonjour <_service._tcp>.") }; CLIOutput.text(try await DiagnosticHandoff.browseBonjour(type: args[1]))
        case "capture":
            guard args.count == 3 else { throw CLIError("Use capture <interface> <output.pcap>. Records private packet headers for up to 15 seconds; requires administrator authorization.") }; try await DiagnosticHandoff.capture(interface: args[1], destination: URL(fileURLWithPath: args[2])); CLIOutput.text("Capture saved.")
        case "wake":
            guard args.count == 2 else { throw CLIError("Use wake <MAC-address>.") }; try DeviceActions.wake(mac: args[1]); CLIOutput.text("Wake packet sent; wake-up is not confirmed.")
        case "interfaces":
            try allow(["--json"])
            let rows = ExpertTools.interfaces()
            if args.contains("--json") { try json(rows) } else { for row in rows { CLIOutput.text("\(row.name)\t\(row.up ? "up" : "down")\t↓ \(row.received)\t↑ \(row.sent)\(row.vpn ? "\tVPN (overlaps physical counters)" : "")") } }
        case "trace": try await TraceCLI.run(args)
        case "ip":
            try allow(["--public", "--json"])
            let path = await ExitPath.current(lookup: args.contains("--public"))
            if args.contains("--json") { CLIOutput.json(try JSONSerialization.data(withJSONObject: exitJSON(path, lookedUp: args.contains("--public")), options: [.sortedKeys, .withoutEscapingSlashes])); return }
            CLIOutput.text(path.summary + ".")
            if let line = path.familyLine { CLIOutput.text(line + (path.splitRoutes == true ? " (split routes)" : "")) }
            if path.throughProxy, let via = path.via { CLIOutput.text("Proxy: \(via)" + (path.fakeIP == true ? ", fake-IP range 198.18.0.0/15" : "") + ". Ping through it isn't a reading of the path.") }
            if !path.connected.isEmpty { CLIOutput.text("Connected VPNs: " + path.connected.joined(separator: ", ")) }
            if let address = path.publicAddress { CLIOutput.text("Public IP: \(address.address)" + (address.countryName.map { ", registered in \($0)" } ?? "")); CLIOutput.text(ExitPath.registryNote) }
            else if args.contains("--public") { CLIOutput.text("Cloudflare didn't say which address it saw.") }
            else { CLIOutput.text("Add --public to ask Cloudflare for your public IP. " + ExitPath.lookupNote) }
        case "speed-compare":
            let keys = try positional(args, ["--json"])
            let tests = NetworkJournal().speedTests
            let pair: (SavedSpeedTest, SavedSpeedTest)
            switch keys.count {
            case 0:
                guard let latest = SpeedComparison.latestPair(tests) else { throw CLIError("Two saved speed tests are needed. Run them in the Kilobat app, which keeps them with their context.") }
                pair = latest
            case 2:
                guard let a = SpeedComparison.find(keys[keys.startIndex], in: tests), let b = SpeedComparison.find(keys[keys.startIndex + 1], in: tests), a.id != b.id else {
                    throw CLIError("Name two different tests by place (1 is the newest) or by id from speed-history.")
                }
                pair = (a, b)
            default: throw CLIError("Use speed-compare [<test> <test>] [--json]: places (1 is the newest) or ids from speed-history; the newest two by default.")
            }
            let comparison = SpeedComparison(pair.0, pair.1)
            if args.contains("--json") { try json(comparison) } else { CLIOutput.text(comparison.text) }
        case "dns-benchmark": try allow(["--json"]); try json(await ExpertTools.benchmarkDNS(candidates: DiagnosticsCLI.dnsCandidates()))
        case "dns-profile":
            guard args.count == 2 else { throw CLIError("Use dns-profile <https-endpoint> > Kilobat-DNS.mobileconfig. Review and install manually.") }; CLIOutput.text(String(decoding: try ExpertTools.encryptedDNSProfile(url: args[1]), as: UTF8.self))
        case "lan-test":
            let hosts = try positional(args, ["--reverse", "--json"])
            guard hosts.count == 1 else { throw CLIError("Use lan-test <server> [--reverse] [--json]. Needs iperf3 on this Mac and iperf3 -s on the server; Kilobat installs nothing.") }
            let result = try await ExpertTools.lanSpeed(host: hosts[hosts.startIndex], reverse: args.contains("--reverse"))
            if args.contains("--json") { try json(result) } else { CLIOutput.text(result.summary) }
        case "spots":
            let journal = SurveyJournal(), args = args.filter { $0 != "--json" }
            switch args.count > 1 ? args[1] : nil {
            case nil: try json(journal.spots)
            case "save":
                guard args.count >= 3 else { throw CLIError("Use spots save <name>.") }
                let name = args.dropFirst(2).joined(separator: " "), radio = await DiagnosticProbe().radio()
                guard radio.rssi != nil else { throw CLIError("No Wi-Fi signal to save. Connect to Wi-Fi first.") }
                journal.saveSpot(name: name, radio: radio)
                CLIOutput.text("\(Terminal.done) Saved “\(name)”: \(radio.rssi ?? 0) dBm, score \(radio.score ?? 0)/100.")
            case "remove":
                guard args.count == 3, let id = UUID(uuidString: args[2]), journal.spots.contains(where: { $0.id == id }) else { throw CLIError("Use spots remove <id>, with an id from kilobat spots.") }
                journal.removeSpot(id); CLIOutput.text("\(Terminal.done) Spot removed.")
            default: throw CLIError("Use spots, spots save <name> or spots remove <id>.")
            }
        case "scan-history":
            try allow(["--json", "--csv"])
            // CSV carries every field and each scan's note, one row per access point; JSON stays the default.
            if args.contains("--csv") { CLIOutput.text(WiFiScanExport.csv(SurveyJournal().scans), terminator: "") } else { try json(SurveyJournal().scans) }
        case "route-history":
            if try TraceCLI.history(args) { return }
            try allow(["--host", "--json"], valued: ["--host"])
            let survey = SurveyJournal(), routes = survey.routes
            guard let index = args.firstIndex(of: "--host") else { try json(routes); return }
            guard index + 1 < args.count else { throw CLIError("Use route-history [--host <host>] [--json], --watches, or --watch <id> [--json|--csv]. Hosts: " + RouteHistory.hosts(routes).joined(separator: ", ")) }
            let history = RouteHistory(host: args[index + 1], routes: routes, watches: survey.watches)
            guard history.runs > 0 else { throw CLIError("No saved traces to \(args[index + 1]). Run kilobat trace \(args[index + 1]) --rounds 3, or --watch.") }
            if args.contains("--json") { try json(history) } else { CLIOutput.text(history.text) }
        case "outages", "speed-history":
            try allow(["--days", "--json"], valued: ["--days"])
            var since = Date.distantPast
            if let index = args.firstIndex(of: "--days") {
                guard index + 1 < args.count, let days = Int(args[index + 1]), (1...365).contains(days) else { throw CLIError("Use \(command) [--days 1…365].") }
                since = Date().addingTimeInterval(-Double(days) * 86400)
            }
            let journal = NetworkJournal()
            if command == "outages" { try json(journal.events.filter { $0.start >= since }.map(\.withoutNetworkKey)) } else { try json(journal.speedTests.filter { $0.result.date >= since }) }
        default: throw CLIError("Unknown expert command.")
        }
    }

    /// The arguments that aren't flags (or a flag's value), after checking every flag is one of `flags`.
    static func positional(_ args: [String], _ flags: Set<String>, valued: Set<String> = []) throws -> [String] {
        var rest: [String] = [], index = 1
        while index < args.count {
            let arg = args[index]
            if arg.hasPrefix("--") {
                guard flags.contains(arg) else { throw CLIError("Unexpected '\(arg)'. Run kilobat \(args[0]) --help.") }
                index += valued.contains(arg) ? 2 : 1
            } else { rest.append(arg); index += 1 }
        }
        return rest
    }

    /// Where traffic leaves, for `kilobat ip --json` and MCP get_exit_path. `lookedUp` says whether Cloudflare was asked.
    static func exitJSON(_ path: ExitPath, lookedUp: Bool) -> [String: Any] {
        let address = path.publicAddress
        return ["date": ISO8601DateFormatter().string(from: path.date), "interface": path.interface ?? NSNull(), "tunnel": path.tunnel, "vpn": path.vpn.rawValue,
                "vpnName": path.vpnName ?? NSNull(), "vpnConnected": path.connected, "publicIP": address?.address ?? NSNull(),
                "publicIPCountry": address?.country ?? NSNull(), "publicIPCountryName": address?.countryName ?? NSNull(),
                "publicIPSource": lookedUp ? "Cloudflare (\(ExitPath.traceURL.absoluteString))" : NSNull(), "lookedUp": lookedUp,
                "summary": path.summary, "note": lookedUp ? ExitPath.registryNote : "Read from this Mac's routes and VPN list; nothing was sent anywhere.",
                "via": path.via ?? NSNull(), "proxy": path.throughProxy, "splitRoutes": path.splitRoutes ?? false, "fakeIP": path.fakeIP ?? false,
                "ipv4": path.tunnel ? "tunnel" : path.interface == nil ? "none" : "direct", "ipv4Interface": path.interface ?? NSNull(),
                "ipv6": path.ipv6Interface.map { TrafficRoute.tunnelInterface(Substring($0)) ? "tunnel" : "direct" } ?? "none", "ipv6Interface": path.ipv6Interface ?? NSNull(),
                "owner": path.owner.map { ["process": $0.process, "app": $0.app ?? NSNull(), "proxy": $0.proxy] as [String: Any] } ?? NSNull()]
    }

    /// The neighbor cache with what Kilobat remembers about each device on this network: the names the user gave,
    /// new, known, unknown or ignored, maker and when it was first seen. `all` adds remembered devices that aren't here now.
    static func deviceListing(all: Bool, registry: DeviceRegistry = DeviceRegistry()) async throws -> [DeviceListing] {
        let names = KilobatCLI.appDefaults.dictionary(forKey: "deviceNames") as? [String: String] ?? [:]
        let normalized = Dictionary(names.compactMap { key, value in MACAddress.normalized(key).map { ($0, value) } }, uniquingKeysWith: { first, _ in first })
        let rows = await ExpertTools.devices(), gateway = await defaultGateway()
        // With a router there is always at least its entry; an empty cache means macOS withheld it from this process.
        if rows.isEmpty, gateway != nil {
            throw CLIError("macOS hid the device list from the CLI. Open Kilobat › Tools › Devices, or allow Local Network access for your terminal in System Settings › Privacy & Security › Local Network.")
        }
        let network = await deviceNetwork(registry.book, rows: rows, gateway: gateway).flatMap { registry.book.networks[$0] }
        return DeviceListing.rows(live: rows, network: network, names: normalized, all: all)
    }
    /// The network the Mac is on, as the app names it, or failing that the one whose router has the gateway's MAC address.
    static func deviceNetwork(_ book: DeviceBook, rows: [LANDevice], gateway: String?) async -> String? {
        if let app = await WiFiCLI.connection(timeout: .seconds(2)), let key = app["networkKey"] as? String, key != "unknown", app["networkIdentified"] as? Bool != false { return key }
        guard let gateway, let router = rows.first(where: { $0.address == gateway })?.mac else { return nil }
        return book.network(router: router)
    }
    static func defaultGateway() async -> String? {
        DiagnosticProbe.matches(#"gateway:\s+(\S+)"#, in: await CommandRunner.run("/sbin/route", ["-n", "get", "default"], timeout: 3).output).first
    }

    /// curl's cumulative timings in milliseconds, keyed for scripts.
    static func httpTiming(_ url: String) async throws -> [String: Any] {
        let output = try await DiagnosticHandoff.httpTiming(url: url)
        var timing: [String: Any] = ["url": url]
        let keys = ["DNS": "dnsMs", "Connect": "connectMs", "TLS": "tlsMs", "First byte": "firstByteMs", "Total": "totalMs"]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else { continue }
            let label = parts.dropLast().joined(separator: " "), value = String(parts.last!)
            if label == "HTTP" { timing["status"] = Int(value) ?? 0 }
            else if let key = keys[label], let seconds = Double(value.dropLast()) { timing[key] = (seconds * 1000).rounded() }
        }
        return timing
    }
}
