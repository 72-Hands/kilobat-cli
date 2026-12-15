import Foundation

/// What the connection icon shows. The menu bar and the Wi-Fi menu's current network both draw from this, so they
/// can't disagree: the same signal, the same hotspot rule and the same corner badge. The app draws the images.
public struct ConnectionGlyph: Equatable, Sendable {
    public enum Base: Equatable, Sendable {
        /// Joined to Wi-Fi; the bars follow the signal.
        case wifi(rssi: Int?)
        /// Joined to a phone's hotspot, or a Wi-Fi network whose data cost is metered.
        case hotspot
        /// Traffic leaves through another port, such as Ethernet, USB or Bluetooth tethering.
        case route(symbol: String)
        /// Wi-Fi switched off, or the Mac has none: macOS's slashed Wi-Fi icon.
        case off
        /// Wi-Fi on but not joined to any network: the bars all dimmed.
        case idle
        /// Joining: the bars fill one at a time, as macOS's own Wi-Fi icon does. `step` runs 0, 1, 2.
        case joining(step: Int)
        /// Joining a phone's hotspot: the hotspot icon fades out and in, as macOS's does. `step` runs to `hotspotFrames`.
        case hotspotJoining(step: Int)
        /// Joined, but the internet doesn't work here yet: macOS's Wi-Fi icon with an exclamation mark.
        case warning(WiFiAttention)

        /// Off or not joined: nothing leaves the Mac, whatever a VPN's leftover route says.
        public var offline: Bool { self == .off || self == .idle }
    }
    /// A small mark at the icon's lower right.
    public enum Badge: Hashable, Sendable {
        case none
        /// All traffic goes through a VPN.
        case vpn
        /// Traffic crosses an open or legacy-security Wi-Fi network with no VPN: the scan list's amber shield.
        case exposed
        public var symbol: String? { switch self { case .none: nil; case .vpn: "shield.fill"; case .exposed: "lock.open.fill" } }
    }
    public var base: Base
    public var badge: Badge = .none

    public init(base: Base, badge: Badge = .none) { self.base = base; self.badge = badge }

    /// Frames in one fade of the hotspot icon while it joins.
    public static let hotspotFrames = 16

    /// The badge for traffic over Wi-Fi: a full VPN covers it; otherwise an open or WEP/WPA network leaves it exposed.
    private static func badge(exit: ExitPath?, overWiFi: Bool, radio: RadioSample?) -> Badge {
        // The default route through a tunnel is a VPN carrying the traffic, even when IPv6 can't be confirmed to follow.
        if exit?.vpn == .full || exit?.tunnel == true { return .vpn }
        guard overWiFi, let level = radio?.securityInfo?.level else { return .none }
        return level == .open || level == .weak ? .exposed : .none
    }

    /// The menu bar's view: the port traffic actually leaves through. A VPN never hides that port, it adds the badge.
    /// `wired`: the physical port under the tunnel when it isn't the Wi-Fi (`DiagnosticSnapshot.wiredInterface`).
    public static func route(exit: ExitPath?, radio: RadioSample?, wired: String?, hotspot: Bool) -> ConnectionGlyph {
        let joined = radio?.ssid != nil || radio?.rssi != nil
        let device = exit?.interface ?? exit?.ipv6Interface
        let wifiBase: Base = hotspot ? .hotspot : .wifi(rssi: radio?.rssi)
        let unjoined: Base = radio?.radioOff == true ? .off : .idle
        let base: Base
        func routeBase(forPort port: String?) -> Base {
            // `ExitPath.connectionSymbol` returns nil specifically for Wi-Fi ports: keep the Wi-Fi glyph rather than falling back to the globe.
            if let port, ExitPath.connectionSymbol(port: port) == nil { return joined ? wifiBase : unjoined }
            return .route(symbol: ExitPath.connectionSymbol(port: port) ?? "network")
        }
        if let exit, let device {
            if exit.tunnel || TrafficRoute.tunnelInterface(Substring(device)) {
                // The tunnel's own port isn't in the route table: the physical port under it is. A cable wins when one
                // is plugged in, as macOS routes it. With neither, a VPN that kept its route after Wi-Fi went off or
                // left a network carries nothing, so the icon says what the Wi-Fi is doing, as macOS's does.
                if let wired { base = routeBase(forPort: exit.connectedPorts?[wired]) }
                else { base = joined ? wifiBase : unjoined }
            } else if device == radio?.interface {
                base = wifiBase
            } else {
                base = routeBase(forPort: exit.port ?? exit.connectedPorts?[device])
            }
        } else {
            base = joined ? wifiBase : unjoined
        }
        // No port carrying traffic: no shield promising a protected connection, and no open-network warning.
        guard !base.offline else { return ConnectionGlyph(base: base) }
        return ConnectionGlyph(base: base, badge: badge(exit: exit, overWiFi: base == wifiBase && joined, radio: radio))
    }

    /// The same glyph saying what the signal can't: still joining, or joined without internet. Plain Wi-Fi cycles
    /// its bars or shows the exclamation mark; a hotspot fades while it joins; another port keeps its own symbol.
    public func showing(_ attention: WiFiAttention?, step: Int) -> ConnectionGlyph {
        guard let attention else { return self }
        switch base {
        case .wifi: return ConnectionGlyph(base: attention == .connecting ? .joining(step: step % 3) : .warning(attention), badge: badge)
        case .hotspot where attention == .connecting: return ConnectionGlyph(base: .hotspotJoining(step: step % Self.hotspotFrames), badge: badge)
        default: return self
        }
    }

    /// How often an animated glyph moves to its next frame; nil when it holds still.
    public var frameInterval: Duration? {
        switch base {
        case .joining: .milliseconds(400)
        case .hotspotJoining: .milliseconds(90)
        default: nil
        }
    }
}
