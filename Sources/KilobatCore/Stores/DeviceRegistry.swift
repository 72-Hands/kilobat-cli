import Foundation
import Observation

/// What the person said about a device on their network. No verdict yet means it was learned or is new.
public enum DeviceVerdict: String, Codable, Sendable, CaseIterable { case mine, unknown, ignored }

/// A device Kilobat has seen on one network, keyed by its hardware (MAC) address.
///
/// Phones, tablets and laptops join Wi-Fi with a private address (the locally administered bit set), which
/// usually stays fixed per network but can rotate. Such a device is also recognised by the name it gives itself
/// (Bonjour or the router's DHCP name) when that name is specific, such as Ritas-iPad; its old addresses are kept
/// in `aliases`. The maker (from the address's OUI) is never used to tell devices apart: every iPhone is Apple,
/// and a private address has no maker at all.
public struct KnownDevice: Codable, Identifiable, Sendable, Equatable {
    public var id: String { mac }
    /// Lowercase and zero-padded, `aa:bb:cc:dd:ee:ff`.
    public var mac: String
    /// Earlier private addresses of the same device.
    public var aliases: [String]? = nil
    /// The name the person gave it.
    public var name: String? = nil
    /// The name it gives itself on the network, as Bonjour or the router's DNS reports it.
    public var hostname: String? = nil
    /// The maker registered for the address, from the bundled IEEE table; nil for private addresses.
    public var vendor: String? = nil
    /// Its IPv4 address when last seen.
    public var address: String? = nil
    public var verdict: DeviceVerdict? = nil
    public var firstSeen: Date
    public var lastSeen: Date
    /// When it joined, or came back after an hour or more away: what a call report compares with a freeze.
    public var arrived: Date
    /// Seen before Kilobat watched this network (its first scan, or a network that isn't marked home), so never alerted.
    public var learned: Bool? = nil
    /// When the new-device notification went out.
    public var alerted: Date? = nil
    /// What it says about itself on the network (Bonjour services, model names, UPnP), merged over scans.
    public var signals: DeviceSignals? = nil
    /// The type the person chose, which beats every signal.
    public var userType: DeviceType? = nil

    public init(mac: String, name: String? = nil, hostname: String? = nil, vendor: String? = nil, address: String? = nil, verdict: DeviceVerdict? = nil,
                firstSeen: Date, lastSeen: Date? = nil, arrived: Date? = nil, learned: Bool? = nil) {
        self.mac = mac; self.name = name; self.hostname = hostname; self.vendor = vendor; self.address = address; self.verdict = verdict
        self.firstSeen = firstSeen; self.lastSeen = lastSeen ?? firstSeen; self.arrived = arrived ?? firstSeen; self.learned = learned
    }

    public enum Status: String, Codable, Sendable { case new, known, unknown, ignored }
    /// New until answered, unless it was learned; yours or learned is known.
    public var status: Status {
        switch verdict {
        case .mine: .known
        case .unknown: .unknown
        case .ignored: .ignored
        case nil: learned == true ? .known : .new
        }
    }
    public var privateAddress: Bool { MACAddress.locallyAdministered(mac) }
    public var macs: [String] { [mac] + (aliases ?? []) }
    /// What kind of device it is: the person's choice, else Kilobat's reading of its signals, name and maker.
    /// `router` says it is the network's gateway.
    public func guess(router: Bool = false) -> DeviceGuess {
        let auto = DeviceClassifier.classify(signals: signals, vendor: vendor, hostname: hostname, router: router)
        guard let userType else { return auto }
        return DeviceGuess(type: userType, confidence: .set, brand: auto.type == userType || DeviceClassifier.related(auto.type, userType) ? auto.brand : nil,
                           evidence: String(localized: "you chose it", comment: "Why Kilobat says a device is of a type: the user set it"))
    }
    /// HomeKit, Matter, Thread border router.
    public var tags: [DeviceTag] { signals?.tags ?? [] }
    /// The name to show: the person's, else the device's own, else its maker's.
    public var label: String {
        if let name, !name.isEmpty { return name }
        if let own = DeviceNames.readable(hostname) { return own }
        if let vendor { return String(localized: "\(vendor) device", comment: "A device on the network named by its maker, such as “Samsung device”") }
        return privateAddress ? String(localized: "Device with a private address", comment: "A device on the network that hides its maker behind a private Wi-Fi address")
                              : String(localized: "Unnamed device", comment: "A device on the network with no name or maker")
    }
    /// How a call report names it: the person's or the device's own name, else "a new Samsung device"; nil when nothing specific is known.
    public var callName: String? {
        if let name, !name.isEmpty { return name }
        if let own = DeviceNames.readable(hostname) { return own }
        let guess = guess()
        if guess.sure { return String(localized: "a new \(guess.named)", comment: "Call report: an unnamed device that just joined the network, named by its type, such as “a new Wyze camera”") }
        return vendor.map { String(localized: "a new \($0) device", comment: "Call report: an unnamed device that just joined the network, named by its maker, such as “a new Samsung device”") }
    }
}

/// One network's devices and whether Kilobat watches it for new ones.
public struct DeviceNetwork: Codable, Sendable, Equatable {
    public var name: String
    /// Marked as the person's home network: Kilobat scans it and says when a new device joins.
    public var home = false
    /// The first scan while it was home, which learns every device present without alerting.
    public var baseline: Date? = nil
    /// The router's MAC address, so the CLI can tell which network it is on without the app.
    public var router: String? = nil
    public var devices: [KnownDevice] = []
    public init(name: String) { self.name = name }
    public func index(of mac: String) -> Int? {
        guard let mac = MACAddress.normalized(mac) else { return nil }
        return devices.firstIndex { $0.macs.contains(mac) }
    }
}

/// A device in the neighbour cache during one scan.
public struct DeviceSighting: Sendable, Equatable {
    public let mac: String
    public let address: String
    public var hostname: String?
    /// What it announced during the scan: Bonjour services and its UPnP description.
    public var signals: DeviceSignals?
    public init(mac: String, address: String, hostname: String? = nil, signals: DeviceSignals? = nil) {
        self.mac = mac; self.address = address; self.hostname = hostname; self.signals = signals
    }
}

/// Every network's devices, as saved in devices.json. Pure, so learning and matching can be tested.
public struct DeviceBook: Codable, Sendable, Equatable {
    public var networks: [String: DeviceNetwork] = [:]
    /// A device away this long counts as arriving again when it reappears.
    public static let away: TimeInterval = 3600
    /// Devices kept per network; the oldest unnamed, unanswered ones go first.
    public static let limit = 400
    public init() {}

    /// Records what a scan saw on `key` and returns the devices that joined since Kilobat began watching it. The
    /// first scan of a home network, and any scan of a network that isn't home, learns devices silently.
    @discardableResult
    public mutating func observe(_ sightings: [DeviceSighting], network key: String, name: String, router: String? = nil,
                                 vendor: (String) -> String? = { _ in nil }, names: [String: String] = [:], now: Date = Date()) -> [KnownDevice] {
        var net = networks[key] ?? DeviceNetwork(name: name)
        net.name = name
        if let router = router.flatMap(MACAddress.normalized) { net.router = router }
        let watching = net.home && net.baseline != nil
        var seen: [String: DeviceSighting] = [:]
        for sighting in sightings {
            guard let mac = MACAddress.normalized(sighting.mac), MACAddress.unicast(mac) else { continue }
            seen[mac] = DeviceSighting(mac: mac, address: sighting.address, hostname: sighting.hostname ?? seen[mac]?.hostname,
                                       signals: DeviceSignals.merge(seen[mac]?.signals, sighting.signals))
        }
        var macToIndex: [String: Int] = [:]
        macToIndex.reserveCapacity(net.devices.count)
        for (idx, device) in net.devices.enumerated() {
            macToIndex[device.mac] = idx
            if let aliases = device.aliases {
                for alias in aliases { macToIndex[alias] = idx }
            }
        }
        var stableCandidates: [String: [Int]] = [:]
        var builtStableCandidates = false
        func ensureStableCandidates() {
            guard !builtStableCandidates else { return }
            builtStableCandidates = true
            for (idx, device) in net.devices.enumerated() {
                guard device.privateAddress, device.verdict == nil,
                      let key = DeviceNames.stable(device.hostname),
                      !device.macs.contains(where: { seen[$0] != nil }) else { continue }
                stableCandidates[key, default: []].append(idx)
            }
        }
        var touched: Set<Int> = [], newcomers: [KnownDevice] = []
        for sighting in seen.values.sorted(by: { $0.mac < $1.mac }) {
            if let index = macToIndex[sighting.mac] {
                update(&net.devices[index], with: sighting, now: now); touched.insert(index); continue
            }
            // A private address the same specific name used before: the device rotated its address, unless the old one is here too.
            if MACAddress.locallyAdministered(sighting.mac), let stableKey = DeviceNames.stable(sighting.hostname) {
                ensureStableCandidates()
                if let index = stableCandidates[stableKey]?.first(where: { !touched.contains($0) }) {
                    var device = net.devices[index]
                    device.aliases = Array(([device.mac] + (device.aliases ?? [])).prefix(8))
                    device.mac = sighting.mac
                    update(&device, with: sighting, now: now)
                    net.devices[index] = device; touched.insert(index)
                    macToIndex[sighting.mac] = index
                    continue
                }
            }
            var device = KnownDevice(mac: sighting.mac, name: names[sighting.mac], hostname: sighting.hostname,
                                     vendor: MACAddress.locallyAdministered(sighting.mac) ? nil : vendor(sighting.mac), address: sighting.address,
                                     firstSeen: now, learned: watching ? nil : true)
            if device.name?.isEmpty == true { device.name = nil }
            device.signals = sighting.signals?.isEmpty == false ? sighting.signals : nil
            let newIdx = net.devices.count
            net.devices.append(device); touched.insert(newIdx); macToIndex[sighting.mac] = newIdx
            if watching { newcomers.append(device) }
        }
        if net.home && net.baseline == nil { net.baseline = now }
        if net.devices.count > Self.limit {
            let keep = net.devices.enumerated().sorted { a, b in
                let ka = a.element.name != nil || a.element.verdict != nil, kb = b.element.name != nil || b.element.verdict != nil
                return ka != kb ? ka : a.element.lastSeen > b.element.lastSeen
            }.prefix(Self.limit).map(\.offset)
            net.devices = Set(keep).sorted().map { net.devices[$0] }
        }
        networks[key] = net
        return newcomers
    }

    private func update(_ device: inout KnownDevice, with sighting: DeviceSighting, now: Date) {
        if now.timeIntervalSince(device.lastSeen) >= Self.away { device.arrived = now }
        device.lastSeen = max(device.lastSeen, now)
        device.address = sighting.address
        if let hostname = sighting.hostname { device.hostname = hostname }
        device.signals = DeviceSignals.merge(device.signals, sighting.signals)
    }

    public mutating func setHome(_ home: Bool, network key: String, name: String) {
        var net = networks[key] ?? DeviceNetwork(name: name)
        net.home = home
        networks[key] = net
    }

    /// Sets the verdict for the device with this address on `network`, or on every network that has it. False when none has.
    @discardableResult
    public mutating func setVerdict(_ verdict: DeviceVerdict?, mac: String, network: String? = nil) -> Bool {
        edit(mac: mac, network: network) { $0.verdict = verdict }
    }

    /// Names the device; an empty name removes it.
    @discardableResult
    public mutating func rename(mac: String, to name: String, network: String? = nil) -> Bool {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        return edit(mac: mac, network: network) { $0.name = clean.isEmpty ? nil : clean }
    }

    /// Sets the device's type, or with nil goes back to Kilobat's own reading.
    @discardableResult
    public mutating func setType(_ type: DeviceType?, mac: String, network: String? = nil) -> Bool {
        edit(mac: mac, network: network) { $0.userType = type }
    }

    public mutating func markAlerted(mac: String, network: String, at date: Date = Date()) {
        edit(mac: mac, network: network) { $0.alerted = date }
    }
    public mutating func markAlerted(macs: [String], network: String, at date: Date = Date()) {
        guard var net = networks[network] else { return }
        var changed = false
        for mac in macs {
            if let index = net.index(of: mac) {
                net.devices[index].alerted = date; changed = true
            }
        }
        if changed { networks[network] = net }
    }

    @discardableResult
    private mutating func edit(mac: String, network: String?, _ change: (inout KnownDevice) -> Void) -> Bool {
        var found = false
        for key in network.map({ [$0] }) ?? Array(networks.keys) {
            guard var net = networks[key], let index = net.index(of: mac) else { continue }
            change(&net.devices[index]); networks[key] = net; found = true
        }
        return found
    }

    public func device(mac: String, network: String) -> KnownDevice? {
        guard let net = networks[network], let index = net.index(of: mac) else { return nil }
        return net.devices[index]
    }

    /// The network whose router has this MAC address.
    public func network(router mac: String) -> String? {
        guard let mac = MACAddress.normalized(mac) else { return nil }
        return networks.filter { $0.value.router == mac }.max { ($0.value.devices.map(\.lastSeen).max() ?? .distantPast) < ($1.value.devices.map(\.lastSeen).max() ?? .distantPast) }?.key
    }

    /// Devices that joined or came back on `network` between the two dates, apart from its router and ones learned at the first scan.
    public func arrivals(network: String, from start: Date, to end: Date) -> [KnownDevice] {
        guard let net = networks[network] else { return [] }
        return net.devices.filter { device in
            device.arrived >= start && device.arrived <= end && device.mac != net.router && !(device.learned == true && device.arrived == device.firstSeen)
        }
    }
}

/// What to tell the person about the devices a scan found new.
public enum DeviceAlert: Equatable, Sendable {
    /// One device, with its answers.
    case one(KnownDevice)
    /// Several at once, as after the router restarts: one notification that opens the list.
    case several(Int)

    /// Nil when there is nothing to say, or alerts aren't allowed (Kilobat Pro and notification permission).
    public static func decide(_ newcomers: [KnownDevice], allowed: Bool) -> DeviceAlert? {
        let fresh = newcomers.filter { $0.verdict == nil && $0.alerted == nil && $0.learned != true }
        guard allowed, let first = fresh.first else { return nil }
        return fresh.count == 1 ? .one(first) : .several(fresh.count)
    }

    /// "A new Wyze camera joined The Batcave" when Kilobat is sure of the type, else "A new device joined The Batcave".
    public static func title(network: String, device: KnownDevice) -> String {
        let guess = device.guess()
        guard guess.sure else { return title(network: network) }
        return String(localized: "A new \(guess.named) joined \(network)", comment: "Notification title; the arguments are a device's maker and type, such as “Wyze camera”, and the home network's Wi-Fi name")
    }
    /// "A new device joined The Batcave"; the name stays on this Mac.
    public static func title(network: String, count: Int = 1) -> String {
        count == 1 ? String(localized: "A new device joined \(network)", comment: "Notification title; the argument is the home network's Wi-Fi name")
                   : String(localized: "\(count) new devices joined \(network)", comment: "Notification title; the arguments are a count and the home network's Wi-Fi name")
    }
    /// What is known: the device's name or maker, its address and when it joined.
    public static func body(_ device: KnownDevice) -> String {
        let guess = device.guess()
        var parts = [device.label]
        // "Probably a camera (Wyze)" says more than "Wyze Labs device"; a sure type is in the title already.
        let named = !(device.name ?? "").isEmpty || DeviceNames.readable(device.hostname) != nil
        if guess.type != .unknown, !guess.sure {
            if named { parts.append(guess.label) } else { parts = [guess.label] }
        } else if guess.sure, !named {
            parts = []
        }
        if let address = device.address { parts.append(address) }
        parts.append(String(localized: "first seen \(device.firstSeen.formatted(date: .omitted, time: .shortened))", comment: "Notification detail; the argument is a time"))
        return parts.joined(separator: " · ")
    }
    public static func body(count: Int) -> String {
        String(localized: "Open Kilobat to say which are yours.", comment: "Notification body when several new devices joined at once")
    }
    /// What to do about a device the person doesn't recognise.
    public static let advice = String(localized: "Check your router’s list of connected devices for it, and if you still don’t know it, change your Wi-Fi password. Everything you haven’t given the new password to drops off. Give visitors a guest network.", comment: "Advice for a device on the home network the user doesn't recognise")
}

/// MAC address helpers: normalising `arp`'s unpadded form and reading the address's flag bits.
public enum MACAddress {
    @inline(__always) private static func hexDigit(_ byte: UInt8) -> UInt8? {
        if byte >= 48 && byte <= 57 { return byte - 48 }
        if byte >= 97 && byte <= 102 { return byte - 87 }
        if byte >= 65 && byte <= 70 { return byte - 55 }
        return nil
    }
    @inline(__always) private static func hexChar(_ nibble: UInt8) -> UInt8 {
        nibble < 10 ? (48 + nibble) : (87 + nibble)
    }
    private static func parseBytes(_ text: String) -> (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)? {
        let utf8 = text.utf8
        var out: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        var octetIndex = 0
        var digits = 0
        var value: UInt8 = 0
        for byte in utf8 {
            if byte == 58 || byte == 45 { // ':' or '-'
                guard digits >= 1 && digits <= 2 && octetIndex < 5 else { return nil }
                switch octetIndex {
                case 0: out.0 = value
                case 1: out.1 = value
                case 2: out.2 = value
                case 3: out.3 = value
                default: out.4 = value
                }
                octetIndex += 1; digits = 0; value = 0
            } else if let d = hexDigit(byte) {
                guard digits < 2 else { return nil }
                value = (value << 4) | d
                digits += 1
            } else {
                return nil
            }
        }
        guard octetIndex == 5 && digits >= 1 && digits <= 2 else { return nil }
        out.5 = value
        return out
    }
    /// `0:1a:2b:3:4:5` or `00-1A-2B-03-04-05` as `00:1a:2b:03:04:05`; nil when it isn't six bytes.
    public static func normalized(_ text: String) -> String? {
        guard let b = parseBytes(text) else { return nil }
        var buf: [UInt8] = [
            hexChar(b.0 >> 4), hexChar(b.0 & 0xF), 58,
            hexChar(b.1 >> 4), hexChar(b.1 & 0xF), 58,
            hexChar(b.2 >> 4), hexChar(b.2 & 0xF), 58,
            hexChar(b.3 >> 4), hexChar(b.3 & 0xF), 58,
            hexChar(b.4 >> 4), hexChar(b.4 & 0xF), 58,
            hexChar(b.5 >> 4), hexChar(b.5 & 0xF)
        ]
        return String(decoding: buf, as: UTF8.self)
    }
    static func firstOctet(_ mac: String) -> UInt8? { parseBytes(mac)?.0 }
    /// The locally administered bit: a private (random) Wi-Fi address rather than one the maker assigned.
    public static func locallyAdministered(_ mac: String) -> Bool { (parseBytes(mac)?.0 ?? 0) & 0x02 != 0 }
    /// A single device, not broadcast or multicast, and not all zeros.
    public static func unicast(_ mac: String) -> Bool {
        guard let b = parseBytes(mac) else { return false }
        return b.0 & 0x01 == 0 && (b.0 | b.1 | b.2 | b.3 | b.4 | b.5) != 0
    }
    /// The first three bytes, for the maker table.
    public static func oui(_ mac: String) -> UInt32? {
        guard let b = parseBytes(mac) else { return nil }
        return UInt32(b.0) << 16 | UInt32(b.1) << 8 | UInt32(b.2)
    }
}

/// The names devices give themselves: shown when readable, and used to recognise a private address that rotated
/// only when specific enough that two devices are unlikely to share it.
public enum DeviceNames {
    static let suffixes = [".local", ".lan", ".home", ".home.arpa", ".localdomain", ".domain", ".router", ".gateway", ".fritz.box", ".station", ".internal", ".box"]
    /// Names many devices share out of the box.
    static let generic: Set<String> = ["iphone", "ipad", "ipod", "android", "localhost", "unknown", "espressif", "esp", "galaxy", "pixel", "macbook", "macbook-pro",
                                       "macbook-air", "imac", "mac", "mac-mini", "watch", "apple-watch", "appletv", "apple-tv", "homepod", "chromecast", "amazon", "echo",
                                       "kindle", "fire-tv", "firetv", "roku", "tv", "printer", "laptop", "desktop", "pc", "phone", "tablet", "dhcp", "host", "device",
                                       "client", "wlan0", "station", "raspberrypi", "linux", "windows", "nintendo", "playstation", "xbox", "sonos", "router", "gateway"]

    /// "Ritas-iPad.local." as "Ritas-iPad"; nil for an empty name or an address.
    public static func readable(_ hostname: String?) -> String? {
        guard var name = hostname?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        while name.hasSuffix(".") { name.removeLast() }
        for suffix in suffixes where name.lowercased().hasSuffix(suffix) && name.count > suffix.count { name = String(name.dropLast(suffix.count)) }
        guard !name.isEmpty, name.contains(where: \.isLetter), !name.allSatisfy({ $0.isHexDigit || ".:-".contains($0) }) || name.count < 7 else { return nil }
        return name
    }

    private static let trailingNumberRegex = try! NSRegularExpression(pattern: #"(-|\s\()\d{1,2}\)?$"#)

    /// The name lowercased, without a domain or the "-2" macOS and iOS add on a clash; nil when it's generic.
    public static func stable(_ hostname: String?) -> String? {
        guard let readable = readable(hostname) else { return nil }
        var name = readable.lowercased().split(separator: ".").first.map(String.init) ?? ""
        let nsRange = NSRange(name.startIndex..<name.endIndex, in: name)
        if let match = trailingNumberRegex.firstMatch(in: name, range: nsRange),
           let range = Range(match.range, in: name) { name.removeSubrange(range) }
        name = name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        guard name.count >= 3, name.contains(where: \.isLetter), !generic.contains(name) else { return nil }
        return name
    }
}

/// devices.json in Kilobat's Application Support folder: every network's devices with the person's names and answers.
/// Never sent anywhere. The CLI writes the same file, so each change rereads it first.
@MainActor @Observable public final class DeviceRegistry {
    public private(set) var book = DeviceBook()
    public private(set) var persistenceError: String?
    private let file: URL
    @ObservationIgnored private var stamp: Date?

    public init(directory: URL? = nil) {
        let folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kilobat")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("devices.json")
        reload()
    }

    /// Reads the file again when something else, such as the CLI, changed it.
    public func reload() {
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard modified != stamp || modified == nil else { return }
        stamp = modified
        book = StoredJSON.read(file) ?? DeviceBook()
    }

    private func change(_ edit: (inout DeviceBook) -> Void) {
        reload()
        var next = book
        edit(&next)
        guard next != book else { return }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(next).write(to: file, options: .atomic)
            book = next
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            stamp = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            persistenceError = nil
        } catch { persistenceError = error.localizedDescription }
    }

    @discardableResult
    public func observe(_ sightings: [DeviceSighting], network key: String, name: String, router: String? = nil,
                        vendor: (String) -> String? = { DeviceVendors.shared.vendor(for: $0) }, names: [String: String] = [:], now: Date = Date()) -> [KnownDevice] {
        var newcomers: [KnownDevice] = []
        change { newcomers = $0.observe(sightings, network: key, name: name, router: router, vendor: vendor, names: names, now: now) }
        return newcomers
    }
    /// Enriches only devices whose address was recently learned from the neighbour cache on this network.
    /// Bonjour instance/friendly names are not identities: repeated names and ambiguous or stale addresses never
    /// attach a model to a different device. This does not add devices, rename them, or emit new-device alerts.
    public func observeServices(_ services: [BonjourService], network: String, now: Date = Date()) {
        guard network != "unknown", !services.isEmpty else { return }
        let grouped = BonjourBrowse.byAddress(services)
        change { book in
            guard var net = book.networks[network] else { return }
            for (address, services) in grouped {
                let matches = net.devices.indices.filter { index in
                    let device = net.devices[index]
                    let age = now.timeIntervalSince(device.lastSeen)
                    return device.address == address && age >= 0 && age <= 600
                }
                guard matches.count == 1, let index = matches.first,
                      let signals = DeviceSignals.from(services: services) else { continue }
                net.devices[index].signals = DeviceSignals.merge(net.devices[index].signals, signals)
            }
            book.networks[network] = net
        }
    }
    public func isHome(_ network: String) -> Bool { book.networks[network]?.home == true }
    public func setHome(_ home: Bool, network: String, name: String) { change { $0.setHome(home, network: network, name: name) } }
    @discardableResult
    public func setVerdict(_ verdict: DeviceVerdict?, mac: String, network: String? = nil) -> Bool {
        var found = false; change { found = $0.setVerdict(verdict, mac: mac, network: network) }; return found
    }
    @discardableResult
    public func rename(mac: String, to name: String, network: String? = nil) -> Bool {
        var found = false; change { found = $0.rename(mac: mac, to: name, network: network) }; return found
    }
    @discardableResult
    public func setType(_ type: DeviceType?, mac: String, network: String? = nil) -> Bool {
        var found = false; change { found = $0.setType(type, mac: mac, network: network) }; return found
    }
    public func markAlerted(mac: String, network: String, at date: Date = Date()) { change { $0.markAlerted(mac: mac, network: network, at: date) } }
    public func markAlerted(macs: [String], network: String, at date: Date = Date()) { change { $0.markAlerted(macs: macs, network: network, at: date) } }
    /// MAC addresses on `network` whose UPnP description Kilobat already has, so a scan doesn't fetch it again.
    public func described(on network: String) -> Set<String> {
        Set(devices(on: network).filter { !($0.signals?.upnp.isEmpty ?? true) }.flatMap(\.macs))
    }
    public func devices(on network: String) -> [KnownDevice] { book.networks[network]?.devices ?? [] }
    public func device(mac: String, network: String) -> KnownDevice? { book.device(mac: mac, network: network) }
}
