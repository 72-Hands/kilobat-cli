import Foundation
import Darwin
import KilobatCore

enum DiagnosticsCLI {
    @MainActor static func run(_ args: [String]) async throws {
        switch args[0] {
        case "diagnose":
            guard args.dropFirst().allSatisfy({ $0 == "--json" }) else { throw CLIError("Use diagnose [--json].") }
            let path = await ExitPath.current()
            let snapshot = await DiagnosticProbe().snapshot(path: path)
            let ssid = snapshot.radio.ssid == nil ? await WiFiCLI.appSSID() : nil
            if args.contains("--json") { print(String(decoding: try diagnoseJSON(snapshot, ssid: ssid, ipv6: await IPv6Probe.summary()), as: UTF8.self)) }
            else {
                let report = DiagnosticStore.report(snapshot)
                print(ssid.map { report.replacingOccurrences(of: "Network: Name unavailable (Location permission may be required)", with: "Network: " + $0) } ?? report)
            }
        case "scan": try await WiFiCLI.scan(Array(args.dropFirst()))
        case "radar":
            guard args.dropFirst().allSatisfy({ ["--watch", "--json"].contains($0) }) else { throw CLIError("Use radar [--watch] [--json].") }
            let probe = DiagnosticProbe()
            let watch = args.contains("--watch")
            var best = 0
            let appSSID = await WiFiCLI.appSSID()
            repeat {
                let radio = await probe.radio()
                best = max(best, radio.score ?? 0)
                if args.contains("--json") { try printJSON(RadioOutput(radio: radio, ssid: radio.ssid ?? appSSID, score: radio.score, signalNoiseRatio: radio.snr)) }
                else {
                    if watch && Terminal.output.depth != .dumb && isatty(STDOUT_FILENO) == 1 { print("\u{1b}[2J\u{1b}[H", terminator: "") }
                    print("Kilobat Radar \(Terminal.dot) \(radio.ssid ?? appSSID ?? "Wi-Fi name unavailable")")
                    print("Signal \(radio.rssi.map { "\($0) dBm" } ?? "unavailable") \(Terminal.dot) SNR \(radio.snr.map { "\($0) dB" } ?? "unavailable")")
                    print("Score \(radio.score.map(String.init) ?? "—")/100 \(Terminal.dot) Best \(best)")
                    print(best - (radio.score ?? best) >= 10 ? "Go back — the previous spot was stronger." : "Walk around to compare signal. q + Return to exit.")
                }
                fflush(stdout)
                if watch {
                    // Asks whether input is waiting instead of making the terminal, shared with whatever runs next, non-blocking.
                    var waiting = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                    if poll(&waiting, 1, 0) > 0 {
                        var input = [UInt8](repeating: 0, count: 32)
                        let count = read(STDIN_FILENO, &input, input.count)
                        if count == 0 || (count > 0 && input.prefix(count).contains(113)) { break }
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } while watch
        case "speedtest":
            var budget = 80
            var index = 1
            while index < args.count {
                if ["--json", "--parallel", "--single", "--progress"].contains(args[index]) { index += 1; continue }
                guard args[index] == "--budget-mb", index + 1 < args.count,
                      let amount = Int(args[index + 1]), (1...80).contains(amount) else {
                    throw CLIError("Use speedtest [--single|--parallel] [--json] [--progress] [--budget-mb 1…80]. Uses at most 80 MB by default.")
                }
                budget = amount; index += 2
            }
            guard !(args.contains("--single") && args.contains("--parallel")) else { throw CLIError("Choose --single or --parallel.") }
            var streams = SpeedTest.preferredStreams(in: KilobatCLI.appDefaults)
            if args.contains("--single") { streams = 1 }
            if args.contains("--parallel") { streams = SpeedTest.parallelStreams }
            // --progress: one JSON line per update on stderr, for tools that draw the test live.
            let live = args.contains("--progress")
            let result = try await SpeedTest.run(maximumBytes: budget * 1_000_000, streams: streams, updates: { update in
                guard live else { return }
                var line: [String: Any] = ["phase": update.phase.rawValue, "fraction": update.fraction, "bytes": update.bytes]
                if let megabits = update.megabits { line["mbps"] = megabits }
                if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
                    FileHandle.standardError.write(data + Data("\n".utf8))
                }
            }) { progress in
                FileHandle.standardError.write(Data((progress + "\n").utf8))
            }
            if args.contains("--json") { print(String(decoding: try speedJSON(result), as: UTF8.self)) }
            else {
                print(String(format: "↓ %.1f Mbps   ↑ %.1f Mbps", result.downloadMbps, result.uploadMbps) + "   \(result.server ?? "Cloudflare") \(Terminal.dot) \(streams == 1 ? "1 connection" : "\(streams) connections")"
                      + (result.context?.vpn.map { " \(Terminal.dot) through \($0)" } ?? ""))
                print("Bufferbloat: \(result.bufferbloat)")
                if let latency = result.addedLatency { print(String(format: "Added latency: %.1f ms", latency)) }
                else { print("Insufficient sustained load or ping replies for a reliable bufferbloat comparison.") }
                print("Video calls: \(result.videoReadiness)   Streaming: \(result.streamingReadiness)")
                for warning in result.callCautionReasons { print("  ! \(warning)") }
                print("\(TrafficFormat.bytes(UInt64(result.transferredBytes))) transferred to/from Cloudflare")
                print("How it measures: " + SpeedTest.method(streams: result.streams))
            }
        case "dns":
            do {
                if let command = try FastestDNSCommand.parse(Array(args.dropFirst())) { try await DNSCLI.run(command); return }
            } catch let error as FastestDNSCommand.CommandError { throw CLIError(error.message) }
            guard args.count <= 2 else { throw CLIError("Use dns [automatic|cloudflare|google|quad9|<IP address>|flush]. Changes require administrator approval. " + FastestDNSCommand.usage) }
            if args.count == 2 && args[1] == "flush" {
                try await NetworkTools.flushDNS(); print("\(Terminal.done) DNS cache flushed."); return
            }
            if args.count == 1 { print("Resolvers: " + (await DiagnosticProbe().snapshot()).dnsServers.joined(separator: ", ")); return }
            let (choice, service) = try await setDNS(args[1])
            print("\(Terminal.done) \(service) now uses \(choice.isNetwork ? "Network DNS" : choice.name + " for DNS").")
        default: throw CLIError("Unknown diagnostics command.")
        }
    }
    // The --json shapes below are shared with `kilobat mcp`, so agents see the same fields either way.
    /// `ssid` fills in the name macOS hides from the CLI, as the running app reports it.
    static func diagnoseJSON(_ snapshot: DiagnosticSnapshot, ssid: String? = nil, ipv6: IPv6Summary? = nil) throws -> Data {
        let brief = HealthBrief.reading(snapshot, ipv6: ipv6.flatMap { $0.confirmed ? $0.verdict : nil })
        return try encode(DiagnosticOutput(measurements: snapshot, ssid: snapshot.radio.ssid ?? ssid, health: snapshot.health.rawValue,
                                    verdict: brief.verdict, verdictTone: brief.tone.name, lead: brief.lead.map { Finding($0) }, also: brief.also.map { Finding($0) },
                                    advice: snapshot.advice, signalScore: snapshot.radio.score, signalNoiseRatio: snapshot.radio.snr,
                                    routerLatencyMs: snapshot.router?.average, internetLatencyMs: snapshot.measured.average, internetJitterMs: snapshot.measured.jitter,
                                    internetLossPercent: snapshot.pingUnanswered && !snapshot.pingBypassed ? nil : snapshot.measured.lossPercent,
                                    internetMeasuredBy: snapshot.pingBypassed ? "https" : "ping", via: snapshot.via, proxy: snapshot.viaProxy == true,
                                    proxyAddsMs: snapshot.proxyAdds, lineLatencyMs: snapshot.line?.average, pingPassesTunnel: snapshot.pingBypassed ? false : nil, ipv6: ipv6))
    }
    /// Scan results with unmeasured noise, channel and band as null, so agents never compute SNR against 0 dBm.
    static func scanJSON(_ networks: [NearbyNetwork]) throws -> Data {
        try encode(networks.map { ScanOutput(id: $0.id, ssid: $0.ssid, rssi: $0.rssi, noise: $0.noise == 0 ? nil : $0.noise, channel: $0.channel > 0 ? $0.channel : nil,
                                             band: $0.band == "Unknown" ? nil : $0.band, widthMHz: $0.widthMHz,
                                             security: $0.security, securityLevel: $0.securityInfo?.level.rawValue,
                                             generation: $0.details?.generation?.name, dfs: $0.channel > 0 ? ChannelPlan.touchesDFS($0.span, band: $0.band) : nil, details: $0.details) })
    }
    static func speedJSON(_ result: SpeedTestResult) throws -> Data {
        try encode(SpeedOutput(measurements: result, bufferbloat: result.bufferbloat, addedLatencyMs: result.addedLatency,
                               idleLatencyMs: result.baseline.average, jitterMs: result.baseline.jitter,
                               voiceCalls: result.voiceReadiness, videoCalls: result.videoReadiness, streaming: result.streamingReadiness, gaming: result.gamingReadiness, agents: result.agentReadiness,
                               callWarnings: result.callCautionReasons, method: SpeedTest.method(streams: result.streams)))
    }
    /// Health's one resolver list: automatic (Network DNS), a preset, or a resolver's IP address, as Fastest DNS names them.
    static func setDNS(_ name: String) async throws -> (DNSResolverChoice, String) {
        guard let choice = DNSResolverChoice.named(name), let service = await DiagnosticProbe().snapshot().networkService else {
            throw CLIError("Choose automatic, cloudflare, google, quad9 or a resolver's IP address on an active network service.")
        }
        try await DNSService.set(choice, service: service)
        return (choice, service)
    }
    /// The resolvers Fastest DNS times, from the person's settings: what dns-benchmark compares too.
    @MainActor static func dnsCandidates() -> [DNSResolverChoice] { TrafficStore(startMonitoring: false).preferences.dnsCandidates() }
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
    private static func printJSON<T: Encodable>(_ value: T) throws { print(String(decoding: try encode(value), as: UTF8.self)) }
    /// One of Health's findings as the app words it: the title, its evidence and its tone.
    private struct Finding: Encodable {
        let title: String, evidence: String, tone: String
        init(_ issue: HealthIssue) { title = issue.title; evidence = issue.evidence; tone = issue.tone.name }
    }
    private struct DiagnosticOutput: Encodable {
        let measurements: DiagnosticSnapshot
        let ssid: String?
        let health: String
        /// The app's one verdict for this reading, such as "Healthy", "Slow" or "Internet down", and its colour:
        /// good, note, actionable or outage (red only for no internet).
        let verdict: String
        let verdictTone: String
        /// The likeliest cause, and up to two more, as Health's card shows them.
        let lead: Finding?
        let also: [Finding]
        let advice: [String]
        let signalScore: Int?
        let signalNoiseRatio: Int?
        let routerLatencyMs: Double?
        let internetLatencyMs: Double?
        let internetJitterMs: Double?
        /// Share of failed probes from the reading that answered; null when ping is blocked but HTTPS works.
        let internetLossPercent: Double?
        /// "https" through a proxy's tunnel, where ping times nothing; "ping" otherwise.
        let internetMeasuredBy: String
        /// The tunnel the probes went through, such as "mihomo (Kumo)"; null when direct.
        let via: String?
        let proxy: Bool
        /// What the proxy hop adds to a round trip: HTTPS through it against TCP around it.
        let proxyAddsMs: Double?
        /// The line's own latency: around the proxy when one carries traffic.
        let lineLatencyMs: Double?
        /// False when a proxy's tunnel carries the traffic and ping isn't a reading of the path.
        let pingPassesTunnel: Bool?
        /// The IPv6 verdict and the facts behind it; never an address.
        let ipv6: IPv6Summary?
    }
    private struct ScanOutput: Encodable {
        let id: String, ssid: String, rssi: Int, noise: Int?, channel: Int?, band: String?, widthMHz: Int, security: String?, securityLevel: String?
        /// "Wi-Fi 7" and the rest of the beacon; null without Location access (the app provides it when running).
        let generation: String?, dfs: Bool?, details: AccessPointDetails?
        enum CodingKeys: CodingKey { case id, ssid, rssi, noise, channel, band, widthMHz, security, securityLevel, generation, dfs, details }
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id); try container.encode(ssid, forKey: .ssid); try container.encode(rssi, forKey: .rssi)
            try container.encode(noise, forKey: .noise); try container.encode(channel, forKey: .channel); try container.encode(band, forKey: .band); try container.encode(widthMHz, forKey: .widthMHz)
            try container.encode(security, forKey: .security); try container.encode(securityLevel, forKey: .securityLevel)
            try container.encode(generation, forKey: .generation); try container.encode(dfs, forKey: .dfs); try container.encode(details, forKey: .details)
        }
    }
    private struct RadioOutput: Encodable {
        let radio: RadioSample
        let ssid: String?
        let score: Int?
        let signalNoiseRatio: Int?
    }
    private struct SpeedOutput: Encodable {
        let measurements: SpeedTestResult
        let bufferbloat: String
        let addedLatencyMs: Double?
        let idleLatencyMs: Double?
        let jitterMs: Double?
        let voiceCalls: String
        let videoCalls: String
        let streaming: String
        let gaming: String
        let agents: String
        let callWarnings: [String]
        let method: String
    }
}
