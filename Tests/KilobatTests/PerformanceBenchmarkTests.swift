import Foundation
import Testing
@testable import KilobatCore

/// Quantitative performance benchmarks covering Kilobat's core hot paths:
/// Settings › Networks, 1 Hz TrafficStore rules/budgets/formatting, History/Bandwidth/UsageComparison,
/// Network Filter DomainPolicy & ProtectionIndex, DestinationHistory, RuleImportPlan, Explainer,
/// DiagnosticProbe regexes, DeviceClassifier, StarlinkSkyMap, WiFiWatch, TunnelRoutes, TeamsSpool.
@Suite("Performance benchmarks")
@MainActor
struct PerformanceBenchmarkTests {
    private static func measureMS(_ iterations: Int = 1, _ block: () -> Void) -> Double {
        let clock = ContinuousClock()
        let duration = clock.measure {
            for _ in 0..<iterations { block() }
        }
        let c = duration.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }

    private static func makeSyntheticStore() -> (store: TrafficStore, now: Date, facts: NetworkDirectory.Facts) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-bench-\(UUID().uuidString)")
        let store = TrafficStore(directory: dir, startMonitoring: false, recordHistory: true, ownsFiles: false)
        let now = Date()
        var sessions: [String: NetworkSession] = [:]
        var home: Set<String> = []
        var hotspots: Set<String> = []
        var names: [String: String] = [:]
        let netCount = 50
        for i in 0..<netCount {
            let key = "net-\(i)"
            let name = i == 0 ? "Home Fibre" : (i % 5 == 0 ? "Phone Hotspot \(i)" : "Network \(i)")
            sessions[key] = NetworkSession(name: name, received: UInt64(i + 1) * 10_000_000, sent: UInt64(i + 1) * 2_000_000)
            names[key] = name
            if i == 0 { home.insert(key) }
            if i % 5 == 0 && i > 0 { hotspots.insert(key) }
        }
        store.networkKey = "net-0"
        store.networkName = "Home Fibre"
        store.previewNetwork(key: "net-0", name: "Home Fibre", identified: true)
        store.networkSessions = sessions

        // 15,000 realistic UsageEntry rows across 365 days (~1 year compacted + recent 24h)
        var entries: [UsageEntry] = []
        entries.reserveCapacity(15_000)
        let appNames = (0..<20).map { "App\($0)" }
        let start = now.addingTimeInterval(-365 * 86_400)
        let step = (365.0 * 86_400.0) / 15_000.0
        for i in 0..<15_000 {
            let d = start.addingTimeInterval(Double(i) * step)
            let netKey = "net-\(i % netCount)"
            let a1 = appNames[i % appNames.count]
            let a2 = appNames[(i + 7) % appNames.count]
            entries.append(UsageEntry(
                date: d,
                received: 500_000,
                sent: 100_000,
                apps: [a1: 400_000, a2: 200_000],
                networkKey: netKey,
                appsSent: [a1: 70_000, a2: 30_000],
                localBytes: 5_000
            ))
        }
        store.usage = entries

        // Data packs & app limits & monthly cycle
        var prefs = store.preferences
        prefs.budgetCycle = BudgetCycle(period: .monthly, anchor: 1)
        prefs.limitGB = 50
        prefs.networkBudgetModes = ["net-0": .block, "net-1": .alert, "net-5": .block]
        prefs.networkLimits = ["net-0": 50, "net-1": 20, "net-5": 10]
        prefs.networkCycles = ["net-0": BudgetCycle(period: .monthly, anchor: 1), "net-1": BudgetCycle(period: .weekly, anchor: 2)]
        prefs.dataPacks = (0..<5).map { idx in
            DataPack(
                name: "Pack \(idx)",
                bytes: 10_000_000_000,
                start: now.addingTimeInterval(-Double(idx + 1) * 5 * 86_400),
                end: now.addingTimeInterval(Double(25 - idx * 3) * 86_400),
                networks: DataPackNetworks(keys: ["net-\(idx * 5 + 5)": "Phone Hotspot \(idx * 5 + 5)"])
            )
        }
        prefs.quotas = (0..<10).map { idx in
            AppLimit(name: "App\(idx)", apps: ["com.example.app\(idx)"], bytes: 5_000_000_000, network: idx % 2 == 0 ? "net-0" : nil, mode: .block)
        }
        prefs.profile = .work
        prefs.rules["work"] = Dictionary(uniqueKeysWithValues: (0..<40).map { ("com.example.app\($0)", $0 % 3 != 0) })
        store.preferences = prefs

        store.apps = (0..<80).map { idx in
            var app = AppTraffic(id: "com.example.app\(idx)", name: "App\(idx)", bundlePath: nil)
            app.processIDs = [Int32(1000 + idx)]
            app.received = UInt64(idx + 1) * 1_000_000
            app.sent = UInt64(idx + 1) * 200_000
            app.downloadRate = idx < 15 ? Double(idx + 1) * 1024 : 0
            app.uploadRate = idx < 10 ? Double(idx + 1) * 256 : 0
            return app
        }
        let facts = NetworkDirectory.Facts(home: home, hotspots: hotspots, signIn: ["net-2", "net-3"], names: names)
        return (store, now, facts)
    }

    @Test func benchmarkAllCoreHotPaths() throws {
        let (store, now, facts) = Self.makeSyntheticStore()
        var report: [String] = []
        func record(_ name: String, _ ms: Double) {
            report.append(String(format: "BENCHMARK %-38s %8.2f ms", (name as NSString).utf8String!, ms))
        }

        // 1. Settings › Networks: networkListings × 20
        var lastListingsCount = 0
        record("networkListings (50 nets, 15k usage x20)", Self.measureMS(20) {
            lastListingsCount = store.networkListings(facts: facts, now: now).count
        })
        #expect(lastListingsCount == 50)

        // 2. Budget + DataPacks + Quotas (1Hz hot path × 10 ticks)
        var quotaCount = 0
        var packSum: UInt64 = 0
        record("budget+packs+quotas (15k usage x10)", Self.measureMS(10) {
            _ = store.budgetUsedBytes
            _ = store.limitFraction
            _ = store.budgetBlocksNewConnections
            quotaCount = store.quotaReached.count
            packSum = store.packStatuses(now: now).reduce(0) { $0 + $1.used }
            _ = store.countedSince
            _ = store.todayHere(now: now)
        })
        #expect(quotaCount >= 0 && packSum > 0)

        // 3. 1 Hz AppList rules & formatting (80 apps × 20 ticks)
        var allowedTotal = 0
        record("appList rules+format (80 apps x20)", Self.measureMS(20) {
            allowedTotal = store.filteredApps.count + store.allowedCount
            for app in store.apps {
                _ = store.isAllowed(app)
                _ = store.asksAbout(app)
                _ = TrafficFormat.shownRate(app.downloadRate)
                _ = TrafficFormat.bytes(app.total)
            }
        })
        #expect(allowedTotal > 0)

        // 4. DomainPolicy.Compiled (5,000 domains × 1,000 lookups)
        let domains = (0..<5_000).map { "tracker\($0).ads\($0 % 50).example.com" }
        let compiled = DomainPolicy.Compiled(domains: domains, exceptions: ["com.example.app": ["allowed.example.com"]])
        let lookupHosts = (0..<1_000).map { i in i % 5 == 0 ? "sub.tracker\(i).ads\(i % 50).example.com" : "api\(i).clean-service.org" }
        var domainHits = 0
        record("DomainPolicy.first (5k rules x1k flows)", Self.measureMS(1) {
            for h in lookupHosts {
                if compiled.first(h, address: "1.1.1.1", app: "com.example.browser") != nil { domainHits += 1 }
            }
        })
        #expect(domainHits == 200)

        // 5. HistoryQuality.slices (400 slices × 8,000 hourly checks)
        let yearStart = now.addingTimeInterval(-120 * 86_400)
        let sliceLen = (120.0 * 86_400.0) / 400.0
        let slices = (0..<400).map { i in DateInterval(start: yearStart.addingTimeInterval(Double(i) * sliceLen), duration: sliceLen) }
        let hourly = (0..<8_000).map { i in
            HourlyCheck(hour: yearStart.addingTimeInterval(Double(i) * 1296), networkKey: "net-\(i % 4)", networkName: "Net", checks: 12,
                        internetMs: i % 17 == 0 ? 180 : 18, routerMs: 3, dnsMs: 12, lossPercent: i % 40 == 0 ? 8 : 0)
        }
        let events = (0..<200).map { i in
            NetworkEvent(start: yearStart.addingTimeInterval(Double(i) * 50_000), end: yearStart.addingTimeInterval(Double(i) * 50_000 + 300),
                         network: "Home Fibre", kind: "Unreachable", detail: "Dropped", routerChecks: 3, routerAnswered: 3, networkKey: "net-0")
        }
        var qualityCount = 0
        record("HistoryQuality.slices (400x8k hourly)", Self.measureMS(1) {
            qualityCount = HistoryQuality.slices(slices, events: events, hourly: hourly, samples: [], networks: nil).count
        })
        #expect(qualityCount == 400)

        // 6. BandwidthInsight + BandwidthPeriod (15k usage)
        var insightTotal: UInt64 = 0
        record("BandwidthInsight+Period (15k usage)", Self.measureMS(1) {
            let period = BandwidthPeriod.history(store.usage, app: "App0", range: .month, offset: 0, now: now)
            let insight = BandwidthInsight.make(store.usage, app: "App0", range: .month, offset: 0, now: now)
            insightTotal = period.received + period.sent + (insight.networks.first?.bytes ?? 0)
        })
        #expect(insightTotal > 0)

        // 7. UsageComparison.make (1-year 8,760h range over 15k usage)
        let yearInterval = DateInterval(start: now.addingTimeInterval(-365 * 86_400), end: now)
        var comparedBytes: UInt64 = 0
        record("UsageComparison.make (365d, 15k usage)", Self.measureMS(1) {
            let c = UsageComparison.make(store.usage, period: yearInterval, scope: nil, names: facts.names,
                                         total: 100, unit: .gb, direction: .both, now: now)
            comparedBytes = c.kilobatBytes
        })
        #expect(comparedBytes > 0)

        // 8. UsageSummary.init (365d over 15k usage)
        var summaryDays = 0
        record("UsageSummary.init (365d, 15k usage)", Self.measureMS(1) {
            summaryDays = UsageSummary(store.usage, days: 365, now: now).daily.count
        })
        #expect(summaryDays > 0)

        // 9. DestinationHistory.add (3,000 unique inserts)
        var destRecords: [DestinationRecord] = []
        var destIndex: [String: Int] = [:]
        record("DestinationHistory.add (3k unique)", Self.measureMS(1) {
            for i in 0..<3_000 {
                DestinationHistory.add(app: "App\(i % 10)", host: "host\(i).example.com", address: "93.184.216.\(i % 250)",
                                       received: 1024, sent: 512, at: now, to: &destRecords, index: &destIndex)
            }
        })
        #expect(destRecords.count == 3_000)

        // 10. RuleImportPlan.init (1,000 destination rules vs 1,000 existing)
        var existingPrefs = SavedPreferences()
        existingPrefs.connectionRules = (0..<1_000).map { i in
            ConnectionRule(app: "com.example.app\(i % 20)", host: "site\(i).example.com", direction: "outgoing",
                           allowed: false, profile: NetworkProfile.work.rawValue)
        }
        var incoming = existingPrefs
        for index in stride(from: 0, to: 1_000, by: 5) { incoming.connectionRules?[index].allowed = true }
        let backup = RuleBackup(incoming, now: now)
        #expect(backup.profiles.compactMap(\.destinations).reduce(0) { $0 + $1.count } == 1_000)
        var changedRules = 0
        record("RuleImportPlan (1k x 1k dest rules)", Self.measureMS(1) {
            let plan = RuleImportPlan(backup, into: existingPrefs, mode: .merge)
            changedRules = plan.changed
        })
        #expect(changedRules == 200)

        // 11. Explainer.host (2,000 lookups)
        let explainer = Explainer.shared
        let expHosts = (0..<2_000).map { i in i % 4 == 0 ? "telemetry.apple.com" : "cdn\(i).unknown-host-\(i % 100).example.net" }
        var expHits = 0
        record("Explainer.host (2k lookups)", Self.measureMS(1) {
            for h in expHosts { if explainer.host(h) != nil { expHits += 1 } }
        })
        #expect(expHits >= 0)

        // 12. DiagnosticProbe.matches (2,000 regex calls)
        let samplePing = "64 bytes from 1.1.1.1: icmp_seq=42 ttl=58 time=12.4 ms"
        var regexHits = 0
        record("DiagnosticProbe.matches (2k regexes)", Self.measureMS(1) {
            for _ in 0..<2_000 {
                regexHits += DiagnosticProbe.matches("time[=<]([0-9.]+)\\s*ms", in: samplePing).count
            }
        })
        #expect(regexHits == 2_000)

        // 13. DeviceClassifier.classify (200 unique devices)
        var classified = 0
        record("DeviceClassifier.classify (200 unique)", Self.measureMS(1) {
            for i in 0..<200 {
                let g = DeviceClassifier.classify(signals: nil, vendor: "Unknown Vendor \(i)", hostname: "device-host-\(i).local")
                if g.type != .router { classified += 1 }
            }
        })
        #expect(classified == 200)

        // 14. StarlinkSkyMap (123x123 × 10 calls)
        var snr = [Float](repeating: 0.9, count: 123 * 123)
        for i in stride(from: 0, to: snr.count, by: 7) { snr[i] = 0.1 }
        let skyMap = StarlinkSkyMap(rows: 123, columns: 123, snr: snr)
        var adviceLen = 0
        record("StarlinkSkyMap advice+sectors (123x123 x10)", Self.measureMS(10) {
            _ = skyMap.mapped
            _ = skyMap.blockedSectors
            adviceLen = skyMap.advice().count
        })
        #expect(adviceLen > 0)

        // 15. WiFiWatchRecording.series (400 scans × 30 radios)
        var recording = WiFiWatchRecording(start: now.addingTimeInterval(-1200), duration: 1200, interval: 3)
        let sampleNearby = (0..<30).map { i in
            NearbyNetwork(id: String(format: "aa:bb:cc:dd:ee:%02x", i), ssid: "WiFi-\(i)",
                          rssi: -45 - (i % 40), noise: -92, channel: 36 + (i % 8) * 4, band: "5 GHz", widthMHz: 80, security: "WPA3")
        }
        for s in 0..<400 {
            recording.add(scan: sampleNearby, at: now.addingTimeInterval(Double(s) * 3))
        }
        var seriesCount = 0
        record("WiFiWatch.series (400 scans x 30 radios)", Self.measureMS(1) {
            seriesCount = recording.series(limit: 16).count
        })
        #expect(seriesCount == 16)

        // 16. TunnelRoutes.reading (0 tunnel routes vs realistic route table × 20)
        let normalRoutes = (0..<40).map { i in
            TunnelRoutes.Route(family: .ipv4, prefix: [192, 168, UInt8(i), 0], length: 24, interface: "en0")
        } + [TunnelRoutes.Route(family: .ipv4, prefix: [0, 0, 0, 0], length: 0, interface: "en0")]
        var tunnelNil = true
        record("TunnelRoutes.reading (0 tunnels x20)", Self.measureMS(20) {
            tunnelNil = TunnelRoutes.reading(normalRoutes).ipv4 == nil
        })
        #expect(tunnelNil)

        // 17. ProtectionIndex open (mmap + digest) & 5k lookups (50,000 entries)
        let protEntries = (0..<50_000).map { "malicious-\($0).bad-domain-\($0 % 200).example" }
        let slot = ProtectionIndex.Slot(slot: 1, id: "bench", name: "Bench", category: .malware, entries: protEntries.count)
        let indexData = ProtectionIndex.build([(slot: slot, entries: protEntries)], built: now)
        let indexURL = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-bench-\(UUID().uuidString).index")
        try indexData.write(to: indexURL)
        defer { try? FileManager.default.removeItem(at: indexURL) }
        var protMatches = 0
        record("ProtectionIndex open (50k entries x10)", Self.measureMS(10) {
            if let idx = ProtectionIndex(contentsOf: indexURL) {
                if idx.count == 50_000 { protMatches += 1 }
            }
        })
        #expect(protMatches == 10)

        // 18. TrafficAttribution.flow (100 processes × 15 sockets, 90% idle × 50 ticks)
        let conns = (0..<15).map { c in
            ConnectionTraffic(id: "tcp4 192.168.1.5:\(40000+c)<->1.1.1.\(c+1):443", route: .internet, interface: "en0", received: 100_000, sent: 50_000)
        }
        let procs = (0..<100).map { p in
            ProcessTraffic(pid: Int32(2000 + p), process: "proc\(p)", received: 1_500_000, sent: 750_000, connections: conns)
        }
        let prevs = procs.map { SeenProcess(traffic: $0, started: now.addingTimeInterval(-60), at: now.addingTimeInterval(-1)) }
        let activeProcs = procs.enumerated().map { idx, p -> ProcessTraffic in
            guard idx < 10 else { return p }
            var c = p.connections
            c[0] = ConnectionTraffic(id: c[0].id, route: .internet, interface: "en0", received: c[0].received + 8_192, sent: c[0].sent + 1_024)
            return ProcessTraffic(pid: p.pid, process: p.process, received: p.received + 8_192, sent: p.sent + 1_024, connections: c)
        }
        var attrBytes: UInt64 = 0
        record("TrafficAttribution (100p x15c x50 ticks)", Self.measureMS(50) {
            for i in 0..<100 {
                if let f = TrafficAttribution.flow(activeProcs[i], started: prevs[i].started, previous: prevs[i],
                                                   lastSample: now.addingTimeInterval(-1), elapsed: 1.0, physical: { $0 == "en0" }) {
                    attrBytes &+= f.total.total
                }
            }
        })
        #expect(attrBytes > 0)

        // 19. TeamsSpool.append (150 samples)
        var spool = TeamsSpool()
        let sampleHealth = TeamsHealthSample(
            snapshot: DiagnosticSnapshot(date: now, radio: .basic(bssid: "aa:bb:cc:dd:ee:ff", ssid: "Home", interface: "en0", rssi: -52, noise: -92, transmitMbps: 866, channel: 36, band: "5 GHz"),
                                         gateway: "192.168.1.1", router: PingResult(host: "192.168.1.1", samples: [2, 3], lossPercent: 0),
                                         internet: PingResult(host: "1.1.1.1", samples: [12, 13], lossPercent: 0), dnsMilliseconds: 10, dnsServers: ["1.1.1.1"], networkService: "Wi-Fi"),
            interval: 60, vpn: .off
        )
        record("TeamsSpool.append (150 samples)", Self.measureMS(1) {
            for _ in 0..<150 { try? spool.append(sampleHealth, now: now) }
        })
        #expect(spool.sampleCount == 150)

        // 20. TrafficStore.setAllAllowed (50 apps)
        let batchStore = Self.makeSyntheticStore().store
        record("TrafficStore.setAllAllowed (80 apps)", Self.measureMS(1) {
            batchStore.setAllAllowed(true)
        })

        print("\n" + report.joined(separator: "\n") + "\n")
    }
}
