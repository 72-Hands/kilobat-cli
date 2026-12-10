import Foundation

/// Every setting an agent may read or change through MCP (get_settings, change_settings), on the same table the
/// settings file uses (`SettingsFile.entries`), so a change gets exactly the checks an import does.
///
/// Left out on purpose: secrets (the phone summary address may hold a token; API and license keys are never in the
/// table), what only macOS can grant (the filter, the login item, the power helper: none are settings), and anything an
/// organisation manages. A change that makes Kilobat less protective or makes it contact another service is never
/// applied by an agent: it comes back as `needsYou`, for the person to make in Settings themselves, since an agent can be
/// talked into weakening its own firewall by something it read.
public enum SettingsAPI {
    /// Areas an agent may see and set.
    public static let areas: Set<SettingsArea> = Set(SettingsArea.allCases).subtracting([.webhook, .networks, .rules, .provider])

    static func listed(_ entry: SettingsFileEntry) -> Bool {
        guard areas.contains(entry.area) else { return false }
        if case .text(_, _, let secret, _) = entry.kind, secret { return false }
        return true
    }

    /// One row of get_settings.
    public struct Setting: Sendable {
        public let path: String
        public let title: String
        public let area: SettingsArea
        public let value: SettingsValue
        public let defaultValue: SettingsValue
        /// "bool", "int", "number", "choice", "text" or "list".
        public let type: String
        public let allowed: [String]?
        public let range: ClosedRange<Double>?
        public let pro: Bool
        /// Takes effect at once; otherwise when Kilobat is next opened.
        public let live: Bool
        public let cli: String?
    }

    /// Every setting with its current value. The menu bar's readings, stored one key each, are one list setting.
    public static func settings(preferences: SavedPreferences, defaults: [String: Any]) -> [Setting] {
        let current = SettingsBackup(preferences: preferences, defaults: defaults, areas: areas, knownNetworks: [:], currentNetwork: nil)
        var rows: [Setting] = [], seen = Set<String>()
        for entry in SettingsFile.entries where listed(entry) && seen.insert(entry.path).inserted {
            let members = SettingsFile.entries.filter { $0.path == entry.path }.compactMap(\.member)
            let value = current.value(at: entry.path) ?? (members.isEmpty ? entry.kind.defaultValue : .array([]))
            if !members.isEmpty {
                rows.append(Setting(path: entry.path, title: String(localized: "Menu bar readings", comment: "Settings for agents: the menu bar's extra readings"), area: entry.area,
                                    value: value, defaultValue: .array([]), type: "list", allowed: members, range: nil, pro: false, live: entry.live, cli: entry.cli))
                continue
            }
            let (type, allowed, range) = describe(entry.kind)
            rows.append(Setting(path: entry.path, title: entry.title, area: entry.area, value: value, defaultValue: entry.kind.defaultValue,
                                type: type, allowed: allowed, range: range, pro: entry.pro, live: entry.live, cli: entry.cli))
        }
        return rows
    }

    static func describe(_ kind: SettingsKind) -> (String, [String]?, ClosedRange<Double>?) {
        switch kind {
        case .bool: ("bool", nil, nil)
        case .int(_, let range, _, _): ("int", nil, Double(range.lowerBound)...Double(range.upperBound))
        case .intChoice(_, let values, _): ("int", values.map(String.init), nil)
        case .double(_, let range, _): ("number", nil, range)
        case .choice: ("choice", nil, nil)
        case .text: ("text", nil, nil)
        case .list: ("list", nil, nil)
        }
    }

    /// What change_settings did.
    public struct Outcome {
        /// The preferences and UserDefaults changes to apply; nil when nothing changes.
        public let plan: SettingsImportPlan?
        public var changed: [String] = []
        public var unchanged: [String] = []
        /// Paths that aren't settings an agent may set.
        public var unknown: [String] = []
        /// Changes only the person may make, with where: a less protective setting, or one that contacts a service.
        public var needsYou: [(path: String, title: String, reason: String)] = []
        /// Why a value wasn't taken: out of range, not one of the choices, the wrong type.
        public var rejected: [(path: String, reason: String)] = []
        public var warnings: [String] = []
        public var needsRelaunch = false
    }

    /// Plans `values` (path → JSON value) against the current settings. Nothing is written: apply the plan's result and
    /// defaults changes, as an import does.
    public static func change(_ values: [String: Any], preferences: SavedPreferences, defaults: [String: Any], hasPro: Bool = true) -> Outcome {
        let before = Dictionary(settings(preferences: preferences, defaults: defaults).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var outcome = Outcome(plan: nil)
        var accepted: [String: SettingsValue] = [:]
        for (path, raw) in values.sorted(by: { $0.key < $1.key }) {
            guard let setting = before[path] else { outcome.unknown.append(path); continue }
            guard let data = try? JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed),
                  let value = try? JSONDecoder().decode(SettingsValue.self, from: data) else {
                outcome.rejected.append((path, "Not a JSON value.")); continue
            }
            if let reason = typeProblem(value, setting) { outcome.rejected.append((path, reason)); continue }
            if same(value, setting.value) { outcome.unchanged.append(path); continue }
            if let reason = loosens(setting, to: value) { outcome.needsYou.append((path, setting.title, reason)); continue }
            accepted[path] = value
        }
        guard !accepted.isEmpty else { return outcome }
        var backup = SettingsBackup()
        for (path, value) in accepted { backup.set(value, at: path) }
        do { try backup.check() } catch {
            outcome.rejected.append(contentsOf: accepted.keys.sorted().map { ($0, error.localizedDescription) })
            return outcome
        }
        let touched = Set(accepted.keys.compactMap { before[$0]?.area })
        let plan = SettingsImportPlan(backup, preferences: preferences, defaults: defaults, areas: touched, hasPro: hasPro)
        let after = Dictionary(settings(preferences: plan.result, defaults: applied(plan, to: defaults)).map { ($0.path, $0.value) }, uniquingKeysWith: { a, _ in a })
        for path in accepted.keys.sorted() {
            if let now = after[path], let was = before[path]?.value, !same(now, was) { outcome.changed.append(path) }
            else { outcome.rejected.append((path, "Kilobat kept the current value: it isn't one this setting takes.")) }
        }
        outcome.warnings = plan.warnings
        outcome.needsRelaunch = plan.needsRelaunch
        return Outcome(plan: outcome.changed.isEmpty ? nil : plan, changed: outcome.changed, unchanged: outcome.unchanged, unknown: outcome.unknown,
                       needsYou: outcome.needsYou, rejected: outcome.rejected, warnings: outcome.warnings, needsRelaunch: outcome.needsRelaunch)
    }

    /// UserDefaults as they'd be after the plan.
    public static func applied(_ plan: SettingsImportPlan, to defaults: [String: Any]) -> [String: Any] {
        var next = defaults
        for (key, change) in plan.defaultsChanges {
            switch change { case .set(let value): next[key] = value.object; case .remove: next[key] = nil }
        }
        return next
    }

    static func same(_ a: SettingsValue, _ b: SettingsValue) -> Bool {
        if let x = a.number, let y = b.number { return x == y }
        if let x = a.array, let y = b.array { return Set(x.compactMap(\.string)) == Set(y.compactMap(\.string)) && x.count == y.count }
        return a == b
    }

    static func typeProblem(_ value: SettingsValue, _ setting: Setting) -> String? {
        switch setting.type {
        case "bool": return value.bool == nil ? "Takes true or false." : nil
        case "int", "number":
            guard let number = value.number, number.isFinite else { return "Takes a number." }
            if let allowed = setting.allowed {
                guard abs(number) < 1e15, number.rounded() == number, allowed.contains(String(Int(number))) else {
                    return "Takes one of \(allowed.joined(separator: ", "))."
                }
            }
            if let range = setting.range, !range.contains(number) { return "Takes a number from \(Int(range.lowerBound)) to \(Int(range.upperBound))." }
            return nil
        case "choice", "text": return value.string == nil ? "Takes text." : nil
        case "list":
            guard let items = value.array, items.allSatisfy({ $0.string != nil }) else { return "Takes a list of names." }
            if let allowed = setting.allowed, let bad = items.compactMap(\.string).first(where: { !allowed.contains($0) }) { return "\(bad) isn't one of \(allowed.joined(separator: ", "))." }
            return nil
        default: return nil
        }
    }

    /// Why a change is the person's to make, or nil: turning off something in Protection or the filter area, weakening
    /// the kill switch, changing DNS resolvers/auto-switching, or turning on something that contacts another service.
    static func loosens(_ setting: Setting, to value: SettingsValue) -> String? {
        switch setting.area {
        case .protection, .filter:
            // killSwitch.allowLocalNetwork has inverted polarity: true allows LAN when VPN drops (less protective).
            if setting.path == "killSwitch.allowLocalNetwork" {
                if setting.value.bool == false, value.bool == true {
                    return "Turning this on makes Kilobat less protective, so only the person can do it: in Kilobat, Settings › Filter & rules."
                }
                return nil
            }
            if setting.value.bool == true, value.bool == false {
                return "Turning this off makes Kilobat less protective, so only the person can do it: in Kilobat, Settings › \(setting.area == .protection ? "Protection" : "Filter & rules")."
            }
            if setting.type != "bool", setting.area == .protection {
                return "Protection limits are the person's to change: in Kilobat, Settings › Protection."
            }
            return nil
        case .dns:
            return "DNS resolver settings are the person's to change: in Kilobat, Health › DNS."
        case .consent:
            if value.bool == true || (setting.type != "bool") {
                return "This makes Kilobat contact another service, so only the person can turn it on: in Kilobat, Settings › Checks."
            }
            return nil
        default: return nil
        }
    }
}
