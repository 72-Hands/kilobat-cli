import Foundation
import SystemConfiguration

/// Where this Mac's traffic leaves: the default route's interface, whether that is a tunnel, the VPN services macOS
/// lists as connected and, only when asked, the public address one outside service sees. Reading the route and the
/// VPN list stays on this Mac; the public address needs one request to Cloudflare, so it is never looked up unasked.
/// None of this says a connection is private or anonymous: it says which way packets go and what one server saw.
public struct ExitPath: Codable, Sendable, Equatable {
    public enum VPN: String, Codable, Sendable {
        /// Traffic leaves through a tunnel: the default route's, or one carrying both halves of IPv4.
        case full
        /// A VPN is connected but the default route doesn't use it, so only some destinations go through it.
        case partial
        /// No tunnel on the default route and no VPN service connected.
        case off
    }

    public struct PublicAddress: Codable, Sendable, Equatable {
        public var address: String
        /// The ISO country the address is registered to, from the bundled DB-IP data; nil when it has none.
        public var country: String?
        public var date: Date
        public init(address: String, country: String?, date: Date = Date()) { self.address = address; self.country = country; self.date = date }
        public var countryName: String? { country.map { GeoIP.Country(code: $0).name } }
    }

    public var date: Date
    /// The interface internet traffic leaves through, such as en0 or utun3: the default route's, or the tunnel that
    /// carries both halves of IPv4.
    public var interface: String?
    /// That interface is a tunnel (utun, ipsec, ppp, tun, tap).
    public var tunnel: Bool
    /// VPN configurations macOS lists as connected (`scutil --nc list`), by the names they were given.
    public var connected: [String]
    public var publicAddress: PublicAddress?
    /// macOS's name for the interface's hardware port, such as Wi-Fi or Thunderbolt Ethernet; nil for tunnels.
    public var port: String?
    /// The default IPv6 route, when one exists.
    public var ipv6Interface: String?
    /// Routed physical interfaces and other ports with an assigned address, including USB and Bluetooth.
    public var connectedPorts: [String: String]?

    public static func connectionSymbol(port: String?, tunnel: Bool = false) -> String? {
        if tunnel { return "network.badge.shield.half.filled" }
        guard let name = port?.lowercased() else { return "network" }
        if name.contains("iphone") || name.contains("ipad") || name.contains("tether") || name.contains("bluetooth") { return "personalhotspot" }
        if name.contains("wi-fi") || name.contains("wifi") || name.contains("airport") { return nil }
        return "network"
    }

    public var connectionSymbol: String? {
        let device = interface ?? ipv6Interface
        guard let device else { return nil }
        return Self.connectionSymbol(port: port ?? connectedPorts?[device], tunnel: tunnel || TrafficRoute.tunnelInterface(Substring(device)))
    }
    public var routeTitle: String? {
        guard interface != nil else {
            if let ipv6Interface { return String(localized: "IPv6 internet route · \(connectedPorts?[ipv6Interface] ?? ipv6Interface)") }
            return nil
        }
        return String(localized: "Internet route · \(interfaceLabel)")
    }

    /// False when the route check failed for a reason other than there being no IPv6 route.
    public var ipv6RouteKnown: Bool?
    /// The tunnel was found from routes narrower than the default (0/1 and 128.0/1, or a fan of them), as TUN-mode
    /// proxies and some VPNs set them. Nil when the default route or both halves of IPv4 already said so.
    public var splitRoutes: Bool?
    /// The program that owns the tunnel when Kilobat can name it, such as mihomo started by Kumo.
    public var owner: TunnelOwner?
    /// The tunnel's gateway sits in 198.18.0.0/15, the fake-IP range of Clash-family proxies and sing-box.
    public var fakeIP: Bool?

    public init(date: Date = Date(), interface: String?, tunnel: Bool? = nil, connected: [String] = [], publicAddress: PublicAddress? = nil, port: String? = nil) {
        self.date = date; self.interface = interface; self.port = port
        self.tunnel = tunnel ?? interface.map { TrafficRoute.tunnelInterface(Substring($0)) } ?? false
        self.connected = connected; self.publicAddress = publicAddress
    }

    /// A VPN that leaves the default route on the physical interface and sends both halves of IPv4 through its tunnel
    /// (OpenVPN's def1, wg-quick) carries the traffic all the same: the tunnel is then the route that matters.
    /// `carrier` is the interface that carries all of IPv4, by the rule the filter's kill switch uses.
    mutating func follow(ipv4Carrier carrier: String?) {
        guard !tunnel, interface != nil, let carrier, TrafficRoute.tunnelInterface(Substring(carrier)) else { return }
        interface = carrier; tunnel = true; port = nil
    }

    /// The whole route table's answer: a tunnel that carries most of a family's public addresses, by split routes the
    /// default route doesn't show, carries that family. IPv4 and IPv6 are followed apart.
    mutating func follow(_ reading: TunnelRoutes.Reading) {
        if let carrier = reading.ipv4, !tunnel, interface != nil {
            interface = carrier.interface; tunnel = true; port = nil; splitRoutes = true
        }
        if let carrier = reading.ipv6, ipv6Interface.map({ !TrafficRoute.tunnelInterface(Substring($0)) }) ?? true {
            ipv6Interface = carrier.interface; ipv6RouteKnown = true
            if carrier.split { splitRoutes = true }
        }
        if reading.fakeIPGateway { fakeIP = true }
    }

    public var vpn: VPN {
        if tunnel {
            return ipv6RouteKnown == false || ipv6Interface.map({ !TrafficRoute.tunnelInterface(Substring($0)) }) == true ? .partial : .full
        }
        return connected.isEmpty && ipv6Interface.map({ TrafficRoute.tunnelInterface(Substring($0)) }) != true ? .off : .partial
    }
    /// The VPN's name when macOS lists exactly one connected; with several, which one carries the route isn't known.
    /// VPN apps that don't register with macOS's VPN list, such as NordVPN, are named from the one VPN app running.
    public var vpnName: String? { connected.count == 1 ? connected[0] : connected.isEmpty ? vpnApp ?? owner?.name : nil }
    /// A proxy's TUN carries the traffic, not a VPN macOS lists: mihomo, sing-box, Surge. Its own network stack answers
    /// apps on the Mac, so ping and TCP handshakes through it don't time the path to the internet.
    public var throughProxy: Bool {
        (tunnel || ipv6Interface.map { TrafficRoute.tunnelInterface(Substring($0)) } == true) && connected.isEmpty && vpnApp == nil && owner?.proxy == true
    }
    /// What carries the traffic, by name, when a tunnel does: "mihomo (Kumo)", "Tailscale". Nil when traffic leaves directly.
    public var via: String? { tunnel || ipv6Interface.map({ TrafficRoute.tunnelInterface(Substring($0)) }) == true ? vpnName : nil }
    /// The carrier label used by a diagnostic sample, including unnamed tunnels.
    public var diagnosticCarrier: String? {
        guard tunnel || ipv6Interface.map({ TrafficRoute.tunnelInterface(Substring($0)) }) == true else { return nil }
        return vpnName ?? interface
    }

    /// "IPv4 through mihomo (Kumo) · IPv6 direct": each family's way out, when a tunnel carries one but not the other.
    public var familyLine: String? {
        let v6 = ipv6Interface.map { TrafficRoute.tunnelInterface(Substring($0)) }
        guard tunnel || v6 == true else { return nil }
        let name = vpnName ?? interface ?? ipv6Interface ?? ""
        switch (tunnel, v6) {
        case (true, false?): return String(localized: "IPv4 through \(name) · IPv6 direct", comment: "Where traffic leaves: IPv4 goes through a tunnel such as mihomo (Kumo), IPv6 doesn't")
        case (false, true?): return String(localized: "IPv6 through \(name) · IPv4 direct", comment: "Where traffic leaves: IPv6 goes through a tunnel, IPv4 doesn't")
        case (true, nil): return String(localized: "IPv4 through \(name) · no IPv6", comment: "Where traffic leaves: IPv4 goes through a tunnel; the network has no IPv6 route")
        default: return String(localized: "IPv4 and IPv6 through \(name)", comment: "Where traffic leaves: both go through a tunnel such as mihomo (Kumo)")
        }
    }
    /// The one known VPN app running while a tunnel carries traffic and macOS lists no VPN as connected.
    public var vpnApp: String?
    /// IPv6 leaves outside the tunnel that carries IPv4.
    public var ipv6Outside: Bool { ipv6Interface.map { !TrafficRoute.tunnelInterface(Substring($0)) } == true }
    /// Traffic goes through the VPN: the default route is a tunnel and IPv6 doesn't go around it. Unlike `vpn`, an IPv6
    /// route that couldn't be checked doesn't count against it; the kill switch keeps that stricter reading.
    public var throughVPN: Bool { tunnel && !ipv6Outside }
    /// The VPN carries everything by the kill switch's own rule (the default route or both halves of IPv4): a tunnel found
    /// only from narrower split routes isn't one the filter would let through, so the kill switch never counts on it.
    public var killSwitchCarrier: Bool { vpn == .full && splitRoutes != true && !throughProxy }
    /// A read that shows no tunnel right after one that did: worth a second look before saying the VPN is off.
    public static func lostTunnel(previous: ExitPath?, current: ExitPath) -> Bool { previous?.tunnel == true && !current.tunnel }
    /// A flag for an ISO country code, such as 🇯🇵 for JP.
    public static func flag(_ code: String) -> String {
        String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }

    /// "utun3 (Tailscale)", "Wi-Fi (en0)", or the interface alone.
    public var interfaceLabel: String {
        guard let interface else { return String(localized: "no default route") }
        if tunnel, throughProxy, let name = vpnName { return "\(interface) · \(name)" }
        if tunnel { return vpnName.map { "\(interface) (\($0))" } ?? String(localized: "\(interface) (a VPN or tunnel)") }
        // Some ports already carry the device: "Ethernet Adapter (en3)".
        return port.map { $0.contains("(\(interface))") ? $0 : "\($0) (\(interface))" } ?? interface
    }

    /// One line, saying only what was measured: "Traffic leaves through utun3 (Tailscale) · exit IP in Germany (registry data)".
    public var summary: String {
        guard interface != nil else { return String(localized: "No default route: this Mac isn't sending traffic to the internet.") }
        var parts = [String(localized: "Traffic leaves through \(interfaceLabel)")]
        if tunnel, ipv6Outside, let ipv6Interface {
            parts.append(String(localized: "IPv6 leaves directly through \(connectedPorts?[ipv6Interface] ?? ipv6Interface)", comment: "Where traffic leaves: IPv6 skips the tunnel; the argument is an interface such as Wi-Fi or en0"))
        } else if vpn == .partial, !tunnel {
            parts.append(vpnName.map { String(localized: "\($0) is connected but the default route doesn't use it, so only some destinations go through it") }
                         ?? String(localized: "a VPN is connected but the default route doesn't use it, so only some destinations go through it"))
        }
        if let address = publicAddress {
            parts.append(address.countryName.map { String(localized: "exit IP in \($0) (registry data)") } ?? String(localized: "exit IP \(address.address), no registry country"))
        }
        return parts.joined(separator: " · ")
    }

    /// The menu bar's short form: "On", "Split" or "Off", with the registry country code when the address was looked up.
    public var badge: String {
        let state = switch throughVPN ? .full : vpn {
        case .full: String(localized: "On", comment: "VPN state in the menu bar")
        case .partial: String(localized: "Split", comment: "VPN state in the menu bar: only some traffic goes through it")
        case .off: String(localized: "Off", comment: "VPN state in the menu bar")
        }
        return state + (publicAddress?.country.map { " " + Self.flag($0) } ?? "")
    }

    /// What the registry country means, worded the same everywhere it's shown.
    public static let registryNote = String(localized: "The country is where the address is registered (DB-IP data, looked up on this Mac), not where you or the server are, and neither it nor a VPN shows that a connection is private or anonymous.")
    public static let lookupNote = String(localized: "Asks Cloudflare (www.cloudflare.com/cdn-cgi/trace) which address your traffic comes from. Cloudflare sees that request, as any website you visit would.")

    // MARK: Reading

    /// Device to port name from `networksetup -listallhardwareports`: en0 → Wi-Fi.
    public static func hardwarePorts(_ output: String) -> [String: String] {
        var ports: [String: String] = [:], name: String?
        for line in output.split(separator: "\n") {
            if line.hasPrefix("Hardware Port: ") { name = String(line.dropFirst("Hardware Port: ".count)) }
            else if line.hasPrefix("Device: "), let current = name { ports[String(line.dropFirst("Device: ".count))] = current; name = nil }
        }
        return ports
    }

    /// The route and VPN list, read on this Mac; `lookup` adds the public address from Cloudflare.
    public static func current(lookup: Bool = false) async -> ExitPath { await read(lookup: lookup).path }

    /// The path with `scutil --nc list` as it came, for the kill switch, which also wants the VPN apps configured.
    /// `ports` names the hardware port, which costs a third command.
    public static func read(lookup: Bool = false, ports: Bool = true) async -> (path: ExitPath, services: String) {
        async let route = CommandRunner.run("/sbin/route", ["-n", "get", "default"], timeout: 3)
        async let route6 = CommandRunner.run("/sbin/route", ["-n", "get", "-inet6", "default"], timeout: 3)
        async let services = CommandRunner.run("/usr/sbin/scutil", ["--nc", "list"], timeout: 3)
        async let hardware = ports ? CommandRunner.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 3).output : ""
        async let routes = TunnelRoutes.current()
        let list = await services.output
        var path = ExitPath(interface: DiagnosticProbe.matches(#"interface:\s+(\S+)"#, in: await route.output).first, connected: connectedVPNs(list))
        path.follow(ipv4Carrier: KillSwitchPolicy.ipv4CarrierName())
        let ipv6 = await route6
        path.ipv6Interface = DiagnosticProbe.matches(#"interface:\s+(\S+)"#, in: ipv6.output).first
        path.ipv6RouteKnown = (path.ipv6Interface != nil || ipv6DefaultMissing(status: ipv6.status, output: ipv6.output)) && KillSwitchPolicy.ipv6Covered()
        path.follow(await routes)
        if ports {
            let names = hardwarePorts(await hardware)
            if !path.tunnel, let interface = path.interface { path.port = names[interface] }
            if let store = SCDynamicStoreCreate(nil, "Kilobat connection overview" as CFString, nil, nil) {
                let routed = Set([path.interface, path.ipv6Interface].compactMap { $0 })
                path.connectedPorts = names.filter { device, _ in
                    routed.contains(device) || ["IPv4", "IPv6"].contains { family in
                        let key = "State:/Network/Interface/\(device)/\(family)" as CFString
                        let state = SCDynamicStoreCopyValue(store, key) as? [String: Any]
                        let addresses = state?["Addresses"] as? [String] ?? []
                        return addresses.contains { !TrafficRoute.isLinkLocalOrLoopback($0) }
                    }
                }
            }
        }
        if path.connected.isEmpty, path.tunnel || path.ipv6Interface.map({ TrafficRoute.tunnelInterface(Substring($0)) }) == true {
            path.vpnApp = await MainActor.run { VPNApps.running(disconnected: VPNApps.disconnected(list)) }
            // A proxy core or a VPN's own process names the tunnel when macOS lists no VPN for it.
            if path.vpnApp == nil { path.owner = TunnelOwner.find(TunnelOwner.processTable(), fakeIP: path.fakeIP == true) }
        }
        if lookup, path.interface != nil { path.publicAddress = try? await publicAddress() }
        return (path, list)
    }

    /// Some versions of route(8) report a missing route on stderr and still exit successfully.
    static func ipv6DefaultMissing(status: Int32, output: String) -> Bool {
        (status == 0 || status == 1) && output.trimmingCharacters(in: .whitespacesAndNewlines) == "route: writing to routing socket: not in table"
    }

    /// Names of the services `scutil --nc list` reports as Connected, e.g. `* (Connected) 1F… VPN (io.tailscale.ipn.macsys) "Tailscale" [VPN:…]`.
    public static func connectedVPNs(_ output: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            guard line.contains("(Connected)"), let name = DiagnosticProbe.matches(#""([^"]+)""#, in: String(line)).first else { return nil }
            return name
        }
    }

    public static let traceURL = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!

    /// The address Cloudflare sees for this Mac, through the system's own path (a system proxy's address when one is set).
    public static func publicAddress() async throws -> PublicAddress {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5; configuration.timeoutIntervalForResource = 6
        configuration.httpShouldSetCookies = false; configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: traceURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let address = traceAddress(String(decoding: data, as: UTF8.self)) else {
            throw DiagnosticError(String(localized: "Cloudflare didn't say which address it saw. Try again later."))
        }
        return PublicAddress(address: address, country: GeoIP.shared.country(address)?.code)
    }

    /// The `ip=` line of a Cloudflare trace, when it holds an address.
    public static func traceAddress(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("ip=") {
            let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return AddressRange.parse(value) == nil ? nil : value
        }
        return nil
    }

    // MARK: Changes

    /// What changed since `previous`, for the event log: the VPN going on or off, and a different public address.
    public func changes(since previous: ExitPath?) -> [(kind: String, detail: String)] {
        guard let previous else { return [] }
        var changes: [(kind: String, detail: String)] = []
        if previous.vpn != vpn {
            switch tunnel ? .full : vpn {
            case .full: changes.append(("VPN on", String(localized: "Traffic now leaves through \(interfaceLabel).")))
            case .partial:
                let route = interface ?? String(localized: "the network")
                changes.append(("VPN on", vpnName.map { String(localized: "\($0) connected; the default route still leaves through \(route), so only some destinations use it.") }
                                ?? String(localized: "A VPN connected; the default route still leaves through \(route), so only some destinations use it.")))
            case .off: changes.append(("VPN off", previous.vpnName.map { String(localized: "Traffic now leaves through \(interfaceLabel); \($0) is no longer connected.") }
                                       ?? String(localized: "Traffic now leaves through \(interfaceLabel).")))
            }
        }
        if let before = previous.publicAddress, let after = publicAddress, before.address != after.address {
            func place(_ address: PublicAddress) -> String { address.countryName.map { String(localized: "\(address.address) (\($0), registry data)") } ?? address.address }
            changes.append(("Public IP changed", String(localized: "From \(place(before)) to \(place(after)).")))
        }
        return changes
    }

    /// Whether to ask Cloudflare again: never unasked, on a new route or VPN state, and otherwise every `interval`.
    public static func lookupDue(enabled: Bool, previous: ExitPath?, current: ExitPath, network: String?, previousNetwork: String?, interval: TimeInterval = 1800, now: Date = Date()) -> Bool {
        guard enabled, current.interface != nil else { return false }
        guard let previous, let address = previous.publicAddress else { return true }
        if previous.interface != current.interface || previous.vpn != current.vpn || network != previousNetwork { return true }
        return now.timeIntervalSince(address.date) >= interval
    }
}
