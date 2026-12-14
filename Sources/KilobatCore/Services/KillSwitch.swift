import Foundation
import Darwin

/// What the kill switch holds the Mac to: a VPN, a proxy's TUN (mihomo started by Kumo, sing-box, Surge), or either.
/// A VPN is the default, so a setting saved before proxy tunnels counted keeps meaning what it did.
public enum KillSwitchConnection: String, Codable, CaseIterable, Sendable {
    case vpn, proxy, either

    public var acceptsVPN: Bool { self != .proxy }
    public var acceptsProxy: Bool { self != .vpn }
}

/// The Internet kill switch as the filter enforces it: while it is armed and the required connection (a VPN, a proxy
/// tunnel, or either) is down, new connections are refused except what the VPN needs to come back (its own app,
/// helpers and network extension, Apple's networking services, the captive-portal login), Kilobat, and, when allowed,
/// the local network. Compiled into the filter as well, so it uses nothing beyond Foundation and the policy evaluator.
public struct KillSwitchPolicy: Sendable, Equatable {
    public var armed = false
    /// The app saw the required connection down. Named for the VPN, which was the only kind before proxy tunnels.
    public var vpnDown = false
    /// The tunnel interface the app last saw carrying traffic as required, such as utun4. The filter blocks on its own
    /// when that interface goes away or stops carrying traffic, before the app reacts and while it is closed.
    public var tunnel: String?
    /// "Allow for 5 minutes": until then nothing is blocked for the VPN. The filter checks the time itself.
    public var allowedUntil: Date?
    /// The local network (printers, file shares, AirPlay) stays reachable while the VPN is down.
    public var allowLAN = true
    /// Signing identifiers of the VPN apps macOS has configurations for (`scutil --nc list`), beyond the known ones.
    public var vpnApps: [String] = []
    public var connection: KillSwitchConnection = .vpn
    /// The tunnel the app last verified as a proxy's TUN in a mode that proxies (not Direct). It never counts as a VPN,
    /// its routes may be narrower than the default (a fan of /1 to /8 routes), and IPv6 it doesn't carry is refused.
    public var proxyTunnel: String?
    /// A known proxy interface in Direct mode or without a current controller reading.
    /// It cannot satisfy a profile by being mistaken for a VPN.
    public var excludedProxyTunnel: String?
    /// A mode change need not remove the interface. Never keep using the last
    /// positive reading indefinitely after the monitor stops.
    public var proxyVerifiedAt: Date?
    public static let proxyLifetime: TimeInterval = 20

    public init(armed: Bool = false, vpnDown: Bool = false, tunnel: String? = nil, allowedUntil: Date? = nil, allowLAN: Bool = true, vpnApps: [String] = [],
                connection: KillSwitchConnection = .vpn, proxyTunnel: String? = nil, excludedProxyTunnel: String? = nil, proxyVerifiedAt: Date? = nil) {
        self.armed = armed; self.vpnDown = vpnDown; self.tunnel = tunnel; self.allowedUntil = allowedUntil; self.allowLAN = allowLAN; self.vpnApps = vpnApps
        self.connection = connection; self.proxyTunnel = proxyTunnel; self.excludedProxyTunnel = excludedProxyTunnel
        self.proxyVerifiedAt = proxyVerifiedAt
    }

    /// From the filter's vendor configuration; a missing entry is a kill switch that is off.
    public init(_ configuration: [String: Any]?) {
        guard let configuration else { return }
        armed = configuration["armed"] as? Bool == true
        vpnDown = configuration["vpnDown"] as? Bool == true
        tunnel = (configuration["tunnel"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        allowedUntil = (configuration["allowedUntil"] as? Double).map { Date(timeIntervalSince1970: $0) }
        allowLAN = configuration["allowLAN"] as? Bool ?? true
        vpnApps = configuration["vpnApps"] as? [String] ?? []
        connection = (configuration["connection"] as? String).flatMap(KillSwitchConnection.init(rawValue:)) ?? .vpn
        proxyVerifiedAt = (configuration["proxyVerifiedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        excludedProxyTunnel = configuration["excludedProxyTunnel"] as? String
        proxyTunnel = (configuration["proxyTunnel"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What `FilterController` saves for the filter. Only an armed kill switch carries anything.
    public var configuration: [String: Any] {
        guard armed else { return ["armed": false] }
        var value: [String: Any] = ["armed": true, "vpnDown": vpnDown, "allowLAN": allowLAN, "vpnApps": vpnApps.sorted()]
        if let tunnel { value["tunnel"] = tunnel }
        if let allowedUntil { value["allowedUntil"] = allowedUntil.timeIntervalSince1970 }
        if connection != .vpn { value["connection"] = connection.rawValue }
        if let proxyVerifiedAt { value["proxyVerifiedAt"] = proxyVerifiedAt.timeIntervalSince1970 }
        if let excludedProxyTunnel { value["excludedProxyTunnel"] = excludedProxyTunnel }
        if let proxyTunnel { value["proxyTunnel"] = proxyTunnel }
        return value
    }

    public var proxyCoversIPv6 = false
    /// The tunnel that satisfies the kill switch now is the proxy's.
    public var throughProxy: Bool { tunnel != nil && tunnel == proxyTunnel }

    /// Whether new connections are refused now. `tunnelUp` asks whether an interface still exists and is up; the
    /// filter passes a real check, everything else trusts the app's reading.
    public func blocks(now: Date = Date(), tunnelUp: (String) -> Bool = { _ in true }) -> Bool {
        guard armed else { return false }
        if let allowedUntil, allowedUntil > now { return false }
        if vpnDown { return true }
        if throughProxy {
            guard let proxyVerifiedAt, (0..<Self.proxyLifetime).contains(now.timeIntervalSince(proxyVerifiedAt)) else { return true }
        }
        if let tunnel, !tunnelUp(tunnel) { return true }
        return false
    }

    /// When "allow for 5 minutes" ends, while it holds off a kill switch that would otherwise block now.
    public func pausedUntil(now: Date = Date(), tunnelUp: (String) -> Bool = { _ in true }) -> Date? {
        guard armed, let allowedUntil, allowedUntil > now else { return nil }
        return vpnDown || tunnel.map({ !tunnelUp($0) }) == true ? allowedUntil : nil
    }

    /// A proxy tunnel holds the kill switch open, but it doesn't carry IPv6, and this flow goes to a global IPv6
    /// address: it would leave outside the proxy, so it is refused. Apps fall back to IPv4, which the tunnel carries.
    /// The proxy core's own connections are its transport and go through; so do the exemptions while blocking.
    public func blocksOutsideProxy(_ flow: FilterPolicy.Flow, now: Date = Date(), tunnelUp: (String) -> Bool = { _ in true }, appleSigned: () -> Bool = { false }) -> Bool {
        guard ipv6OutsideProxy(now: now, tunnelUp: tunnelUp), let bytes = (flow.address ?? flow.host).flatMap(AddressRange.parse), bytes.count == 16,
              !Self.isLocal(bytes), !(bytes[0] == 0 && bytes[1] == 0) else { return false }
        return !Self.proxyCore(flow) && exemption(flow, appleSigned: appleSigned) == nil
    }

    public func ipv6OutsideProxy(now: Date = Date(), tunnelUp: (String) -> Bool) -> Bool {
        armed && throughProxy && (allowedUntil ?? .distantPast) <= now && !blocks(now: now, tunnelUp: tunnelUp) && !proxyCoversIPv6
    }

    static func proxyCore(_ flow: FilterPolicy.Flow) -> Bool {
        proxyProcesses.contains(flow.process) || [flow.app, flow.via].compactMap { $0 }.contains { app in proxyIdentifiers.contains { app.hasPrefix($0) } }
    }
    /// Executables of proxy cores that run a TUN.
    public static let proxyProcesses: Set<String> = ["mihomo", "verge-mihomo", "verge-mihomo-alpha", "clash-meta", "clash", "sing-box", "FlClashCore", "xray", "v2ray", "hysteria", "tuic-client", "tun2socks"]
    static let proxyIdentifiers = ["io.kumo.", "com.nssurge.", "com.west2online.ClashX", "com.metacubex.ClashX", "io.nekohasekai.sfavt"]

    /// Why a connection still goes through while the kill switch blocks.
    public enum Exemption: Sendable, Equatable {
        case kilobat
        /// The VPN app, a helper or its network extension; carries the name that matched.
        case vpnApp(String)
        /// An Apple service networking needs: DNS, DHCP, certificate checks, the captive-portal login, built-in VPNs.
        case appleNetworking(String)
        /// A device on the local network, or DHCP.
        case localNetwork
    }

    /// The exemption for a flow, if any. Apple services count only when `appleSigned` confirms the signature, so
    /// another binary can't borrow their names. A third-party identifier can be copied by any app; the kill switch
    /// stops leaks from ordinary apps, it isn't a wall against malware.
    public func exemption(_ flow: FilterPolicy.Flow, appleSigned: () -> Bool = { false }) -> Exemption? {
        let names = [flow.app, flow.via].compactMap { $0 }
        if names.contains(where: Self.kilobat.contains) { return .kilobat }
        if let name = names.first(where: { Self.vpnApp($0, configured: vpnApps) }) { return .vpnApp(name) }
        if Self.vpnProcesses.contains(flow.process) { return .vpnApp(flow.process) }
        if let name = names.first(where: Self.appleNetworking), appleSigned() { return .appleNetworking(name) }
        if allowLAN, Self.isLocal(host: flow.host, address: flow.address) { return .localNetwork }
        return nil
    }

    // MARK: Who may connect

    static let kilobat: Set<String> = ["co.seifi.kilobat", "co.seifi.kilobat.cli", "kilobat"]

    /// Signing identifier prefixes of VPN apps, their helpers and network extensions, as their developers ship them.
    public static let vpnIdentifiers = [
        "com.wireguard.", "io.tailscale.", "net.mullvad.", "com.nordvpn.", "ch.protonvpn.", "ch.protonmail.vpn",
        "com.expressvpn.", "com.surfshark.", "com.cisco.anyconnect", "com.cisco.secureclient", "com.cisco.Cisco-AnyConnect",
        "com.paloaltonetworks.", "org.openvpn.", "net.openvpn.", "net.tunnelblick.", "com.privateinternetaccess.",
        "com.windscribe.", "com.cloudflare.1dot1dot1dot1", "net.ivpn.", "com.fortinet.", "net.pulsesecure.", "com.zscaler.",
        "com.sparklabs.", "com.astrill.", "com.cyberghost", "com.anchorfree.", "com.tunnelbear.", "org.outline.", "com.zerotier.",
    ]
    /// Executables VPNs run under names of their own, often signed without a developer identifier.
    public static let vpnProcesses: Set<String> = [
        "wireguard-go", "openvpn", "openconnect", "tailscaled", "mullvad-daemon", "vpnagentd", "PanGPS", "PanGPA",
        "nordvpnd", "expressvpnd", "pia-daemon", "charon",
    ]
    /// Apple's own services networking depends on, matched only when Apple signed them.
    static let appleServices: Set<String> = [
        "com.apple.mDNSResponder", "com.apple.trustd", "com.apple.configd", "com.apple.captiveagent", "com.apple.CaptiveNetworkAssistant",
        "com.apple.nesessionmanager", "com.apple.neagent", "com.apple.nehelper", "com.apple.racoon", "com.apple.pppd",
    ]

    static func vpnApp(_ identifier: String, configured: [String]) -> Bool {
        vpnIdentifiers.contains { identifier.hasPrefix($0) || identifier == $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            || configured.contains { identifier == $0 || identifier.hasPrefix($0 + ".") }
    }
    static func appleNetworking(_ identifier: String) -> Bool {
        appleServices.contains(identifier) || identifier.hasPrefix("com.apple.NetworkExtension.")
    }

    /// The local network: private and link-local addresses, multicast and broadcast, and .local names. Carrier-grade
    /// NAT space (100.64/10) isn't local: Tailscale and some carriers use it for addresses beyond this network.
    public static func isLocal(host: String?, address: String?) -> Bool {
        if let bytes = address.flatMap(AddressRange.parse) { return isLocal(bytes) }
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !host.isEmpty else { return false }
        if let bytes = AddressRange.parse(host) { return isLocal(bytes) }
        return host.hasSuffix(".local")
    }
    static func isLocal(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            return bytes[0] == 10 || (bytes[0] == 172 && bytes[1] & 0xF0 == 16) || (bytes[0] == 192 && bytes[1] == 168)
                || (bytes[0] == 169 && bytes[1] == 254) || bytes[0] >= 224
        }
        return (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) || bytes[0] & 0xFE == 0xFC || bytes[0] == 0xFF
    }

    /// Configured VPN apps from `scutil --nc list`: `* (Disconnected) 3B… VPN (io.tailscale.ipn.macsys) "Tailscale" [VPN:…]`.
    /// Apple's own VPN types (IKEv2, L2TP) have no app of their own and are left out.
    public static func configuredApps(_ output: String) -> [String] {
        var apps: [String] = []
        for line in output.split(separator: "\n") {
            guard let match = line.range(of: #"VPN \(([A-Za-z0-9.\-]+)\)"#, options: .regularExpression) else { continue }
            let id = line[match].dropFirst(5).dropLast()
            if !id.hasPrefix("com.apple."), !apps.contains(String(id)) { apps.append(String(id)) }
        }
        return apps
    }

    /// An up interface is insufficient if the tunnel's routes disappeared. A tunnel can carry IPv4
    /// with one default route or with both halves of the address space overriding a physical default.
    public static func ipv4Covered(tunnel: String) -> Bool {
        let tunnelIndex = if_nametoindex(tunnel)
        guard tunnelIndex != 0, let routes = ipv4Routes() else { return false }
        return ipv4Covered(routes: routes, tunnel: tunnelIndex)
    }

    /// The kernel's unscoped, up IPv4 routes; nil when the table can't be read or parsed, which callers treat as "not covered".
    static func ipv4Routes() -> [(destination: UInt32, mask: UInt32, interface: UInt32)]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP2, 0]
        let count = UInt32(mib.count)
        var size = 0
        guard sysctl(&mib, count, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += 4096
        var table = Data(count: size)
        guard table.withUnsafeMutableBytes({ sysctl(&mib, count, $0.baseAddress, &size, nil, 0) }) == 0 else { return nil }
        return table.withUnsafeBytes { bytes -> [(destination: UInt32, mask: UInt32, interface: UInt32)]? in
            var offset = 0
            var routes: [(destination: UInt32, mask: UInt32, interface: UInt32)] = []
            let headerSize = MemoryLayout<rt_msghdr2>.size
            while offset + headerSize <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: rt_msghdr2.self)
                let end = offset + Int(header.rtm_msglen)
                var cursor = offset + headerSize
                guard end > cursor, end <= size else { return nil }
                offset = end
                guard header.rtm_flags & (RTF_UP | RTF_IFSCOPE | RTF_REJECT | RTF_BLACKHOLE) == RTF_UP,
                      header.rtm_addrs & RTA_DST != 0 else { continue }
                var destination: UInt32?, mask: UInt32?
                for field in 0..<Int(RTAX_MAX) where header.rtm_addrs & (1 << field) != 0 {
                    guard cursor + 2 <= end else { return nil }
                    let length = Int(bytes[cursor])
                    guard cursor + length <= end else { return nil }
                    if field == Int(RTAX_DST), length >= 8, bytes[cursor + 1] == UInt8(AF_INET) {
                        destination = bytes.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self).bigEndian
                    }
                    if field == Int(RTAX_NETMASK) {
                        var value: UInt32 = 0
                        for i in 0..<4 {
                            value <<= 8
                            if 4 + i < length { value |= UInt32(bytes[cursor + 4 + i]) }
                        }
                        mask = value
                    }
                    cursor += max(4, (length + 3) & ~3)
                }
                if let destination, let mask {
                    routes.append((destination, mask, UInt32(header.rtm_index)))
                }
            }
            return offset == size ? routes : nil
        }
    }

    static func ipv4Covered(routes: [(destination: UInt32, mask: UInt32, interface: UInt32)], tunnel: UInt32) -> Bool {
        let half: UInt32 = 0x8000_0000
        let defaults = routes.filter { $0.destination == 0 && $0.mask == 0 }
        return [UInt32(0), half].allSatisfy { destination in
            let halves = routes.filter { $0.destination == destination && $0.mask == half }
            let covering = halves.isEmpty ? defaults : halves
            return !covering.isEmpty && covering.allSatisfy { $0.interface == tunnel }
        }
    }

    /// The one interface that carries all of IPv4 by the rule above, or nil when the halves disagree or aren't covered.
    /// Defined through that rule on purpose: the app can then never name a carrier the filter would reject.
    static func ipv4Carrier(routes: [(destination: UInt32, mask: UInt32, interface: UInt32)]) -> UInt32? {
        let candidates = Set(routes.filter { ($0.destination == 0 && $0.mask == 0) || $0.mask == 0x8000_0000 }.map { $0.interface })
        return candidates.first { ipv4Covered(routes: routes, tunnel: $0) }
    }
    /// Its name, such as utun4 or en0, read from the kernel now.
    public static func ipv4CarrierName() -> String? {
        guard let routes = ipv4Routes(), let index = ipv4Carrier(routes: routes) else { return nil }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(index, &name) != nil else { return nil }
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// A proxy's TUN (mihomo with auto-route, sing-box) often leaves the default route on Wi-Fi and adds a fan of
    /// narrower routes through its utun (1/8, 2/7, 4/6 … 128.0/1). Whether `tunnel` carries IPv4 by that looser rule:
    /// both well-known resolvers go through it by a broad route, and so do most public /8s. Only a proxy tunnel the
    /// app verified is judged this way; a VPN still needs the default route or both halves.
    public static func ipv4Carried(tunnel: String) -> Bool {
        let tunnelIndex = if_nametoindex(tunnel)
        guard tunnelIndex != 0, let routes = ipv4Routes() else { return false }
        return ipv4Carried(routes: routes, tunnel: tunnelIndex)
    }

    static let publicSamples: [UInt32] = (1...223).compactMap { first -> UInt32? in
        [10, 127].contains(first) ? nil : UInt32(first) << 24 | 0x5A_5A5A
    }
    static let resolverProbes: [UInt32] = [0x0101_0101, 0x0808_0808]

    static func ipv4Carried(routes: [(destination: UInt32, mask: UInt32, interface: UInt32)], tunnel: UInt32) -> Bool {
        func route(_ address: UInt32) -> (interface: UInt32, length: Int)? {
            var best = -1, interfaces = Set<UInt32>()
            for route in routes where address & route.mask == route.destination & route.mask {
                let length = route.mask.nonzeroBitCount
                if length > best { best = length; interfaces = [route.interface] } else if length == best { interfaces.insert(route.interface) }
            }
            return best >= 0 && interfaces.count == 1 ? (interfaces.first!, best) : nil
        }
        guard resolverProbes.allSatisfy({ route($0).map { $0.interface == tunnel && $0.length <= 16 } == true }) else { return false }
        let carried = publicSamples.filter { route($0)?.interface == tunnel }.count
        return carried * 2 >= publicSamples.count
    }

    /// The tunnel that carries IPv4 by the looser rule above, read from the kernel now: the app names a proxy's
    /// tunnel through the very rule the filter checks it by.
    public static func ipv4SplitCarrierName() -> String? {
        guard let routes = ipv4Routes() else { return nil }
        for index in Set(routes.map(\.interface)) where ipv4Carried(routes: routes, tunnel: index) {
            var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            guard if_indextoname(index, &name) != nil else { continue }
            let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if isTunnelInterface(text) { return text }
        }
        return nil
    }

    /// Fail closed if the kernel has an unscoped IPv6 default or global-unicast override outside a tunnel,
    /// or if the route table cannot be read. Reject/blackhole routes do not leak; split-default routes
    /// (`::/1` + `8000::/1` or `2000::/3`) on tunnel interfaces override a physical `::/0`.
    public static func ipv6Covered() -> Bool {
        guard let routes = ipv6Routes() else { return false }
        return ipv6Covered(routes: routes)
    }

    public static func ipv6Covered(by tunnel: String) -> Bool {
        guard let routes = ipv6Routes() else { return false }
        return ipv6Covered(routes: routes, required: tunnel)
    }

    static func ipv6Routes() -> [(destination: [UInt8], prefix: Int, interface: String)]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET6, NET_RT_DUMP2, 0]
        let mibCount = UInt32(mib.count)
        var size = 0
        guard sysctl(&mib, mibCount, nil, &size, nil, 0) == 0 else { return nil }
        if size == 0 { return [] }
        size += 4096
        var table = Data(count: size)
        guard table.withUnsafeMutableBytes({ sysctl(&mib, mibCount, $0.baseAddress, &size, nil, 0) }) == 0 else { return nil }
        return table.withUnsafeBytes { bytes -> [(destination: [UInt8], prefix: Int, interface: String)]? in
            var offset = 0
            var routes: [(destination: [UInt8], prefix: Int, interface: String)] = []
            let headerSize = MemoryLayout<rt_msghdr2>.size
            while offset + headerSize <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: rt_msghdr2.self)
                let end = offset + Int(header.rtm_msglen)
                var cursor = offset + headerSize
                guard end > cursor, end <= size else { return nil }
                offset = end
                guard header.rtm_flags & (RTF_UP | RTF_IFSCOPE | RTF_REJECT | RTF_BLACKHOLE) == RTF_UP,
                      header.rtm_addrs & RTA_DST != 0 else { continue }
                var destination: [UInt8]?, prefix: Int?
                for field in 0..<Int(RTAX_MAX) where header.rtm_addrs & (1 << field) != 0 {
                    guard cursor + 2 <= end else { return nil }
                    let length = Int(bytes[cursor])
                    guard cursor + length <= end else { return nil }
                    if field == Int(RTAX_DST), length >= MemoryLayout<sockaddr_in6>.size, bytes[cursor + 1] == UInt8(AF_INET6) {
                        let address = bytes.loadUnaligned(fromByteOffset: cursor, as: sockaddr_in6.self)
                        var ip = address.sin6_addr
                        destination = withUnsafeBytes(of: &ip) { Array($0) }
                    }
                    if field == Int(RTAX_NETMASK) {
                        var mask = [UInt8](repeating: 0, count: 16)
                        for i in 0..<16 where 8 + i < length { mask[i] = bytes[cursor + 8 + i] }
                        guard let parsed = ipv6PrefixLength(mask) else { return nil }
                        prefix = parsed
                    }
                    cursor += max(4, (length + 3) & ~3)
                }
                guard let destination else { continue }
                let bits = prefix ?? ((header.rtm_flags & RTF_HOST) != 0 ? 128 : 0)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(header.rtm_index), &name) != nil else { return nil }
                let interface = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                routes.append((destination, bits, interface))
            }
            return offset == size ? routes : nil
        }
    }

    private static func ipv6PrefixLength(_ mask: [UInt8]) -> Int? {
        var bits = 0, ended = false
        for byte in mask {
            if byte == 0xFF, !ended { bits += 8; continue }
            for shift in stride(from: 7, through: 0, by: -1) {
                let set = (byte & (1 << shift)) != 0
                if set {
                    if ended { return nil }
                    bits += 1
                } else { ended = true }
            }
        }
        return bits
    }

    static func isTunnelInterface(_ interface: String) -> Bool {
        ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: interface.hasPrefix)
    }

    static func ipv6Covered(routes: [(destination: [UInt8], prefix: Int, interface: String)], required: String? = nil) -> Bool {
        func covers(_ name: String) -> Bool { required.map { $0 == name } ?? isTunnelInterface(name) }
        let zero = [UInt8](repeating: 0, count: 16)
        let upperHalf: [UInt8] = [0x80] + [UInt8](repeating: 0, count: 15)
        let globalUnicast: [UInt8] = [0x20] + [UInt8](repeating: 0, count: 15)
        func matches(_ route: (destination: [UInt8], prefix: Int, interface: String), _ target: [UInt8], _ prefix: Int) -> Bool {
            route.prefix == prefix && route.destination == target
        }
        let defaults = routes.filter { matches($0, zero, 0) }
        let lowHalf = routes.filter { matches($0, zero, 1) }
        let highHalf = routes.filter { matches($0, upperHalf, 1) }
        let global = routes.filter { matches($0, globalUnicast, 3) }
        // Any unscoped non-tunnel route for ::/1, 8000::/1, or 2000::/3 leaks global IPv6 traffic outside the tunnel.
        guard lowHalf.allSatisfy({ covers($0.interface) }),
              highHalf.allSatisfy({ covers($0.interface) }),
              global.allSatisfy({ covers($0.interface) }) else { return false }
        if defaults.isEmpty || defaults.allSatisfy({ covers($0.interface) }) { return true }
        // A physical ::/0 is overridden only when tunnel routes cover both halves (::/1 + 8000::/1) or global unicast (2000::/3).
        return (!lowHalf.isEmpty && !highHalf.isEmpty) || !global.isEmpty
    }

    /// Whether an interface exists and is up, from the kernel's interface list.
    public static func interfaceUp(_ name: String) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        var entry: UnsafeMutablePointer<ifaddrs>? = first
        while let current = entry {
            if String(cString: current.pointee.ifa_name) == name, current.pointee.ifa_flags & UInt32(IFF_UP) != 0 { return true }
            entry = current.pointee.ifa_next
        }
        return false
    }
}
