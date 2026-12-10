import Foundation

public enum DomainPolicy {
    public static func parseList(_ data: Data) throws -> [String] {
        func invalid(_ message: String) -> NSError { NSError(domain: "Kilobat", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        guard data.count <= 5_000_000 else { throw invalid(String(localized: "List is larger than 5 MB.")) }
        var domains = Set<String>()
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        for line in text.split(whereSeparator: \.isNewline) {
            let clean = (line.split(separator: "#", omittingEmptySubsequences: false).first ?? "").trimmingCharacters(in: .whitespaces)
            if clean.isEmpty { continue }
            if clean.contains("|") || clean.hasPrefix("!") || clean.hasPrefix("[") { throw invalid(String(localized: "Use a plain domains or hosts list; Adblock syntax is not supported.")) }
            // Hosts files map addresses to names; only the names after them are blocked. A line with only an
            // address or range blocks that address.
            let all = clean.split(whereSeparator: \.isWhitespace).map(String.init)
            let words = all.count == 1 ? all : Array(all.drop(while: isAddress))
            for word in words {
                guard let entry = entry(word) else { continue }
                domains.insert(entry)
                guard domains.count <= 10000 else { throw invalid(String(localized: "Use at most 10,000 domains.")) }
            }
        }
        guard !domains.isEmpty else { throw invalid(String(localized: "No domains found in list.")) }
        return domains.sorted()
    }

    /// One blocklist entry: a domain (a leading `*.` is accepted and means the same), an IP address or a CIDR range.
    public static func entry(_ word: String) -> String? {
        var domain = word.lowercased().trimmingCharacters(in: .whitespaces)
        if domain.hasPrefix("*.") { domain.removeFirst(2) }
        domain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if let range = AddressRange(domain) {
            // Hosts files point names at 0.0.0.0 or loopback; those addresses are not themselves worth blocking.
            let local = range.bytes.allSatisfy { $0 == 0 } || range.bytes.first == 127 || range.bytes == [UInt8](repeating: 0, count: 15) + [1]
            return range.isEverything || local ? nil : range.description
        }
        if ["localhost", "localhost.localdomain", "broadcasthost", "ip6-localhost", "ip6-loopback"].contains(domain) { return nil }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard domain.count <= 253, labels.count > 1,
              domain.contains(where: { $0.isLetter }), labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }) else { return nil }
        return domain
    }

    static func isAddress(_ word: String) -> Bool {
        word.contains(":") || (!word.isEmpty && word.allSatisfy { $0.isNumber || $0 == "." })
    }

    public static func matches(_ host: String, domain: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var domain = domain.lowercased()
        if domain.hasPrefix("*.") { domain.removeFirst(2) }
        domain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return !domain.isEmpty && (host == domain || host.hasSuffix("." + domain))
    }
    /// The entry that blocks a connection, matching the hostname against domains and the remote address
    /// against IPs and ranges. An app's exceptions win.
    public static func blocked(_ host: String?, address: String? = nil, app: String, domains: [String], exceptions: [String: [String]]) -> String? {
        let ip = address.flatMap(AddressRange.parse) ?? host.flatMap(AddressRange.parse)
        func hit(_ entry: String) -> Bool {
            if let range = AddressRange(entry) { return ip.map(range.contains) ?? false }
            return host.map { matches($0, domain: entry) } ?? false
        }
        guard !(exceptions[app] ?? []).contains(where: hit) else { return nil }
        return domains.first(where: hit)
    }

    /// A blocklist parsed once: each entry is an address range or a normalised domain. `first` gives what
    /// `blocked(_:address:app:domains:exceptions:)` gives for the same lists, without parsing every entry per flow.
    public struct Compiled: Sendable {
        enum Entry: Sendable { case range(AddressRange), domain(String, suffix: String) }
        struct IndexedRange: Sendable { let index: Int; let text: String; let range: AddressRange }
        struct ExceptionSet: Sendable {
            var domains: Set<String> = []
            var ranges: [AddressRange] = []
            var isEmpty: Bool { domains.isEmpty && ranges.isEmpty }
        }
        /// Normalized domain -> earliest (index, original text) in input order.
        let domainIndex: [String: (index: Int, text: String)]
        let ranges: [IndexedRange]
        let exceptions: [String: ExceptionSet]

        public init(domains: [String] = [], exceptions: [String: [String]] = [:]) {
            var domainIndex: [String: (index: Int, text: String)] = [:]
            domainIndex.reserveCapacity(domains.count)
            var ranges: [IndexedRange] = []
            for (idx, raw) in domains.enumerated() {
                switch Self.entry(raw) {
                case .range(let range):
                    ranges.append(IndexedRange(index: idx, text: raw, range: range))
                case .domain(let name, _):
                    if !name.isEmpty, domainIndex[name] == nil {
                        domainIndex[name] = (idx, raw)
                    }
                }
            }
            self.domainIndex = domainIndex
            self.ranges = ranges
            var compiledExceptions: [String: ExceptionSet] = [:]
            compiledExceptions.reserveCapacity(exceptions.count)
            for (app, list) in exceptions where !list.isEmpty {
                var set = ExceptionSet()
                for raw in list {
                    switch Self.entry(raw) {
                    case .range(let range): set.ranges.append(range)
                    case .domain(let name, _): if !name.isEmpty { set.domains.insert(name) }
                    }
                }
                if !set.isEmpty { compiledExceptions[app] = set }
            }
            self.exceptions = compiledExceptions
        }
        static func entry(_ text: String) -> Entry {
            if let range = AddressRange(text) { return .range(range) }
            var domain = text.lowercased()
            if domain.hasPrefix("*.") { domain.removeFirst(2) }
            let name = Self.trimDots(domain)
            return .domain(name, suffix: "." + name)
        }
        @inline(__always) private static func normalizeHost(_ host: String) -> String {
            var s = host.lowercased()
            if s.first == "." || s.last == "." { s = trimDots(s) }
            return s
        }
        @inline(__always) private static func trimDots(_ s: String) -> String {
            var start = s.startIndex, end = s.endIndex
            while start < end && s[start] == "." { start = s.index(after: start) }
            while end > start && s[s.index(before: end)] == "." { end = s.index(before: end) }
            return start == s.startIndex && end == s.endIndex ? s : String(s[start..<end])
        }
        @inline(__always) private static func matchesDomainSet(_ name: String, in set: Set<String>) -> Bool {
            guard !name.isEmpty else { return false }
            if set.contains(name) { return true }
            var cursor = name.startIndex
            while let dot = name[cursor...].firstIndex(of: ".") {
                let next = name.index(after: dot)
                guard next < name.endIndex else { break }
                if set.contains(String(name[next...])) { return true }
                cursor = next
            }
            return false
        }
        public func first(_ host: String?, address: String? = nil, app: String) -> String? {
            let hasDomains = !domainIndex.isEmpty
            let hasRanges = !ranges.isEmpty
            guard hasDomains || hasRanges else { return nil }
            let appExceptions = exceptions[app]
            let needsIP = hasRanges || (appExceptions?.ranges.isEmpty == false)
            let ip = needsIP ? (address.flatMap(AddressRange.parse) ?? host.flatMap(AddressRange.parse)) : nil
            let needsName = hasDomains || (appExceptions?.domains.isEmpty == false)
            let name = needsName ? host.map(Self.normalizeHost) : nil
            if let appExceptions {
                if let name, !appExceptions.domains.isEmpty, Self.matchesDomainSet(name, in: appExceptions.domains) { return nil }
                if let ip, !appExceptions.ranges.isEmpty, appExceptions.ranges.contains(where: { $0.contains(ip) }) { return nil }
            }
            var bestIndex = Int.max
            var bestText: String?
            if hasDomains, let name, !name.isEmpty {
                if let hit = domainIndex[name], hit.index < bestIndex {
                    bestIndex = hit.index; bestText = hit.text
                }
                var cursor = name.startIndex
                while let dot = name[cursor...].firstIndex(of: ".") {
                    let next = name.index(after: dot)
                    guard next < name.endIndex else { break }
                    if let hit = domainIndex[String(name[next...])], hit.index < bestIndex {
                        bestIndex = hit.index; bestText = hit.text
                    }
                    cursor = next
                }
            }
            if hasRanges, let ip {
                for item in ranges {
                    if item.index >= bestIndex { break }
                    if item.range.contains(ip) {
                        bestIndex = item.index; bestText = item.text
                        break
                    }
                }
            }
            return bestText
        }
        /// Whether the app has an exception covering this host or address ("despite the blocklist").
        public func excepts(_ host: String?, address: String? = nil, app: String) -> Bool {
            guard let appExceptions = exceptions[app] else { return false }
            if !appExceptions.domains.isEmpty, let host {
                let name = Self.normalizeHost(host)
                if Self.matchesDomainSet(name, in: appExceptions.domains) { return true }
            }
            if !appExceptions.ranges.isEmpty, let ip = address.flatMap(AddressRange.parse) ?? host.flatMap(AddressRange.parse) {
                if appExceptions.ranges.contains(where: { $0.contains(ip) }) { return true }
            }
            return false
        }
    }
}

/// An IPv4 or IPv6 address, or a CIDR range of them.
struct AddressRange: CustomStringConvertible, Sendable {
    let bytes: [UInt8]
    let prefix: Int
    init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let bytes = Self.parse(String(parts[0])) else { return nil }
        let bits = bytes.count * 8
        if parts.count == 2 { guard let prefix = Int(parts[1]), (0...bits).contains(prefix) else { return nil }; self.prefix = prefix } else { prefix = bits }
        self.bytes = bytes
    }
    var isEverything: Bool { prefix == 0 }
    var description: String {
        let address: String
        if bytes.count == 4 { address = bytes.map(String.init).joined(separator: ".") }
        else {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN)), raw = bytes
            address = inet_ntop(AF_INET6, &raw, &buffer, socklen_t(buffer.count)) != nil ? String(cString: buffer) : ""
        }
        return prefix == bytes.count * 8 ? address : address + "/\(prefix)"
    }
    func contains(_ other: [UInt8]) -> Bool {
        guard other.count == bytes.count else { return false }
        var remaining = prefix
        for index in bytes.indices where remaining > 0 {
            let take = min(8, remaining), mask = UInt8(truncatingIfNeeded: 0xFF << (8 - take))
            if bytes[index] & mask != other[index] & mask { return false }
            remaining -= take
        }
        return true
    }
    static func parse(_ text: String) -> [UInt8]? {
        var v4 = in_addr(), v6 = in6_addr()
        let clean = text.split(separator: "%").first.map(String.init) ?? text
        if inet_pton(AF_INET, clean, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        if inet_pton(AF_INET6, clean, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            // IPv4-mapped IPv6 addresses match IPv4 entries.
            return bytes.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] ? Array(bytes.suffix(4)) : bytes
        }
        return nil
    }
}

extension AddressRange {
    /// One whole address.
    init(bytes: [UInt8]) { self.bytes = bytes; prefix = bytes.count * 8 }
    private init(bytes: [UInt8], prefix: Int) { self.bytes = bytes; self.prefix = prefix }
    /// The range with the host bits cleared: 10.1.2.3/8 is 10.0.0.0/8.
    var network: AddressRange {
        var masked = bytes, remaining = prefix
        for index in masked.indices {
            let take = min(8, max(0, remaining))
            masked[index] &= take == 0 ? 0 : UInt8(truncatingIfNeeded: 0xFF << (8 - take))
            remaining -= take
        }
        return AddressRange(bytes: masked, prefix: prefix)
    }
}
