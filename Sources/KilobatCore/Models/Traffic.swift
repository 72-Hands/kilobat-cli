import Foundation
import os

public struct ProcessTraffic: Identifiable, Sendable {
    public let pid: Int32
    public let process: String
    public let received: UInt64
    public let sent: UInt64
    /// Its open connections, each with its bytes since it opened.
    public var connections: [ConnectionTraffic] = []
    public var id: Int32 { pid }
    public var total: UInt64 { received + sent }
    public init(pid: Int32, process: String, received: UInt64, sent: UInt64, connections: [ConnectionTraffic] = []) {
        self.pid = pid; self.process = process; self.received = received; self.sent = sent; self.connections = connections
    }
}

/// One socket from nettop's per-connection rows, keyed by protocol and endpoints.
public struct ConnectionTraffic: Sendable, Equatable {
    public let id: String
    public let route: TrafficRoute
    public let interface: String
    public let received: UInt64
    public let sent: UInt64
    public init(id: String, route: TrafficRoute, interface: String, received: UInt64, sent: UInt64) {
        self.id = id; self.route = route; self.interface = interface; self.received = received; self.sent = sent
    }
}

public struct TrafficSnapshot: Sendable {
    public let timestamp: Date
    public let processes: [ProcessTraffic]
}

/// Process and socket counters from the same nettop sample, used by both site histories.
struct SocketSample {
    let at: Date
    let total: ByteCount
    private var sockets: [String: ByteCount] = [:]

    init(_ process: ProcessTraffic, at: Date, includeLocal: Bool = true) {
        self.at = at
        total = ByteCount(received: process.received, sent: process.sent)
        for socket in process.connections where includeLocal || socket.route != .local {
            sockets[socket.id, default: ByteCount()] += ByteCount(received: socket.received, sent: socket.sent)
        }
    }

    /// A socket can disappear for a sample and return with lifetime counters. Charge continuing
    /// sockets first and never exceed the process's delta. Return bytes with no matching socket.
    @discardableResult func changes(since before: SocketSample?, record: (String, ByteCount, Bool) -> Void) -> ByteCount {
        var remaining = total - (before?.total ?? ByteCount())
        var opened: [(String, ByteCount)] = []
        for (id, current) in sockets {
            guard let old = before?.sockets[id], current.received >= old.received, current.sent >= old.sent else {
                opened.append((id, current))
                continue
            }
            let delta = (current - old).capped(remaining)
            remaining = remaining - delta
            if delta != ByteCount() { record(id, delta, false) }
        }
        guard !opened.isEmpty else { return remaining }
        // If several new sockets overclaim a direction, leave those bytes unmatched instead
        // of assigning them to whichever site the dictionary happens to yield first.
        let claimed = opened.reduce(ByteCount()) { $0 + $1.1 }
        let limit = ByteCount(received: opened.count == 1 || claimed.received <= remaining.received ? remaining.received : 0,
                              sent: opened.count == 1 || claimed.sent <= remaining.sent ? remaining.sent : 0)
        for (id, bytes) in opened {
            let delta = bytes.capped(limit)
            remaining = remaining - delta
            record(id, delta, true)
        }
        return remaining
    }
}

/// One process's rates in the latest sample.
public struct ProcessRate: Sendable, Equatable {
    public var down: Double
    public var up: Double
    public init(down: Double, up: Double) { self.down = down; self.up = up }
}

public struct AppTraffic: Identifiable {
    public let id: String
    public var name: String
    public var processIDs: [Int32] = []
    public var ownerPath: String? = nil
    public var bundlePath: String?
    /// The agent rule follows versioned command-line executables across updates.
    public var stableRuleKey: String {
        guard let agent = AgentIdentifier.identify(path: executablePath ?? bundlePath, name: name), !agent.app else { return id }
        return ProfileRuleIdentity.agent(agent.id)
    }

    public var owningRuleKey: String? {
        let path = ownerPath ?? bundlePath.flatMap(ProcessOwnership.outerApplication) ?? ProcessOwnership.helperApplication(for: executablePath ?? bundlePath)
        return path.flatMap(ProfileRuleIdentity.bundleID(at:)).map(ProfileRuleIdentity.owner)
    }

    /// Everything the app moved, local network included; `local` and `tunnel` say how much of it was which.
    public var received: UInt64 = 0
    public var sent: UInt64 = 0
    public var downloadRate: Double = 0
    public var uploadRate: Double = 0
    /// Bytes to this network, AirDrop and other nearby devices, which budgets don't count.
    public var local: UInt64 = 0
    /// Bytes through a VPN tunnel. A budget counts the tunnel where it leaves the Mac, on Wi-Fi or Ethernet.
    public var tunnel: UInt64 = 0
    /// The latest sample's rates by process.
    public var rates: [Int32: ProcessRate] = [:]
    /// Where the executable of a command-line tool Kilobat doesn't recognise lives.
    public var executablePath: String? = nil
    /// A proxy core or VPN tunnel: what it moves is other apps' traffic, counted for them.
    public var carrier = false
    public var total: UInt64 { received + sent }
    /// What a budget counts for the app: everything but the local network.
    public var internet: UInt64 { total > local ? total - local : 0 }
    public var rate: Double { downloadRate + uploadRate }

    /// The app counting only `pids`, so a run owns the helpers it started rather than every process with the
    /// same name. Byte totals are shared out by process count; rates come from each process's own.
    public func only(_ pids: Set<Int32>) -> AppTraffic {
        var copy = self
        copy.processIDs = processIDs.filter(pids.contains)
        guard copy.processIDs.count != processIDs.count else { return self }
        let share = Double(copy.processIDs.count) / Double(max(1, processIDs.count))
        copy.rates = rates.filter { pids.contains($0.key) }
        if rates.isEmpty { copy.downloadRate *= share; copy.uploadRate *= share }
        else { copy.downloadRate = copy.rates.values.reduce(0) { $0 + $1.down }; copy.uploadRate = copy.rates.values.reduce(0) { $0 + $1.up } }
        copy.received = UInt64(Double(received) * share); copy.sent = UInt64(Double(sent) * share)
        copy.local = UInt64(Double(local) * share); copy.tunnel = UInt64(Double(tunnel) * share)
        return copy
    }
}

public struct UsageEntry: Codable, Identifiable {
    public var id: UUID = UUID()
    public let date: Date
    public let received: UInt64
    public let sent: UInt64
    public internal(set) var apps: [String: UInt64]
    public var networkKey: String? = nil
    /// Bytes each app sent; the rest of its total was received. Missing in history from before 1.2.
    public var appsSent: [String: UInt64]? = nil
    /// Bytes to this network, AirDrop and other nearby devices, kept out of `received`, `sent` and `apps`. Missing before 1.3.
    public var localBytes: UInt64? = nil
    public var appsLocal: [String: UInt64]? = nil
    /// Bytes the network interfaces carried that no process accounts for, packet headers included; already part of `received` and `sent`.
    public var unattributed: UInt64? = nil
    /// The network was metered while these bytes moved, by macOS or by hand; nil when it wasn't or before 1.22.
    public var metered: Bool? = nil
    /// Network totals kept solely to finish accounting for an active allowance.
    var allowanceOnly: Bool? = nil
    /// The original bytes omitted from legacy app totals. Zero marks a row recorded with corrected accounting.
    var excludedCoreDeviceBytes: ByteCount? = nil
    public var total: UInt64 { received + sent }

    func correctingLegacyCoreDeviceAttribution() -> UsageEntry {
        let name = CoreDeviceAttribution.name
        // Allowance-only rows can intentionally lack Mac totals. A missing unattributed field in
        // legacy history also leaves no evidence that the Mac total came from interface counters.
        guard excludedCoreDeviceBytes == nil, allowanceOnly != true, unattributed != nil,
              let total = apps[name], let uploaded = appsSent?[name], uploaded <= total else { return self }
        let bytes = ByteCount(received: total - uploaded, sent: uploaded)
        let excluded = CoreDeviceAttribution.unverified(bytes, link: ByteCount(received: received, sent: sent))
        guard excluded != ByteCount() else { return self }
        var entry = self
        let verified = bytes - excluded
        entry.apps[name] = verified.total > 0 ? verified.total : nil
        entry.appsSent?[name] = verified.total > 0 ? verified.sent : nil
        entry.excludedCoreDeviceBytes = excluded
        return entry
    }
}

public struct NetworkSession: Codable, Sendable {
    public var name: String
    public var received: UInt64 = 0
    public var sent: UInt64 = 0
    /// False for a network Kilobat couldn't tell apart from others, such as Wi-Fi whose name macOS hid; nil when it could.
    public var identified: Bool? = nil
    public var routeSignature: String? = nil
    public var local: UInt64? = nil
    public var unattributed: UInt64? = nil
    public var budgetSession: UUID? = nil
    /// When the count on this network started: first joined, or last reset. Nil for counts begun before Kilobat kept it.
    public var since: Date? = nil
    public init(name: String, received: UInt64 = 0, sent: UInt64 = 0, identified: Bool? = nil, local: UInt64? = nil, unattributed: UInt64? = nil, budgetSession: UUID? = nil) {
        self.name = name; self.received = received; self.sent = sent; self.identified = identified; self.local = local; self.unattributed = unattributed; self.budgetSession = budgetSession
    }
}

/// What a network costs, set by hand for hotspots and tethering macOS doesn't flag. Automatic follows macOS.
public enum NetworkCost: String, CaseIterable, Identifiable, Sendable {
    case automatic, metered, unmetered
    public var id: String { rawValue }
    public var title: String {
        switch self { case .automatic: String(localized: "Automatic"); case .metered: String(localized: "Metered"); case .unmetered: String(localized: "Unmetered") }
    }
    public func metered(os: Bool) -> Bool { self == .automatic ? os : self == .metered }
    /// For JSON: `metered` is what Kilobat acts on, `osMetered` what macOS says and `meteredSource` which of the two decided.
    public func fields(os: Bool) -> [String: Any] { ["metered": metered(os: os), "osMetered": os, "meteredSource": self == .automatic ? "macOS" : "you"] }
}
public struct SavedPreferences: Codable, Equatable {
    public var connectionRules: [ConnectionRule]? = nil
    public var temporaryRules: [String: TemporaryRule]? = nil
    public var networkProfiles: [String: String]? = nil
    public var networkBudgetModes: [String: NetworkBudgetMode]? = nil
    public var networkLimits: [String: Double]? = nil
    public var trafficScope: String? = nil
    public var blockedDomains: [String]? = nil
    /// Domains, IPs and ranges blocked by hand for every app, kept apart from an imported list.
    public var blockedHosts: [String]? = nil
    public var blocklistName: String? = nil
    public var domainExceptions: [String: [String]]? = nil
    /// The profile to restore when the metered network that switched to Travel goes away.
    public var autoProfileFrom: String? = nil
    public var profile: NetworkProfile = .travel
    /// On disk only: the profile in use when it's one the person added. `profile` is then written as Work, so a copy of
    /// Kilobat or its command line from before profiles of your own still reads the file instead of starting over.
    public var customProfile: String? = nil
    /// Names and icons the person gave the built-in profiles, and profiles they added. See `ProfileDefinition`.
    public var profileDefinitions: [ProfileDefinition]? = nil
    /// Weekly times to switch profile (Pro). See `ProfileScheduler`.
    public var profileSchedules: [ProfileSchedule]? = nil
    /// The schedule that switched the profile, and the profile it switched from.
    public var profileScheduleState: ProfileScheduleState? = nil
    /// Where apps sent and received data, per site per day (Pro); nil is off. See `DestinationHistory`.
    public var destinationHistory: DestinationHistorySettings? = nil
    public var rules: [String: [String: Bool]] = [:] {
        didSet {
            guard let marked = automaticOwnerBlocks else { return }
            for (profile, keys) in marked {
                let remaining = keys.filter { rules[profile]?[$0] == false && oldValue[profile]?[$0] == false }
                if remaining != keys { automaticOwnerBlocks?[profile] = remaining.isEmpty ? nil : remaining }
            }
        }
    }
    // A previous decision in the log cannot prove who last wrote the current rule.
    var automaticOwnerBlocks: [String: Set<String>]?

    mutating func saveAppRule(_ key: String, allowed: Bool, profile: String, automatic: Bool = false) {
        let fresh = rules[profile]?[key] == nil
        rules[profile, default: [:]][key] = allowed
        guard key.hasPrefix("owner:") else { return }
        if automatic && !allowed && fresh {
            if automaticOwnerBlocks == nil { automaticOwnerBlocks = [:] }
            automaticOwnerBlocks?[profile, default: []].insert(key)
        } else if !automatic {
            automaticOwnerBlocks?[profile]?.remove(key)
        }
    }
    public var limitGB: Double = 5
    public var fallbackProfile: String? = nil
    public var profileOptions: [String: ProfileOptions]? = nil
    public var allowedRuleNetworks: [String: [String]]? = nil
    public var autoHotspot: Bool = true
    public var defaultAllow: Bool = false
    /// How long usage history is kept; nil means a year.
    public var historyDays: Int? = nil
    /// Hold connections from apps without a rule until the user allows or blocks them.
    public var askNewApps: Bool? = nil
    /// Apple-signed software connects without a rule when new apps are blocked or asked about.
    public var allowApple: Bool? = nil
    /// Close an app's open connections when a rule, the profile, a budget or the kill switch starts to block it,
    /// instead of leaving them until the app reconnects. Nil is on; false turns it off (the command line's
    /// `settings cut-open-connections`). `cutOpenConnectionsOnly` narrows it to some apps (rule keys), for testing.
    public var cutOpenConnections: Bool? = nil
    public var cutOpenConnectionsOnly: [String]? = nil
    /// Alert mode: apps without a rule connect (`defaultAllow` is true), and the filter lists them quietly for review.
    /// Older copies of Kilobat that don't know it simply allow new apps.
    public var alertNewApps: Bool? = nil
    /// Apps (rule keys) that ask before reaching a destination their rules don't cover (Pro). Nil is none.
    public var askDestinations: [String]? = nil
    /// Developer names for developer rules, by Team ID ("Example Inc"), so the Rules list can name them. Nil is none.
    public var developerNames: [String: String]? = nil
    /// Blocklists subscribed to by URL; nil is none. See `BlocklistSubscription`.
    public var blocklistSubscriptions: [BlocklistSubscription]? = nil
    /// The connection log keeps the last hour in memory while Kilobat runs; false pauses it. Nil is on.
    public var connectionLog: Bool? = nil
    /// The connection log also lists browsers, whose destinations are browsing history; nil leaves them out.
    public var connectionLogBrowsers: Bool? = nil
    /// The current network's budget cycle, kept per network in `networkCycles` like `limitGB` in `networkLimits`. Nil is a total budget.
    public var budgetCycle: BudgetCycle? = nil
    public var networkCycles: [String: BudgetCycle]? = nil
    /// App limits, under the key they had as quotas so older files keep decoding.
    public var quotas: [AppLimit]? = nil
    /// Notify when an app uploads far more than usual in an hour.
    public var uploadAlerts: Bool? = nil
    /// "metered" or "unmetered" per network key; networks without an entry follow macOS.
    public var networkCost: [String: String]? = nil
    /// Block updater helpers while the network is metered; nil means on. See `UpdaterPause`.
    public var pauseUpdaters: Bool? = nil
    /// Block cloud storage clients (Dropbox, Google Drive, OneDrive…) while the network is metered; nil means on. See `CloudSyncPause`.
    public var pauseCloudSync: Bool? = nil
    /// A Focus filter pauses updaters on every network while its Focus is on; nil otherwise. See `FocusFilterStore`.
    public var focusPausesUpdaters: Bool? = nil
    /// The VPN kill switch (Pro): new connections wait while the VPN is down. Nil is off. See `KillSwitchState`.
    public var killSwitch: Bool? = nil
    /// Read once by settleProfiles when upgrading 1.64 preferences.
    var killSwitchConnection: String? = nil
    /// While the kill switch blocks, the local network stays reachable; nil means it does.
    public var killSwitchLAN: Bool? = nil
    /// "Allow for 5 minutes": the kill switch lets traffic through until then, or until the VPN is back.
    public var killSwitchAllowedUntil: Date? = nil
    /// Protection: known malware, phishing and scam destinations (Pro). Nil is on.
    public var protectThreats: Bool? = nil
    /// Protection: tracker and ad hosts in apps. Nil is off.
    public var protectTrackers: Bool? = nil
    /// Which tracker list (`ProtectionLists.trackers`); nil is HaGeZi Multi Light.
    public var trackerList: String? = nil
    /// The stricter agent guard (Pro). Nil is off.
    public var agentGuard: Bool? = nil
    /// The agent guard's large-upload limit in MB; nil is 10.
    public var agentGuardUploadMB: Int? = nil
    /// Sites allowed with "Allow this site": no Protection list or rule applies to them.
    public var allowedSites: [String]? = nil
    /// Switch to the fastest DNS on every network (Pro). Nil is off. See `FastestDNS`.
    public var fastestDNS: Bool? = nil
    /// The same per network key, overriding `fastestDNS`.
    public var networkFastestDNS: [String: Bool]? = nil
    /// Resolvers never timed or picked: "cloudflare", "quad9", "google".
    public var dnsExcluded: [String]? = nil
    /// Resolvers the person added by IP address, timed alongside the presets.
    public var dnsExtra: [String]? = nil
    /// Prepaid data packs, such as a travel eSIM reached through a phone's hotspot: running, upcoming and a year of finished ones.
    public var dataPacks: [DataPack]? = nil
    /// The resolver asked over DNS-over-HTTPS for a control answer while a failure is diagnosed: "cloudflare" or "quad9". Nil is Cloudflare.
    public var blockCheckResolver: String? = nil
    /// The resolver fastest DNS falls back to when the one it picked fails, before the network's own; nil is none.
    public var dnsFallback: String? = nil
    /// On disk only: the layout version of the file. A command line older than the file's number doesn't save over it
    /// (`TrafficStore`); `settleProfiles()` clears it after a read. Bumped only for a change an older writer would damage.
    public var schema: Int? = nil
    public static let currentSchema = 1
    public func budgetMode(for network: String) -> NetworkBudgetMode {
        if let mode = networkBudgetModes?[network] { return mode }
        // Older versions saved 5 GB even on networks the user never configured.
        if networkCycles?[network] != nil || (networkLimits?[network] ?? 5) != 5 { return .block }
        return .off
    }

    public mutating func setBudgetMode(_ mode: NetworkBudgetMode, for network: String) {
        let previous = budgetMode(for: network)
        networkBudgetModes = (networkBudgetModes ?? [:]).merging([network: mode]) { _, new in new }
        if previous != .alert, mode == .alert, (networkCycles?[network] ?? BudgetCycle()).thresholds.isEmpty {
            var cycle = networkCycles?[network] ?? BudgetCycle()
            cycle.alerts = BudgetCycle.defaultAlerts
            networkCycles = (networkCycles ?? [:]).merging([network: cycle]) { _, new in new }
        }
    }

    public func cost(of network: String) -> NetworkCost { networkCost?[network].flatMap(NetworkCost.init) ?? .automatic }
    public mutating func setCost(_ cost: NetworkCost, for network: String) {
        var costs = networkCost ?? [:]
        costs[network] = cost == .automatic ? nil : cost.rawValue
        networkCost = costs.isEmpty ? nil : costs
    }
}

public enum TrafficFormat {
    private struct LocaleCache: @unchecked Sendable {
        var localeID: String = ""
        var decimalSeparator: String = "."
        var isASCII: Bool = true
        var kb: String = " KB"
        var mb: String = " MB"
        var gb: String = " GB"
        var formatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .decimal
            return f
        }()
    }

    private static let cache = OSAllocatedUnfairLock(initialState: LocaleCache())
    private static let bitsState = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private static let bitsObserver: Void = {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            bitsState.withLock { $0 = nil }
        }
    }()

    /// Localized rate template resolved once, keeping the exact catalog key "%@/s".
    private static let rateTemplate: (prefix: String, suffix: String) = {
        let marker = "\u{FFFC}"
        let resolved = String(localized: "\(marker)/s", comment: "A data rate, e.g. 3.2 MB/s")
        if let range = resolved.range(of: marker) {
            return (String(resolved[..<range.lowerBound]), String(resolved[range.upperBound...]))
        }
        return ("", "/s")
    }()

    private static func suffix(from formatted: String, fallback: String) -> String {
        guard let idx = formatted.firstIndex(where: { $0 < "0" || $0 > "9" }) else { return fallback }
        return String(formatted[idx...])
    }

    private static func currentMetrics() -> (dec: String, isASCII: Bool, kb: String, mb: String, gb: String) {
        let locale = Locale.current
        let id = locale.identifier
        return cache.withLock { state in
            if state.localeID != id {
                state.localeID = id
                state.decimalSeparator = locale.decimalSeparator ?? "."
                state.isASCII = locale.numberingSystem.identifier == "latn" || "0" == 0.formatted(.number.locale(locale))
                if state.isASCII {
                    state.kb = suffix(from: state.formatter.string(fromByteCount: 1_000), fallback: " KB")
                    state.mb = suffix(from: state.formatter.string(fromByteCount: 1_000_000), fallback: " MB")
                    state.gb = suffix(from: state.formatter.string(fromByteCount: 1_000_000_000), fallback: " GB")
                }
            }
            return (state.decimalSeparator, state.isASCII, state.kb, state.mb, state.gb)
        }
    }

    public static func bytes(_ value: UInt64) -> String {
        let m = currentMetrics()
        if !m.isASCII {
            if value < 1000 { return value.formatted() + " B" }
            return cache.withLock { $0.formatter.string(fromByteCount: Int64(clamping: value)) }
        }
        if value < 1_000 { return "\(value) B" }
        if value < 999_500 {
            return "\((value + 500) / 1_000)\(m.kb)"
        }
        if value < 999_950_000 {
            let tenths = (value + 50_000) / 100_000
            let whole = tenths / 10, frac = tenths % 10
            return frac == 0 ? "\(whole)\(m.mb)" : "\(whole)\(m.dec)\(frac)\(m.mb)"
        }
        if value < 999_995_000_000 {
            let hundredths = (value + 5_000_000) / 10_000_000
            let whole = hundredths / 100, frac = hundredths % 100
            if frac == 0 { return "\(whole)\(m.gb)" }
            if frac % 10 == 0 { return "\(whole)\(m.dec)\(frac / 10)\(m.gb)" }
            return frac < 10 ? "\(whole)\(m.dec)0\(frac)\(m.gb)" : "\(whole)\(m.dec)\(frac)\(m.gb)"
        }
        return cache.withLock { $0.formatter.string(fromByteCount: Int64(clamping: value)) }
    }

    public static func rate(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < Double(UInt64.max) else { return "—" }
        let formatted = bytes(UInt64(value))
        if rateTemplate.prefix.isEmpty { return formatted + rateTemplate.suffix }
        return rateTemplate.prefix + formatted + rateTemplate.suffix
    }

    /// The preference behind Settings › Menu bar › Style › Rates and `kilobat settings units`.
    public static let bitsKey = "menu.bits"

    /// Bytes per second written in bits, as plans and speed tests are: "640 bps", "850 kbps", "3.2 Mbps", "1.25 Gbps".
    public static func bitRate(_ bytesPerSecond: Double, locale: Locale = .current) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 0, bytesPerSecond < Double(UInt64.max) else { return "—" }
        let bits = bytesPerSecond * 8
        // The same steps and decimals ByteCountFormatter uses for bytes: none for k, one for M, two for G.
        let number: Double, digits: Int, unit: String
        if bits < 1_000 { (number, digits, unit) = (bits, 0, "bps") }
        else if bits < 999_500 { (number, digits, unit) = (bits / 1_000, 0, "kbps") }
        else if bits < 999_950_000 { (number, digits, unit) = (bits / 1_000_000, 1, "Mbps") }
        else { (number, digits, unit) = (bits / 1_000_000_000, 2, "Gbps") }
        let isASCII = locale.numberingSystem.identifier == "latn"
        if isASCII && number < 1_000 {
            let dec = locale.decimalSeparator ?? "."
            switch digits {
            case 0:
                return "\(Int(number.rounded())) \(unit)"
            case 1:
                let tenths = Int((number * 10).rounded())
                return "\(tenths / 10)\(dec)\(tenths % 10) \(unit)"
            default:
                let hundredths = Int((number * 100).rounded())
                let frac = hundredths % 100
                return frac < 10 ? "\(hundredths / 100)\(dec)0\(frac) \(unit)" : "\(hundredths / 100)\(dec)\(frac) \(unit)"
            }
        }
        return number.formatted(.number.precision(.fractionLength(digits)).locale(locale)) + " " + unit
    }

    /// A live rate as the app shows it: bits when the person chose "Rates in bits per second", else bytes.
    /// The CLI keeps `rate(_:)`.
    public static func shownRate(_ bytesPerSecond: Double, defaults: UserDefaults = .standard) -> String {
        let bits: Bool
        if defaults === UserDefaults.standard {
            _ = bitsObserver
            if let cached = bitsState.withLock({ $0 }) {
                bits = cached
            } else {
                let value = defaults.bool(forKey: bitsKey)
                bitsState.withLock { $0 = value }
                bits = value
            }
        } else {
            bits = defaults.bool(forKey: bitsKey)
        }
        return bits ? bitRate(bytesPerSecond) : rate(bytesPerSecond)
    }

    /// The menu bar's short form, whole numbers only: "24 Mbps" or "3 MB/s".
    public static func compactRate(_ bytesPerSecond: Double, bits: Bool) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return "—" }
        var number = bytesPerSecond * (bits ? 8 : 1)
        var index = 0
        while number >= 999.5 && index < 3 { number /= 1000; index += 1 }
        let unit: String
        if bits {
            switch index { case 0: unit = "bps"; case 1: unit = "kbps"; case 2: unit = "Mbps"; default: unit = "Gbps" }
        } else {
            switch index { case 0: unit = "B/s"; case 1: unit = "KB/s"; case 2: unit = "MB/s"; default: unit = "GB/s" }
        }
        let rounded = Int(min(999, number).rounded())
        if currentMetrics().isASCII { return "\(rounded) \(unit)" }
        return min(999, number).formatted(.number.precision(.fractionLength(0))) + " " + unit
    }
}

/// Compact usage history for scripts and agents: raw samples can run to megabytes. Totals and top apps count
/// Internet bytes; `localBytes` is the local network and AirDrop traffic left out (recorded since 1.3).
public struct UsageSummary: Codable, Equatable {
    public struct Day: Codable, Equatable { public let day: String; public let downloadBytes: UInt64; public let uploadBytes: UInt64 }
    public struct App: Codable, Equatable { public let name: String; public let bytes: UInt64 }
    public let days: Int
    public let samples: Int
    public let downloadBytes: UInt64
    public let uploadBytes: UInt64
    public let localBytes: UInt64
    public let daily: [Day]
    public let topApps: [App]

    public init(_ usage: [UsageEntry], days: Int, now: Date = Date(), calendar: Calendar = .current) {
        let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) ?? now
        var perDay: [String: (UInt64, UInt64)] = [:], perApp: [String: UInt64] = [:]
        perDay.reserveCapacity(min(days, 400))
        var sampleCount = 0
        var totalDown: UInt64 = 0, totalUp: UInt64 = 0, totalLocal: UInt64 = 0
        var cachedDayStart = Date.distantFuture, cachedDayEnd = Date.distantPast, cachedDayKey = ""
        for entry in usage {
            let date = entry.date
            guard date >= start && date <= now else { continue }
            sampleCount += 1
            totalDown += entry.received
            totalUp += entry.sent
            totalLocal += entry.localBytes ?? 0
            let day: String
            if date >= cachedDayStart && date < cachedDayEnd {
                day = cachedDayKey
            } else {
                let dayStart = calendar.startOfDay(for: date)
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
                let comps = calendar.dateComponents([.year, .month, .day], from: dayStart)
                let y = comps.year ?? 0, m = comps.month ?? 0, d = comps.day ?? 0
                day = "\(y)-\(m < 10 ? "0" : "")\(m)-\(d < 10 ? "0" : "")\(d)"
                cachedDayStart = dayStart; cachedDayEnd = dayEnd; cachedDayKey = day
            }
            if let existing = perDay[day] {
                perDay[day] = (existing.0 + entry.received, existing.1 + entry.sent)
            } else {
                perDay[day] = (entry.received, entry.sent)
            }
            for (app, bytes) in entry.apps where bytes > 0 { perApp[app, default: 0] += bytes }
        }
        self.days = days
        samples = sampleCount
        downloadBytes = totalDown
        uploadBytes = totalUp
        localBytes = totalLocal
        daily = perDay.sorted { $0.key < $1.key }.map { Day(day: $0.key, downloadBytes: $0.value.0, uploadBytes: $0.value.1) }
        topApps = perApp.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(10).map { App(name: $0.key, bytes: $0.value) }
    }
}
