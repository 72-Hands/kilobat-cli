import Foundation
import Darwin

/// Which interface carries internet traffic for each IP family, read from the whole route table rather than the default
/// route alone. A TUN-mode proxy (mihomo, sing-box, Surge) or a VPN often leaves the default route on Wi-Fi and adds
/// 0/1 and 128.0/1, or a fan of narrower routes (1/8, 2/7 … 128.0/1), through its utun: by the default route the Mac
/// looks direct while nearly every destination goes through the tunnel. IPv4 and IPv6 are judged apart, as a proxy that
/// captures IPv4 often leaves IPv6 on the physical interface.
public enum TunnelRoutes {
    public enum Family: String, Codable, Sendable { case ipv4, ipv6 }

    /// One unscoped, usable route: a prefix and the interface it leaves through.
    public struct Route: Sendable, Equatable {
        public var family: Family
        public var prefix: [UInt8]
        public var length: Int
        public var interface: String
        public var gateway: String?
        public init(family: Family, prefix: [UInt8], length: Int, interface: String, gateway: String? = nil) {
            self.family = family; self.prefix = prefix; self.length = length; self.interface = interface; self.gateway = gateway
        }
        func contains(_ address: [UInt8]) -> Bool {
            guard address.count == prefix.count else { return false }
            var bits = length, index = 0
            while bits > 0 {
                let mask: UInt8 = bits >= 8 ? 0xFF : UInt8(truncatingIfNeeded: 0xFF << (8 - bits))
                if address[index] & mask != prefix[index] & mask { return false }
                bits -= 8; index += 1
            }
            return true
        }
    }

    /// The tunnel that carries one family's internet traffic.
    public struct Carrier: Codable, Sendable, Equatable {
        public var interface: String
        /// Share of the public address space whose most specific route leaves through it, 0…1.
        public var share: Double
        /// Found from routes narrower than the default (0/1 and 128.0/1, or a fan of them), not from the default route.
        public var split: Bool
        public var gateway: String?
        public init(interface: String, share: Double, split: Bool, gateway: String? = nil) {
            self.interface = interface; self.share = share; self.split = split; self.gateway = gateway
        }
    }

    public struct Reading: Codable, Sendable, Equatable {
        public var ipv4: Carrier?
        public var ipv6: Carrier?
        public init(ipv4: Carrier? = nil, ipv6: Carrier? = nil) { self.ipv4 = ipv4; self.ipv6 = ipv6 }
        /// The tunnel's gateway sits in 198.18.0.0/15, the range Clash-family proxies (mihomo, Clash Verge) and
        /// sing-box hand out as fake IPs: a proxy, not a VPN.
        public var fakeIPGateway: Bool { [ipv4?.gateway, ipv6?.gateway].contains { $0.map(TunnelRoutes.fakeIP) == true } }
    }

    /// A tunnel carries a family when at least this share of its public addresses routes through it.
    public static let majority = 0.5
    /// Well-known addresses: when every one routes through the same tunnel, that tunnel carries the family's internet
    /// traffic even if its routes cover less than half of the space.
    static let probes4 = ["1.1.1.1", "8.8.8.8"]
    static let probes6 = ["2606:4700:4700::1111", "2001:4860:4860::8888"]

    // MARK: Judging

    public static func reading(_ routes: [Route]) -> Reading {
        Reading(ipv4: carrier(routes.filter { $0.family == .ipv4 }, family: .ipv4), ipv6: carrier(routes.filter { $0.family == .ipv6 }, family: .ipv6))
    }

    /// The tunnel that carries `family`'s internet traffic, or nil when it leaves directly.
    static func carrier(_ routes: [Route], family: Family) -> Carrier? {
        // Fast path: if no route for this family leaves through a tunnel interface, no tunnel can win.
        guard routes.contains(where: { TrafficRoute.tunnelInterface(Substring($0.interface)) }) else { return nil }
        var counts: [String: Int] = [:]
        if family == .ipv4 {
            // Match the longest prefix first, with the last route winning equal-length matches.
            let ordered = routes.enumerated().compactMap { idx, route -> (prefix: UInt32, mask: UInt32, length: Int, order: Int, interface: String)? in
                guard route.prefix.count == 4 else { return nil }
                let mask: UInt32 = route.length == 0 ? 0 : (route.length >= 32 ? 0xFFFF_FFFF : (~UInt32(0)) << (32 - route.length))
                let value = (UInt32(route.prefix[0]) << 24 | UInt32(route.prefix[1]) << 16 | UInt32(route.prefix[2]) << 8 | UInt32(route.prefix[3])) & mask
                return (value, mask, route.length, idx, route.interface)
            }.sorted { $0.length != $1.length ? $0.length > $1.length : $0.order > $1.order }
            for value in samples4U32 {
                for route in ordered {
                    if value & route.mask == route.prefix {
                        counts[route.interface, default: 0] += 1
                        break
                    }
                }
            }
        } else {
            let ordered = routes.enumerated().compactMap { idx, route -> (hi: UInt64, lo: UInt64, maskHi: UInt64, maskLo: UInt64, length: Int, order: Int, interface: String)? in
                guard route.prefix.count == 16 else { return nil }
                let maskHi: UInt64 = route.length == 0 ? 0 : (route.length >= 64 ? ~UInt64(0) : (~UInt64(0)) << (64 - route.length))
                let maskLo: UInt64 = route.length <= 64 ? 0 : (route.length >= 128 ? ~UInt64(0) : (~UInt64(0)) << (128 - route.length))
                let hi = Self.u64(route.prefix, offset: 0) & maskHi
                let lo = Self.u64(route.prefix, offset: 8) & maskLo
                return (hi, lo, maskHi, maskLo, route.length, idx, route.interface)
            }.sorted { $0.length != $1.length ? $0.length > $1.length : $0.order > $1.order }
            for sample in samples6U64 {
                for route in ordered {
                    if (sample.hi & route.maskHi == route.hi) && (sample.lo & route.maskLo == route.lo) {
                        counts[route.interface, default: 0] += 1
                        break
                    }
                }
            }
        }
        let sampleCount = family == .ipv4 ? samples4U32.count : samples6U64.count
        let tunnels = counts.filter { TrafficRoute.tunnelInterface(Substring($0.key)) }
        // Only a broad route counts for a probe: a VPN that routes just its DNS server, 1.1.1.1/32, doesn't carry the internet.
        let probes = (family == .ipv4 ? probes4Bytes : probes6Bytes).map { address in
            match(address, in: routes).flatMap { $0.length <= (family == .ipv4 ? 16 : 32) ? $0.interface : nil }
        }
        let probed = probes.first.flatMap { $0 }.flatMap { first in probes.allSatisfy { $0 == first } && TrafficRoute.tunnelInterface(Substring(first)) ? first : nil }
        guard let best = tunnels.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) ?? probed.map({ ($0, counts[$0] ?? 0) }) else { return nil }
        let share = sampleCount == 0 ? 0 : Double(best.value) / Double(sampleCount)
        guard share >= majority || probed == best.key else { return nil }
        let own = routes.filter { $0.interface == best.key }
        let viaDefault = own.contains { $0.length == 0 }
        return Carrier(interface: best.key, share: share, split: !viaDefault, gateway: own.first { $0.length > 0 && $0.length < 32 }?.gateway ?? own.first?.gateway)
    }

    @inline(__always) private static func u64(_ bytes: [UInt8], offset: Int) -> UInt64 {
        UInt64(bytes[offset]) << 56 | UInt64(bytes[offset + 1]) << 48 | UInt64(bytes[offset + 2]) << 40 | UInt64(bytes[offset + 3]) << 32 |
        UInt64(bytes[offset + 4]) << 24 | UInt64(bytes[offset + 5]) << 16 | UInt64(bytes[offset + 6]) << 8 | UInt64(bytes[offset + 7])
    }
    private static let probes4Bytes: [[UInt8]] = probes4.compactMap(AddressRange.parse)
    private static let probes6Bytes: [[UInt8]] = probes6.compactMap(AddressRange.parse)
    private static let samples4U32: [UInt32] = samples4.map { UInt32($0[0]) << 24 | UInt32($0[1]) << 16 | UInt32($0[2]) << 8 | UInt32($0[3]) }
    private static let samples6U64: [(hi: UInt64, lo: UInt64)] = samples6.map { (u64($0, offset: 0), u64($0, offset: 8)) }

    /// The most specific route for an address.
    static func match(_ address: [UInt8], in routes: [Route]) -> Route? {
        var best: Route?
        for route in routes where route.contains(address) && route.length >= (best?.length ?? -1) { best = route }
        return best
    }

    /// Public IPv4 space, sampled every 2^20 addresses away from any prefix boundary; private, loopback, shared,
    /// link-local and multicast ranges are left out, so a LAN route never counts.
    static let samples4: [[UInt8]] = (0..<4096).compactMap { index -> [UInt8]? in
        let value = UInt32(index) << 20 | 0x5_A5A5
        let bytes = [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        switch bytes[0] {
        case 0, 10, 127: return nil
        case 100 where bytes[1] & 0xC0 == 64: return nil
        case 169 where bytes[1] == 254: return nil
        case 172 where bytes[1] & 0xF0 == 16: return nil
        case 192 where bytes[1] == 168: return nil
        case 224...: return nil
        default: return bytes
        }
    }
    /// Global unicast IPv6 (2000::/3), sampled the same way across its first 32 bits.
    static let samples6: [[UInt8]] = (0..<4096).map { index in
        let value = 0x2000_0000 as UInt32 | UInt32(index) << 17 | 0x5A5A
        return [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] + [UInt8](repeating: 0x5A, count: 12)
    }

    /// 198.18.0.0/15: benchmarking space that Clash-family proxies and sing-box hand out as fake IPs for names.
    public static func fakeIP(_ address: String) -> Bool {
        guard let bytes = AddressRange.parse(address), bytes.count == 4 else { return false }
        return bytes[0] == 198 && bytes[1] & 0xFE == 18
    }

    /// The IPv4 answers in `dig` output: a fake-IP proxy answers every name from 198.18.0.0/15.
    public static func fakeIPAnswer(_ dig: String) -> Bool {
        let answers = DiagnosticProbe.matches(#"\sIN\s+A\s+([0-9.]+)"#, in: dig)
        return !answers.isEmpty && answers.allSatisfy(fakeIP)
    }

    // MARK: Reading

    /// `netstat -rn`: the Internet and Internet6 tables. Scoped (I), reject (R) and blackhole (B) routes and routes
    /// that aren't up are left out, as the kernel skips them for an unbound connection.
    public static func parseNetstat(_ output: String) -> [Route] {
        var family: Family?, routes: [Route] = []
        for line in output.split(separator: "\n") {
            if line.hasPrefix("Internet6") { family = .ipv6; continue }
            if line.hasPrefix("Internet") { family = .ipv4; continue }
            guard let family else { continue }
            let columns = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard columns.count >= 4, columns[0] != "Destination" else { continue }
            let flags = columns[2]
            guard flags.contains("U"), !flags.contains("I"), !flags.contains("R"), !flags.contains("B") else { continue }
            guard let (prefix, length) = destination(String(columns[0]), family: family) else { continue }
            let gateway = String(columns[1])
            routes.append(Route(family: family, prefix: prefix, length: length, interface: String(columns[3]),
                                gateway: gateway.hasPrefix("link#") || gateway.contains(":") && family == .ipv4 ? nil : gateway))
        }
        return routes
    }

    /// netstat's destination: `default`, `1` (1.0.0.0/8), `128.0/1`, `192.168.1` (/24), `2409:8a55::/64`, `fe80::%lo0/64`.
    /// IPv4 without a length has as many bits as octets written; an IPv6 or four-octet address alone is a host.
    static func destination(_ text: String, family: Family) -> ([UInt8], Int)? {
        let size = family == .ipv4 ? 4 : 16
        if text == "default" { return ([UInt8](repeating: 0, count: size), 0) }
        let parts = text.split(separator: "/", maxSplits: 1)
        var address = String(parts[0])
        if let zone = address.firstIndex(of: "%") { address = String(address[..<zone]) }
        let explicit = parts.count == 2 ? Int(parts[1]) : nil
        if family == .ipv4 {
            let octets = address.split(separator: ".").map { UInt8($0) }
            guard !octets.isEmpty, octets.count <= 4, octets.allSatisfy({ $0 != nil }) else { return nil }
            let bytes = octets.compactMap { $0 } + [UInt8](repeating: 0, count: 4 - octets.count)
            let length = explicit ?? octets.count * 8
            return (0...32).contains(length) ? (bytes, length) : nil
        }
        guard let bytes = AddressRange.parse(address), bytes.count == 16 else { return nil }
        let length = explicit ?? 128
        return (0...128).contains(length) ? (bytes, length) : nil
    }

    /// Reads the table now: one `netstat -rn`, nothing sent anywhere.
    public static func current() async -> Reading {
        reading(parseNetstat(await CommandRunner.run("/usr/sbin/netstat", ["-rn"], timeout: 3).output))
    }
}

/// The program that owns a tunnel, when Kilobat can name it: a proxy core such as mihomo with the app that started it
/// (Kumo, Clash Verge), or a VPN's tunnel process. Read from the process list, which every user can see.
public struct TunnelOwner: Codable, Sendable, Equatable {
    /// The core or tunnel process, as people know it: mihomo, sing-box, Surge, tailscaled.
    public var process: String
    /// The app around it, when that's a different name: Kumo, Clash Verge.
    public var app: String?
    /// A proxy core (its TUN stack answers apps itself), not a VPN.
    public var proxy: Bool
    public init(process: String, app: String? = nil, proxy: Bool) { self.process = process; self.app = app; self.proxy = proxy }

    /// "mihomo (Kumo)", or "Surge" when the app is the core.
    public var name: String {
        guard let app, app.caseInsensitiveCompare(process) != .orderedSame else { return process }
        return "\(process) (\(app))"
    }

    /// Executable names of proxy cores and apps that run a TUN, with the name people know them by.
    static let proxies: [String: String] = [
        "mihomo": "mihomo", "verge-mihomo": "mihomo", "verge-mihomo-alpha": "mihomo", "clash-meta": "mihomo", "clash": "Clash",
        "FlClashCore": "mihomo", "ClashX": "ClashX", "ClashX Pro": "ClashX Pro", "ClashX Meta": "ClashX Meta", "sing-box": "sing-box", "SFM": "sing-box",
        "Surge": "Surge", "Surge Mac": "Surge", "Stash": "Stash", "Shadowrocket": "Shadowrocket", "Loon": "Loon", "Quantumult X": "Quantumult X",
        "xray": "Xray", "v2ray": "V2Ray", "V2rayU": "V2rayU", "hysteria": "Hysteria", "tuic-client": "TUIC", "tun2socks": "tun2socks",
        "HiddifyCli": "Hiddify", "Hiddify": "Hiddify",
    ]
    /// VPN tunnel processes that run as plain programs, not Network Extensions macOS lists.
    static let vpns: [String: String] = ["tailscaled": "Tailscale", "wireguard-go": "WireGuard", "openvpn": "OpenVPN", "nordvpnd": "NordVPN"]

    /// The owner among running processes: a proxy core first (with `fakeIP`, the Clash-family range, only those),
    /// else a VPN process; nil when none runs or several different ones do.
    public static func find(_ processes: [(pid: Int32, ppid: Int32, path: String)], fakeIP: Bool = false) -> TunnelOwner? {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        func owners(_ table: [String: String], proxy: Bool) -> [TunnelOwner] {
            var found: [TunnelOwner] = []
            for process in processes {
                let executable = (process.path as NSString).lastPathComponent
                guard let name = table[executable] else { continue }
                var app = application(process.path)
                if app == nil, let parent = byPID[process.ppid] { app = application(parent.path) }
                if app == nil { app = supportFolder(process.path) }
                let owner = TunnelOwner(process: name, app: app, proxy: proxy)
                if !found.contains(owner) { found.append(owner) }
            }
            return found
        }
        let proxies = owners(Self.proxies, proxy: true)
        // A core and its own app (Surge, Stash) count once: the core inside the app's bundle names the app.
        let distinct = Dictionary(grouping: proxies) { $0.name }.keys
        if distinct.count == 1 { return proxies.first }
        if fakeIP, let clash = proxies.first(where: { $0.process == "mihomo" || $0.process == "sing-box" }),
           proxies.allSatisfy({ $0.name == clash.name || !["mihomo", "sing-box"].contains($0.process) }) { return clash }
        guard proxies.isEmpty else { return nil }
        let vpns = owners(Self.vpns, proxy: false)
        return vpns.count == 1 ? vpns[0] : nil
    }

    /// "Kumo" for /Applications/Kumo.app/Contents/…, the outermost app bundle.
    static func application(_ path: String) -> String? {
        guard let bundle = ProcessOwnership.outerApplication(in: path) else { return nil }
        return ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
    }
    /// "Kumo" for ~/Library/Application Support/Kumo/cores/mihomo; nil for a reverse-DNS folder.
    static func supportFolder(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "Application Support"), index + 2 < parts.count else { return nil }
        let folder = parts[index + 1]
        return folder.split(separator: ".").count >= 3 ? nil : folder
    }

    /// Every process's pid, parent and executable path, read from the kernel in one KERN_PROC_ALL sysctl; nothing is launched.
    public static func processTable() -> [(pid: Int32, ppid: Int32, path: String)] {
        let ppids = allParentPIDs()
        return ProxyEnvironment.processTable().map { ($0.pid, ppids[$0.pid] ?? parent($0.pid), $0.path) }
    }
    private static func allParentPIDs() -> [Int32: Int32] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &actualSize, nil, 0) == 0 else { return [:] }
        let count = actualSize / MemoryLayout<kinfo_proc>.stride
        var map: [Int32: Int32] = [:]
        map.reserveCapacity(count)
        for i in 0..<count {
            map[procs[i].kp_proc.p_pid] = procs[i].kp_eproc.e_ppid
        }
        return map
    }
    static func parent(_ pid: Int32) -> Int32 {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }
}
