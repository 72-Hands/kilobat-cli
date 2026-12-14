import Foundation
import Testing
@testable import KilobatCore

struct ProxyKillSwitchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private typealias Route = (destination: UInt32, mask: UInt32, interface: UInt32)
    private func route(_ a: UInt32, _ b: UInt32 = 0, _ length: Int, _ interface: UInt32) -> Route {
        (a << 24 | b << 16, length == 0 ? 0 : ~UInt32(0) << (32 - length), interface)
    }
    private var mihomoFan: [Route] {
        [route(0, 0, 0, 4)] + (0..<7).map { route(1 << $0, 0, 8 - $0, 9) } + [route(128, 0, 1, 9), route(192, 168, 16, 4), route(100, 64, 10, 12)]
    }

    @Test func aMihomoFanCarriesIPv4ForTheProxyButNotAsAVPN() {
        #expect(KillSwitchPolicy.ipv4Carried(routes: mihomoFan, tunnel: 9))
        #expect(!KillSwitchPolicy.ipv4Carried(routes: mihomoFan, tunnel: 4))
        #expect(!KillSwitchPolicy.ipv4Covered(routes: mihomoFan, tunnel: 9))
        #expect(KillSwitchPolicy.ipv4Carried(routes: [route(0, 0, 0, 4), route(0, 0, 1, 9), route(128, 0, 1, 9)], tunnel: 9))
    }

    @Test func narrowOrMissingRoutesDontCarryIPv4() {
        let dnsOnly = [route(0, 0, 0, 4), (UInt32(0x0101_0101), ~UInt32(0), UInt32(9)), (UInt32(0x0808_0808), ~UInt32(0), UInt32(9))]
        #expect(!KillSwitchPolicy.ipv4Carried(routes: dnsOnly, tunnel: 9))
        #expect(!KillSwitchPolicy.ipv4Carried(routes: [route(0, 0, 0, 4)], tunnel: 9))
        #expect(!KillSwitchPolicy.ipv4Carried(routes: mihomoFan + [route(8, 0, 8, 4)], tunnel: 9))
        #expect(!KillSwitchPolicy.ipv4Carried(routes: mihomoFan + [route(8, 0, 5, 4)], tunnel: 9))
    }

    @Test func theConfigurationCarriesTheConnectionAndFailsClosedToAVPN() {
        let policy = KillSwitchPolicy(armed: true, vpnDown: false, tunnel: "utun2", connection: .proxy, proxyTunnel: "utun2", proxyVerifiedAt: now)
        #expect(KillSwitchPolicy(policy.configuration) == policy)
        #expect(KillSwitchPolicy(armed: true, tunnel: "utun4").configuration["connection"] == nil)
        var unknown = policy.configuration
        unknown["connection"] = "satellite"
        #expect(KillSwitchPolicy(unknown).connection == .vpn)
    }

    private func flow(_ app: String?, process: String = "", address: String?) -> FilterPolicy.Flow {
        .init(app: app, process: process, host: nil, address: address, port: "443")
    }

    @Test func throughAProxyIPv6OutsideItIsRefusedAndIPv4Isnt() {
        let killSwitch = KillSwitchPolicy(armed: true, tunnel: "utun2", connection: .proxy, proxyTunnel: "utun2", proxyVerifiedAt: now)
        var preferences = SavedPreferences()
        preferences.profile = .work; preferences.defaultAllow = true
        var policy = FilterPolicy(FilterController.policy(preferences, budgetReached: false, killSwitch: killSwitch))
        #expect(policy.decide(flow("com.apple.Safari", address: "2606:4700::1111"), now: now).reason == .killSwitch)
        #expect(policy.decide(flow("com.apple.Safari", address: "93.184.216.34"), now: now).verdict == .allow)
        #expect(policy.decide(flow("com.apple.Safari", address: "fe80::1"), now: now).verdict == .allow)
        #expect(policy.decide(flow("mihomo", process: "mihomo", address: "2606:4700::1111"), now: now).verdict == .allow)
        policy.killSwitch.proxyCoversIPv6 = true
        #expect(policy.decide(flow("com.apple.Safari", address: "2606:4700::1111"), now: now).verdict == .allow)
        let vpn = FilterPolicy(FilterController.policy(preferences, budgetReached: false, killSwitch: KillSwitchPolicy(armed: true, tunnel: "utun4", connection: .either, proxyTunnel: "utun2")))
        #expect(vpn.decide(flow("com.apple.Safari", address: "2606:4700::1111"), now: now).verdict == .allow)
        #expect(policy.decide(flow("com.apple.Safari", address: "93.184.216.34"), now: now, tunnelUp: { _ in false }).reason == .killSwitch)
    }

    @Test func aProfileRequirementCountsTheRightTunnel() {
        func resolved(_ connection: KillSwitchConnection, strict: String?, proxyTunnel: String?, carried: Bool) -> String? {
            var policy = FilterPolicy()
            policy.requiresVPN = true
            policy.killSwitch = KillSwitchPolicy(armed: true, vpnDown: true, connection: connection, proxyTunnel: proxyTunnel)
            policy.resolveRequiredVPN(carrier: { strict }, ipv6Covered: { true }, proxyCarried: { _ in carried })
            #expect(policy.killSwitch.vpnDown == (policy.killSwitch.tunnel == nil))
            return policy.killSwitch.tunnel
        }
        #expect(resolved(.vpn, strict: "utun2", proxyTunnel: "utun2", carried: true) == nil)
        #expect(resolved(.vpn, strict: "utun4", proxyTunnel: "utun2", carried: true) == "utun4")
        #expect(resolved(.proxy, strict: "utun4", proxyTunnel: "utun2", carried: true) == "utun2")
        #expect(resolved(.proxy, strict: "utun4", proxyTunnel: "utun2", carried: false) == nil)
        #expect(resolved(.proxy, strict: nil, proxyTunnel: nil, carried: true) == nil)
        #expect(resolved(.either, strict: nil, proxyTunnel: "utun2", carried: true) == "utun2")
        #expect(resolved(.either, strict: "utun4", proxyTunnel: "utun2", carried: true) == "utun4")
    }

    @Test func aProfileThatRequiresAProxyTellsTheFilter() {
        var preferences = SavedPreferences()
        preferences.profile = .work
        preferences.setKillSwitchRequirement(.proxy, for: .work)
        let saved = FilterController.policy(preferences, budgetReached: false, killSwitch: KillSwitchPolicy(proxyTunnel: "utun2"))
        let policy = KillSwitchPolicy(saved["killSwitch"] as? [String: Any])
        #expect(saved["requiresVPN"] as? Bool == true && policy.armed && policy.connection == .proxy && policy.proxyTunnel == "utun2")
    }

    private func kumoExit(halves: Bool = false) -> ExitPath {
        var exit = ExitPath(interface: "utun2", tunnel: true, connected: ["Tailscale"])
        exit.splitRoutes = halves ? nil : true
        exit.fakeIP = true
        exit.ipv6Interface = nil; exit.ipv6RouteKnown = true
        return exit
    }

    @Test func kumoInRuleModeIsAVerifiedProxyTunnelNotAVPN() throws {
        let core = KillSwitchCarriers.ProxyCore(name: "Kumo", tun: true, mode: .rule, device: "utun2")
        let carriers = KillSwitchCarriers.read(exit: kumoExit(), splitCarrier: "utun2", core: core)
        #expect(carriers.proxyTunnel == "utun2" && carriers.vpn == nil)
        let halves = KillSwitchCarriers.read(exit: kumoExit(halves: true), splitCarrier: "utun2", core: core)
        #expect(halves.proxyTunnel == "utun2" && halves.vpn == nil)
        let vpnLine = try #require(KillSwitchState.connectionLine(.vpn, carriers: carriers))
        #expect(vpnLine.text == "Waiting for a VPN · Kumo is a proxy tunnel" && !vpnLine.ok)
        let proxyLine = try #require(KillSwitchState.connectionLine(.proxy, carriers: carriers))
        #expect(proxyLine.text == "Kumo connected · Rule mode allows direct connections" && proxyLine.ok)
        #expect(KillSwitchState.connectionLine(.either, carriers: carriers)!.ok)
    }

    @Test func directModeTunOffAndStaleStatusDontCount() {
        let exit = kumoExit()
        let direct = KillSwitchCarriers.read(exit: exit, splitCarrier: "utun2", core: .init(name: "Kumo", tun: true, mode: .direct, device: "utun2"))
        #expect(direct.proxyTunnel == nil && direct.proxy?.issue == .direct && direct.vpn == nil)
        #expect(KillSwitchState.connectionLine(.proxy, carriers: direct)!.text == "Waiting for a proxy tunnel · Kumo is in Direct mode")
        let wifi = ExitPath(interface: "en0")
        let proxyOnly = KillSwitchCarriers.read(exit: wifi, splitCarrier: nil, core: .init(name: "Kumo", tun: false, mode: .rule))
        #expect(proxyOnly.proxyTunnel == nil && proxyOnly.proxy?.issue == .tunOff)
        let stale = KillSwitchCarriers.read(exit: exit, splitCarrier: "utun2", core: .init(name: "Kumo", tun: true, mode: .rule, device: "utun7"))
        #expect(stale.proxyTunnel == nil && stale.proxy?.issue == .stale)
        let gone = KillSwitchCarriers.read(exit: wifi, splitCarrier: nil, core: .init(name: "Kumo", tun: true, mode: .global, device: "utun2"))
        #expect(gone.proxy?.issue == .stale)
    }

    @Test func anOrdinaryVPNStaysAVPNAndAnUnknownFanIsNothing() {
        var vpn = ExitPath(interface: "utun4", tunnel: true, connected: ["Office WireGuard"])
        vpn.ipv6RouteKnown = true
        let carriers = KillSwitchCarriers.read(exit: vpn, splitCarrier: "utun4", core: nil)
        #expect(carriers.vpn == "utun4" && carriers.vpnName == "Office WireGuard" && carriers.proxy == nil)
        #expect(carriers.satisfying(.proxy) == nil && carriers.satisfying(.either)?.proxy == false)
        #expect(KillSwitchState.connectionLine(.proxy, carriers: carriers)!.text == "Waiting for a proxy tunnel · Office WireGuard is a VPN")
        var fan = ExitPath(interface: "utun6", tunnel: true)
        fan.splitRoutes = true
        let unknown = KillSwitchCarriers.read(exit: fan, splitCarrier: "utun6", core: nil)
        #expect(unknown.vpn == nil && unknown.proxyTunnel == nil)
    }

    @Test func incompleteProxyEvidenceCannotOpenTheFilter() {
        for core in [KillSwitchCarriers.ProxyCore(name: "Kumo", tun: true, mode: .rule),
                     .init(name: "Kumo", tun: true, device: "utun2"),
                     .init(name: "Kumo", mode: .rule, device: "utun2")] {
            let reading = KillSwitchCarriers.read(exit: kumoExit(halves: true), splitCarrier: "utun2", core: core)
            #expect(reading.proxy?.issue == .unverified)
            #expect(reading.satisfying(.either) == nil)
        }
        var policy = FilterPolicy()
        policy.requiresVPN = true
        policy.killSwitch = KillSwitchPolicy(KillSwitchPolicy(armed: true, connection: .either, excludedProxyTunnel: "utun2").configuration)
        policy.resolveRequiredVPN(carrier: { "utun2" }, ipv6Covered: { true })
        #expect(policy.killSwitch.blocks())
    }

    @Test func ipv6LeavingAnOtherwiseHealthyProxyTriggersASweep() {
        var trigger = OpenFlowSweepTrigger()
        var policy = FilterPolicy()
        policy.killSwitch = KillSwitchPolicy(armed: true, tunnel: "utun2", connection: .proxy, proxyTunnel: "utun2", proxyVerifiedAt: now)
        policy.killSwitch.proxyCoversIPv6 = true
        let initial = trigger.due(configuration: [:], policy: policy, tunnelUp: { _ in true }, now: now)
        let unchanged = trigger.due(configuration: [:], policy: policy, tunnelUp: { _ in true }, now: now)
        policy.killSwitch.proxyCoversIPv6 = false
        let lost = trigger.due(configuration: [:], policy: policy, tunnelUp: { _ in true }, now: now)
        let stillOutside = trigger.due(configuration: [:], policy: policy, tunnelUp: { _ in true }, now: now)
        #expect(initial && !unchanged)
        #expect(lost && !stillOutside)
    }

    @Test func staleProxyCannotStayOpenOrBecomeAVPN() {
        let saved = KillSwitchPolicy(armed: true, tunnel: "utun2", connection: .either,
                                     proxyTunnel: "utun2", proxyVerifiedAt: now).configuration
        let policy = KillSwitchPolicy(saved)
        var missing = saved
        missing.removeValue(forKey: "proxyVerifiedAt")
        #expect(KillSwitchPolicy(missing).blocks(now: now))
        #expect(!policy.blocks(now: now))
        #expect(policy.blocks(now: now.addingTimeInterval(KillSwitchPolicy.proxyLifetime)))
        #expect(policy.blocks(now: now.addingTimeInterval(-1)))
    }

    @Test func proxyDefaultBlocksBeforeTheFirstMonitorReading() {
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        preferences.killSwitchDefaultConnection = .proxy
        for old in [KillSwitchPolicy(), KillSwitchPolicy(armed: true, tunnel: "utun4")] {
            let policy = FilterPolicy(FilterController.policy(preferences, budgetReached: false, killSwitch: old))
            #expect(policy.killSwitch.blocks())
            #expect(policy.killSwitch.connection == .proxy)
        }
    }

    @Test func anotherTunnelCannotCoverProxyIPv6() {
        let zero = Array(repeating: UInt8(0), count: 16)
        #expect(!KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "utun4")], required: "utun2"))
        #expect(KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "utun2")], required: "utun2"))
    }

    @Test func theStateFollowsTheRequiredConnection() {
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        let carriers = KillSwitchCarriers.read(exit: kumoExit(), splitCarrier: "utun2", core: .init(name: "Kumo", tun: true, mode: .rule, device: "utun2"))
        let vpnOnly = KillSwitchState.evaluate(preferences, pro: true, filterActive: true, exit: kumoExit(), carriers: carriers, armed: true, now: now)
        #expect(vpnOnly.status == .blocking && vpnOnly.policy().blocks(now: now))
        preferences.killSwitchDefaultConnection = .proxy
        let proxy = KillSwitchState.evaluate(preferences, pro: true, filterActive: true, exit: kumoExit(), carriers: carriers, armed: true, now: now)
        #expect(proxy.status == .protected && proxy.throughProxy && proxy.vpnName == "Kumo")
        #expect(proxy.policy() == KillSwitchPolicy(armed: true, vpnDown: false, tunnel: "utun2", connection: .proxy, proxyTunnel: "utun2"))
        #expect(proxy.title == "Kill switch on · Kumo is up")
        let waiting = KillSwitchState.evaluate(preferences, pro: true, filterActive: true, exit: ExitPath(interface: "en0"), carriers: KillSwitchCarriers(), armed: false, now: now)
        #expect(waiting.status == .blocking && waiting.policy().blocks(now: now))
    }

    @Test func aProxyReadingWaitsLessForAModeChange() {
        #expect(!KillSwitchState.readDue(changed: false, hasReading: true, sinceLast: 10))
        #expect(KillSwitchState.readDue(changed: false, hasReading: true, sinceLast: 10, fallback: KillSwitchState.proxyRead))
    }

    @Test func profileRequirementsKeepTheirKindAndOlderSettingsReadAsAVPN() {
        var preferences = SavedPreferences()
        preferences.profile = .work
        #expect(preferences.killSwitchDefaultConnection == .vpn && preferences.killSwitchRequirement(for: .work) == .inherit)
        preferences.setVPNRequirement(.required, for: .work)
        #expect(preferences.killSwitchRequirement(for: .work) == .vpn && KillSwitchState.connection(preferences) == .vpn)
        for requirement in KillSwitchRequirement.allCases {
            preferences.setKillSwitchRequirement(requirement, for: .work)
            #expect(preferences.killSwitchRequirement(for: .work) == requirement)
        }
        preferences.setKillSwitchRequirement(.proxy, for: .work)
        #expect(preferences.vpnRequirement(for: .work) == .required && KillSwitchState.connection(preferences) == .proxy)
        preferences.setKillSwitchInUse(false)
        #expect(preferences.killSwitchRequirement(for: .work) == .off)
        preferences.setKillSwitchInUse(true)
        #expect(preferences.killSwitchRequirement(for: .work) == .proxy)
        preferences.setKillSwitchRequirement(.inherit, for: .work)
        preferences.killSwitch = true
        preferences.killSwitchDefaultConnection = .either
        #expect(preferences.killSwitchConnection == "either" && KillSwitchState.connection(preferences) == .either)
        preferences.killSwitchDefaultConnection = .vpn
        #expect(preferences.killSwitchConnection == nil)
    }

    @Test func theRequiredConnectionTravelsInSettingsAndProfileFiles() throws {
        let entry = try #require(SettingsFile.entry("killSwitch.connection"))
        var preferences = SavedPreferences()
        #expect(entry.read?(preferences) == .string("vpn"))
        entry.write?(&preferences, .string("either"))
        #expect(preferences.killSwitchDefaultConnection == .either)
        entry.write?(&preferences, .string("vpn"))
        #expect(preferences.killSwitchConnection == nil)

        preferences.setKillSwitchRequirement(.either, for: .work)
        preferences.rules[NetworkProfile.work.rawValue] = ["com.example.app": true]
        let file = try SharedProfile(profile: .work, in: preferences)
        let parsed = try SharedProfile.parse(try file.data())
        #expect(parsed.vpn == .required && parsed.connection == .either)
        var other = SavedPreferences()
        let added = try parsed.add(named: parsed.suggestedName(in: other), to: &other)
        #expect(other.killSwitchRequirement(for: added) == .either)
        let decoded = try JSONDecoder().decode(SavedPreferences.self, from: try JSONEncoder().encode(preferences))
        #expect(decoded.killSwitchRequirement(for: .work) == .either)
    }

    @Test func kumoAndMihomoAnswersAreReadAndTrimmed() throws {
        let status = """
        {"ok": true, "data": {"state": "running", "mode": "rule", "tun": true, "controller": "127.0.0.1:9101",
         "profile": {"remoteURL": "https://example.invalid/sub?token=secret"}}, "error": null}
        """
        let kumo = try #require(ProxyCoreStatus.kumo(status))
        #expect(kumo == .init(running: true, tun: true, mode: .rule, controller: "127.0.0.1:9101"))
        #expect(ProxyCoreStatus.kumo(status.replacingOccurrences(of: "127.0.0.1:9101", with: "192.168.1.5:9090"))?.controller == nil)
        #expect(ProxyCoreStatus.kumo(#"{"ok": false, "data": null, "error": "not running"}"#) == nil)
        let configs = Data(#"{"mode": "Direct", "tun": {"enable": true, "device": "utun2"}}"#.utf8)
        let mihomo = try #require(ProxyCoreStatus.mihomo(configs))
        #expect(mihomo == .init(mode: .direct, tun: true, device: "utun2"))
        let core = ProxyCoreStatus.core(owner: TunnelOwner(process: "mihomo", app: "Kumo", proxy: true), kumo: kumo, mihomo: mihomo)
        #expect(core == .init(name: "Kumo", tun: true, mode: .direct, device: "utun2"))
        let stopped = ProxyCoreStatus.core(owner: TunnelOwner(process: "mihomo", app: "Kumo", proxy: true), kumo: .init(running: false, tun: true, mode: .rule), mihomo: nil)
        #expect(stopped == .init(name: "Kumo"))
    }
}
