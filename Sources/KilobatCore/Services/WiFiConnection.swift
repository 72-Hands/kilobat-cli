@preconcurrency import CoreWLAN
import Foundation

public struct WiFiChoice: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let signal: Int
    public let band: String
    public let secured: Bool
    public let enterprise: Bool
    public let weakSecurity: Bool
    public var known: Bool
    var accessPoint: String?
    public init(id: String, name: String, signal: Int, band: String, secured: Bool, enterprise: Bool, weakSecurity: Bool, known: Bool, bssid: String? = nil) {
        accessPoint = WiFiJoinAttempt.accessPoint(bssid)
        self.id = id; self.name = name; self.signal = signal; self.band = band
        self.secured = secured; self.enterprise = enterprise; self.weakSecurity = weakSecurity; self.known = known
    }
    /// Saved and open networks join on a click, as macOS does; only a new secured network (or an enterprise one) asks first.
    public var joinsOnClick: Bool { !enterprise && (known || !secured) }
}
public struct WiFiChoices: Sendable {
    public let powered: Bool
    public let current: String?
    public let networks: [WiFiChoice]
}
/// CoreWLAN calls block. Keep both scans and association off the UI and Swift cooperative executors.
public actor WiFiConnection {
    private static let wlanQueue = DispatchQueue(label: "co.seifi.kilobat.corewlan", qos: .userInitiated)
    private var scanned: [String: CWNetwork] = [:]
    private var scannedAt: Date?
    public init() {}
    private struct WLANBox<T>: @unchecked Sendable { let value: T }
    private nonisolated static func onWLAN<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let boxed: WLANBox<T> = try await withCheckedThrowingContinuation { continuation in
            wlanQueue.async {
                do { continuation.resume(returning: WLANBox(value: try work())) }
                catch { continuation.resume(throwing: error) }
            }
        }
        return boxed.value
    }
    public func connection() async throws -> WiFiChoices {
        try await Self.onWLAN {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            return WiFiChoices(powered: interface.powerOn(), current: interface.ssid(), networks: [])
        }
    }
    public func scan() async throws -> WiFiChoices {
        let powered: Bool = try await Self.onWLAN {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            return interface.powerOn()
        }
        guard powered else { return WiFiChoices(powered: false, current: nil, networks: []) }
        let found = try await Self.scanAsync(ssid: nil)
        let (strongest, choices, current) = try await Self.onWLAN { () -> ([String: CWNetwork], [WiFiChoice], String?) in
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            let known = Set(interface.configuration()?.networkProfiles.compactMap { ($0 as? CWNetworkProfile)?.ssid } ?? [])
            var strongest: [String: CWNetwork] = [:]
            for network in found {
                guard let name = network.ssid, !name.isEmpty else { continue }
                if network.rssiValue > (strongest[name]?.rssiValue ?? -999) { strongest[name] = network }
            }
            let choices = strongest.map { name, network in
                WiFiChoice(id: name, name: name, signal: network.rssiValue,
                           band: network.wlanChannel?.channelBand == .band2GHz ? "2.4 GHz" : network.wlanChannel?.channelBand == .band5GHz ? "5 GHz" : "6 GHz",
                           secured: !network.supportsSecurity(.none), enterprise: network.supportsSecurity(.enterprise),
                           weakSecurity: (network.supportsSecurity(.WEP) || network.supportsSecurity(.wpaPersonal)) && !network.supportsSecurity(.wpa2Personal) && !network.supportsSecurity(.wpa3Personal), known: known.contains(name), bssid: network.bssid)
            }.sorted { $0.signal != $1.signal ? $0.signal > $1.signal : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return (strongest, choices, interface.ssid())
        }
        scanned = strongest
        scannedAt = Date()
        return WiFiChoices(powered: true, current: current, networks: choices)
    }
    public func join(_ id: String, password: String?) async throws {
        let (_, error) = await joinRecording(id, password: password)
        if let error { throw error }
    }
    /// Capture the evidence at the CoreWLAN call site, even when the first access point fails and the retry succeeds.
    public func joinRecording(_ id: String, password: String?) async -> (WiFiJoinAttempt, (any Error)?) {
        var attempt = WiFiJoinAttempt(name: id)
        guard !Task.isCancelled else { return (attempt, CancellationError()) }
        func mark(_ stage: WiFiJoinAttempt.Stage, _ network: CWNetwork? = nil, error: NSError? = nil, actualBSSID: String? = nil) {
            let address = actualBSSID ?? network?.bssid
            let key = WiFiJoinAttempt.accessPoint(address)
            attempt.steps.append(.init(date: Date(), stage: stage, ap: key, suffix: key.flatMap { _ in address.map { String($0.suffix(5)) } },
                                       signal: network.map(\.rssiValue), channel: network?.wlanChannel?.channelNumber,
                                       domain: error?.domain, code: error?.code))
        }
        let selected = scanned[id]
        mark(.seen, selected)
        let hasInterface = (try? await Self.onWLAN { CWWiFiClient.shared().interface() != nil }) ?? false
        guard hasInterface, let selected else {
            mark(.unavailable)
            return (attempt, WiFiError.rescan)
        }
        let ssid = selected.ssidData ?? Data(id.utf8)
        let security = Self.securityModes(selected)
        let credential: String? = if let password { password } else {
            (try? await Self.onWLAN {
                var saved: NSString?
                return CWKeychainFindWiFiPassword(.user, ssid, &saved) == 0 ? (saved as String?) : nil
            }) ?? nil
        }

        func tryCandidate(_ candidate: CWNetwork) async -> (any Error)? {
            guard !Task.isCancelled else { return CancellationError() }
            mark(.joining, candidate)
            do {
                let actualBSSID = try await associate(to: candidate, password: credential, typed: password != nil)
                // macOS can finish the join on another radio advertising this name.
                mark(.joined, actualBSSID: actualBSSID)
                return nil
            } catch let failure as WiFiJoinError {
                mark(.joinFailed, candidate, error: failure.underlying)
                return failure
            } catch {
                mark(.unconfirmed, candidate)
                return error
            }
        }

        // Fast path: when the menu scan is fresh (<12s), associate directly with the cached CWNetwork
        // instead of paying a redundant directed scan before every join. Only rescan on stale cache or transient retry.
        let fresh = scannedAt.map { Date().timeIntervalSince($0) < 12 } ?? false
        if fresh {
            let firstFailure = await tryCandidate(selected)
            guard let firstFailure else { return (attempt, nil) }
            guard (firstFailure as? WiFiJoinError)?.transient == true, !Task.isCancelled else {
                return (attempt, firstFailure)
            }
            if let rescanned = try? await Self.scanAsync(ssid: ssid) {
                let candidates = rescanned
                    .filter { $0.ssid == id && Self.securityModes($0) == security }
                    .sorted { $0.rssiValue > $1.rssiValue }
                if let address = selected.bssid,
                   let alternate = candidates.first(where: { $0.bssid.map { $0 != address } == true }) {
                    let retryFailure = await tryCandidate(alternate)
                    return (attempt, retryFailure)
                }
            }
            return (attempt, firstFailure)
        }

        let candidates: [CWNetwork]
        do {
            candidates = try await Self.scanAsync(ssid: ssid)
                .filter { $0.ssid == id && Self.securityModes($0) == security }
                .sorted { $0.rssiValue > $1.rssiValue }
        } catch where WiFiScanBusy.matches(error) {
            mark(.scanFailed, error: NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY)))
            candidates = [selected]
        } catch {
            mark(.scanFailed, error: error as NSError)
            return (attempt, error)
        }
        guard let network = candidates.first else {
            mark(.unavailable)
            return (attempt, WiFiError.rescan)
        }
        var failure = await tryCandidate(network)
        if (failure as? WiFiJoinError)?.transient == true, !Task.isCancelled, let address = network.bssid,
           let alternate = candidates.dropFirst().first(where: { $0.bssid.map { $0 != address } == true }) {
            failure = await tryCandidate(alternate)
        }
        return (attempt, failure)
    }

    private static func securityModes(_ network: CWNetwork) -> [Int] {
        WiFiLink.securityValues.filter { CWSecurity(rawValue: $0).map(network.supportsSecurity) ?? false }
    }
    /// Joins `name` on `band`, the strongest access point there, with the password macOS saved: for moving a Mac
    /// from 2.4 GHz to the same router's 5 GHz, under the same name or another. macOS may roam back if 5 GHz is weak.
    public func join(name: String, band: String) async throws {
        // Directed SSID scan first (~150-300ms vs 2-4s full-channel scan); fall back to full scan if needed.
        var found = (try? await Self.scanAsync(ssid: Data(name.utf8)))?.filter { $0.ssid == name && Self.band($0.wlanChannel?.channelBand) == band } ?? []
        if found.isEmpty {
            found = try await Self.scanAsync(ssid: nil).filter { $0.ssid == name && Self.band($0.wlanChannel?.channelBand) == band }
        }
        guard let network = found.max(by: { $0.rssiValue < $1.rssiValue }) else { throw WiFiError.rescan }
        let credential: String? = (try? await Self.onWLAN {
            guard let ssid = network.ssidData else { return nil }
            var saved: NSString?
            return CWKeychainFindWiFiPassword(.user, ssid, &saved) == 0 ? (saved as String?) : nil
        }) ?? nil
        _ = try await associate(to: network, password: credential, typed: false)
    }
    /// Joins `name` on whichever band is strongest, with the password macOS saved: back to the usual Wi-Fi after a
    /// printer's or camera's own network.
    public func join(name: String) async throws {
        try await join(name: name, password: nil)
    }
    /// Joins `name` on its strongest access point with `password`, or the one macOS saved when nil: a saved device's Wi-Fi.
    public func join(name: String, password: String?) async throws {
        try await join(name: name, password: password, scanRetries: 0)
    }

    public func joinHotspot(name: String, password: String) async throws {
        // macOS can serve cached results for ten seconds after a live scan. A just-enabled hotspot may be
        // absent from those results even after its phone has answered.
        try await join(name: name, password: password, scanRetries: 6)
    }

    private func join(name: String, password: String?, scanRetries: Int) async throws {
        let ssid = Data(name.utf8)
        var found = (try? await Self.scanAsync(ssid: ssid))?.filter { $0.ssid == name } ?? []
        if found.isEmpty {
            found = try await Self.scanAsync(ssid: nil).filter { $0.ssid == name }
        }
        let network = try await Self.waitForNetwork(found.max(by: { $0.rssiValue < $1.rssiValue }), retries: scanRetries) {
            try await Self.scanAsync(ssid: ssid).filter { $0.ssid == name }.max { $0.rssiValue < $1.rssiValue }
        }
        let credential: String? = if let password { password } else {
            (try? await Self.onWLAN {
                guard let ssid = network.ssidData else { return nil }
                var saved: NSString?
                return CWKeychainFindWiFiPassword(.user, ssid, &saved) == 0 ? (saved as String?) : nil
            }) ?? nil
        }
        _ = try await associate(to: network, password: credential, typed: password != nil)
    }

    static func waitForNetwork<Network>(
        _ initial: Network?, retries: Int, interval: Duration = .seconds(2), rescan: () async throws -> Network?
    ) async throws -> Network {
        try Task.checkCancellation()
        if let initial { return initial }
        for _ in 0..<retries {
            try await Task.sleep(for: interval)
            let network = try await rescan()
            try Task.checkCancellation()
            if let network { return network }
        }
        throw WiFiError.rescan
    }

    /// Non-blocking scan with busy retry on the dedicated WLAN queue (never blocks Swift's cooperative pool).
    private nonisolated static func scanAsync(ssid: Data?, attempts: Int = 5) async throws -> Set<CWNetwork> {
        for attempt in 1...attempts {
            do {
                return try await onWLAN {
                    guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
                    return try interface.scanForNetworks(withSSID: ssid)
                }
            } catch where WiFiScanBusy.matches(error) {
                if attempt == attempts { throw WiFiScanBusy() }
                try await Task.sleep(for: .milliseconds(350))
            }
        }
        throw WiFiScanBusy()
    }
    /// CoreWLAN can fail an association with a transient error (`tmpErr`, a timeout) while macOS is still switching
    /// networks, then join anyway a moment later. Fast-fail on non-transient errors (e.g. wrong password) instead of
    /// sleeping 6 seconds, and poll asynchronously at 120ms granularity off the cooperative thread pool.
    private func associate(to network: CWNetwork, password: String?, typed: Bool) async throws -> String? {
        let name = network.ssid
        let secured = !network.supportsSecurity(.none)
        let assocError: (any Error)? = try await Self.onWLAN {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            do {
                try interface.associate(to: network, password: password)
                return nil
            } catch {
                return error
            }
        }
        if let assocError {
            let joinError = WiFiJoinError(name: name ?? "", underlying: assocError as NSError, secured: secured, hadPassword: password != nil, typed: typed)
            // Check once immediately; non-transient errors (like wrong password) fail right away without a 6s sleep.
            if let bssid = await Self.confirmSSID(name) { return bssid }
            guard joinError.transient else { throw joinError }
            for _ in 0..<30 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(150))
                if let bssid = await Self.confirmSSID(name) { return bssid }
            }
            throw joinError
        }
        if let bssid = await Self.confirmSSID(name) { return bssid }
        for _ in 0..<25 {
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(120))
            if let bssid = await Self.confirmSSID(name) { return bssid }
        }
        throw WiFiError.notConnected
    }
    private nonisolated static func confirmSSID(_ name: String?) async -> String? {
        guard let name else { return nil }
        return (try? await onWLAN { () -> String? in
            guard let interface = CWWiFiClient.shared().interface(), interface.ssid() == name else { return nil }
            return interface.bssid() ?? ""
        }) ?? nil
    }
    static func band(_ band: CWChannelBand?) -> String {
        switch band { case .band2GHz: "2.4 GHz"; case .band5GHz: "5 GHz"; case .band6GHz: "6 GHz"; default: "Unknown" }
    }
    public func disconnect() async throws {
        try await Self.onWLAN {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            interface.disassociate()
            guard interface.ssid() == nil else { throw WiFiError.notDisconnected }
        }
    }
    public func forget(_ name: String) async throws {
        let interface: String = try await Self.onWLAN {
            guard let name = CWWiFiClient.shared().interface()?.interfaceName else { throw WiFiError.unavailable }
            return name
        }
        try await NetworkTools.forgetWiFi(name, interface: interface)
    }
    public func power(_ on: Bool) async throws {
        try await Self.onWLAN {
            guard let interface = CWWiFiClient.shared().interface() else { throw WiFiError.unavailable }
            try interface.setPower(on)
        }
    }
}
/// macOS turns a scan away with EBUSY while another one is running on the radio: its own Wi-Fi menu's, Location
/// Services', another app's, or a join. That clears within a second or two, so it's a wait, not a failure.
public struct WiFiScanBusy: LocalizedError, Equatable {
    public init() {}
    public static func matches(_ error: any Error) -> Bool {
        if error is WiFiScanBusy { return true }
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && error.code == Int(EBUSY)
    }
    public var errorDescription: String? {
        String(localized: "macOS is busy with another Wi-Fi scan. Try again in a moment.", comment: "Wi-Fi scan refused because another scan is running")
    }
}

extension CWInterface {
    /// A scan that waits out another one already running (`WiFiScanBusy`), up to about three seconds, rather than
    /// failing with "Resource busy". Throws `WiFiScanBusy` when the radio is still busy after that.
    func scanWaitingIfBusy(ssid: Data? = nil, attempts: Int = 5) throws -> Set<CWNetwork> {
        for attempt in 1...attempts {
            do { return try scanForNetworks(withSSID: ssid) } catch where WiFiScanBusy.matches(error) {
                if attempt == attempts { throw WiFiScanBusy() }
                Thread.sleep(forTimeInterval: 0.7)
            }
        }
        throw WiFiScanBusy()
    }
}

/// Why joining a network failed, in words a person can act on. `needsPassword` tells the Wi-Fi menu to ask for one.
public struct WiFiJoinError: LocalizedError {
    public let name: String
    let underlying: NSError
    let secured: Bool
    let hadPassword: Bool
    let typed: Bool

    /// CoreWLAN's timeouts and its `tmpErr`: the network or macOS didn't answer in time, which a retry usually fixes.
    var transient: Bool {
        let text = underlying.localizedDescription + " " + underlying.debugDescription
        return text.contains("tmpErr") || [-3905, -3925, -3931, -3958].contains(underlying.code)
    }
    /// A secured network with no saved password Kilobat could read, or a saved or typed password that was refused.
    public var needsPassword: Bool { secured && !transient }

    public var errorDescription: String? {
        if transient { return String(localized: "\(name) didn’t answer in time. Try again in a moment.", comment: "Wi-Fi join failed with a temporary error; the argument is the network name") }
        if secured && typed { return String(localized: "Couldn’t join \(name). Check the password and try again.", comment: "Wi-Fi join with a typed password failed; the argument is the network name") }
        if secured { return String(localized: "Couldn’t join \(name) with the saved password. Enter it to try again.", comment: "Wi-Fi join with the saved password failed; the argument is the network name") }
        return String(localized: "Couldn’t join \(name). Try again, or open Wi-Fi Settings.", comment: "Wi-Fi join failed; the argument is the network name")
    }
}

private enum WiFiError: LocalizedError {
    case unavailable, rescan, notConnected, notDisconnected
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "No Wi-Fi interface is available.")
        case .rescan: String(localized: "This network is no longer available. Refresh and try again.")
        case .notConnected: String(localized: "The Mac did not join the selected network. Try again or open Wi-Fi Settings.")
        case .notDisconnected: String(localized: "macOS kept the connection active. Use Wi-Fi Settings to disconnect.")
        }
    }
}
