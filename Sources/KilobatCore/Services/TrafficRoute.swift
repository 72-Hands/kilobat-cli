import Foundation
import Network

/// Where a connection's bytes go. Only Internet bytes count against a budget: local ones stay on this network
/// (LAN, AirDrop, other nearby devices), and tunnel ones are counted where the tunnel leaves the Mac.
public enum TrafficRoute: String, Codable, Sendable {
    case internet, local, tunnel

    /// Discovery and address services that only ever talk to the local network: mDNS, LLMNR, SSDP, NetBIOS, DHCP, WS-Discovery.
    static let localPorts: Set<String> = ["5353", "5355", "1900", "137", "138", "67", "68", "546", "547", "3702"]

    /// A connection from nettop's per-connection rows, such as `tcp4 192.168.1.20:5000<->17.1.2.3:443` on en0.
    public static func classify(_ connection: Substring, interface: Substring) -> TrafficRoute {
        guard let arrow = connection.range(of: "<->"), let space = connection[..<arrow.lowerBound].firstIndex(of: " ") else { return .internet }
        let v6 = connection[..<space].hasSuffix("6")
        let local = endpointSlice(connection[connection.index(after: space)..<arrow.lowerBound], v6: v6)
        let remote = endpointSlice(connection[arrow.upperBound...], v6: v6)
        return routeSlice(address: remote.address, port: remote.port, localPort: local.port, interface: interface)
    }

    static func route(address: String, port: String, localPort: String, interface: Substring) -> TrafficRoute {
        routeSlice(address: Substring(address), port: Substring(port), localPort: Substring(localPort), interface: interface)
    }

    private static func routeSlice(address: Substring, port: Substring, localPort: Substring, interface: Substring) -> TrafficRoute {
        // An app talking to a local proxy (Clash, Surge, sing-box…) is reaching the Internet through it: those bytes
        // are the app's, and the proxy's own connection out is not charged to it again.
        if isLoopbackSlice(address) && ProxyRouting.shared.isProxyPort(String(port)) { return .internet }
        if interface.hasPrefix("lo") || interface.hasPrefix("awdl") || interface.hasPrefix("llw") { return .local }
        if address == "*" { return localPorts.contains(String(localPort)) ? .local : tunnelInterface(interface) ? .tunnel : .internet }
        if let (a, b, c, d) = parseIPv4(address) {
            if a == 127 || (a == 169 && b == 254) || a >= 224 || (a == 0 && b == 0 && c == 0 && d == 0) { return .local }
            if tunnelInterface(interface) { return .tunnel }
            let isRFC1918 = a == 10 || (a == 172 && (b & 0xF0) == 16) || (a == 192 && b == 168)
            return isRFC1918 && port != "53" ? .local : .internet
        }
        if isIPv6LinkLocalOrLoopback(address) { return .local }
        if tunnelInterface(interface) { return .tunnel }
        return isIPv6UniqueLocal(address) && port != "53" ? .local : .internet
    }

    /// utun (WireGuard, Tailscale, most VPN apps and TUN-mode proxies), ipsec (built-in IKEv2 and IPsec), ppp (L2TP).
    public static func tunnelInterface(_ name: Substring) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("tun") || name.hasPrefix("tap")
    }

    private static func endpointSlice(_ text: Substring, v6: Bool) -> (address: Substring, port: Substring) {
        guard let split = v6 ? text.lastIndex(of: ".") : text.lastIndex(of: ":") else { return (text, "") }
        var address = text[..<split]
        if let zone = address.firstIndex(of: "%") { address = address[..<zone] }
        if address.hasPrefix("::ffff:") { address = address.dropFirst(7) }
        return (address, text[text.index(after: split)...])
    }

    /// nettop writes IPv4 endpoints as address:port and IPv6 ones as address.port, with an optional %zone.
    static func endpoint(_ text: Substring, v6: Bool) -> (address: String, port: String) {
        let s = endpointSlice(text, v6: v6)
        return (String(s.address), String(s.port))
    }

    /// Zero-allocation UTF-8 IPv4 dotted-quad parser.
    @inline(__always) static func parseIPv4<S: StringProtocol>(_ text: S) -> (UInt8, UInt8, UInt8, UInt8)? {
        var o0: UInt16 = 0, o1: UInt16 = 0, o2: UInt16 = 0, o3: UInt16 = 0
        var part = 0, digits = 0, current: UInt16 = 0
        for byte in text.utf8 {
            if byte >= 48 && byte <= 57 {
                current = current * 10 + UInt16(byte - 48)
                digits += 1
                if digits > 3 || current > 255 { return nil }
            } else if byte == 46 {
                guard digits > 0, part < 3 else { return nil }
                switch part {
                case 0: o0 = current
                case 1: o1 = current
                default: o2 = current
                }
                part += 1; current = 0; digits = 0
            } else {
                return nil
            }
        }
        guard part == 3, digits > 0 else { return nil }
        o3 = current
        return (UInt8(o0), UInt8(o1), UInt8(o2), UInt8(o3))
    }

    @inline(__always) private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? byte + 32 : byte
    }

    private static func isIPv6LinkLocalOrLoopback<S: StringProtocol>(_ address: S) -> Bool {
        if address == "::1" || address == "::" { return true }
        let utf8 = address.utf8
        guard utf8.count >= 2 else { return false }
        let i0 = utf8.startIndex
        let i1 = utf8.index(after: i0)
        let b0 = asciiLower(utf8[i0]), b1 = asciiLower(utf8[i1])
        if b0 == 102 && b1 == 102 { return true } // "ff"
        if b0 == 102 && b1 == 101 && utf8.count >= 3 {
            let b2 = asciiLower(utf8[utf8.index(after: i1)])
            return b2 == 56 || b2 == 57 || b2 == 97 || b2 == 98 // "fe8".."feb"
        }
        return false
    }

    private static func isIPv6UniqueLocal<S: StringProtocol>(_ address: S) -> Bool {
        let utf8 = address.utf8
        guard utf8.count >= 2 else { return false }
        let i0 = utf8.startIndex
        let b0 = asciiLower(utf8[i0]), b1 = asciiLower(utf8[utf8.index(after: i0)])
        return b0 == 102 && (b1 == 99 || b1 == 100) // "fc" or "fd"
    }

    /// Loopback, link-local, multicast and broadcast: never routed past this network.
    public static func isLinkLocalOrLoopback(_ address: String) -> Bool {
        if let (a, b, c, d) = parseIPv4(address) {
            return a == 127 || (a == 169 && b == 254) || a >= 224 || (a == 0 && b == 0 && c == 0 && d == 0)
        }
        return isIPv6LinkLocalOrLoopback(address)
    }

    private static func isLoopbackSlice(_ address: Substring) -> Bool { address.hasPrefix("127.") || address == "::1" || address == "localhost" }
    static func isLoopback(_ address: String) -> Bool { address.hasPrefix("127.") || address == "::1" || address == "localhost" }

    /// Private ranges (RFC 1918, IPv6 unique local) and everything `isLinkLocalOrLoopback` covers.
    public static func isPrivate(_ address: String) -> Bool {
        if let (a, b, c, d) = parseIPv4(address) {
            if a == 127 || (a == 169 && b == 254) || a >= 224 || (a == 0 && b == 0 && c == 0 && d == 0) { return true }
            return a == 10 || (a == 172 && (b & 0xF0) == 16) || (a == 192 && b == 168)
        }
        return isIPv6LinkLocalOrLoopback(address) || isIPv6UniqueLocal(address)
    }

    static func octets(_ address: String) -> [Int]? {
        guard let (a, b, c, d) = parseIPv4(address) else { return nil }
        return [Int(a), Int(b), Int(c), Int(d)]
    }
}
