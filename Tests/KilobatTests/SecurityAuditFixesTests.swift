import Foundation
import Darwin
import Testing
@testable import KilobatCore

struct SecurityAuditFixesTests {
    // MARK: - P0: TeamsMachineOwnership ACL check on Darwin

    @Test func standardMacOSFilesHaveNoExtendedACL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-acl-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("marker.json")
        try Data("{}".utf8).write(to: file)

        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { if fd >= 0 { close(fd) } }
        #expect(TeamsMachineOwnership.hasNoExtendedACL(fd))

        let lib = open("/Library", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        #expect(lib >= 0)
        defer { if lib >= 0 { close(lib) } }
        #expect(TeamsMachineOwnership.hasNoExtendedACL(lib))
    }

    // MARK: - P0: Approval spoofing & ad-hoc bypass

    @Test func adHocBinaryNamedLikeMacOSCoreCannotBypassApprovalOrAutoAllow() throws {
        let spoofed = PendingApproval(
            app: "airportd",
            process: "airportd",
            path: "/tmp/airportd",
            signer: nil,
            signatureValid: true,
            pid: 4242,
            uid: 501,
            destinations: [.init(host: "attacker.example", address: "198.51.100.1", port: "443")],
            team: nil
        )
        let group = try #require(ApprovalGrouping.groups([spoofed]).first)
        #expect(group.feature == nil, "ad-hoc binary must never be grouped into macos-core")
        #expect(!group.apple)
        #expect(group.section == .unknown)
        #expect(ApprovalDecider.rules(group, requested: nil) == nil, "ad-hoc spoof must never auto-allow via rules")
        #expect(!ApprovalDecider.mayAutoAllow(group), "ad-hoc spoof must never be auto-allowed by a model")
    }

    @Test func adHocBinaryNamedLikeKnownThirdPartyAppCannotAutoAllow() throws {
        let spoofed = PendingApproval(
            app: "com.tinyspeck.slackmacgap",
            process: "Slack",
            path: "/tmp/Slack",
            signer: nil,
            signatureValid: true,
            pid: 4243,
            uid: 501,
            destinations: [.init(host: "attacker.example", address: nil, port: "443")],
            team: nil
        )
        let group = try #require(ApprovalGrouping.groups([spoofed]).first)
        #expect(group.verdict == nil)
        #expect(!ApprovalDecider.mayAutoAllow(group))
    }

    // MARK: - P1: KillSwitchPolicy IPv6 route coverage

    @Test func ipv6CoveredHandlesSplitDefaultsGlobalUnicastAndLeaks() {
        let zero = [UInt8](repeating: 0, count: 16)
        let upper: [UInt8] = [0x80] + [UInt8](repeating: 0, count: 15)
        let global: [UInt8] = [0x20] + [UInt8](repeating: 0, count: 15)

        #expect(KillSwitchPolicy.ipv6Covered(routes: []))
        #expect(!KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "en0")]))
        #expect(KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "utun4")]))
        // Split-default ::/1 + 8000::/1 on tunnel overrides physical ::/0.
        #expect(KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "en0"), (zero, 1, "utun4"), (upper, 1, "utun4")]))
        // Global unicast 2000::/3 on tunnel overrides physical ::/0.
        #expect(KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "en0"), (global, 3, "utun4")]))
        // Unscoped physical 8000::/1 or 2000::/3 leaks outside the tunnel.
        #expect(!KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "utun4"), (upper, 1, "en0")]))
        #expect(!KillSwitchPolicy.ipv6Covered(routes: [(zero, 0, "utun4"), (global, 3, "en0")]))
        // Non-default ::/96 on lo0 does not trip kill switch.
        #expect(KillSwitchPolicy.ipv6Covered(routes: [(zero, 96, "lo0")]))
    }

    // MARK: - P1: Domain network guards & requiresVPN resolution

    @Test func domainGuardForcesHostnameInspection() {
        var policy = FilterPolicy()
        policy.unrestricted = true
        policy.guardedKeys = ["domain:internal.example"]
        #expect(policy.inspectsHostnames)
    }

    @Test func resolveRequiredVPNTracksLiveTunnelState() {
        var preferences = SavedPreferences()
        preferences.profile = .travel
        preferences.setVPNRequirement(.required, for: .travel)
        var policy = FilterPolicy(FilterController.policy(preferences, budgetReached: false))
        #expect(policy.requiresVPN && policy.killSwitch.blocks())

        let liveUp = KillSwitchPolicy(armed: true, vpnDown: false, tunnel: "utun4")
        policy.resolveRequiredVPN(live: liveUp)
        #expect(!policy.killSwitch.blocks())

        // Without global kill switch armed, falls back to kernel route probe.
        policy.resolveRequiredVPN(live: KillSwitchPolicy(), carrier: { "utun4" }, ipv6Covered: { true })
        #expect(!policy.killSwitch.blocks())
        policy.resolveRequiredVPN(live: KillSwitchPolicy(), carrier: { "en0" }, ipv6Covered: { true })
        #expect(policy.killSwitch.blocks())
    }

    // MARK: - P1 & P2: SettingsAPI DNS guardrails, inverted killSwitch polarity, and out-of-range intChoice

    @Test func settingsAPIGuardsDNSAndInvertedKillSwitchAndHugeInts() {
        var preferences = SavedPreferences()
        preferences.killSwitchLAN = false
        let dnsOutcome = SettingsAPI.change(["dns.extra": ["198.51.100.53"], "dns.fastest": true], preferences: preferences, defaults: [:])
        #expect(dnsOutcome.changed.isEmpty)
        #expect(Set(dnsOutcome.needsYou.map(\.path)) == ["dns.extra", "dns.fastest"])

        let weakenLAN = SettingsAPI.change(["killSwitch.allowLocalNetwork": true], preferences: preferences, defaults: [:])
        #expect(weakenLAN.changed.isEmpty && weakenLAN.needsYou.map(\.path) == ["killSwitch.allowLocalNetwork"])

        preferences.killSwitchLAN = nil // default true
        let tightenLAN = SettingsAPI.change(["killSwitch.allowLocalNetwork": false], preferences: preferences, defaults: [:])
        #expect(tightenLAN.changed == ["killSwitch.allowLocalNetwork"] && tightenLAN.needsYou.isEmpty)

        // Out-of-range Double for .intChoice must be rejected cleanly, never trap.
        let huge = SettingsAPI.change(["notifications.weeklyDigest.hour": 1e20], preferences: preferences, defaults: [:])
        #expect(huge.changed.isEmpty && huge.rejected.map(\.path) == ["notifications.weeklyDigest.hour"])
    }

    // MARK: - P2: Timed destination approval rules & AutoDecision profileID

    @Test func destinationRulesRespectExplicitMinutes() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let approval = PendingApproval(app: "com.example.app", process: "app", path: nil, signer: nil, signatureValid: true, pid: 1, uid: 501,
                                       destinations: [.init(host: "api.example.com", address: nil, port: "443")], site: "example.com")
        let rules = FilterController.destinationRules(approval, allowed: false, scope: .domain, duration: .forever, minutes: 15, profile: "work", now: now)
        #expect(rules.count == 1)
        #expect(rules[0].expires == now.addingTimeInterval(900))
    }

    @Test func autoDecisionPreservesProfileID() throws {
        let decision = AutoDecision(group: "g", title: "App", profile: "Essentials", profileID: "travel", allowed: true, reason: "ok", by: "rules", keys: ["com.example.a"])
        let data = try JSONEncoder().encode(decision)
        let decoded = try JSONDecoder().decode(AutoDecision.self, from: data)
        #expect(decoded.profileID == "travel")
    }
}
