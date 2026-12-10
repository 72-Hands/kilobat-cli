import AppKit
import Foundation

public struct ProfileRuleCandidate: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let detail: String
    public var lastSeen: Date?

    public init(id: String, name: String, detail: String, lastSeen: Date? = nil) {
        self.id = id; self.name = name; self.detail = detail; self.lastSeen = lastSeen
    }

    static func installed(in folders: [URL]) -> [Self] {
        var found: [Self] = []
        for folder in folders {
            guard let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for url in contents where url.pathExtension == "app" {
                guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
                found.append(Self(id: ProfileRuleIdentity.owner(id), name: AppTrafficGroup.displayName(url.path),
                                  detail: String(localized: "App and its helpers")))
            }
        }
        return found
    }

    static let tools: [Self] = {
        var result = AgentIdentifier.commands.values.map { Self(id: ProfileRuleIdentity.agent($0.id), name: $0.name, detail: String(localized: "Command-line tool and its helpers")) }
        for service in ServiceCatalog.services where !service.hosts.isEmpty {
            for host in service.hosts {
                result.append(Self(id: ProfileRuleIdentity.domain(host), name: service.name + " · " + host, detail: String(localized: "Website and subdomains")))
            }
        }
        return result
    }()
}

extension TrafficStore {
    public var ruleCandidates: [ProfileRuleCandidate] {
        access(keyPath: \.ruleSightings)
        access(keyPath: \.installedRuleApps)
        access(keyPath: \.preferences)
        if let cached = cachedRuleCandidates { return cached }
        var found = ruleSightings
        let existing = Set(preferences.rules.values.flatMap(\.keys)).union(preferences.allowedRuleNetworks?.keys.map { $0 } ?? [])
        for key in existing where found[key] == nil {
            found[key] = ProfileRuleCandidate(id: key, name: RuleImportPlan.plainName(key), detail: String(localized: "Saved rule"))
        }
        for item in ProfileRuleCandidate.tools + installedRuleApps {
            var current = item
            current.lastSeen = found[item.id]?.lastSeen
            found[item.id] = current
        }
        let sorted = found.values.sorted {
            if $0.lastSeen != $1.lastSeen { return ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        cachedRuleCandidates = sorted
        return sorted
    }

    /// Scanning Applications only reads bundle metadata and never launches the selected app.
    func loadInstalledRuleApps() async {
        let paths = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        installedRuleApps = await Task.detached(priority: .utility) {
            ProfileRuleCandidate.installed(in: paths.map { URL(fileURLWithPath: $0) })
        }.value
    }
}
