import Network

/// Standalone because the network filter compiles only the files project.yml lists for it.
public enum LinkLocalAddress {
    /// One device on the same cable or radio link: 169.254.0.0/16 and fe80::/10, with or without a zone. Not loopback,
    /// multicast, or private addresses, which a router can carry elsewhere.
    public static func isUnicast(_ address: String) -> Bool {
        let bare = address.prefix { $0 != "%" }
        if !bare.contains(":") {
            let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({ (1...3).contains($0.count) && $0.utf8.allSatisfy { (48...57).contains($0) } && UInt8($0) != nil })
            else { return false }
            return parts[0] == "169" && parts[1] == "254"
        }
        guard let v6 = IPv6Address(String(bare)) else { return false }
        if let v4 = v6.asIPv4 { return v4.rawValue.starts(with: [169, 254]) }
        return v6.rawValue[v6.rawValue.startIndex] == 0xfe && v6.rawValue[v6.rawValue.startIndex + 1] & 0xc0 == 0x80
    }
}
