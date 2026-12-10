import Foundation

/// The readings the Kilobat status item can show beside the bat, and the order it shows them in. Each reading is
/// switched on by its own `menu.<name>` key; the order is one stored list, empty for the built-in order.
public enum MenuBarReadings {
    /// The order, as names joined by commas. Empty, as for everyone before the order could change, means `names`.
    public static let orderKey = "menu.order"
    /// Every reading, in the built-in order.
    public static let names = ["download", "upload", "latency", "speed", "vpn", "budget", "game"]

    /// Every reading once, in the stored order: unknown and repeated names dropped, missing ones added in the
    /// built-in order.
    public static func order(_ stored: String?) -> [String] {
        var result: [String] = []
        for part in (stored ?? "").split(separator: ",") {
            let name = part.trimmingCharacters(in: .whitespaces)
            if names.contains(name) && !result.contains(name) { result.append(name) }
        }
        return result + names.filter { !result.contains($0) }
    }

    /// What to store for an order: empty while it is the built-in one, so a default stays a default.
    public static func stored(_ order: [String]) -> String {
        let full = self.order(order.joined(separator: ","))
        return full == names ? "" : full.joined(separator: ",")
    }

    /// The shown readings first, in the order given, then the hidden ones in the order they had.
    public static func arranged(shown: [String], in order: [String]) -> [String] {
        let full = self.order(order.joined(separator: ","))
        let first = shown.filter(names.contains)
        return self.order((first + full.filter { !first.contains($0) }).joined(separator: ","))
    }

    /// `shown` with `name` moved `offset` places (clamped to the ends), or unchanged when it isn't shown.
    public static func moving(_ name: String, by offset: Int, in shown: [String]) -> [String] {
        guard let index = shown.firstIndex(of: name) else { return shown }
        var list = shown
        list.remove(at: index)
        list.insert(name, at: min(max(0, index + offset), list.count))
        return list
    }

    /// A stored order a settings file may carry: known names only, each once.
    public static func valid(_ stored: String) -> Bool {
        let parts = stored.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        return stored.isEmpty || (parts.allSatisfy(names.contains) && Set(parts).count == parts.count)
    }
}
