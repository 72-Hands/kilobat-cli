import Foundation

/// Reads the proxy core that runs, for the kill switch: its name from the process list and, for Kumo, whether its TUN
/// is on, which mode Mihomo is in and which utun it uses. Kumo answers through its own CLI (`kumo status --json`, the
/// supported interface) and Mihomo through its controller on this Mac; nothing leaves the Mac and nothing is changed.
public enum ProxyCoreStatus {
    /// What `kumo status --json` says, as far as the kill switch needs it.
    public struct Kumo: Equatable, Sendable {
        public var running: Bool
        public var tun: Bool?
        public var mode: KillSwitchCarriers.ProxyMode?
        /// Mihomo's controller, "127.0.0.1:9101"; only a loopback address is kept.
        public var controller: String?
    }

    /// What Mihomo's controller (`GET /configs`) says.
    public struct Mihomo: Equatable, Sendable {
        public var mode: KillSwitchCarriers.ProxyMode?
        public var tun: Bool?
        public var device: String?
    }


    /// `kumo status --json`: `{"ok": true, "data": {"state": "running", "mode": "rule", "tun": true, "controller": "127.0.0.1:9101", …}}`.
    /// Everything else it prints (the profile's subscription address among it) is dropped here.
    public static func kumo(_ output: String) -> Kumo? {
        guard let object = json(output), object["ok"] as? Bool == true, let data = object["data"] as? [String: Any] else { return nil }
        let controller = (data["controller"] as? String).flatMap { loopback($0) ? $0 : nil }
        return Kumo(running: data["state"] as? String == "running", tun: data["tun"] as? Bool,
                    mode: (data["mode"] as? String).flatMap { mode($0) }, controller: controller)
    }

    /// Mihomo's `/configs`: `{"mode": "rule", "tun": {"enable": true, "device": "utun2", …}, …}`.
    public static func mihomo(_ data: Data) -> Mihomo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let tun = object["tun"] as? [String: Any]
        let device = (tun?["device"] as? String).flatMap { KillSwitchPolicy.isTunnelInterface($0) ? $0 : nil }
        return Mihomo(mode: (object["mode"] as? String).flatMap { mode($0) }, tun: tun?["enable"] as? Bool, device: device)
    }

    static func mode(_ text: String) -> KillSwitchCarriers.ProxyMode? { KillSwitchCarriers.ProxyMode(rawValue: text.lowercased()) }

    static func json(_ output: String) -> [String: Any]? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
              let data = String(output[start...end]).data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func loopback(_ address: String) -> Bool {
        guard let url = URL(string: "http://" + address), let host = url.host, url.port != nil, url.path.isEmpty || url.path == "/" else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    /// The core as the kill switch sees it, from what could be read. A Kumo that isn't running leaves the process
    /// list's word; a controller's answer wins over Kumo's own, as it is the core's live state.
    public static func core(owner: TunnelOwner, kumo: Kumo?, mihomo: Mihomo?) -> KillSwitchCarriers.ProxyCore {
        var core = KillSwitchCarriers.ProxyCore(name: owner.app ?? owner.process)
        if let kumo, kumo.running { core.tun = kumo.tun; core.mode = kumo.mode }
        if let mihomo {
            core.mode = mihomo.mode ?? core.mode
            core.tun = mihomo.tun ?? core.tun
            core.device = mihomo.tun == false ? nil : mihomo.device
        }
        return core
    }


    static let kumoPaths = ["/Applications/Kumo.app/Contents/MacOS/Kumo", NSHomeDirectory() + "/Applications/Kumo.app/Contents/MacOS/Kumo",
                            "/usr/local/bin/kumo", "/opt/homebrew/bin/kumo"]

    /// Kumo's status, or nil when it isn't installed or doesn't answer within two seconds.
    public static func readKumo() async -> Kumo? {
        guard let path = kumoPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        return kumo(await CommandRunner.run(path, ["status", "--json"], timeout: 2).output)
    }

    /// Mihomo's controller, or nil when it needs a secret, isn't there, or doesn't answer within a second.
    public static func readMihomo(controller: String) async -> Mihomo? {
        guard loopback(controller), let url = URL(string: "http://\(controller)/configs") else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1; configuration.timeoutIntervalForResource = 1.5
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return mihomo(data)
    }
}
