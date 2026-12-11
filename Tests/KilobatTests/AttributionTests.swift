import Foundation
import Testing
@testable import KilobatCore

/// Per-process attribution, Internet vs local traffic, interface totals and the services that download for other apps.
@MainActor struct AttributionTests {
    private func store(counters: (() -> [String: ByteCount]?)? = nil, starts: [Int32: Date] = [:]) -> (TrafficStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = TrafficStore(directory: directory, startMonitoring: false)
        store.readCounters = counters
        store.startTime = { starts[$0] }
        return (store, directory)
    }
    private func connection(_ id: String, _ interface: String, _ received: UInt64, _ sent: UInt64 = 0) -> ConnectionTraffic {
        let parts = id.split(separator: "|")
        return ConnectionTraffic(id: String(parts[0]), route: TrafficRoute.classify(parts[0], interface: Substring(interface)), interface: interface, received: received, sent: sent)
    }

    @Test func connectionsAreInternetLocalOrTunnel() {
        let cases: [(String, String, TrafficRoute)] = [
            ("tcp4 192.168.1.20:5000<->17.1.2.3:443", "en0", .internet),
            ("tcp4 192.168.1.20:5000<->192.168.1.30:445", "en0", .local),
            ("tcp4 10.0.0.2:5000<->172.16.4.1:22", "en0", .local),
            ("tcp4 10.0.0.2:5000<->172.32.4.1:443", "en0", .internet),
            // A hotspot's resolver forwards DNS to the Internet.
            ("udp4 172.20.10.2:5000<->172.20.10.1:53", "en0", .internet),
            ("udp4 192.168.1.20:5000<->169.254.10.1:80", "en0", .local),
            ("udp4 *:5353<->*:*", "en0", .local),
            ("udp6 *.5353<->*.*", "en0", .local),
            ("udp4 *:61000<->*:*", "en0", .internet),
            ("udp6 fe80::e88c:60ff:fe81:8e08%awdl0.65253<->fe80::9488:cfff:fefa:5578%awdl0.50123", "awdl0", .local),
            ("udp6 fe80::1%llw0.5000<->fe80::2%llw0.6000", "llw0", .local),
            ("tcp6 fd00::2.5000<->fd00::1.8080", "en0", .local),
            ("tcp6 2001:db8::2.5000<->2606:4700::1111.443", "en0", .internet),
            ("tcp4 192.168.1.20:5000<->::ffff:192.168.1.9:80", "en0", .local),
            ("tcp4 10.8.0.2:5000<->1.1.1.1:443", "utun4", .tunnel),
            // A company network behind a VPN still travels over the Internet.
            ("tcp4 10.8.0.2:5000<->10.0.0.5:22", "utun4", .tunnel),
            ("tcp4 10.8.0.2:5000<->10.0.0.5:22", "ipsec0", .tunnel),
            ("udp4 224.0.0.251:5353<->224.0.0.251:5353", "utun4", .local)
        ]
        for (row, interface, expected) in cases {
            #expect(TrafficRoute.classify(Substring(row), interface: Substring(interface)) == expected, "\(row) on \(interface)")
        }
        #expect(TrafficRoute.isPrivate("100.64.1.1") == false && TrafficRoute.isPrivate("192.168.0.1") && TrafficRoute.isLinkLocalOrLoopback("ff02::fb"))
    }

    @Test func connectionRowsBelongToTheirProcess() {
        var rows: [ProcessTraffic] = []
        var orphaned = false
        for line in ["sharingd.730,,19389,16460,", "udp6 fe80::1%awdl0.65253<->fe80::2%awdl0.50123,awdl0,6752,5962,",
                     "Browser Helper.774,,1000,500,", "tcp4 192.168.1.1:61511<->172.64.148.10:443,en0,900,400,", "tcp4 192.168.1.1:61512<->192.168.1.7:8080,en0,100,100,"] {
            NettopMonitor.parse(line, into: &rows, orphaned: &orphaned)
        }
        #expect(rows.map(\.pid) == [730, 774] && rows[1].process == "Browser Helper")
        #expect(rows[0].connections.map(\.route) == [.local] && rows[1].connections.map(\.route) == [.internet, .local])
        #expect(rows[1].connections[0].interface == "en0")
    }

    @Test func connectionsOfAnUnreadableProcessAreDropped() {
        var rows: [ProcessTraffic] = []
        var orphaned = false
        for line in ["sharingd.730,,100,100,", "tcp4 192.168.1.1:1<->1.1.1.1:443,en0,10,10,",
                     "Acme, Inc Helper.812,,5000,400,", "tcp4 192.168.1.1:2<->172.64.148.10:443,en0,5000,400,",
                     "Browser Helper.774,,1000,500,", "tcp4 192.168.1.1:3<->172.64.148.10:443,en0,900,400,"] {
            NettopMonitor.parse(line, into: &rows, orphaned: &orphaned)
        }
        #expect(rows.map(\.pid) == [730, 774])
        #expect(rows[0].connections.count == 1 && rows[1].connections.count == 1)
    }

    @Test func truncatedProcessDoesNotGiveItsConnectionsToThePreviousApp() {
        var rows: [ProcessTraffic] = []
        var orphaned = false
        for line in ["sharingd.730,,100,100,", "Browser Helper.812,,5000", "tcp4 192.168.1.1:2<->172.64.148.10:443,en0,5000,400,",
                     "Mail.774,,10,10,", "tcp4 192.168.1.1:3<->172.64.148.10:443,en0,10,10,"] {
            NettopMonitor.parse(line, into: &rows, orphaned: &orphaned)
        }
        #expect(rows.map { $0.connections.count } == [0, 1])
    }

    @Test func budgetsAndQuotasCountOnlyInternetBytes() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        func sample(_ at: Double, internet: UInt64, local: UInt64) -> TrafficSnapshot {
            TrafficSnapshot(timestamp: start.addingTimeInterval(at), processes: [ProcessTraffic(pid: 123456, process: "sync", received: internet + local, sent: 0, connections: [
                connection("tcp4 192.168.1.20:5000<->17.1.2.3:443", "en0", internet), connection("tcp4 192.168.1.20:5001<->192.168.1.30:445", "en0", local)])])
        }
        store.consume(sample(0, internet: 1_000, local: 1_000))
        store.consume(sample(1, internet: 4_000, local: 9_000))
        #expect(store.total == 3_000 && store.local == 8_000)
        #expect(store.apps.first?.total == 11_000 && store.apps.first?.internet == 3_000 && store.apps.first?.local == 8_000)
        // Local bytes still show as activity.
        #expect(store.download == 11_000)
        store.preferences.quotas = [AppLimit(name: "sync", apps: ["process:sync"], bytes: 5_000)]
        store.flush()
        let entry = try #require(store.usage.last)
        #expect(entry.total == 3_000 && entry.apps["sync"] == 3_000 && entry.localBytes == 8_000 && entry.appsLocal?["sync"] == 8_000)
        #expect(store.budgetUsedBytes == 3_000 && store.limitUsed(store.preferences.quotas![0]) == 3_000 && store.quotaReached.isEmpty)
        #expect(UsageSummary(store.usage, days: 1).topApps.first?.bytes == 3_000 && UsageSummary(store.usage, days: 1).localBytes == 8_000)
    }

    @Test func historyFromBeforeLocalSplitStillLoads() throws {
        let old = #"[{"id":"6B1C4C6E-0E8B-4C55-9A1B-6F0E1D3C2B10","date":700000000,"received":10,"sent":5,"apps":{"Safari":15},"networkKey":"home"}]"#
        let entries = try JSONDecoder().decode([UsageEntry].self, from: Data(old.utf8))
        #expect(entries[0].localBytes == nil && entries[0].appsLocal == nil && entries[0].unattributed == nil && entries[0].total == 15)
        let session = try JSONDecoder().decode([String: NetworkSession].self, from: Data(#"{"home":{"name":"Home","received":1,"sent":2}}"#.utf8))
        #expect(session["home"]?.local == nil)
        // Merging old and new entries keeps what was recorded and leaves what wasn't missing.
        // Five minutes into an hour three days ago, so both entries land in the same hourly bucket whatever the clock says.
        let hour = Calendar.current.dateInterval(of: .hour, for: Date().addingTimeInterval(-3 * 86_400))!.start
        let date = hour.addingTimeInterval(300)
        var new = UsageEntry(date: date.addingTimeInterval(60), received: 1, sent: 1, apps: ["Safari": 2], networkKey: "home")
        new.localBytes = 7; new.appsLocal = ["Safari": 7]
        let merged = TrafficStore.compact([UsageEntry(date: date, received: 1, sent: 1, apps: ["Safari": 2], networkKey: "home"), new])
        #expect(merged.count == 1 && merged[0].localBytes == 7 && merged[0].appsLocal?["Safari"] == 7 && merged[0].unattributed == nil)
        let untouched = TrafficStore.compact([UsageEntry(date: date, received: 1, sent: 1, apps: [:], networkKey: "home"), UsageEntry(date: date.addingTimeInterval(9), received: 1, sent: 1, apps: [:], networkKey: "home")])
        #expect(untouched[0].localBytes == nil)
    }

    @Test func interfaceCountersGiveTheMacTotalAndUnattributedBytes() {
        var en0 = ByteCount(received: 1_000_000, sent: 1_000_000), awdl = ByteCount(received: 0, sent: 0)
        var failing = false
        let (store, directory) = store(counters: { MainActor.assumeIsolated { failing ? nil : ["en0": en0, "awdl0": awdl, "utun3": awdl] } })
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        var cumulative = ByteCount(), lan: UInt64 = 0, at = 0.0
        func step(internet: UInt64, local: UInt64 = 0, link: UInt64, peer: UInt64 = 0) {
            cumulative.received += internet + local; lan += local
            en0.received += link; awdl.received += peer; at += 1
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(at), processes: [ProcessTraffic(pid: 123456, process: "sync", received: cumulative.received, sent: 0, connections: [
                connection("tcp4 192.168.1.20:5001<->192.168.1.30:445", "en0", lan)])]))
        }
        step(internet: 0, link: 0)
        // 300 to the Internet and 200 to the LAN from the app; the interface also carried 500 no process accounts for. AirDrop isn't counted.
        step(internet: 300, local: 200, link: 1_000, peer: 50_000)
        #expect(store.total == 800 && store.local == 200 && store.unattributedBytes == 500 && store.countsInterfaces)
        // Less on the interface than the processes claim never makes unattributed negative.
        step(internet: 1_000, link: 100)
        #expect(store.unattributedBytes == 0 && store.total == 900)
        // A reset counter starts over instead of counting backwards, and an impossible jump is dropped.
        en0 = ByteCount(); step(internet: 0, link: 0)
        step(internet: 0, link: 400)
        #expect(store.total == 1_300)
        step(internet: 0, link: 50_000_000_000_000)
        #expect(store.total == 1_300)
        // A missed reading is caught up by the next.
        failing = true; step(internet: 0, link: 700)
        #expect(store.total == 1_300 && store.countsInterfaces)
        failing = false; step(internet: 0, link: 0)
        #expect(store.total == 2_000)
        // After a wake the first sample only sets baselines, for processes and interfaces.
        store.rebaseline(); step(internet: 9_000, link: 9_000)
        #expect(store.total == 2_000 && store.apps.first.map { $0.total } == 1_500)
        step(internet: 100, link: 100)
        #expect(store.total == 2_100)
        // Counters gone for good: what processes account for stands in.
        failing = true
        for _ in 0..<5 { step(internet: 10, link: 10) }
        #expect(!store.countsInterfaces && store.total == 2_110)
    }

    @Test func shortLivedAndReusedProcesses() {
        let start = Date()
        var starts: [Int32: Date] = [70: start.addingTimeInterval(-3_600), 71: start.addingTimeInterval(-3_600)]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrafficStore(directory: directory, startMonitoring: false)
        store.startTime = { pid in MainActor.assumeIsolated { starts[pid] } }
        store.consume(TrafficSnapshot(timestamp: start, processes: [ProcessTraffic(pid: 70, process: "app", received: 5_000, sent: 0)]))
        // 71 ran long before monitoring: its first sighting only sets a baseline. 72 started after the last sample: all of it is new.
        starts[72] = start.addingTimeInterval(0.5)
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(1), processes: [
            ProcessTraffic(pid: 70, process: "app", received: 5_100, sent: 0), ProcessTraffic(pid: 71, process: "daemon", received: 90_000, sent: 0),
            ProcessTraffic(pid: 72, process: "curl", received: 2_000, sent: 30)]))
        #expect(store.total == 2_130)
        // 72 has exited (no start time) but still shows: counted from where it was. Then its pid comes back as another process.
        starts[72] = nil
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(2), processes: [ProcessTraffic(pid: 72, process: "curl", received: 2_500, sent: 30)]))
        #expect(store.total == 2_630)
        starts[72] = start.addingTimeInterval(2.5)
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(3), processes: [ProcessTraffic(pid: 72, process: "curl", received: 400, sent: 0)]))
        #expect(store.total == 3_030)
        // The same pid with an earlier start than the last sample and another name is a baseline, not a spike.
        starts[72] = start.addingTimeInterval(-10)
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(4), processes: [ProcessTraffic(pid: 72, process: "python3", received: 999_999, sent: 0)]))
        #expect(store.total == 3_030)
    }

    @Test func repeatedProcessCounterReboundsDoNotBecomeInternetUsage() throws {
        var link = ByteCount()
        let (store, directory) = store(counters: { ["en0": link] })
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        func sample(_ second: Int, device: UInt64, browser: UInt64) {
            var rows: [ProcessTraffic] = [], orphaned = false
            for line in ["CoreDeviceService.123456,,\(device),0,", "Browser.123457,,\(browser),0,"] {
                NettopMonitor.parse(line, into: &rows, orphaned: &orphaned)
            }
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(Double(second)), processes: rows))
        }
        sample(0, device: 0, browser: 0)
        // Small enough to pass the old rate check, even though the link barely moved.
        for second in 1...24 {
            link.received += 4_096
            sample(second, device: second.isMultiple(of: 2) ? 0 : 2_000_000_000, browser: UInt64(second) * 2_048)
        }
        store.flush(at: start.addingTimeInterval(24))
        let entry = try #require(store.usage.last)
        #expect(entry.received == 24 * 4_096)
        #expect(entry.apps["Browser"] == 24 * 2_048)
        #expect((entry.apps["CoreDeviceService"] ?? 0) == 0)
        #expect(store.apps.first { $0.name == "CoreDeviceService" }?.received == 0)
    }

    @Test func coreDeviceKeepsClassifiedLocalAndCorroboratedInternetBytes() throws {
        var en0 = ByteCount()
        let (store, directory) = store(counters: { ["en0": en0] })
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        func sample(_ second: Double, total: UInt64, local: UInt64, direct: UInt64, tunnel: UInt64) {
            let process = ProcessTraffic(pid: 123456, process: "CoreDeviceService", received: total, sent: 0, connections: [
                connection("tcp6 fe80::1%utun3.5000<->fe80::2%utun3.6000", "utun3", local),
                connection("tcp6 fd00::1.5000<->fd00::2.6000", "utun3", tunnel),
                connection("tcp4 192.168.1.20:5000<->17.1.2.3:443", "en0", direct)
            ])
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(second), processes: [process]))
        }
        sample(0, total: 0, local: 0, direct: 0, tunnel: 0)
        // The working Internet socket precedes the link reading. The device's link-local
        // transfer is local even on utun, and the other tunnel delta cannot prove Internet use.
        sample(1, total: 1_700_000_000, local: 500_000_000, direct: 200_000_000, tunnel: 1_000_000_000)
        en0.received = 200_100_000
        sample(2, total: 1_700_000_000, local: 500_000_000, direct: 200_000_000, tunnel: 1_000_000_000)
        store.flush(at: start.addingTimeInterval(2))
        let entry = try #require(store.usage.last)
        #expect(entry.received == 200_100_000)
        #expect(entry.apps["CoreDeviceService"] == 200_000_000)
        #expect(entry.appsLocal?["CoreDeviceService"] == 500_000_000)
        #expect(entry.localBytes == 500_000_000)
        #expect(store.apps.first?.internet == 200_000_000 && store.apps.first?.tunnel == 0)
    }

    @Test func coreDeviceKeepsTrafficWithoutComparableCounters() throws {
        var counters: [String: ByteCount]? = ["en0": ByteCount(received: 4_096)]
        let (store, directory) = store(counters: { counters })
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        let transfer: UInt64 = 200_000_000
        func sample(_ second: Int) {
            let process = ProcessTraffic(pid: 123456, process: "CoreDeviceService", received: UInt64(second) * transfer, sent: 0)
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(Double(second)), processes: [process]))
        }
        sample(0)
        counters = ["en0": ByteCount()] // Reset.
        sample(1)
        counters = nil // Missed reading.
        sample(2)
        counters = ["en1": ByteCount()] // Replaced interface and first reading.
        sample(3)
        counters = [:] // No in-scope interface.
        sample(4)
        store.readCounters = nil // Process-only fallback.
        sample(5)
        store.flush(at: start.addingTimeInterval(5))
        #expect(store.total == transfer)
        #expect(store.apps.first?.received == 5 * transfer)
        #expect(store.usage.last?.apps["CoreDeviceService"] == 5 * transfer)
    }

    @Test func newProcessGetsTheSameCounterJumpCheck() {
        let start = Date()
        let (store, directory) = store(starts: [123456: start.addingTimeInterval(0.5)])
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        store.consume(TrafficSnapshot(timestamp: start, processes: []))
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(1), processes: [
            ProcessTraffic(pid: 123456, process: "CoreDeviceService", received: 48_280_144_860, sent: 2_048)
        ]))
        #expect(store.received == 0 && store.sent == 2_048)
        store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(2), processes: [
            ProcessTraffic(pid: 123456, process: "CoreDeviceService", received: 48_280_149_860, sent: 3_048)
        ]))
        #expect(store.received == 5_000 && store.sent == 3_048)
    }

    @Test func ownerLookupsPerSample() {
        let start = Date()
        let starts: [Int32: Date] = [70: start.addingTimeInterval(-3_600), 71: start.addingTimeInterval(-3_600), 72: start.addingTimeInterval(-3_600)]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrafficStore(directory: directory, startMonitoring: false)
        store.startTime = { starts[$0] }
        var lookups: [Int32] = []
        store.ownerPath = { pid in MainActor.assumeIsolated { lookups.append(pid) }; return pid == 71 ? "/Applications/Example.app" : nil }
        for second in 0...10 {
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(Double(second)), processes: [70, 71, 72].map {
                ProcessTraffic(pid: $0, process: "p\($0)", received: UInt64(1_000 * (second + 1)), sent: 0)
            }))
        }
        print("OWNER LOOKUPS over 10 samples of 3 processes:", lookups.count)
        #expect(lookups.sorted() == [70, 71, 72])
        #expect(store.apps.first { $0.processIDs.contains(71) }?.ownerPath == "/Applications/Example.app")
        // One real lookup's cost on this Mac, for scale.
        let clock = ContinuousClock(), me = getpid()
        let each = clock.measure { for _ in 0..<1_000 { _ = ProcessOwnership.applicationPath(pid: me) } } / 1_000
        print("OWNER LOOKUP cost for this test process:", each)
    }

    @Test func aReusedPidIsLookedUpAgain() {
        let start = Date()
        var starts: [Int32: Date] = [72: start.addingTimeInterval(-3_600)]
        var owner = "/Applications/A.app"
        var lookups: [Int32] = []
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrafficStore(directory: directory, startMonitoring: false)
        store.startTime = { pid in MainActor.assumeIsolated { starts[pid] } }
        store.ownerPath = { pid in MainActor.assumeIsolated { lookups.append(pid); return owner } }
        func sample(_ second: Double, _ name: String, _ received: UInt64) {
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(second), processes: [ProcessTraffic(pid: 72, process: name, received: received, sent: 0)]))
        }
        sample(0, "helper", 1_000); sample(1, "helper", 2_000); sample(2, "helper", 3_000)
        #expect(lookups == [72] && store.apps.first?.ownerPath == "/Applications/A.app")
        // The pid comes back as another process with another start time.
        owner = "/Applications/B.app"
        starts[72] = start.addingTimeInterval(2.5)
        sample(3, "other", 400); sample(4, "other", 900)
        // The old name's row is still listed, without processes; the pid's row is the one that counts.
        #expect(lookups == [72, 72] && store.apps.first { $0.processIDs.contains(72) }?.ownerPath == "/Applications/B.app")
    }

    @Test func historyCountsAHelperUnderItsOwner() {
        let start = Date()
        let starts: [Int32: Date] = [71: start.addingTimeInterval(-3_600)]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrafficStore(directory: directory, startMonitoring: false)
        store.startTime = { starts[$0] }
        store.ownerPath = { _ in "/Applications/Example.app" }
        for second in 0...3 {
            store.consume(TrafficSnapshot(timestamp: start.addingTimeInterval(Double(second)), processes: [ProcessTraffic(pid: 71, process: "helper", received: UInt64(1_000 * (second + 1)), sent: 0)]))
        }
        store.flush()
        #expect(store.usage.last?.apps[AppTrafficGroup.displayName("/Applications/Example.app")] == 3_000)
    }

    @Test func runsCountOnlyTheirOwnHelpers() {
        let processes = FakeProcesses()
        // Two Claude Code sessions (800, 900) each run curl (801, 901); another curl (999) belongs to neither.
        processes.children = [800: [801], 900: [901]]; processes.alive = [800, 801, 900, 901, 999]
        let defaults = FixtureDefaults(product: "Kilobat")
        defaults.register(defaults: ["awake.agents": false, "awake.notify": false, "awake.quietMinutes": 3, "awake.webhook": ""])
        let sessions = SessionStore(directory: nil, defaults: defaults)
        sessions.probe = processes.probe
        let start = Date()
        sessions.receive(AgentEvent(kind: .working, agent: "claude", session: "a", pid: 800, time: start))
        sessions.receive(AgentEvent(kind: .working, agent: "claude", session: "b", pid: 900, time: start))
        let claude = AppTraffic(id: "process:claude", name: "claude", processIDs: [800, 900])
        var curl = AppTraffic(id: "process:curl", name: "curl", processIDs: [801, 901, 999], downloadRate: 1_400_000)
        curl.rates = [801: ProcessRate(down: 100_000, up: 0), 901: ProcessRate(down: 300_000, up: 0), 999: ProcessRate(down: 1_000_000, up: 0)]
        sessions.tick(apps: [claude, curl], interval: 2, now: start + 2)
        let a = sessions.agents["Claude Code|a"], b = sessions.agents["Claude Code|b"]
        #expect(a?.apps["curl"] == 200_000 && b?.apps["curl"] == 600_000)
        #expect(a?.sharedTraffic != true && b?.sharedTraffic != true)
    }

    @Test func onlyKeepsTheChosenProcesses() {
        var app = AppTraffic(id: "process:node", name: "node", processIDs: [1, 2], received: 1_000, sent: 200, downloadRate: 40, uploadRate: 4)
        app.rates = [1: ProcessRate(down: 30, up: 1), 2: ProcessRate(down: 10, up: 3)]
        let one = app.only([2])
        #expect(one.processIDs == [2] && one.downloadRate == 10 && one.uploadRate == 3 && one.received == 500)
        #expect(app.only([1, 2, 3]).downloadRate == 40)
        // Without per-process rates, processes share equally.
        let even = AppTraffic(id: "process:node", name: "node", processIDs: [1, 2], downloadRate: 40).only([1])
        #expect(even.downloadRate == 20)
    }

    @Test func systemDownloadsShowWhoTheyAreFor() throws {
        let now = Date()
        let flows = [DelegatedFlows(process: "com.apple.nsurlsessiond", app: "com.apple.Music", allowed: 3, last: now.addingTimeInterval(-60)),
                     DelegatedFlows(process: "com.apple.nsurlsessiond", app: "com.apple.Podcasts", allowed: 1, last: now),
                     DelegatedFlows(process: "com.apple.mobileassetd", app: "com.apple.Music", blocked: 1, last: now),
                     DelegatedFlows(process: "com.example.helper", app: "com.example.App", allowed: 1, last: now)]
        let apps = SystemDownloads.apps(flows)
        #expect(apps["nsurlsessiond"] == ["com.apple.Podcasts", "com.apple.Music"] && apps["mobileassetd"] == ["com.apple.Music"] && apps.count == 2)
        let services = [AppTraffic(id: "process:nsurlsessiond", name: "nsurlsessiond"), AppTraffic(id: "process:softwareupdated", name: "softwareupdated"),
                        AppTraffic(id: "com.apple.Safari", name: "Safari")]
        #expect(SystemDownloads.service(for: services[0])?.process == "nsurlsessiond" && SystemDownloads.service(for: services[2]) == nil)
        let groups = AppTrafficGroup.make(services, grouped: true)
        #expect(groups.first { $0.id == AppTrafficGroup.systemDownloads }?.members.count == 2 && groups.first { $0.id == AppTrafficGroup.systemDownloads }?.summary.name == "System downloads")
        #expect(AppTrafficGroup.make(services, grouped: false).count == 3)
        // Blocked events from before the filter recorded the delegating service still decode.
        let event = try JSONDecoder().decode(FilterEvent.self, from: Data(#"{"id":"6B1C4C6E-0E8B-4C55-9A1B-6F0E1D3C2B10","date":700000000,"app":"com.apple.Music","endpoint":"x","direction":"outgoing","reason":"r"}"#.utf8))
        #expect(event.via == nil)
        let encoded = try JSONEncoder().encode(FilterEvent(app: "com.apple.Music", endpoint: "x", direction: "outgoing", reason: "r", via: "com.apple.nsurlsessiond"))
        #expect(try JSONDecoder().decode(FilterEvent.self, from: encoded).via == "com.apple.nsurlsessiond")
    }

    @Test func unrecognizedToolsAreTheOnesOutsideAppsAndMacOS() {
        for path in ["/opt/homebrew/bin/node", "/Users/me/.local/bin/deno", "/Users/me/.bun/bin/bun", "/usr/local/bin/python3", "/Users/me/go/bin/agent", "/tmp/x"] {
            #expect(CommandLineTools.unrecognized(path), "\(path)")
        }
        for path in ["/usr/bin/curl", "/usr/libexec/nsurlsessiond", "/System/Library/CoreServices/x", "/Applications/Foo.app/Contents/MacOS/Foo",
                     "/Users/me/Applications/Bar.app/Contents/Helpers/bar", "/Library/Developer/CommandLineTools/usr/bin/git", "relative"] {
            #expect(!CommandLineTools.unrecognized(path), "\(path)")
        }
    }
}

@Test func privilegedHelperGroupsUnderItsApp() {
    let apps = ["com.nordvpn.macos": "/Applications/NordVPN.app", "com.example": "/Applications/Example.app"]
    #expect(ProcessOwnership.helperApplication(named: "com.nordvpn.macos.helper", lookup: { apps[$0] }) == "/Applications/NordVPN.app")
    // Two parts at least, and only a real app bundle counts.
    #expect(ProcessOwnership.helperApplication(named: "nordvpnd", lookup: { apps[$0] }) == nil)
    #expect(ProcessOwnership.helperApplication(named: "com.other.helper", lookup: { apps[$0] }) == nil)
    #expect(ProcessOwnership.helperApplication(named: "com.example.agent.helper", lookup: { apps[$0] }) == "/Applications/Example.app")
}
