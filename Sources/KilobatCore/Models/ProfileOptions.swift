import Foundation

public enum ProfileVPNRequirement: String, Codable, CaseIterable, Sendable {
    case inherit, required, off
}

/// A profile's Internet kill switch as its picker offers it: the default, off, or the connection it waits for.
/// Stored as `ProfileVPNRequirement` (`required` for all three kinds) plus the kind, so a profile saved or shared by an
/// older version reads as it did, and an older version reading a proxy profile holds it to a VPN rather than to nothing.
public enum KillSwitchRequirement: String, Codable, CaseIterable, Sendable {
    case inherit, off, vpn, proxy, either

    public init(_ vpn: ProfileVPNRequirement, connection: KillSwitchConnection?) {
        self = vpn == .required ? Self(rawValue: (connection ?? .vpn).rawValue) ?? .vpn : Self(rawValue: vpn.rawValue) ?? .inherit
    }
    public var stored: ProfileVPNRequirement { ProfileVPNRequirement(rawValue: rawValue) ?? .required }
    /// The connection it waits for; nil for the default and off.
    public var connection: KillSwitchConnection? { KillSwitchConnection(rawValue: rawValue) }
}

public struct ProfileOptions: Equatable, Codable, Sendable {
    var mode: NewAppPolicy.Mode?
    var vpn: ProfileVPNRequirement?
    var connection: KillSwitchConnection?
    var apple: Bool?
    /// What the person wants from this profile, in their own words ("save mobile data; only Codex and Slack matter"),
    /// for an agent or a model deciding about new apps on their behalf.
    var goal: String?
    /// Kilobat answers new apps itself from the goal, with the model chosen in Settings.
    var auto: Bool?
}

extension SavedPreferences {
    public var usesProfileProxy: Bool {
        profileOptions?.values.contains { $0.vpn == .required && $0.connection?.acceptsProxy == true } == true
    }
    public var usesProfileVPN: Bool { profileOptions?.values.contains(where: { $0.vpn == .required }) == true }

    /// What profiles set to Use default wait for while the default is on; nil (a VPN) for settings saved before proxy tunnels counted.
    public var killSwitchDefaultConnection: KillSwitchConnection {
        get { killSwitchConnection.flatMap(KillSwitchConnection.init(rawValue:)) ?? .vpn }
        set { killSwitchConnection = newValue == .vpn ? nil : newValue.rawValue }
    }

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
        setKillSwitchRequirement(KillSwitchRequirement(vpn, connection: nil), for: profile)
    }

    /// The profile's kill switch with its kind, as its picker shows it.
    public func killSwitchRequirement(for profile: NetworkProfile) -> KillSwitchRequirement {
        KillSwitchRequirement(vpnRequirement(for: profile), connection: profileOptions?[profile.rawValue]?.connection)
    }

    public mutating func setKillSwitchRequirement(_ requirement: KillSwitchRequirement, for profile: NetworkProfile) {
        updateOptions(for: profile) {
            $0.vpn = requirement == .inherit ? nil : requirement.stored
            $0.connection = requirement.connection.flatMap { $0 == .vpn ? nil : $0 }
        }
    }

    /// What the kill switch waits for in `profile` when it is on there: the profile's own kind, else the default's.
    public func killSwitchConnection(for profile: NetworkProfile) -> KillSwitchConnection {
        killSwitchRequirement(for: profile).connection ?? killSwitchDefaultConnection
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
        if vpnRequirement(for: profile) == .inherit {
            killSwitch = on ? true : nil
        } else {
            updateOptions(for: profile) { $0.vpn = on ? .required : .off }
        }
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
