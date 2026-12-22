import Foundation

public enum ProfileVPNRequirement: String, Codable, CaseIterable, Sendable {
    case inherit, required, off
}

public struct ProfileOptions: Equatable, Codable, Sendable {
    var mode: NewAppPolicy.Mode?
    var vpn: ProfileVPNRequirement?
    /// Legacy 1.64 choice. Cleared on load, including imported rules.
    var connection: String?
    var apple: Bool?
    /// What the person wants from this profile, in their own words ("save mobile data; only Codex and Slack matter"),
    /// for an agent or a model deciding about new apps on their behalf.
    var goal: String?
    /// Kilobat answers new apps itself from the goal, with the model chosen in Settings.
    var auto: Bool?
}

extension SavedPreferences {
    public var usesProfileVPN: Bool { profileOptions?.values.contains(where: { $0.vpn == .required }) == true }

    public func behaviourSummary(for profile: NetworkProfile) -> String {
        profile.keepsRules ? newAppsMode(for: profile).title : NewAppPolicy.Mode.allow.title
    }

    public func newAppsMode(for profile: NetworkProfile) -> NewAppPolicy.Mode {
        profileOptions?[profile.rawValue]?.mode ?? NewAppPolicy.legacyMode(self)
    }

    public func asksAboutNewApps(in profile: NetworkProfile) -> Bool {
        profile.keepsRules && newAppsMode(for: profile) == .ask
    }

    public mutating func setNewAppsMode(_ mode: NewAppPolicy.Mode, for profile: NetworkProfile) {
        updateOptions(for: profile) { $0.mode = mode }
    }

    public func allowsApple(in profile: NetworkProfile) -> Bool {
        profileOptions?[profile.rawValue]?.apple ?? (allowApple == true)
    }

    public mutating func setAllowsApple(_ allow: Bool, for profile: NetworkProfile) {
        updateOptions(for: profile) { $0.apple = allow }
    }

    public func vpnRequirement(for profile: NetworkProfile) -> ProfileVPNRequirement {
        profileOptions?[profile.rawValue]?.vpn ?? .inherit
    }

    public mutating func setVPNRequirement(_ vpn: ProfileVPNRequirement, for profile: NetworkProfile) {
        updateOptions(for: profile) { $0.vpn = vpn == .inherit ? nil : vpn }
    }

    /// Whether the kill switch is on in `profile`: its own choice, or the default.
    public func killSwitchEnabled(in profile: NetworkProfile) -> Bool {
        switch vpnRequirement(for: profile) {
        case .inherit: killSwitch == true
        case .off: false
        case .required: true
        }
    }

    public func goal(for profile: NetworkProfile) -> String? { profileOptions?[profile.rawValue]?.goal }

    public mutating func setGoal(_ goal: String?, for profile: NetworkProfile) {
        let text = goal?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_000)
        updateOptions(for: profile) { $0.goal = text.flatMap { $0.isEmpty ? nil : String($0) } }
    }

    public func decidesForYou(in profile: NetworkProfile) -> Bool { profileOptions?[profile.rawValue]?.auto == true }

    public mutating func setDecidesForYou(_ on: Bool, in profile: NetworkProfile) {
        updateOptions(for: profile) { $0.auto = on ? true : nil }
    }

    /// Turns the kill switch on or off as the profile in use has it: that profile's own choice when it has one, the
    /// default for every other profile otherwise. The app's banner, `kilobat settings kill-switch` and MCP all write
    /// here, so what they read back (`KillSwitchState.enabled`) is what they just set.
    public mutating func setKillSwitchInUse(_ on: Bool) {
        if vpnRequirement(for: profile) != .inherit { setVPNRequirement(on ? .required : .off, for: profile) } else { killSwitch = on ? true : nil }
        if !on { killSwitchAllowedUntil = nil }
    }

    /// The default that profiles without a VPN choice of their own follow. Turning it off ends a pause only when the
    /// profile in use stops waiting for the VPN too.
    public mutating func setKillSwitchDefault(_ on: Bool) {
        killSwitch = on ? true : nil
        if !KillSwitchState.enabled(self) { killSwitchAllowedUntil = nil }
    }

    private mutating func updateOptions(for profile: NetworkProfile, _ update: (inout ProfileOptions) -> Void) {
        var options = profileOptions ?? [:]
        var entry = options[profile.rawValue] ?? ProfileOptions()
        update(&entry)
        options[profile.rawValue] = entry == ProfileOptions() ? nil : entry
        profileOptions = options.isEmpty ? nil : options
    }
}
