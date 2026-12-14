import Foundation

public struct KillSwitchCarriers: Codable, Sendable, Equatable {
    public enum ProxyMode: String, Codable, Sendable { case rule, global, direct }
    /// Why a proxy that runs doesn't count as a proxy tunnel.
    public enum ProxyIssue: String, Codable, Sendable {
        /// Direct mode: everything leaves directly, whatever the tunnel.
        case direct
        /// No TUN: only apps that use the system proxy go through it.
        case tunOff
        case unverified, stale
    }
    /// The proxy core as Kilobat reads it, before it is matched with the route table.
    public struct ProxyCore: Codable, Sendable, Equatable {
        public var name: String
        /// Whether it says its TUN is on; nil when it can't be asked.
        public var tun: Bool?
        public var mode: ProxyMode?
        /// The utun its TUN uses, when it says (Mihomo's controller does).
        public var device: String?
        public init(name: String, tun: Bool? = nil, mode: ProxyMode? = nil, device: String? = nil) {
            self.name = name; self.tun = tun; self.mode = mode; self.device = device
        }
    }
    public struct Proxy: Codable, Sendable, Equatable {
        public var name: String
        public var mode: ProxyMode?
        /// Its tunnel, when one of its own carries traffic.
        public var interface: String?
        public var issue: ProxyIssue?
        public init(name: String, mode: ProxyMode? = nil, interface: String? = nil, issue: ProxyIssue? = nil) {
            self.name = name; self.mode = mode; self.interface = interface; self.issue = issue
        }
    }

    /// The tunnel of a VPN that carries all traffic (the default route or both halves of IPv4, IPv6 covered).
    public var vpn: String?
    public var vpnName: String?
    public var proxy: Proxy?

    public init(vpn: String? = nil, vpnName: String? = nil, proxy: Proxy? = nil) { self.vpn = vpn; self.vpnName = vpnName; self.proxy = proxy }

    /// A proxy tunnel Kilobat verified: its own tunnel carries traffic, its TUN is on and it isn't in Direct mode.
    public var proxyTunnel: String? { proxy?.issue == nil ? proxy?.interface : nil }

    public func applyProxyEvidence(to policy: inout KillSwitchPolicy, observedAt: Date) {
        policy.proxyTunnel = proxyTunnel
        policy.proxyVerifiedAt = proxyTunnel == nil ? nil : observedAt
        policy.excludedProxyTunnel = proxyTunnel == nil ? proxy?.interface : nil
    }

    /// The tunnel that satisfies `connection`, a VPN first, and whether it is the proxy's.
    public func satisfying(_ connection: KillSwitchConnection) -> (tunnel: String, proxy: Bool)? {
        if connection.acceptsVPN, let vpn { return (vpn, false) }
        if connection.acceptsProxy, let proxyTunnel { return (proxyTunnel, true) }
        return nil
    }

    public static func read(exit: ExitPath, splitCarrier: String?, core: ProxyCore?) -> KillSwitchCarriers {
        var carriers = KillSwitchCarriers()
        let suspectedProxy = core?.device ?? (exit.fakeIP == true ? splitCarrier : nil)
        let vpnListed = !exit.connected.isEmpty || exit.vpnApp != nil
        if let core {
            var proxy = Proxy(name: core.name, mode: core.mode, interface: suspectedProxy)
            if core.mode == .direct { proxy.issue = .direct }
            else if core.tun == false { proxy.issue = .tunOff }
            else if core.device == nil || core.tun == nil || core.mode == nil { proxy.issue = .unverified }
            else if core.device != splitCarrier { proxy.issue = .stale }
            carriers.proxy = proxy
        }
        if exit.killSwitchCarrier, let interface = exit.interface, interface != suspectedProxy,
           !(exit.fakeIP == true && core != nil), !(exit.throughProxy && !vpnListed) {
            carriers.vpn = interface
            carriers.vpnName = exit.connected.count == 1 ? exit.connected[0] : exit.connected.isEmpty ? exit.vpnApp ?? (exit.owner?.proxy == false ? exit.owner?.name : nil) : nil
        }
        return carriers
    }

    /// From the route and VPN list alone, as before proxy tunnels counted: for callers with no process or Kumo reading.
    public init(exit: ExitPath) {
        self = Self.read(exit: exit, splitCarrier: exit.tunnel ? exit.interface : nil, core: exit.throughProxy ? exit.owner.map { ProxyCore(name: $0.app ?? $0.process) } : nil)
    }
}

/// Explicit requirements and proxy-capable defaults enforce immediately. The legacy VPN-only
/// default waits for its first connection after boot.
public struct KillSwitchState: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        /// The setting is off.
        case off
        /// On, but Kilobat Pro isn't active, so nothing is enforced.
        case needsPro
        /// On, but the network filter is off, so nothing can be blocked.
        case needsFilter
        /// On, waiting to see the required connection carry traffic once before it arms.
        case waiting
        /// Armed, and the required connection carries traffic.
        case protected
        /// Armed, the required connection is down, new connections are blocked.
        case blocking
        /// Armed and the required connection is down, but the person allowed traffic for a few minutes.
        case allowed
    }

    public var status: Status
    public var enabled: Bool
    public var allowLAN: Bool
    public var armed: Bool
    /// The required connection carries traffic. Named for the VPN, the only kind before proxy tunnels.
    public var vpnUp: Bool
    /// The name of what carries traffic as required: the VPN's when macOS lists exactly one connected, or the proxy's.
    public var vpnName: String?
    /// The tunnel interface carrying traffic as required, such as utun4.
    public var tunnel: String?
    public var allowedUntil: Date?
    public var filterActive: Bool
    /// What the kill switch waits for.
    public var connection: KillSwitchConnection
    /// The tunnel that satisfies it is a proxy's.
    public var throughProxy: Bool

    /// How long "Allow for 5 minutes" lets traffic through.
    public static let allowMinutes = 5

    public init(status: Status, enabled: Bool, allowLAN: Bool = true, armed: Bool = false, vpnUp: Bool = false, vpnName: String? = nil, tunnel: String? = nil,
                allowedUntil: Date? = nil, filterActive: Bool = false, connection: KillSwitchConnection = .vpn, throughProxy: Bool = false) {
        self.status = status; self.enabled = enabled; self.allowLAN = allowLAN; self.armed = armed; self.vpnUp = vpnUp; self.vpnName = vpnName
        self.tunnel = tunnel; self.allowedUntil = allowedUntil; self.filterActive = filterActive
        self.connection = connection; self.throughProxy = throughProxy
    }

    /// Whether the setting is on for the profile in use.
    public static func enabled(_ preferences: SavedPreferences) -> Bool { preferences.killSwitchEnabled(in: preferences.profile) }
    public static func allowLAN(_ preferences: SavedPreferences) -> Bool { preferences.killSwitchLAN != false }
    /// What the kill switch waits for in the profile in use.
    public static func connection(_ preferences: SavedPreferences) -> KillSwitchConnection { preferences.killSwitchConnection(for: preferences.profile) }
    /// Profiles that set the kill switch apart from the default, in the order they're listed: those that always wait
    /// for a connection, and those that never do.
    public static func overrides(_ preferences: SavedPreferences) -> (required: [NetworkProfile], off: [NetworkProfile]) {
        let profiles = preferences.definedProfiles
        return (profiles.filter { preferences.vpnRequirement(for: $0) == .required }, profiles.filter { preferences.vpnRequirement(for: $0) == .off })
    }

    /// The state for this moment. `armed` comes from `arm`; `exit` is the latest reading of the route and VPN list, and
    /// `carriers` what it makes of that with the process list and the proxy's own status (from `exit` alone when nil).
    public static func evaluate(_ preferences: SavedPreferences, pro: Bool, filterActive: Bool, exit: ExitPath, carriers: KillSwitchCarriers? = nil,
                                armed: Bool, now: Date = Date()) -> KillSwitchState {
        let armed = armed || preferences.vpnRequirement(for: preferences.profile) == .required || connection(preferences).acceptsProxy
        let carriers = carriers ?? KillSwitchCarriers(exit: exit)
        let connection = connection(preferences), satisfied = carriers.satisfying(connection)
        let enabled = enabled(preferences), vpnUp = satisfied != nil
        let until = preferences.killSwitchAllowedUntil.flatMap { $0 > now ? $0 : nil }
        let status: Status = !enabled ? .off : !pro ? .needsPro : !filterActive ? .needsFilter : !armed ? .waiting
            : vpnUp ? .protected : until != nil ? .allowed : .blocking
        let name = satisfied.map { $0.proxy ? carriers.proxy?.name : carriers.vpnName } ?? (connection == .proxy ? nil : exit.vpnName)
        return KillSwitchState(status: status, enabled: enabled, allowLAN: allowLAN(preferences), armed: armed && enabled && pro, vpnUp: vpnUp,
                               vpnName: name, tunnel: satisfied?.tunnel, allowedUntil: status == .allowed ? until : nil, filterActive: filterActive,
                               connection: connection, throughProxy: satisfied?.proxy == true)
    }

    /// The boot session the kill switch was armed in, after this reading: it arms when the required connection carries
    /// traffic with the setting on, stays armed for the rest of that boot, and is forgotten when the setting goes off or the Mac restarts.
    public static func arm(armedBoot: String?, boot: String, enabled: Bool, vpnUp: Bool) -> String? {
        guard enabled else { return nil }
        if armedBoot == boot { return boot }
        return vpnUp ? boot : nil
    }

    /// When this Mac booted, in seconds since 1970. Kept to carry over what older versions saved, and as a fallback.
    public static func bootTime() -> Double {
        var time = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 else { return 0 }
        return Double(time.tv_sec)
    }

    /// This boot, as the kernel names it. Unlike the boot time, it can't move when the clock is set.
    /// Falls back to the boot time when it can't be read, so arming still works.
    public static func bootSession() -> String {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 {
                let value = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !value.isEmpty { return value }
            }
        }
        return String(Int(bootTime()))
    }

    /// What was saved as "armed", in today's terms: a boot session as it is, and a boot time from before sessions
    /// were used only if it is still this boot's, so an update doesn't disarm a kill switch that is on guard.
    public static func armedSession(saved: Any?, boot: String, bootTime: Double) -> String? {
        if let session = saved as? String { return session }
        if let time = saved as? Double, time == bootTime { return boot }
        return nil
    }

    /// How long the monitor trusts a route reading with no change reported. Events (the path monitor and the routing
    /// socket) trigger a read within a second; this only catches what they might miss, such as a VPN app that reports
    /// itself disconnected while its tunnel and routes stay up. The filter checks the tunnel's routes on its own.
    public static let fallbackRead: TimeInterval = 30
    /// The same while a proxy tunnel could satisfy the kill switch: a switch to Direct mode or TUN off changes no route
    /// the events hear, only what the proxy says of itself.
    public static let proxyRead: TimeInterval = 5
    /// Whether the monitor should read the route and VPN list now. A clock set back counts as due.
    public static func readDue(changed: Bool, hasReading: Bool, sinceLast: TimeInterval, fallback: TimeInterval = fallbackRead) -> Bool {
        changed || !hasReading || !(0..<fallback).contains(sinceLast)
    }

    /// Why an armed kill switch stopped enforcing without the person turning it off: Pro ended, or the network
    /// filter went off. Nil for every other change, the setting going off included.
    public static func lapse(wasArmed: Bool, next: KillSwitchState?) -> Status? {
        guard wasArmed, let status = next?.status, status == .needsPro || status == .needsFilter else { return nil }
        return status
    }

    /// What the filter gets. Only an armed kill switch the filter can enforce carries anything.
    public func policy(vpnApps: [String] = []) -> KillSwitchPolicy {
        guard [.protected, .blocking, .allowed].contains(status) else { return KillSwitchPolicy() }
        return KillSwitchPolicy(armed: true, vpnDown: !vpnUp, tunnel: tunnel, allowedUntil: allowedUntil, allowLAN: allowLAN, vpnApps: vpnApps,
                                connection: connection, proxyTunnel: throughProxy ? tunnel : nil)
    }

    /// Whether new connections are being refused now.
    public var blocking: Bool { status == .blocking }
    /// Whether the filter is holding the Mac to the VPN in this state (the states `policy` arms).
    public var enforcing: Bool { [.protected, .blocking, .allowed].contains(status) }

    // MARK: Words

    public var title: String {
        switch (status, connection) {
        case (.off, _): String(localized: "Internet kill switch is off")
        case (.needsPro, _): String(localized: "Internet kill switch needs Kilobat Pro")
        case (.needsFilter, _): String(localized: "Internet kill switch needs the network filter")
        case (.waiting, _): String(localized: "Kill switch waiting for your VPN")
        case (.protected, _): vpnName.map { String(localized: "Kill switch on · \($0) is up") }
            ?? (throughProxy ? String(localized: "Kill switch on · proxy tunnel is up") : String(localized: "Kill switch on · VPN is up"))
        case (.blocking, .vpn): String(localized: "Blocked: VPN is down")
        case (.blocking, .proxy): String(localized: "Blocked: proxy tunnel is down")
        case (.blocking, .either): String(localized: "Blocked: no VPN or proxy tunnel")
        case (.allowed, _): String(localized: "Kill switch paused until \((allowedUntil ?? Date()).formatted(date: .omitted, time: .shortened))")
        }
    }

    public var detail: String {
        switch (status, connection) {
        case (.off, _): String(localized: "Blocks new connections whenever your VPN is down, so nothing leaks over café or hotel Wi-Fi.")
        case (.needsPro, _): String(localized: "The setting is kept, but nothing is blocked without Kilobat Pro.")
        case (.needsFilter, _): String(localized: "Nothing can be blocked while the network filter is off. Turn it on to use the kill switch.")
        case (.waiting, _): String(localized: "It arms the first time your VPN carries all traffic, so turning it on without a VPN never cuts you off.")
        case (.protected, .vpn): String(localized: "If the VPN drops, Kilobat blocks new connections until it’s back.")
        case (.protected, .proxy): String(localized: "If the proxy tunnel drops, or its app switches to Direct mode, Kilobat blocks new connections until it’s back.")
        case (.protected, .either): String(localized: "If it drops, Kilobat blocks new connections until a VPN or proxy tunnel is back.")
        case (.blocking, .vpn):
            allowLAN ? String(localized: "Reconnect your VPN. Until it’s back, only your VPN app, network login pages, Kilobat and the local network can connect.")
                : String(localized: "Reconnect your VPN. Until it’s back, only your VPN app, network login pages and Kilobat can connect.")
        case (.blocking, _):
            allowLAN ? String(localized: "Turn on your proxy’s TUN mode in Rule or Global mode, or connect a VPN if it counts. Until then, only VPN apps, network login pages, Kilobat and the local network can connect.")
                : String(localized: "Turn on your proxy’s TUN mode in Rule or Global mode, or connect a VPN if it counts. Until then, only VPN apps, network login pages and Kilobat can connect.")
        case (.allowed, .vpn): String(localized: "Traffic flows without the VPN until then. If it’s still down, Kilobat blocks again.")
        case (.allowed, _): String(localized: "Traffic flows without a VPN or proxy tunnel until then. If it’s still down, Kilobat blocks again.")
        }
    }

    /// One line on what is connected against what `connection` needs, for Settings: "Kumo connected · Rule mode allows
    /// direct connections", "Waiting for a VPN · Kumo is a proxy tunnel". Nil without a reading. `ok` is whether the
    /// requirement is met.
    public static func connectionLine(_ connection: KillSwitchConnection, carriers: KillSwitchCarriers?) -> (text: String, ok: Bool)? {
        guard let carriers else { return nil }
        if let satisfied = carriers.satisfying(connection) {
            guard satisfied.proxy, let proxy = carriers.proxy else {
                return (carriers.vpnName.map { String(localized: "\($0) connected", comment: "Kill switch status: a VPN or proxy app by name is connected") }
                        ?? String(localized: "VPN connected", comment: "Kill switch status"), true)
            }
            let name = String(localized: "\(proxy.name) connected", comment: "Kill switch status: a VPN or proxy app by name is connected")
            return (proxy.mode == .rule ? name + " · " + String(localized: "Rule mode allows direct connections", comment: "Kill switch status: the proxy's Rule mode lets some traffic go directly by design") : name, true)
        }
        let waiting = switch connection {
        case .vpn: String(localized: "Waiting for a VPN", comment: "Kill switch status")
        case .proxy: String(localized: "Waiting for a proxy tunnel", comment: "Kill switch status")
        case .either: String(localized: "Waiting for a VPN or proxy tunnel", comment: "Kill switch status")
        }
        var reason: String?
        if let proxy = carriers.proxy {
            switch proxy.issue {
            case nil where connection == .vpn: reason = String(localized: "\(proxy.name) is a proxy tunnel", comment: "Kill switch status: why a running proxy such as Kumo doesn't count as a VPN")
            case .direct?: reason = String(localized: "\(proxy.name) is in Direct mode", comment: "Kill switch status: the proxy app sends everything directly")
            case .tunOff? where connection != .vpn: reason = String(localized: "\(proxy.name)’s TUN mode is off", comment: "Kill switch status: the proxy only works as a system proxy")
            case .stale? where connection != .vpn: reason = String(localized: "\(proxy.name)’s tunnel isn’t carrying traffic", comment: "Kill switch status: the proxy says its TUN is on, but no tunnel of its own routes traffic")
            default: break
            }
        }
        if reason == nil, connection == .proxy, carriers.vpn != nil, let name = carriers.vpnName {
            reason = String(localized: "\(name) is a VPN", comment: "Kill switch status: why a VPN doesn't count as a proxy tunnel")
        }
        return (reason.map { waiting + " · " + $0 } ?? waiting, false)
    }

    /// For `kilobat vpn --json`, `conditions` and MCP. `state` is null when only the saved setting is known.
    public static func json(_ state: KillSwitchState?, preferences: SavedPreferences?) -> [String: Any] {
        let preferences = preferences ?? SavedPreferences()
        guard let state else {
            return ["enabled": enabled(preferences), "allowLAN": allowLAN(preferences), "state": NSNull(), "armed": NSNull(), "vpnUp": NSNull(), "allowedUntil": NSNull(),
                    "filterActive": NSNull(), "summary": enabled(preferences) ? "On. Open the Kilobat app to see whether it is armed; it watches the VPN and tells the filter." : "Off."]
        }
        return ["enabled": state.enabled, "allowLAN": state.allowLAN, "state": state.status.rawValue, "armed": state.armed, "vpnUp": state.vpnUp,
                "allowedUntil": state.allowedUntil.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(), "filterActive": state.filterActive,
                "summary": state.title + ". " + state.detail]
    }

    /// One line for `kilobat vpn` and `kilobat conditions`, from `json`.
    public static func line(_ value: [String: Any]) -> String {
        let enabled = value["enabled"] as? Bool == true
        guard let state = value["state"] as? String else { return enabled ? "on · open the Kilobat app to see whether it is armed" : "off · kilobat settings kill-switch on" }
        let words = ["off": "off · kilobat settings kill-switch on", "needsPro": "on, but it needs Kilobat Pro", "needsFilter": "on, but the network filter is off",
                     "waiting": "on · arms the first time the required connection carries traffic", "protected": "on · armed, the required connection is up",
                     "blocking": "BLOCKING · the required connection is down; new connections wait until it’s back", "allowed": "paused"]
        var line = words[state] ?? state
        if state == "allowed", let until = (value["allowedUntil"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) {
            line += " until " + until.formatted(date: .omitted, time: .shortened)
        }
        if enabled, ["waiting", "protected", "blocking", "allowed"].contains(state) { line += value["allowLAN"] as? Bool == false ? " · local network blocked too" : " · local network allowed" }
        return line
    }

    /// The limits, worded the same in Settings, the CLI and the docs.
    public static let limits = String(localized: "Open connections are closed and new ones blocked; one opened before Kilobat’s filter last started can’t be closed, though most die with the tunnel they used. If Kilobat quits, the filter keeps the last state it got and still blocks when the VPN’s tunnel goes away: open Kilobat to allow traffic or turn this off.")
    public static let settingsLimits = String(localized: "Kilobat can’t close connections opened before the filter last started. If you quit Kilobat, the filter keeps its last setting. Open Kilobat to allow traffic or turn the kill switch off.")
}

extension KillSwitchConnection {
    public var title: String {
        switch self {
        case .vpn: String(localized: "VPN only", comment: "Kill switch: required connection")
        case .proxy: String(localized: "Proxy tunnel only", comment: "Kill switch: required connection")
        case .either: String(localized: "VPN or proxy tunnel", comment: "Kill switch: required connection; either one is enough")
        }
    }
    public var explanation: String {
        switch self {
        case .vpn: String(localized: "Internet access requires a VPN.", comment: "Kill switch explanation")
        case .proxy: String(localized: "Internet access requires a proxy tunnel.", comment: "Kill switch explanation")
        case .either: String(localized: "Internet access requires a VPN or a proxy tunnel.", comment: "Kill switch explanation")
        }
    }
    public static let offExplanation = String(localized: "Apps connect with or without a VPN or proxy tunnel.", comment: "Kill switch explanation: it is off")
}
