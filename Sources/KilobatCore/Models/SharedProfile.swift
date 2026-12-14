import Foundation

/// A portable, inert profile. Its schema deliberately has no fields for network bindings,
/// activation, other profiles or a Mac's traffic history.
public struct SharedProfile: Codable, Sendable {
    public static let fileExtension = "kilobatprofile"
    public let format: String
    public let version: Int
    public let name: String
    public let symbol: String?
    public let newApps: NewAppPolicy.Mode
    public let allowApple: Bool
    public let vpn: ProfileVPNRequirement
    /// What `vpn == .required` waits for, when not a VPN; absent in files from before proxy tunnels counted, and
    /// ignored by versions that don't know it, which then wait for a VPN.
    public let connection: KillSwitchConnection?
    public let apps: [RuleBackup.AppRule]
    public let destinations: [RuleBackup.DestinationRule]

    public init(profile: NetworkProfile, in preferences: SavedPreferences) throws {
        guard profile.keepsRules, let saved = RuleBackup(preferences).profiles.first(where: { $0.id == RuleBackup.fileID(profile.rawValue) }) else {
            throw RuleBackupError.invalid(String(localized: "Choose a profile with rules."))
        }
        format = "kilobat-profile"
        version = 1
        name = preferences.title(of: profile.rawValue)
        symbol = saved.symbol ?? profile.defaultSymbol
        newApps = preferences.newAppsMode(for: profile)
        allowApple = preferences.allowsApple(in: profile)
        vpn = preferences.vpnRequirement(for: profile)
        connection = preferences.killSwitchRequirement(for: profile).connection.flatMap { $0 == .vpn ? nil : $0 }
        apps = saved.apps ?? []
        destinations = saved.destinations ?? []
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func read(_ url: URL) throws -> Self {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw RuleBackupError.unreadable }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try parse(try handle.read(upToCount: RuleBackup.maxBytes + 1) ?? Data())
    }

    public static func parse(_ data: Data) throws -> Self {
        guard data.count <= RuleBackup.maxBytes else { throw RuleBackupError.invalid(String(localized: "This profile file is too large.")) }
        let file = try JSONDecoder().decode(Self.self, from: data)
        try file.validate()
        return file
    }

    private func validate() throws {
        let file = self
        guard file.format == "kilobat-profile", file.version == 1 else { throw RuleBackupError.invalid(String(localized: "This profile format is unsupported.")) }
        let clean = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean == file.name, clean.rangeOfCharacter(from: .controlCharacters) == nil,
              clean.count <= ProfileEditing.maxName, file.apps.count <= 20_000,
              Set(file.apps.map(\.app)).count == file.apps.count else { throw RuleBackupError.invalid(String(localized: "The profile name or app rules are invalid.")) }
        var validation = RuleBackup(SavedPreferences())
        validation.profiles = [.init(id: "Custom-import", name: file.name, symbol: file.symbol, apps: file.apps, destinations: file.destinations)]
        try validation.validate()
    }

    public func suggestedName(in preferences: SavedPreferences) -> String {
        let reserved = Set(preferences.definedProfiles.map { NetworkProfile.slug(preferences.title(of: $0.rawValue)) } + NetworkProfile.builtIn.map(\.cliName))
        var candidate = name
        var suffix = 2
        while reserved.contains(NetworkProfile.slug(candidate)) || (try? ProfileEditing.validName(candidate, for: nil, in: preferences.profileDefinitions ?? [])) == nil {
            let ending = " \(suffix)"
            candidate = String(name.prefix(ProfileEditing.maxName - ending.count)) + ending
            suffix += 1
            if suffix > ProfileEditing.maxCustom + NetworkProfile.builtIn.count + 4 { break }
        }
        return candidate
    }

    @discardableResult public func add(named name: String, to preferences: inout SavedPreferences) throws -> NetworkProfile {
        try validate()
        var next = preferences
        let profile = try next.addProfile(named: name, symbol: symbol)
        next.setNewAppsMode(newApps, for: profile)
        next.setAllowsApple(allowApple, for: profile)
        next.setKillSwitchRequirement(KillSwitchRequirement(vpn, connection: connection), for: profile)
        next.rules[profile.rawValue] = Dictionary(uniqueKeysWithValues: apps.map { ($0.app, $0.allow) })
        let added = destinations.map {
            ConnectionRule(app: $0.app, host: $0.host, port: $0.port ?? "", direction: $0.direction ?? "any", allowed: $0.allow,
                           profile: profile.rawValue, transport: $0.networkProtocol, exact: $0.exact)
        }
        if !added.isEmpty { next.connectionRules = (next.connectionRules ?? []) + added }
        preferences = next
        return profile
    }
}
