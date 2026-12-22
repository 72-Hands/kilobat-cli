import Foundation
import Testing
@testable import KilobatCore

@MainActor struct TravelProfileTests {
    @Test func sharingCreatesAnInactiveIndependentCopy() throws {
        var local = SavedPreferences()
        let trip = try local.addProfile(named: "Conference")
        local.profile = trip
        local.setNewAppsMode(.ask, for: trip)
        local.setVPNRequirement(.required, for: trip)
        local.setAllowsApple(true, for: trip)
        local.rules[trip.rawValue] = ["owner:example.Editor": false, "agent:claude": false, "domain:claude.ai": false]
        local.connectionRules = [ConnectionRule(app: "example.Browser", host: "other.test", allowed: false, profile: trip.rawValue)]
        local.networkProfiles = ["private-network": trip.rawValue]
        local.fallbackProfile = trip.rawValue
        local.blockedHosts = ["private.example"]
        let bytes = try SharedProfile(profile: trip, in: local).data()
        let json = String(decoding: bytes, as: UTF8.self)
        #expect(!json.contains("private-") && !json.contains("private.example") && !json.contains(trip.rawValue))
        let document = try SharedProfile.parse(bytes)
        let before = local
        let imported = try document.add(named: document.suggestedName(in: local), to: &local)
        #expect(imported != trip && local.profile == trip && local.title(of: imported.rawValue) == "Conference 2")
        #expect(local.networkProfiles == before.networkProfiles && local.fallbackProfile == before.fallbackProfile)
        #expect(local.rules[imported.rawValue] == local.rules[trip.rawValue])
        #expect(local.vpnRequirement(for: imported) == .required && local.newAppsMode(for: imported) == .ask)
        #expect(local.connectionRules?.last?.profile == imported.rawValue && local.connectionRules?.first?.id != local.connectionRules?.last?.id)
    }

    @Test func aSingleSampleProcessRemainsAvailableAfterRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TrafficStore(directory: directory, startMonitoring: false)
        let now = Date()
        store.consume(TrafficSnapshot(timestamp: now, processes: [ProcessTraffic(pid: 1_234_567, process: "short-tool", received: 0, sent: 0)]))
        store.consume(TrafficSnapshot(timestamp: now.addingTimeInterval(1), processes: []))
        store.shutdown()
        let reopened = TrafficStore(directory: directory, startMonitoring: false)
        #expect(reopened.ruleSightings["process:short-tool"]?.lastSeen != nil)
    }

    @Test func rejectsMalformedAndOversizedProfileFiles() {
        #expect(throws: (any Error).self) { try SharedProfile.parse(Data("{}".utf8)) }
        #expect(throws: (any Error).self) { try SharedProfile.parse(Data(repeating: 0, count: RuleBackup.maxBytes + 1)) }
    }

    @Test func profileModesInheritExistingPreferencesUntilChanged() {
        var p = SavedPreferences()
        p.askNewApps = true
        #expect(p.newAppsMode(for: .work) == .ask && p.newAppsMode(for: .travel) == .ask)
        p.setNewAppsMode(.block, for: .work)
        p.setAllowsApple(true, for: .work)
        #expect(p.newAppsMode(for: .work) == .block && p.newAppsMode(for: .travel) == .ask)
        #expect(p.allowsApple(in: .work) && !p.allowsApple(in: .travel))
    }

    @Test func newHelpersAndVersionChangesFollowTheRule() {
        var p = SavedPreferences()
        p.profile = .work
        p.defaultAllow = true
        p.rules["Work"] = ["owner:com.example.T3": false, "agent:claude": false]
        let filter = FilterPolicy(FilterController.policy(p, budgetReached: false))
        var node = FilterPolicy.Flow(app: "node", process: "node", host: nil)
        #expect(filter.decide(node).verdict == .allow)
        node.ownerRule = "owner:com.example.T3"
        #expect(filter.decide(node).verdict == .block)
        var updated = FilterPolicy.Flow(app: "com.anthropic.claude-code", process: "2.1.328", host: nil)
        updated.agentRule = "agent:claude"
        #expect(filter.decide(updated).verdict == .block)
    }

    /// Work on a phone hotspot, with the rules "Decide for me" saved for a build tool that runs ssh over a cable.
    private func workPolicy(_ change: (inout SavedPreferences) -> Void = { _ in }, budgetReached: Bool = false,
                            killSwitch: KillSwitchPolicy = KillSwitchPolicy()) -> FilterPolicy {
        var p = SavedPreferences()
        p.profile = .work
        p.defaultAllow = true
        p.rules["Work"] = ["com.example.Builder": false]
        p.saveAppRule("owner:com.example.Builder", allowed: false, profile: "Work", automatic: true)
        change(&p)
        return FilterPolicy(FilterController.policy(p, budgetReached: budgetReached, killSwitch: killSwitch))
    }

    private func ssh(to address: String?, host: String? = nil, port: String = "22", owner: String? = "owner:com.example.Builder") -> FilterPolicy.Flow {
        var flow = FilterPolicy.Flow(app: "com.apple.ssh", process: "ssh", host: host, address: address, port: port, transport: "tcp")
        flow.ownerRule = owner
        return flow
    }

    @Test(arguments: ["fe80::1c2b:3d4e%en6", "fe80::1", "febf::1", "169.254.192.157", "169.254.1.2%en6", "::ffff:169.254.1.2"])
    func anInheritedBlockLeavesACabledDeviceReachable(address: String) {
        let flow = ssh(to: address, host: "build-mac.local")
        let work = workPolicy()
        #expect(work.decide(flow, appleSigned: { true }).verdict == .allow)
        #expect(work.closes(flow, appleSigned: { true }) == nil)
        #expect(work.trace(flow, appleSigned: { true }).decision.verdict == .allow)
        #expect(workPolicy { $0.profile = .unrestricted }.decide(flow, appleSigned: { true }).verdict == .allow)
    }

    @Test(arguments: ["140.82.121.4", "2606:4700::1111", "172.20.10.1", "192.168.1.20", "10.0.0.5", "100.64.1.1", "fd12::1", "fec0::1",
                      "127.0.0.1", "::1", "224.0.0.251", "ff02::fb", "169.253.1.1", "169.254.1", "169.254.300.1", "169.254.1.1.1", "169.254.+1.1", nil] as [String?])
    func anInheritedBlockStillHoldsBeyondTheLink(address: String?) {
        let flow = ssh(to: address, host: "build-mac.local")
        let blocked = FilterPolicy.Reason.inheritedRule("owner:com.example.Builder", false)
        let work = workPolicy()
        #expect(work.decide(flow, appleSigned: { true }).reason == blocked)
        #expect(work.closes(flow, appleSigned: { true }) == blocked)
        #expect(workPolicy { $0.profile = .unrestricted }.decide(flow, appleSigned: { true }).verdict == .allow)
    }

    @Test func automaticGroupSavePreservesTimedOwnerDeny() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TrafficStore(directory: folder, startMonitoring: false)
        store.preferences.profile = .work
        store.preferences.defaultAllow = true
        store.preferences.setNewAppsMode(.allow, for: .work)
        let key = "owner:com.example.Builder"
        let cable = ssh(to: "fe80::1%en6")
        let now = Date()
        store.preferences.temporaryRules = ["Work|" + key: TemporaryRule(allowed: false, expires: now.addingTimeInterval(60))]
        let group = ApprovalGroup(id: key, title: "Builder", summary: nil, breaks: nil, verdict: nil, feature: nil,
                                  apple: false, bundlePath: nil, ownerBundleID: "com.example.Builder", members: [])
        FilterController().decide(group, allowed: false, duration: .forever, store: store, automatic: true)
        let work = FilterPolicy(FilterController.policy(store.preferences, budgetReached: false))
        #expect(work.decide(cable, now: now, appleSigned: { true }).verdict == .block)
        #expect(work.closes(cable, now: now, appleSigned: { true }) != nil)
        let later = now.addingTimeInterval(61)
        #expect(work.decide(cable, now: later, appleSigned: { false }).reason == .inheritedRule(key, false))
        #expect(work.decide(cable, now: later, appleSigned: { true }).verdict == .allow)
    }

    @Test func manualAndLegacyBlocksStayInForce() throws {
        let key = "owner:com.example.Builder"
        let cable = ssh(to: "169.254.1.2")
        let blocked = FilterPolicy.Reason.inheritedRule(key, false)
        func policy(_ p: SavedPreferences) -> FilterPolicy {
            FilterPolicy(FilterController.policy(p, budgetReached: false))
        }
        var p = SavedPreferences()
        p.profile = .work
        p.defaultAllow = true
        p.rules["Work"] = [key: false]
        #expect(policy(p).decide(cable, appleSigned: { true }).reason == blocked)
        p.saveAppRule(key, allowed: false, profile: "Work", automatic: true)
        #expect(policy(p).decide(cable, appleSigned: { true }).reason == blocked)
        p.rules["Work"]?[key] = nil
        p.saveAppRule(key, allowed: false, profile: "Work", automatic: true)
        p = try JSONDecoder().decode(SavedPreferences.self, from: JSONEncoder().encode(p))
        #expect(policy(p).decide(cable, appleSigned: { true }).verdict == .allow)
        p.saveAppRule(key, allowed: false, profile: "Work")
        #expect(policy(p).closes(cable, appleSigned: { true }) == blocked)
        #expect(policy(p).decide(cable, appleSigned: { true }).reason == blocked)
    }

    @Test func importingMatchingRulesKeepsLocalProvenanceOnly() throws {
        let key = "owner:com.example.Builder"
        var local = SavedPreferences()
        local.saveAppRule(key, allowed: false, profile: "Work", automatic: true)
        var source = local
        source.rules["Work"]?["com.example.New"] = true
        let backup = try RuleBackup.parse(RuleBackup(source).data())
        let merged = RuleImportPlan(backup, into: local, mode: .merge).result
        #expect(merged.rules["Work"]?["com.example.New"] == true)
        #expect(merged.automaticOwnerBlocks?["Work"]?.contains(key) == true)
        let fresh = RuleImportPlan(backup, into: SavedPreferences(), mode: .merge).result
        #expect(fresh.rules["Work"]?[key] == false)
        #expect(fresh.automaticOwnerBlocks == nil)
    }

    @Test func replacingRulesTurnsAnAutomaticBlockIntoThePersonsOwn() throws {
        let key = "owner:com.example.Builder"
        var local = SavedPreferences()
        local.profile = .work
        local.defaultAllow = true
        local.saveAppRule(key, allowed: false, profile: "Work", automatic: true)
        var source = local
        source.saveAppRule(key, allowed: false, profile: "Work")
        let file = try RuleBackup.parse(RuleBackup(source).data())
        let plan = RuleImportPlan(file, into: local, mode: .replace), replaced = plan.result
        #expect(plan.changed == 1 && plan.lines.count == 1)
        #expect(RuleImportPlan(file, into: replaced, mode: .replace).isEmpty)
        #expect(replaced.rules["Work"]?[key] == false && replaced.automaticOwnerBlocks == nil)
        #expect(FilterPolicy(FilterController.policy(replaced, budgetReached: false)).decide(ssh(to: "169.254.1.2"), appleSigned: { true }).reason == .inheritedRule(key, false))
    }

    @Test func unrelatedLocalTrafficKeepsTheOwnerBlock() {
        let work = workPolicy()
        var other = ssh(to: "169.254.1.2")
        other.app = "com.example.Helper"
        var inbound = ssh(to: "fe80::1")
        inbound.direction = "incoming"
        var datagram = ssh(to: "fe80::1")
        datagram.transport = "udp"
        for flow in [other, inbound, datagram, ssh(to: "169.254.1.2", port: "53")] {
            #expect(work.decide(flow, appleSigned: { true }).reason == .inheritedRule("owner:com.example.Builder", false))
        }
    }

    @Test func everyOtherBlockStillCoversACabledDevice() {
        let cable = ssh(to: "fe80::1%en6")
        var app = FilterPolicy.Flow(app: "com.example.Builder", process: "Builder", host: nil, address: "fe80::1%en6", port: "22")
        app.ownerRule = "owner:com.example.Builder"
        #expect(workPolicy().decide(app, appleSigned: { true }).verdict == .block)
        #expect(workPolicy { $0.rules["Work"]?["com.example.Builder"] = nil }.decide(app, appleSigned: { true }).reason == .inheritedRule("owner:com.example.Builder", false))

        #expect(workPolicy { $0.rules["Work"]?["com.apple.ssh"] = false }.decide(cable, appleSigned: { true }).reason == .appRule(false))
        #expect(workPolicy { $0.rules["Work"]?["process:ssh"] = false }.decide(cable, appleSigned: { true }).reason == .appRule(false))
        #expect(workPolicy { $0.defaultAllow = false }.decide(cable, appleSigned: { true }).reason == .newAppDefault(false))
        #expect(workPolicy(budgetReached: true).decide(cable, appleSigned: { true }).reason == .budget)

        var agent = cable
        agent.agentRule = "agent:claude"
        #expect(workPolicy { $0.rules["Work"]?["agent:claude"] = false }.decide(agent, appleSigned: { true }).reason == .inheritedRule("agent:claude", false))

        let rule = ConnectionRule(app: "com.apple.ssh", host: "build-mac.local", allowed: false, profile: "Work")
        let named = ssh(to: "fe80::1%en6", host: "build-mac.local")
        #expect(workPolicy { $0.connectionRules = [rule] }.decide(named, appleSigned: { true }).reason == .connectionRule(rule))
        #expect(workPolicy { $0.blockedHosts = ["build-mac.local"] }.decide(named, appleSigned: { true }).reason == .blocklist("build-mac.local"))

        var restricted = workPolicy()
        restricted.restrictedKeys = ["owner:com.example.Builder"]
        #expect(restricted.decide(cable, appleSigned: { true }).reason == .networkRestriction("owner:com.example.Builder"))
        var teams = workPolicy()
        teams.teamsBlockedApps = ["com.apple.ssh"]
        #expect(teams.decide(cable, appleSigned: { true }).verdict == .block)
    }

    @Test func theKillSwitchKeepsItsOwnLocalNetworkChoice() {
        let cable = ssh(to: "fe80::1%en6")
        let strict = KillSwitchPolicy(armed: true, vpnDown: true, allowLAN: false)
        #expect(workPolicy(killSwitch: strict).decide(cable, appleSigned: { true }).reason == .killSwitch)
        let lan = KillSwitchPolicy(armed: true, vpnDown: true, allowLAN: true)
        #expect(workPolicy(killSwitch: lan).decide(cable, appleSigned: { true }).verdict == .allow)
        #expect(workPolicy(killSwitch: lan).decide(ssh(to: "140.82.121.4")).reason == .killSwitch)
    }

    @Test func lostOrUnidentifiedHotspotRevokesAccessEvenInUnrestricted() {
        var config: [String: Any] = ["enabled": true, "profile": "Unrestricted", "unrestricted": true, "activeNetwork": "phone",
                                    "allowedRuleNetworks": ["com.example.Tool": ["phone"]]]
        config["fallbackProfile"] = "Work"
        config["networkPolicies"] = ["Work": ["enabled": true, "profile": "Work", "defaultAllow": false]]
        let cache = FilterPolicyCache()
        let tool = FilterPolicy.Flow(app: "com.example.Tool", process: "tool", host: nil)
        let phone = cache.onNetwork("phone", configuration: config)
        #expect(phone.decide(tool).verdict == .allow && phone.watches(tool))
        #expect(!phone.watches(FilterPolicy.Flow(app: "com.example.Other", process: "other", host: nil)))
        var trigger = OpenFlowSweepTrigger()
        let firstSweep = trigger.due(configuration: config, policy: phone, tunnelUp: { _ in true })
        #expect(firstSweep)
        for next: String? in [nil, "hotel"] {
            let filter = cache.onNetwork(next, configuration: config)
            #expect(filter.profile == "Work" && filter.decide(tool).verdict == .block && filter.closes(tool) == .networkRestriction("com.example.Tool"))
            if next == nil {
                let changed = trigger.due(configuration: config, policy: filter, tunnelUp: { _ in true })
                #expect(changed)
            }
        }
    }

    @Test func fallbackAndRememberedHotspotAlternate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TrafficStore(directory: folder, startMonitoring: false)
        func snapshot(_ ssid: String?) -> DiagnosticSnapshot {
            DiagnosticSnapshot(date: Date(), radio: RadioSample(ssid: ssid, interface: "en0", rssi: -50, noise: -90, transmitMbps: 100, channel: 1, band: "2.4 GHz"),
                               gateway: "192.168.1.1", router: nil, internet: PingResult(host: "test", samples: [], lossPercent: 0), dnsMilliseconds: nil, dnsServers: [], networkService: "Wi-Fi")
        }
        store.preferences.fallbackProfile = NetworkProfile.travel.rawValue
        store.preferences.setVPNRequirement(.required, for: .travel)
        store.preferences.setVPNRequirement(.off, for: .work)
        let phone = snapshot("My phone")
        store.switchNetwork(phone)
        store.rememberProfile(.work, for: phone.networkKey)
        #expect(store.preferences.profile == .work)
        for unknown in [snapshot(nil), snapshot("Conference")] {
            store.switchNetwork(unknown)
            #expect(store.preferences.profile == .travel)
            let policy = FilterPolicy(FilterController.policy(store.preferences, budgetReached: false))
            #expect(policy.requiresVPN && policy.killSwitch.blocks())
        }
        store.switchNetwork(phone)
        #expect(store.preferences.profile == .work)
        #expect(!FilterPolicy(FilterController.policy(store.preferences, budgetReached: false)).killSwitch.blocks())
    }

    @Test func aLiveRouteMustNameOnePhysicalNetwork() {
        let service = "State:/Network/Service/one/IPv4"
        var state: [String: [String: Any]] = [
            "State:/Network/Global/IPv4": ["PrimaryInterface": "utun3"], service: ["InterfaceName": "en0", "Router": "192.168.1.1"],
            "Setup:/Network/Service/one/Interface": ["Hardware": "AirPort"], "State:/Network/Interface/en0/AirPort": ["SSID_STR": "Phone"]]
        let expected = ProfileNetworkPath.key(ssid: "Phone", gateway: "192.168.1.1", interface: "en0")
        #expect(ProfileNetworkPath.identify(state) == expected)
        state["State:/Network/Service/two/IPv4"] = ["InterfaceName": "en7", "Router": "192.168.1.1"]
        #expect(ProfileNetworkPath.identify(state) == nil)
        state["State:/Network/Global/IPv4"] = ["PrimaryInterface": "en0"]
        #expect(ProfileNetworkPath.identify(state) == expected)
        state["State:/Network/Interface/en0/AirPort"] = ["ProfileID": "known-local-configuration"]
        state[service]?["ARPResolvedHardwareAddress"] = "01:02:03:04:05:06"
        let redacted = ProfileNetworkPath.route(state)
        #expect(redacted?.resolved(using: [:]) == nil)
        if let signature = redacted?.signature {
            #expect(redacted?.resolved(using: [signature: expected]) == expected)
            state[service]?["ARPResolvedHardwareAddress"] = "0a:0b:0c:0d:0e:0f"
            #expect(ProfileNetworkPath.route(state)?.resolved(using: [signature: expected]) == nil)
        } else { Issue.record("Missing route signature") }
        state["State:/Network/Interface/en0/AirPort"] = nil
        #expect(ProfileNetworkPath.identify(state) == nil)
    }

    /// An iPhone over USB as macOS describes it: the service is stored as "iPhone", and shown as "iPhone USB".
    private static let tetherID = "391C91FF-CB05-43BF-88B3-9BD19C304E13"
    private static func tether(router: String = "2A:D5:B1:73:FB:64") -> [String: [String: Any]] {
        ["State:/Network/Global/IPv4": ["PrimaryInterface": "en5"],
         "State:/Network/Service/" + tetherID + "/IPv4": ["InterfaceName": "en5", "Router": "172.20.10.1", "ARPResolvedHardwareAddress": router],
         "Setup:/Network/Service/" + tetherID: ["UserDefinedName": "iPhone"],
         "Setup:/Network/Service/" + tetherID + "/Interface": ["Hardware": "Ethernet", "UserDefinedName": "iPhone USB"]]
    }
    private static func tetherCheck(mac: String = "2a:d5:b1:73:fb:64", gateway: String = "172.20.10.1") -> DiagnosticSnapshot {
        DiagnosticSnapshot(date: Date(), radio: RadioSample(ssid: nil, interface: "en0", rssi: nil, noise: nil, transmitMbps: nil, channel: nil, band: nil),
                           gateway: gateway, router: nil, internet: PingResult(host: "test", samples: [], lossPercent: 0), dnsMilliseconds: nil, dnsServers: [],
                           networkService: "iPhone USB", wiredInterface: "en5", physicalGateway: gateway, gatewayMAC: mac)
    }

    @Test func aWiredLinkIsKnownByWhatTheAppConfirmedNotByItsServiceName() throws {
        let saved = Self.tetherCheck().networkKey
        #expect(saved == ProfileNetworkPath.key(ssid: nil, gateway: "172.20.10.1", interface: "iPhone USB", wired: "en5", mac: "2a:d5:b1:73:fb:64"))
        let route = try #require(ProfileNetworkPath.route(Self.tether()))
        let signature = try #require(route.signature)
        // The stored name gives another key, which is how the filter came to apply the fallback under a shown profile.
        #expect(route.key != saved && route.resolved(using: [:]) != saved)
        #expect(route.resolved(using: [signature: saved]) == saved)
        // Another phone, port or router address is another link.
        #expect(ProfileNetworkPath.route(Self.tether(router: "2a:d5:b1:73:fb:65"))?.resolved(using: [signature: saved]) != saved)
        var moved = Self.tether()
        moved["State:/Network/Service/" + Self.tetherID + "/IPv4"]?["Router"] = "172.20.10.9"
        #expect(ProfileNetworkPath.route(moved)?.resolved(using: [signature: saved]) != saved)
    }

    @Test func aWiredKeyReadsTheRouterAddressAsArpPrintsIt() throws {
        var state = Self.tether(router: "00:1A:2B:03:04:05")
        state["Setup:/Network/Service/" + Self.tetherID] = ["UserDefinedName": "USB 10/100/1000 LAN"]
        let app = ProfileNetworkPath.key(ssid: nil, gateway: "172.20.10.1", interface: "USB 10/100/1000 LAN", wired: "en5", mac: "0:1a:2b:3:4:5")
        #expect(ProfileNetworkPath.identify(state) == app)
        #expect(ProfileNetworkPath.normalized("0:1a:2B:3:4:5") == "00:1a:2b:03:04:05" && ProfileNetworkPath.normalized("0:1a:2b") == nil)
        state["State:/Network/Service/" + Self.tetherID + "/IPv4"]?["ARPResolvedHardwareAddress"] = nil
        #expect(ProfileNetworkPath.route(state) == nil)
    }

    @Test func theShownProfileAppliesOnAnIPhoneUSBTether() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TrafficStore(directory: folder, startMonitoring: false)
        let china = try store.preferences.addProfile(named: "China")
        store.preferences.setNewAppsMode(.allow, for: china)
        store.preferences.rules[china.rawValue] = ["domain:claude.ai": false]
        store.preferences.fallbackProfile = china.rawValue
        var live = Self.tether()
        store.liveRoute = { ProfileNetworkPath.route(live) }
        let check = Self.tetherCheck()
        store.switchNetwork(check)
        #expect(store.preferences.profile == china)
        store.preferences.profile = .unrestricted
        let route = try #require(ProfileNetworkPath.route(live)), signature = try #require(route.signature)
        #expect(store.networkSessions[check.networkKey]?.routeSignature == signature)

        let controller = FilterController()
        controller.observe(store)
        let configuration = controller.policy(store.preferences, budgetReached: false)
        let confirmed = try #require(configuration["confirmedRoutes"] as? [String: String])
        #expect(confirmed == [signature: check.networkKey] && configuration["activeNetwork"] as? String == check.networkKey)
        let cache = FilterPolicyCache()
        let claude = FilterPolicy.Flow(app: "com.example.Browser", process: "browser", host: "claude.ai")
        let tethered = cache.onNetwork(route.resolved(using: confirmed), configuration: configuration)
        #expect(tethered.profile == "Unrestricted" && tethered.decide(claude).verdict == .allow)
        // Before 1.55 the filter read the service's stored name, found another network and applied the fallback.
        let misread = cache.onNetwork(route.key, configuration: configuration)
        #expect(misread.profile == china.rawValue && misread.decide(claude).verdict == .block)
        // Hotel Wi-Fi, or no route at all: the fallback, whatever the menu last showed.
        for elsewhere: String? in [nil, "hotel"] {
            #expect(cache.onNetwork(elsewhere, configuration: configuration).profile == china.rawValue)
        }
        // A check that describes another link than the live one confirms nothing.
        live = Self.tether(router: "2a:d5:b1:73:fb:65")
        let other = Self.tetherCheck(mac: "aa:bb:cc:dd:ee:ff")
        store.switchNetwork(other)
        #expect(store.networkSessions[other.networkKey]?.routeSignature == nil)
    }

    @Test func aRenamedServiceHandsItsSignatureToTheNewKey() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TrafficStore(directory: folder, startMonitoring: false)
        store.preferences.fallbackProfile = NetworkProfile.work.rawValue
        store.liveRoute = { ProfileNetworkPath.route(Self.tether()) }
        let first = Self.tetherCheck()
        store.switchNetwork(first)
        var renamed = first
        renamed = DiagnosticSnapshot(date: Date(), radio: first.radio, gateway: first.gateway, router: nil, internet: first.internet, dnsMilliseconds: nil, dnsServers: [],
                                     networkService: "Sam’s iPhone", wiredInterface: "en5", physicalGateway: first.physicalGateway, gatewayMAC: first.gatewayMAC)
        store.switchNetwork(renamed)
        #expect(renamed.networkKey != first.networkKey)
        #expect(store.networkSessions[first.networkKey]?.routeSignature == nil && store.networkSessions[renamed.networkKey]?.routeSignature != nil)
    }

    @Test func fullBackupAndSharedFileHaveDifferentScopes() throws {
        var p = SavedPreferences()
        p.setNewAppsMode(.block, for: .work)
        p.setVPNRequirement(.off, for: .work)
        p.fallbackProfile = NetworkProfile.work.rawValue
        p.allowedRuleNetworks = ["agent:claude": ["known-hotspot"], "owner:com.example.Editor": []]
        let exported = SettingsBackup(preferences: p, defaults: [:], areas: [.networks, .rules])
        let file = try SettingsBackup.parse(exported.data())
        #expect(file.allowedRuleNetworks == p.allowedRuleNetworks)
        let applied = RuleImportPlan(try #require(file.rules), into: SavedPreferences(), mode: .merge).result
        #expect(applied.newAppsMode(for: .work) == .block && applied.vpnRequirement(for: .work) == .off)
        #expect(applied.fallbackProfile == p.fallbackProfile)
        let shared = try SharedProfile(profile: .work, in: p)
        let encoded = String(decoding: try shared.data(), as: UTF8.self)
        #expect(!encoded.contains("known-hotspot") && !encoded.contains("fallbackProfile"))
    }

    @Test func descendantsGetAnOwnerThroughAnExternalExecutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Editor.app/Contents")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.Editor", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: bundle.appendingPathComponent("Info.plist"))
        let lookup = AgentLineage.Lookup(entry: { pid in .init(ppid: pid == 27 ? 14 : 1, name: "tool", start: 1) },
                                        path: { pid in pid == 14 ? bundle.appendingPathComponent("MacOS/Editor").path : "/usr/local/bin/node" }, arguments: { _ in nil })
        #expect(ProfileRuleIdentity.owningBundle(pid: 27, lookup: lookup) == "com.example.Editor")
        #expect(ProfileRuleIdentity.owningBundle(pid: 33, lookup: lookup) == nil)
        #expect(AppTraffic(id: "process:2.1.999", name: "2.1.999", executablePath: "/user/claude/versions/2.1.999").stableRuleKey == "agent:claude")
    }
}
