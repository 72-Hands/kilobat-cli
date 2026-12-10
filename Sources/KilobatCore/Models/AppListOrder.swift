import Foundation

/// The popover's app list order. Apps sort by what they've used in total, largest first, never by live rate: totals only
/// grow, so rows hold their place. While the list is open, positions freeze as well: a row that overtakes another keeps
/// its place, rows only come in (where the total order puts them) or go out, and one that comes back returns to where it
/// was. Active is the same order with idle apps left out.
public final class AppListOrder {
    /// Seconds an app stays in Active after its traffic stops, so a pause between packets doesn't drop the row.
    public static let activeGrace = 10

    private var rank: [String: Double] = [:]

    public init() {}

    /// Forgets the frozen positions; the next order is the total order again. Call when the list opens.
    public func reset() { rank = [:] }

    /// Largest total first; equal totals by id, so the order never depends on the order apps arrived in.
    public static func cumulative<Item>(_ items: [Item], id: (Item) -> String, total: (Item) -> UInt64) -> [Item] {
        items.sorted { a, b in
            let x = total(a), y = total(b)
            return x != y ? x > y : id(a) < id(b)
        }
    }

    /// Active: the total order, idle apps left out. `active` says whether an app moved data in the last `activeGrace` seconds.
    public static func active<Item>(_ items: [Item], id: (Item) -> String, total: (Item) -> UInt64, active: (Item) -> Bool) -> [Item] {
        cumulative(items.filter(active), id: id, total: total)
    }

    /// `items`, already in the order they should take, with every row seen before kept in its first place. A new row goes
    /// in right after the row that comes before it in `items`.
    public func frozen<Item>(_ items: [Item], id: (Item) -> String) -> [Item] {
        let ids = items.map(id)
        guard !rank.isEmpty else {
            for (index, key) in ids.enumerated() { rank[key] = Double(index) }
            return items
        }
        // Known rows in their frozen order; each new row hangs off the known row before it in the given order.
        var after: [String: [String]] = [:], leading: [String] = [], previous: String?
        for key in ids {
            if rank[key] != nil { previous = key } else if let previous { after[previous, default: []].append(key) } else { leading.append(key) }
        }
        let known = ids.filter { rank[$0] != nil }.sorted { rank[$0]! != rank[$1]! ? rank[$0]! < rank[$1]! : $0 < $1 }
        // Ranks for new rows: evenly between their known neighbours, so they keep that place on the next pass.
        func place(_ run: [String], between low: Double, _ high: Double) {
            for (index, key) in run.enumerated() { rank[key] = low + (high - low) * Double(index + 1) / Double(run.count + 1) }
        }
        let lowest = rank.values.min() ?? 0
        place(leading, between: lowest - 1, lowest)
        for (index, key) in known.enumerated() {
            guard let run = after[key], let low = rank[key] else { continue }
            // Up to the next row still in the list, or any absent row in between, so one coming back keeps its place too.
            let next = index + 1 < known.count ? rank[known[index + 1]]! : low + 1
            let ceiling = rank.values.filter { $0 > low && $0 <= next }.min() ?? next
            place(run, between: low, ceiling)
        }
        let byID = Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        return ids.sorted { rank[$0]! != rank[$1]! ? rank[$0]! < rank[$1]! : $0 < $1 }.compactMap { byID[$0] }
    }
}

public extension AppTraffic {
    /// A made-up app for screenshots and tests: its totals on this network and its rates now.
    init(sample id: String, name: String, bundlePath: String? = nil, received: UInt64, sent: UInt64, down: Double = 0, up: Double = 0) {
        self.init(id: id, name: name, bundlePath: bundlePath)
        self.received = received; self.sent = sent; downloadRate = down; uploadRate = up
    }
}
