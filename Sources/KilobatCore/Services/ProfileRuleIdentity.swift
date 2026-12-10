import Foundation
import os

/// Rule keys shared by the filter, the live list and portable profiles.
public enum ProfileRuleIdentity {
    public static func owner(_ bundleID: String) -> String { "owner:" + bundleID }
    public static func agent(_ identifier: String) -> String { "agent:" + identifier }
    public static func domain(_ host: String) -> String { "domain:" + host.lowercased() }

    private static let identifiers = OSAllocatedUnfairLock(initialState: [String: String]())

    public static func bundleID(at path: String) -> String? {
        if let id = identifiers.withLock({ $0[path] }) { return id.isEmpty ? nil : id }
        let id = Bundle(path: path)?.bundleIdentifier
        identifiers.withLock {
            if $0.count >= 1_024 { $0.removeAll(keepingCapacity: true) }
            $0[path] = id ?? ""
        }
        return id
    }

    public static func bundleID(containing path: String) -> String? {
        guard let appPath = outerApplication(in: path) else { return nil }
        return bundleID(at: appPath)
    }

    /// The outermost application bundle containing an executable. Shared by the filter and the app.
    static func outerApplication(in path: String) -> String? {
        // Fast pure-string path scan for the common clean absolute path without ".." or "//" or trailing "/."
        if path.hasPrefix("/") && !path.contains("/./") && !path.contains("/../") && !path.contains("//") && !path.hasSuffix("/.") && !path.hasSuffix("/..") {
            let utf8 = path.utf8
            var segStart = utf8.index(after: utf8.startIndex)
            var idx = segStart
            while idx <= utf8.endIndex {
                if idx == utf8.endIndex || utf8[idx] == 47 {
                    if utf8.distance(from: segStart, to: idx) >= 4 {
                        let dot = utf8.index(idx, offsetBy: -4)
                        if utf8[dot] == 46,
                           utf8[utf8.index(after: dot)] == 97,
                           utf8[utf8.index(dot, offsetBy: 2)] == 112,
                           utf8[utf8.index(dot, offsetBy: 3)] == 112 {
                            return String(path[..<idx])
                        }
                    }
                    if idx == utf8.endIndex { break }
                    segStart = utf8.index(after: idx)
                }
                idx = utf8.index(after: idx)
            }
            return nil
        }
        let parts = URL(fileURLWithPath: path, isDirectory: false).standardized.pathComponents
        guard let end = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return NSString.path(withComponents: Array(parts[...end]))
    }

    /// Follow the actual origin of this socket. The first application is the owning app,
    /// including helpers inside its bundle and external command-line children.
    public static func owningBundle(pid: Int32, lookup: AgentLineage.Lookup = .live) -> String? {
        var current = pid
        for _ in 0..<32 {
            guard current > 1, let entry = lookup.entry(current) else { return nil }
            if let path = lookup.path(current), let identifier = bundleID(containing: path) { return identifier }
            guard entry.ppid != current else { return nil }
            current = entry.ppid
        }
        return nil
    }

    static func domains(matching host: String?) -> [String] {
        guard let host else { return [] }
        var label = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))[...]
        var keys: [String] = []
        while let dot = label.firstIndex(of: ".") {
            keys.append("domain:" + label)
            label = label[label.index(after: dot)...]
        }
        return keys
    }
}
