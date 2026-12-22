import Foundation
import Testing
@testable import KilobatCore

struct VPNOnlyKillSwitchTests {
    @Test(arguments: ["proxy", "either"])
    func legacySettingsRetainOnlyTheVPNChoice(_ kind: String) throws {
        var preferences = SavedPreferences()
        preferences.profile = .work
        preferences.killSwitch = true
        preferences.rules[NetworkProfile.work.rawValue] = ["com.example.app": true]
        preferences.setVPNRequirement(.required, for: .work)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences)) as! [String: Any]
        json["killSwitchConnection"] = kind
        json["profileOptions"] = [NetworkProfile.work.rawValue: ["vpn": "required", "connection": kind]]
        var decoded = try JSONDecoder().decode(SavedPreferences.self, from: JSONSerialization.data(withJSONObject: json))
        decoded.settleProfiles()
        let expected: ProfileVPNRequirement = kind == "proxy" ? .off : .required
        #expect((decoded.killSwitch == true) == (kind == "either"))
        #expect(decoded.vpnRequirement(for: .work) == expected)
        #expect(!String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("killSwitchConnection"))

        var shared = try JSONSerialization.jsonObject(with: SharedProfile(profile: .work, in: preferences).data()) as! [String: Any]
        shared["connection"] = kind
        let parsed = try SharedProfile.parse(JSONSerialization.data(withJSONObject: shared))
        var other = SavedPreferences()
        let added = try parsed.add(named: parsed.suggestedName(in: other), to: &other)
        #expect(other.vpnRequirement(for: added) == expected)

        let backup = try SettingsBackup.parse(Data("""
        {"format":"kilobat-settings","version":1,"settings":{"killSwitch":{"enabled":true,"connection":"\(kind)"}}}
        """.utf8))
        #expect(backup.value(at: "killSwitch.enabled") == .bool(kind == "either"))
        #expect(backup.value(at: "killSwitch.connection") == nil)
        #expect(SettingsFile.entry("killSwitch.connection") == nil)
    }

    @Test(arguments: ["proxy", "either"])
    func oldEvidenceCannotUnlockTheFilter(_ kind: String) {
        let old: [String: Any] = ["armed": true, "vpnDown": false, "connection": kind, "tunnel": "utun2",
                                  "proxyTunnel": "utun2", "proxyVerifiedAt": Date().timeIntervalSince1970]
        let saved = FilterController.savedState(["inheritedKillSwitch": old]).killSwitch
        #expect(saved.migratingArmedPolicy == (kind == "either"))
        #expect(saved.blocks())
        #expect(saved.configuration["proxyVerifiedAt"] == nil)
        let restored = KillSwitchPolicy(saved.configuration)
        #expect(restored.blocks() && !restored.migratingArmedPolicy)
        var preferences = SavedPreferences()
        preferences.profile = .work
        preferences.setVPNRequirement(.required, for: .work)
        var policy = FilterPolicy(FilterController.policy(preferences, budgetReached: false, killSwitch: restored))
        policy.resolveRequiredVPN(carrier: { "utun2" }, ipv6Covered: { true })
        #expect(policy.killSwitch.blocks())
        policy.resolveRequiredVPN(carrier: { "utun4" }, ipv6Covered: { true })
        #expect(!policy.killSwitch.blocks())
        preferences.setVPNRequirement(.off, for: .work)
        let disabled = FilterPolicy(FilterController.policy(preferences, budgetReached: false, killSwitch: restored))
        #expect(!disabled.killSwitch.armed)
    }

    @Test func mixedProfilesStayMigratedAfterSavingAndRestarting() throws {
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        preferences.killSwitchAllowedUntil = Date.distantFuture
        preferences.profileOptions = [
            NetworkProfile.work.rawValue: ProfileOptions(vpn: .required, connection: "proxy"),
            NetworkProfile.travel.rawValue: ProfileOptions(vpn: .required, connection: "either")
        ]
        let old = try JSONEncoder().encode(preferences)
        preferences.settleProfiles()
        let data = try preferences.dataForDisk(over: old)
        var restarted = try JSONDecoder().decode(SavedPreferences.self, from: data)
        restarted.settleProfiles()
        #expect(restarted.killSwitch == true)
        #expect(restarted.killSwitchAllowedUntil == Date.distantFuture)
        #expect(!restarted.killSwitchEnabled(in: .work))
        #expect(restarted.vpnRequirement(for: .travel) == .required)
        #expect(restarted.profileOptions?.values.allSatisfy { $0.connection == nil } == true)
        restarted.profile = .work
        let armed = KillSwitchPolicy(armed: true, vpnDown: true)
        let policy = FilterPolicy(FilterController.policy(restarted, budgetReached: false, killSwitch: armed))
        #expect(!policy.killSwitch.armed && !policy.requiresVPN)
    }

    @Test func routeLookupsDoNotTriggerAnotherReading() {
        #expect(!KillSwitchState.routeChanged(type: UInt8(RTM_GET)))
        for type in [RTM_ADD, RTM_DELETE, RTM_CHANGE, RTM_IFINFO] {
            #expect(KillSwitchState.routeChanged(type: UInt8(type)))
        }
    }

    @Test func oneHourOfStableReadingsThenDropAndRecovery() {
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        preferences.connectionRules = [ConnectionRule(app: "com.example.app", host: "example.com", allowed: true,
                                                     profile: preferences.profile.rawValue)]
        let vpn = ExitPath(interface: "utun2", tunnel: true)
        var proxy = vpn
        proxy.owner = TunnelOwner(process: "mihomo", app: "Kumo", proxy: true)
        #expect(!proxy.killSwitchCarrier)
        var previous: NSDictionary?
        var changes = 0
        for second in 0..<3602 {
            let state = KillSwitchState.evaluate(preferences, pro: true, filterActive: true,
                                                 exit: second == 3600 ? proxy : vpn, armed: true,
                                                 now: Date(timeIntervalSince1970: Double(second)))
            let policy = state.policy()
            let configuration = FilterController.policy(preferences, budgetReached: false, killSwitch: policy,
                                                        boot: "test", uptime: Double(second)) as NSDictionary
            if previous != configuration { changes += 1 }
            previous = configuration
            if second == 3599 { #expect(changes == 1) }
            if second == 3600 { #expect(policy.blocks()) }
            if second == 3601 { #expect(!policy.blocks()) }
        }
        #expect(changes == 3)
    }
}
