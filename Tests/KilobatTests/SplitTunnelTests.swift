import Foundation
import Testing
@testable import KilobatCore

/// A proxy's TUN (mihomo, sing-box, Surge) or a VPN with split routes: found from the whole route table, named, and
/// read by Health as the path apps use, so ping into the tunnel never counts as internet loss.
struct SplitTunnelTests {
    // MARK: Captured route tables (`netstat -rn`), addresses redacted to documentation ranges

    /// mihomo in Kumo, TUN with auto-route: IPv4 split into 1/8 … 128.0/1 through utun2 (gateway in the fake-IP range),
    /// the default route left on Wi-Fi, IPv6 left on Wi-Fi, and macOS's own scoped utun defaults.
    static let mihomo = """
    Routing tables

    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.168.1.1        UGScg                 en0
    1                  198.18.0.1         UGSc                utun2
    2/7                198.18.0.1         UGSc                utun2
    4/6                198.18.0.1         UGSc                utun2
    8/5                198.18.0.1         UGSc                utun2
    16/4               198.18.0.1         UGSc                utun2
    32/3               198.18.0.1         UGSc                utun2
    64/2               198.18.0.1         UGSc                utun2
    127                127.0.0.1          UCS                   lo0
    127.0.0.1          127.0.0.1          UH                    lo0
    128.0/1            198.18.0.1         UGSc                utun2
    169.254            link#11            UCS                   en0      !
    192.168.1          link#11            UCS                   en0      !
    192.168.1.1/32     link#11            UCS                   en0      !
    192.168.1.1        0:0:5e:0:53:1      UHLWIir               en0   1195
    192.168.1.203      link#11            UHRLWI                en0      !
    198.18.0.1         198.18.0.1         UH                  utun2
    224.0.0/4          link#11            UmCS                  en0      !
    255.255.255.255/32 link#11            UCS                   en0      !

    Internet6:
    Destination                             Gateway                                 Flags               Netif Expire
    default                                 fe80::1%en0                             UGcg                  en0
    default                                 fe80::%utun0                            UGcIg               utun0
    default                                 fe80::%utun1                            UGcIg               utun1
    default                                 fe80::%utun3                            UGcIg               utun3
    ::1                                     ::1                                     UHL                   lo0
    2001:db8:1:2::/64                       link#11                                 UC                    en0
    2001:db8:1:2::10                        0:0:5e:0:53:2                           UHLWIi                en0
    fe80::%lo0/64                           fe80::1%lo0                             UcI                   lo0
    fe80::%en0/64                           link#11                                 UCI                   en0
    fe80::%utun2/64                         fe80::abcd%utun2                        UcI                 utun2
    ff00::/8                                ::1                                     UmCI                  lo0
    """

    /// WireGuard as a full tunnel: both defaults through utun4.
    static let fullTunnel = """
    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            link#23            UCSg                utun4
    default            192.168.1.1        UGScIg                en0
    10.64.0.1          10.64.0.1          UH                  utun4
    127                127.0.0.1          UCS                   lo0
    192.168.1          link#11            UCS                   en0      !

    Internet6:
    Destination                             Gateway                                 Flags               Netif Expire
    default                                 link#23                                 UCSg                utun4
    default                                 fe80::1%en0                             UGcIg                 en0
    ::1                                     ::1                                     UHL                   lo0
    """

    /// Nothing in the way: Wi-Fi defaults, and only macOS's scoped utun defaults.
    static let direct = """
    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.168.1.1        UGScg                 en0
    127                127.0.0.1          UCS                   lo0
    192.168.1          link#11            UCS                   en0      !

    Internet6:
    Destination                             Gateway                                 Flags               Netif Expire
    default                                 fe80::1%en0                             UGcg                  en0
    default                                 fe80::%utun0                            UGcIg               utun0
    default                                 fe80::%utun1                            UGcIg               utun1
    """

    /// A work VPN that carries only its own ranges and its DNS server: not the internet.
    static let corporate = """
    Internet:
    Destination        Gateway            Flags               Netif Expire
    default            192.168.1.1        UGScg                 en0
    1.1.1.1/32         10.8.0.1           UGSc                utun5
    10                 10.8.0.1           UGSc                utun5
    172.16/12          10.8.0.1           UGSc                utun5
    192.168.1          link#11            UCS                   en0      !
    """

    @Test func mihomoSplitRoutesCarryIPv4WhileIPv6StaysDirect() throws {
        let reading = TunnelRoutes.reading(TunnelRoutes.parseNetstat(Self.mihomo))
        let ipv4 = try #require(reading.ipv4)
        #expect(ipv4.interface == "utun2")
        #expect(ipv4.split)
        #expect(ipv4.share > 0.95)
        #expect(ipv4.gateway == "198.18.0.1")
        #expect(reading.ipv6 == nil)
        #expect(reading.fakeIPGateway)
    }

    @Test func zeroAndOneTwentyEightHalvesCountAsSplit() throws {
        let table = """
        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            192.168.1.1        UGScg                 en0
        0/1                10.8.0.1           UGSc                utun3
        128.0/1            10.8.0.1           UGSc                utun3
        """
        let carrier = try #require(TunnelRoutes.reading(TunnelRoutes.parseNetstat(table)).ipv4)
        #expect(carrier.interface == "utun3" && carrier.split && carrier.share == 1)
    }

    @Test func fullTunnelVPNCarriesBothFamiliesByItsDefaultRoutes() throws {
        let reading = TunnelRoutes.reading(TunnelRoutes.parseNetstat(Self.fullTunnel))
        let ipv4 = try #require(reading.ipv4), ipv6 = try #require(reading.ipv6)
        #expect(ipv4.interface == "utun4" && !ipv4.split)
        #expect(ipv6.interface == "utun4" && !ipv6.split)
        #expect(!reading.fakeIPGateway)
    }

    @Test func noTunnelAndScopedUtunDefaultsMeanDirect() {
        let reading = TunnelRoutes.reading(TunnelRoutes.parseNetstat(Self.direct))
        #expect(reading.ipv4 == nil && reading.ipv6 == nil)
        // A VPN that routes its own ranges and a DNS server's /32 doesn't carry the internet.
        #expect(TunnelRoutes.reading(TunnelRoutes.parseNetstat(Self.corporate)).ipv4 == nil)
    }

    @Test func netstatDestinationsParseByOctets() throws {
        #expect(try #require(TunnelRoutes.destination("1", family: .ipv4)) == ([1, 0, 0, 0], 8))
        #expect(try #require(TunnelRoutes.destination("128.0/1", family: .ipv4)) == ([128, 0, 0, 0], 1))
        #expect(try #require(TunnelRoutes.destination("192.168.1", family: .ipv4)) == ([192, 168, 1, 0], 24))
        #expect(try #require(TunnelRoutes.destination("default", family: .ipv4)).1 == 0)
        #expect(try #require(TunnelRoutes.destination("2001:db8::/32", family: .ipv6)).1 == 32)
        #expect(try #require(TunnelRoutes.destination("fe80::%utun2/64", family: .ipv6)).1 == 64)
        #expect(TunnelRoutes.destination("link#11", family: .ipv4) == nil)
    }

    @Test func fakeIPAnswersAreRecognised() {
        let fake = """
        ;; ANSWER SECTION:
        example.com.\t\t1\tIN\tA\t198.18.0.42

        ;; Query time: 1 msec
        """
        let real = """
        ;; ANSWER SECTION:
        example.com.\t\t900\tIN\tA\t104.20.23.154
        example.com.\t\t900\tIN\tA\t172.66.147.243
        """
        #expect(TunnelRoutes.fakeIPAnswer(fake))
        #expect(!TunnelRoutes.fakeIPAnswer(real))
        #expect(!TunnelRoutes.fakeIPAnswer(""))
        #expect(TunnelRoutes.fakeIP("198.19.255.1") && !TunnelRoutes.fakeIP("198.20.0.1") && !TunnelRoutes.fakeIP("::1"))
    }

    // MARK: Who owns the tunnel

    @Test func theCoreIsNamedWithTheAppThatStartedIt() {
        let kumo: [(pid: Int32, ppid: Int32, path: String)] = [
            (671, 1, "/Applications/Kumo.app/Contents/MacOS/Kumo"),
            (967, 671, "/Users/someone/Library/Application Support/Kumo/cores/mihomo"),
            (12, 1, "/usr/libexec/identityservicesd"),
        ]
        #expect(TunnelOwner.find(kumo, fakeIP: true) == TunnelOwner(process: "mihomo", app: "Kumo", proxy: true))
        #expect(TunnelOwner.find(kumo)?.name == "mihomo (Kumo)")
        // An orphaned core still names its app from where it lives.
        #expect(TunnelOwner.find([(967, 1, "/Users/someone/Library/Application Support/Kumo/cores/mihomo")])?.name == "mihomo (Kumo)")
        let verge: [(pid: Int32, ppid: Int32, path: String)] = [(5, 1, "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo")]
        #expect(TunnelOwner.find(verge)?.name == "mihomo (Clash Verge)")
        #expect(TunnelOwner.find([(5, 1, "/Applications/Surge.app/Contents/MacOS/Surge")])?.name == "Surge")
        let tailscale = TunnelOwner.find([(9, 1, "/usr/local/bin/tailscaled")])
        #expect(tailscale?.name == "Tailscale" && tailscale?.proxy == false)
        #expect(TunnelOwner.find([(3, 1, "/Applications/Safari.app/Contents/MacOS/Safari")]) == nil)
    }

    // MARK: The exit path

    static func mihomoPath() -> ExitPath {
        var path = ExitPath(interface: "en0", port: "Wi-Fi")
        path.ipv6Interface = "en0"; path.ipv6RouteKnown = true
        path.connectedPorts = ["en0": "Wi-Fi"]
        path.follow(TunnelRoutes.reading(TunnelRoutes.parseNetstat(mihomo)))
        path.owner = TunnelOwner(process: "mihomo", app: "Kumo", proxy: true)
        return path
    }

    @Test func exitPathFollowsSplitRoutesAndNamesTheProxy() {
        let path = Self.mihomoPath()
        #expect(path.interface == "utun2" && path.tunnel && path.splitRoutes == true && path.fakeIP == true)
        #expect(path.ipv6Outside)
        #expect(path.throughProxy)
        #expect(path.via == "mihomo (Kumo)")
        #expect(path.familyLine == "IPv4 through mihomo (Kumo) · IPv6 direct")
        #expect(path.interfaceLabel == "utun2 · mihomo (Kumo)")
        #expect(path.summary.contains("IPv6 leaves directly through Wi-Fi"))
        #expect(!path.summary.contains("default route doesn't use it"))
        // The kill switch keeps its own stricter rule: split routes never count as the VPN being up.
        #expect(!path.killSwitchCarrier)
        let context = SpeedTestContext(exit: path, radio: RadioSample(ssid: "Home", interface: "en0", rssi: -50, noise: -90, transmitMbps: 600, channel: 36, band: "5 GHz"))
        #expect(context.vpn == "mihomo (Kumo)" && context.path == "mihomo (Kumo)" && context.proxy == true)
    }

    @Test func directPathIsUnchanged() {
        var path = ExitPath(interface: "en0", port: "Wi-Fi")
        path.ipv6Interface = "en0"
        path.follow(TunnelRoutes.reading(TunnelRoutes.parseNetstat(Self.direct)))
        #expect(!path.tunnel && path.via == nil && path.familyLine == nil && !path.throughProxy && path.splitRoutes == nil)
        #expect(SpeedTestContext(exit: path, radio: RadioSample(ssid: nil, interface: "en0", rssi: nil, noise: nil, transmitMbps: nil, channel: nil, band: nil)).path == SpeedTestContext.direct)
    }

    @Test func aProxysOwnTunnelIsntAVPNBesideIt() {
        let clash = ProxyEnvironment.Client(name: "mihomo", running: true, tun: true)
        let check = TunnelCheck.make(exit: Self.mihomoPath(), proxy: ProxyEnvironment(date: Date(), system: .init(), clients: [clash], carriers: []),
                                     dnsServer: nil, dnsInterface: nil, ipv6Interface: nil)
        #expect(!check.findings.contains { $0.id == "proxyAndVPN" })
    }

    // MARK: Health through the proxy

    /// The owner's reading: ping to 1.1.1.1 swallowed by the TUN, 8.8.8.8 answered by it, HTTPS through mihomo fine.
    static func proxied(https: String = #"{"host":"www.cloudflare.com","samples":[221,240,205,218],"lossPercent":0}"#,
                        direct: String = #"{"host":"223.5.5.5","samples":[17,15,19],"lossPercent":0}"#) -> DiagnosticSnapshot {
        let json = #"{"date":0,"radio":{"interface":"en0","ssid":"Home","rssi":-40,"noise":-91,"transmitMbps":1200,"channel":52,"band":"5 GHz"},"gateway":"192.168.1.1","router":{"host":"192.168.1.1","samples":[4,5,6,5],"lossPercent":0},"internet":{"host":"1.1.1.1","samples":[],"lossPercent":100},"secondary":{"host":"8.8.8.8","samples":[42,113,60,59],"lossPercent":0},"dnsMilliseconds":18,"dnsServers":["192.168.1.1"],"networkService":"Wi-Fi","via":"mihomo (Kumo)","viaProxy":true,"https":\#(https),"direct":\#(direct)}"#
        return try! JSONDecoder().decode(DiagnosticSnapshot.self, from: Data(json.utf8))
    }

    @Test func pingIntoTheTunnelIsntInternetLoss() {
        let snapshot = Self.proxied()
        #expect(snapshot.pingBypassed)
        #expect(snapshot.reachability == .up)
        #expect(snapshot.health == .good)
        #expect(snapshot.measured.host == "www.cloudflare.com" && snapshot.measured.lossPercent == 0)
        #expect(snapshot.pingUnanswered)
        // The proxy hop is named and measured; no ping, loss or unsteady-latency line, no "Healthy" beside a caution.
        let advice = snapshot.advice
        #expect(advice.count == 1)
        #expect(advice[0].hasPrefix("Traffic goes through mihomo (Kumo)."))
        #expect(advice[0].contains("the proxy adds about"))
        #expect(!advice.contains { $0.hasPrefix("Some internet ping") || $0.hasPrefix("The internet ping target") || $0.hasPrefix("Internet latency varies") })
        #expect(Int(snapshot.proxyAdds ?? 0) > 190)
    }

    @Test func httpsFailingThroughTheProxyIsTheProblem() {
        let snapshot = Self.proxied(https: #"{"host":"www.cloudflare.com","samples":[],"lossPercent":100}"#)
        var failed = snapshot; failed.httpReachable = false
        #expect(failed.reachability == .down && failed.health == .poor)
        #expect(failed.advice.first?.hasPrefix("HTTPS doesn’t get through mihomo (Kumo).") == true)
        let found = PathSoftware(items: [PathItem(kind: .contentFilter, name: "Kilobat", bundleID: "co.seifi.kilobat", on: true, kilobat: true, source: .configuration)],
                                 macOSVersion: "27.2.1", macOSUpdated: Date().addingTimeInterval(-86400)).healthFinding(failed, major: 27)
        #expect(found?.title == "Check mihomo (Kumo)")
        #expect(found?.problem == true)
        #expect(found.map { !$0.detail.contains("Kilobat") && !$0.detail.contains("macOS") } == true)
        #expect(found?.advice.contains("TUN mode in Kumo") == true)
        // A slow line around the proxy still reads as the line's fault, and only that.
        let slowLine = Self.proxied(direct: #"{"host":"223.5.5.5","samples":[180,170,175],"lossPercent":0}"#)
        #expect(slowLine.health == .degraded)
    }

    @Test func oneVerdictForHeaderAndHeadline() {
        #expect(HealthVerdict.combine(.good, findings: .degraded) == .degraded)
        #expect(HealthVerdict.combine(.good, findings: nil) == .good)
        #expect(HealthVerdict.combine(.degraded, findings: .good) == .degraded)
        #expect(HealthVerdict.combine(.unknown, findings: .good) == .unknown)
        #expect(HealthVerdict.combine(.unknown, findings: .poor) == .poor)
    }

    @Test func pingBlockedWhileHTTPSWorksIsntLossOffAProxy() {
        let json = #"{"date":0,"radio":{"interface":"en0","ssid":"Home","rssi":-40,"noise":-91,"transmitMbps":1200,"channel":52,"band":"5 GHz"},"gateway":"192.168.1.1","router":{"host":"192.168.1.1","samples":[4,5],"lossPercent":0},"internet":{"host":"1.1.1.1","samples":[],"lossPercent":100},"secondary":{"host":"8.8.8.8","samples":[],"lossPercent":100},"httpReachable":true,"dnsMilliseconds":18,"dnsServers":["192.168.1.1"],"networkService":"Wi-Fi"}"#
        let snapshot = try! JSONDecoder().decode(DiagnosticSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.reachability == .up && snapshot.pingUnanswered && !snapshot.pingBypassed)
    }

    // MARK: Speed history

    private let now = ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!
    /// Every test reads as Wi-Fi here, as the owner's did before split routes were read, so only the way out tells them apart.
    private func test(_ daysAgo: Double, down: Double, path: String?, server: String = "Cloudflare SJC") -> SavedSpeedTest {
        let ping = #"{"host":"x","samples":[14],"lossPercent":0}"#
        let vpn = path.flatMap { $0 == SpeedTestContext.direct ? nil : $0 }
        var context = #"{"kind":"Wi-Fi""#
        if let vpn { context += #","vpn":"\#(vpn)""# }
        if let path { context += #","path":"\#(path)""# }
        context += "}"
        let json = #"{"id":"\#(UUID().uuidString)","networkKey":"home","networkName":"Home","result":{"date":\#(now.addingTimeInterval(-daysAgo * 86_400).timeIntervalSinceReferenceDate),"downloadMbps":\#(down),"uploadMbps":10,"baseline":\#(ping),"downloadLoaded":\#(ping),"uploadLoaded":\#(ping),"downloadSeconds":8,"uploadSeconds":8,"transferredBytes":1,"server":"\#(server)","context":\#(context)}}"#
        return try! JSONDecoder().decode(SavedSpeedTest.self, from: Data(json.utf8))
    }

    @Test func tunnelledTestsAreNeverComparedWithOthersAcrossAnUpdate() throws {
        let timeline = [MacOSRelease(version: "27.2", date: now.addingTimeInterval(-90 * 86_400)), MacOSRelease(version: "27.2.1", date: now.addingTimeInterval(-4 * 86_400))]
        // The owner's history: every test from before the way out was recorded, through mihomo now. Read as it was, the
        // update gets the blame; with the way out known, nothing is compared.
        let unknown = [test(6, down: 11, path: nil), test(5, down: 11.5, path: nil), test(2, down: 1.7, path: nil), test(1, down: 1.9, path: nil)]
        let blamed = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: unknown, network: "home", now: now))
        #expect(blamed.worse.map(\.metric) == [.download])
        let unblamed = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: unknown, network: "home", path: "mihomo (Kumo)", now: now))
        #expect(!unblamed.changes.contains { $0.metric == .download })
        // Older "direct" hours from before proxy detection must not override the active proxy path.
        let directAfterHours = (1...6).map { HourlyCheck(hour: now.addingTimeInterval(-Double($0) * 3_600), networkKey: "home", networkName: "Home", checks: 12, internetMs: 24, routerMs: 3, dnsMs: 14, lossPercent: 0, macOS: "27.2.1", path: SpeedTestContext.direct) }
        let withDirectHours = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: directAfterHours, events: [], speedTests: unknown, network: "home", path: "mihomo (Kumo)", now: now))
        #expect(withDirectHours.worse.isEmpty)
        let since = [test(2, down: 1.7, path: "mihomo (Kumo)"), test(1, down: 1.9, path: "mihomo (Kumo)")]
        let mixed = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: Array(unknown.prefix(2)) + since, network: "home", now: now))
        #expect(!mixed.changes.contains { $0.metric == .download })
        // Direct before, through the proxy since: a changed path, not the update.
        let directBefore = [test(6, down: 11, path: SpeedTestContext.direct), test(5, down: 11.5, path: SpeedTestContext.direct)]
        let changedPath = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: directBefore + since, network: "home", now: now))
        #expect(changedPath.worse.isEmpty)
        // Another proxy node (Cloudflare answered from Tokyo, not San Jose) is another path too.
        let otherNode = [test(6, down: 11, path: "mihomo (Kumo)", server: "Cloudflare NRT"), test(5, down: 11.5, path: "mihomo (Kumo)", server: "Cloudflare NRT")]
        let nodes = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: otherNode + since, network: "home", now: now))
        #expect(nodes.worse.isEmpty)
        // The same path and exit on both sides still compares.
        let samePath = [test(6, down: 11, path: "mihomo (Kumo)"), test(5, down: 11.5, path: "mihomo (Kumo)")]
        let same = try #require(MacOSUpgradeComparison.make(timeline: timeline, hourly: [], events: [], speedTests: samePath + since, network: "home", now: now))
        #expect(same.worse.map(\.metric) == [.download])
    }

    @Test func hoursRecordTheWayOutAndTheLinesLatency() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let hours = HourlyCheck.summarize([Self.proxied()], macOS: { _ in "27.2.1" }, calendar: calendar)
        #expect(hours.first?.path == "mihomo (Kumo)")
        // The line's own latency, not ping into the tunnel; and no 100% loss from a target the proxy swallows.
        #expect(hours.first?.internetMs == 17)
        #expect(hours.first?.lossPercent == nil)
    }

    // MARK: IPv6 where Google and Cloudflare are blocked

    @Test func ipv6ReachingANeutralAddressIsBlockedHereNotBroken() async throws {
        let local = IPv6Probe.Local(ipv4Interface: "en0", ipv6Interface: "en0", globalAddress: true, ipv4Tunnelled: true)
        let bound = Bound()
        // The owner's network: Cloudflare, Google and Quad9 silent both ways, AliDNS answering both ways.
        let reading = await IPv6Probe.reading(connect: true, local: local) { host, v6, interface in
            if !v6 { await bound.note(interface) }
            return host == "2400:3200::1" || host == "223.5.5.5"
        }
        #expect(reading.reachable == false && reading.neutralReachable == true)
        #expect(reading.ipv4Reachable == true && reading.ipv4TargetBlocked == true)
        #expect(IPv6Check.verdict(reading) == .blockedHere)
        // IPv4 is compared around the tunnel, on the physical interface.
        #expect(await bound.interfaces == ["en0", "en0"])
        let finding = try #require(IPv6Check.finding(.blockedHere, confirmed: false))
        #expect(finding.level == .fine)
        #expect(finding.title == "Blocked here, not down")
        #expect(finding.detail == "Google and Cloudflare don’t answer over IPv6 on this network; they may be blocked here.")
        #expect(!finding.detail.contains("router") && !finding.help.contains("router"))
        // With nothing answering over IPv6, the old verdict stands.
        let dead = await IPv6Probe.reading(connect: true, local: local) { _, v6, _ in !v6 }
        #expect(IPv6Check.verdict(dead) == .advertisedButBroken)
    }

    private actor Bound {
        private(set) var interfaces: [String?] = []
        func note(_ interface: String?) { interfaces.append(interface) }
    }
}
