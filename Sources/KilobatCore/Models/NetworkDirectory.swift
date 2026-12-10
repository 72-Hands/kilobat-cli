import Foundation

/// One network in Settings › Networks' list: what kind it is, whether it costs data, and its budget, for the icon and
/// the one-line subtitle ("Home · unlimited", "Hotspot · metered").
public struct NetworkListing: Identifiable, Equatable, Sendable {
    /// What the network is to the person, most telling first: a running data pack says more than a hotspot, a hotspot
    /// more than home.
    public enum Role: String, Sendable, CaseIterable {
        case pack, hotspot, metered, home, signIn, other
    }
    public let id: String
    public var name: String
    /// The network the Mac is on now.
    public var current: Bool
    public var role: Role
    public var metered: Bool
    /// The repeating budget in GB, when it has one that isn't off.
    public var budgetGB: Double?
    /// The running data pack's name, for `.pack`.
    public var packName: String?
    /// When Kilobat last counted data on it; nil when it never did or it's the current one.
    public var lastSeen: Date?

    public init(id: String, name: String, current: Bool = false, role: Role = .other, metered: Bool = false, budgetGB: Double? = nil,
                packName: String? = nil, lastSeen: Date? = nil) {
        self.id = id; self.name = name; self.current = current; self.role = role; self.metered = metered; self.budgetGB = budgetGB
        self.packName = packName; self.lastSeen = lastSeen
    }

    public var roleTitle: String {
        switch role {
        case .pack: String(localized: "Data pack", comment: "Settings › Networks: a network on a prepaid data pack")
        case .hotspot: String(localized: "Hotspot", comment: "Settings › Networks: a phone's hotspot")
        case .metered: String(localized: "Metered", comment: "Settings › Networks: a network whose data costs")
        case .home: String(localized: "Home", comment: "Settings › Networks: the person's home network")
        case .signIn: String(localized: "Sign-in", comment: "Settings › Networks: public Wi-Fi with a sign-in page, such as a hotel's")
        case .other: String(localized: "Network", comment: "Settings › Networks: a network with nothing special about it")
        }
    }

    /// "Home · unlimited", "Hotspot · metered", "Home · 50 GB budget", "Data pack · Portugal eSIM".
    public var subtitle: String {
        let second: String?
        if role == .pack {
            second = packName
        } else if let budgetGB {
            second = String(localized: "\(budgetGB.formatted(.number.precision(.fractionLength(0...2)))) GB budget", comment: "Settings › Networks subtitle: the network's data budget, such as “50 GB budget”")
        } else if role == .metered {
            second = nil
        } else {
            second = metered ? String(localized: "metered", comment: "Settings › Networks subtitle, after the kind of network: its data costs")
                             : String(localized: "unlimited", comment: "Settings › Networks subtitle, after the kind of network: no budget and its data doesn't cost")
        }
        return [roleTitle, second].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Every network Kilobat knows, for Settings › Networks: the current one first, then the most recently used.
public enum NetworkDirectory {
    /// What the app knows about networks beyond the traffic store, by network key.
    public struct Facts: Sendable {
        public var home: Set<String> = []
        public var hotspots: Set<String> = []
        public var signIn: Set<String> = []
        /// Names for networks known elsewhere (Devices, sign-in pages), used when history has none.
        public var names: [String: String] = [:]
        public init(home: Set<String> = [], hotspots: Set<String> = [], signIn: Set<String> = [], names: [String: String] = [:]) {
            self.home = home; self.hotspots = hotspots; self.signIn = signIn; self.names = names
        }
    }

    /// The role a network gets from what's known about it.
    public static func role(pack: Bool, hotspot: Bool, metered: Bool, home: Bool, signIn: Bool) -> NetworkListing.Role {
        if pack { return .pack }
        if hotspot { return .hotspot }
        if home { return .home }
        if metered { return .metered }
        if signIn { return .signIn }
        return .other
    }

    /// Orders listings: the current network first, then the most recently used, then by name.
    public static func sorted(_ listings: [NetworkListing]) -> [NetworkListing] {
        listings.sorted { a, b in
            if a.current != b.current { return a.current }
            switch (a.lastSeen, b.lastSeen) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
    }
}

/// The main window's quiet network chip beside the profile: the Wi-Fi name, or how the Mac is connected when there is
/// no name to show ("iPhone hotspot · metered", "Ethernet", "Wi-Fi · via VPN"). Amber only when the network is metered
/// or its budget or data pack is running low.
public struct NetworkChipLabel: Equatable, Sendable {
    /// "Hide network name in the window": the chip says "Wi-Fi" instead of the name, for screenshots and screen sharing.
    public static let hideNameKey = "window.hideNetworkName"
    /// A budget or pack this far used counts as running low.
    public static let lowFraction = 0.8

    public enum Link: Equatable, Sendable { case wifi, hotspot(HotspotKind), ethernet, offline }

    public var text: String
    public var link: Link
    /// Metered, or a budget or pack running low.
    public var warns: Bool
    public var accessibility: String

    public init(connected: Bool, ssid: String?, wired: Bool, hotspot: HotspotKind?, metered: Bool, vpn: Bool, low: Bool, hideName: Bool) {
        let meteredWord = String(localized: "metered", comment: "Settings › Networks subtitle, after the kind of network: its data costs")
        let wifi = String(localized: "Wi-Fi")
        var base: String, showsMetered = false
        if !connected {
            link = .offline; base = String(localized: "Offline")
        } else if let hotspot, hotspot != .metered {
            link = .hotspot(hotspot); base = hotspot.title; showsMetered = metered
        } else if wired {
            link = .ethernet; base = String(localized: "Ethernet")
        } else if let ssid, !ssid.isEmpty, !hideName {
            link = .wifi; base = ssid
        } else {
            // Unknown, or a name macOS or the person hides: "Wi-Fi" only.
            link = .wifi; base = wifi
        }
        let via = connected && vpn ? String(localized: "via VPN", comment: "Network chip: traffic goes through a VPN, as in “Wi-Fi · via VPN”") : nil
        text = [base, showsMetered ? meteredWord : nil, via].compactMap { $0 }.joined(separator: " · ")
        warns = connected && (metered || low)
        let parts = [base, metered && connected ? meteredWord : nil, via,
                     low && connected ? String(localized: "data running low", comment: "Network chip, for VoiceOver: the budget or data pack is nearly used up") : nil].compactMap { $0 }
        accessibility = String(localized: "Network: \(parts.joined(separator: ", "))", comment: "Network chip, for VoiceOver; the argument is like “Home Wi-Fi, metered”")
    }
}
