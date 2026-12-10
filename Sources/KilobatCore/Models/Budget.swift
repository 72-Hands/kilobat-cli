import Foundation

/// What a budget or an app limit does once reached; budgets and app limits share these modes.
public enum NetworkBudgetMode: String, Codable, CaseIterable, Sendable {
    case off, alert, block

    public var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .alert: String(localized: "Alert only")
        case .block: String(localized: "Block new connections")
        }
    }
}

/// When a network's data budget starts over. `session`, stored under its old name, counts everything on the network
/// until the count is reset by hand; app limits need a calendar, so they never use it.
public enum BudgetPeriod: String, Codable, CaseIterable, Identifiable, Sendable {
    case session, daily, weekly, monthly
    public var id: String { rawValue }
    /// For “Counts: Each month”.
    public var title: String {
        switch self {
        case .session: String(localized: "In total", comment: "Budget period: everything on this network until the count is reset")
        case .daily: String(localized: "Each day"); case .weekly: String(localized: "Each week"); case .monthly: String(localized: "Each month")
        }
    }
    /// "this month", for "1.2 of 5 GB this month".
    public var phrase: String {
        switch self { case .session: String(localized: "on this network"); case .daily: String(localized: "today"); case .weekly: String(localized: "this week"); case .monthly: String(localized: "this month") }
    }
    /// The periods an app limit can count in.
    public static let calendar: [BudgetPeriod] = [.daily, .weekly, .monthly]
}

/// A budget's reset cycle and the percentages that notify.
public struct BudgetCycle: Codable, Equatable, Sendable {
    public var period: BudgetPeriod = .session
    /// The weekday a weekly budget starts on (1 Sunday … 7 Saturday, as `Calendar` counts), or the day of the
    /// month a monthly one starts on (1–31; short months start on their last day).
    public var anchor: Int? = nil
    /// Percentages that notify once per cycle. Nil means 80 and 100, except for a session budget, which
    /// stays quiet unless alerts were chosen, as it was before cycles.
    public var alerts: [Int]? = nil

    public init(period: BudgetPeriod = .session, anchor: Int? = nil, alerts: [Int]? = nil) {
        self.period = period; self.anchor = anchor; self.alerts = alerts
    }

    public static let defaultAlerts = [80, 100]
    public var thresholds: [Int] { Array(Set((alerts ?? (period == .session ? [] : Self.defaultAlerts)).filter { (1...100).contains($0) })).sorted() }

    /// The cycle that contains `date`; nil for a session budget, which follows no calendar. Days are counted
    /// with the calendar, so a daylight saving change can't move a reset off midnight.
    public func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval? {
        switch period {
        case .session: return nil
        case .daily: return calendar.dateInterval(of: .day, for: date)
        case .weekly:
            let weekday = min(7, max(1, anchor ?? calendar.firstWeekday)), today = calendar.startOfDay(for: date)
            let back = (calendar.component(.weekday, from: today) - weekday + 7) % 7
            guard let start = calendar.date(byAdding: .day, value: -back, to: today), let end = calendar.date(byAdding: .day, value: 7, to: start) else { return nil }
            return DateInterval(start: start, end: end)
        case .monthly:
            let day = min(31, max(1, anchor ?? 1))
            guard let month = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
            func start(_ offset: Int) -> Date? {
                guard let first = calendar.date(byAdding: .month, value: offset, to: month), let length = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
                return calendar.date(byAdding: .day, value: min(day, length) - 1, to: first)
            }
            guard let this = start(0) else { return nil }
            let offset = date >= this ? 0 : -1
            guard let begin = start(offset), let end = start(offset + 1) else { return nil }
            return DateInterval(start: begin, end: end)
        }
    }

    /// App limits need a calendar, so a total cycle counts by the day for them.
    public func limitInterval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        interval(containing: date, calendar: calendar) ?? calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
    }

    /// "Each month from day 5", "Each week from Monday", "Each day", "In total".
    public func summary(calendar: Calendar = .current) -> String {
        switch period {
        case .session, .daily: return period.title
        case .weekly: return String(localized: "Each week from \(calendar.weekdaySymbols[min(7, max(1, anchor ?? calendar.firstWeekday)) - 1])")
        case .monthly: return String(localized: "Each month from day \(min(31, max(1, anchor ?? 1)))")
        }
    }

    /// When it starts over, worded the same for budgets and app limits: "starts over each day", "starts over each
    /// Monday", "starts over on day 5 of each month"; a total counts until it is reset. Written to follow “·”.
    public func resets(calendar: Calendar = .current) -> String {
        switch period {
        case .session: return String(localized: "counts until you reset it", comment: "A total budget; follows “·”")
        case .daily: return String(localized: "starts over each day", comment: "A budget or app limit; follows “·”")
        case .weekly:
            return String(localized: "starts over each \(calendar.weekdaySymbols[min(7, max(1, anchor ?? calendar.firstWeekday)) - 1])", comment: "A budget or app limit, such as “starts over each Monday”; follows “·”")
        case .monthly: return String(localized: "starts over on day \(min(31, max(1, anchor ?? 1))) of each month", comment: "A budget or app limit; follows “·”")
        }
    }

    /// The limits offered everywhere a budget or an app limit is set, in GB; any other amount can be typed.
    public static let limitChoices: [Double] = [1, 2, 5, 10, 20, 50, 100]
    /// The alert percentages offered for budgets, packs and app limits.
    public static let alertChoices = [50, 80, 95, 100]

    /// "1.2 of 5 GB this month · resets 1 Nov"; a session budget has no reset date.
    public func progress(used: UInt64, limitGB: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
        let gb = Double(used) / 1_000_000_000
        let amount = gb.formatted(.number.precision(.fractionLength(0...(gb < 0.1 ? 2 : 1)))), limit = limitGB.formatted(), phrase = period.phrase
        var text = String(localized: "\(amount) of \(limit) GB \(phrase)")
        if let end = interval(containing: now, calendar: calendar)?.end { text += " · " + String(localized: "resets \(end.formatted(.dateTime.day().month()))") }
        return text
    }

    /// Bytes recorded in `interval`, on one network or every network when nil, for one app (by its history name) when given.
    public static func used(_ usage: [UsageEntry], in interval: DateInterval, network: String?, app: String? = nil, uploadOnly: Bool = false) -> UInt64 {
        let start = interval.start, end = interval.end
        var total: UInt64 = 0
        for entry in usage {
            guard entry.date >= start, entry.date < end, network == nil || entry.networkKey == network else { continue }
            guard let app else { total += (uploadOnly ? entry.sent : entry.total); continue }
            let bytes = entry.apps[app] ?? 0
            guard bytes > 0 else { continue }
            total += uploadOnly ? min(bytes, entry.estimatedSent(for: app, total: bytes)) : bytes
        }
        return total
    }

    /// Binary-search variant when `usage` is known to be sorted ascending by `date`.
    static func usedSorted(_ usage: [UsageEntry], in interval: DateInterval, network: String?, app: String? = nil, uploadOnly: Bool = false) -> UInt64 {
        let start = interval.start, end = interval.end
        guard !usage.isEmpty else { return 0 }
        var low = 0, high = usage.count
        while low < high {
            let mid = (low + high) >> 1
            if usage[mid].date < start { low = mid + 1 } else { high = mid }
        }
        var total: UInt64 = 0
        var i = low
        while i < usage.count {
            let entry = usage[i]
            if entry.date >= end { break }
            i += 1
            guard network == nil || entry.networkKey == network else { continue }
            guard let app else { total += (uploadOnly ? entry.sent : entry.total); continue }
            let bytes = entry.apps[app] ?? 0
            guard bytes > 0 else { continue }
            total += uploadOnly ? min(bytes, entry.estimatedSent(for: app, total: bytes)) : bytes
        }
        return total
    }
}

/// An app limit: how much one app may use each day, week or month, on one network or every network. Usage is
/// sampled, so the app may run a little over before it stops. Saved under `quotas`, its name before limits had modes.
public struct AppLimit: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The app as usage history names it; helpers count under the app that owns them.
    public var name: String
    /// Rule keys (bundle IDs or process:<name>) the filter stops once a blocking limit is used up.
    public var apps: [String]
    public var bytes: UInt64
    public var uploadOnly: Bool
    /// The network key the limit counts on; nil counts every network.
    public var network: String?
    /// Alert only or Block. Nil is Block: every limit saved before modes, as a quota, blocked.
    public var mode: NetworkBudgetMode?
    /// Its own period and alerts. Nil, as quotas were saved, follows its network's budget period (each day for a
    /// total budget) and notifies only once it is used up.
    public var cycle: BudgetCycle?

    public init(name: String, apps: [String], bytes: UInt64, uploadOnly: Bool = false, network: String? = nil, mode: NetworkBudgetMode? = nil, cycle: BudgetCycle? = nil) {
        self.id = UUID(); self.name = name; self.apps = apps; self.bytes = bytes; self.uploadOnly = uploadOnly; self.network = network
        self.mode = mode; self.cycle = cycle
    }

    public var effectiveMode: NetworkBudgetMode { mode ?? .block }
    /// Whether the filter stops the app's new connections once the limit is used up.
    public var blocks: Bool { effectiveMode == .block }

    /// Whether the limit counts traffic on `network`.
    public func applies(to network: String) -> Bool { self.network == nil || self.network == network }

    /// The cycle it counts in: its own, or else its network's budget period with an alert when used up. Never a total,
    /// which follows no calendar: that counts by the day.
    public func resolvedCycle(budget: BudgetCycle) -> BudgetCycle {
        var resolved = cycle ?? BudgetCycle(period: budget.period, anchor: budget.anchor, alerts: [100])
        if resolved.period == .session { resolved.period = .daily; resolved.anchor = nil }
        return resolved
    }

    /// Bytes the app used in the cycle containing `now`; `budget` is the budget cycle of the network it counts on.
    public func used(_ usage: [UsageEntry], budget: BudgetCycle, now: Date = Date(), calendar: Calendar = .current) -> UInt64 {
        BudgetCycle.used(usage, in: resolvedCycle(budget: budget).limitInterval(containing: now, calendar: calendar), network: network, app: name, uploadOnly: uploadOnly)
    }
}

/// Alerts already sent, so each fires once per cycle, also across relaunches. Values are when a key was last
/// seen, so old cycles can be dropped.
public struct AlertLedger: Codable, Equatable, Sendable {
    public var seen: [String: Date] = [:]
    public init() {}

    /// The thresholds `fraction` reached that haven't notified under `key` yet, now marked. Falling back under
    /// one (a reset, or a bigger budget) re-arms it.
    public mutating func crossed(_ thresholds: [Int], fraction: Double, key: String, now: Date = Date()) -> [Int] {
        var fresh: [Int] = []
        for threshold in thresholds {
            let id = key + "|" + String(threshold)
            if fraction * 100 >= Double(threshold) {
                if let last = seen[id] {
                    // Kept fresh for `prune`, a day at a time: the ledger is saved whenever it changes.
                    if now.timeIntervalSince(last) >= 86_400 { seen[id] = now }
                } else { fresh.append(threshold); seen[id] = now }
            } else { seen[id] = nil }
        }
        return fresh
    }

    /// True the first time `key` is seen.
    public mutating func once(_ key: String, now: Date = Date()) -> Bool {
        guard seen[key] == nil else { return false }
        seen[key] = now
        return true
    }

    public mutating func prune(now: Date = Date()) { seen = seen.filter { now.timeIntervalSince($0.value) < 35 * 86_400 } }
}

/// An app that uploaded far more in the last hour than it usually does in an hour.
public struct UploadAnomaly: Equatable, Sendable {
    public let app: String
    public let bytes: UInt64
    public let ratio: Double

    public static let minimumBytes: UInt64 = 50_000_000
    public static let factor = 5.0

    /// "Dropbox uploaded 2.1 GB in the last hour, 9× its usual."
    public var message: String { String(localized: "\(app) uploaded \(TrafficFormat.bytes(bytes)) in the last hour, \(Int(ratio.rounded()))× its usual.") }

    /// Apps that uploaded at least 50 MB in the hour before `now`, and at least five times their usual: the
    /// average over the hours of the week before in which they uploaded anything. Apps with fewer than three such
    /// hours have no usual yet. `pending` adds bytes not yet saved to history.
    public static func detect(_ usage: [UsageEntry], pending: [String: UInt64] = [:], now: Date = Date(), calendar: Calendar = .current) -> [UploadAnomaly] {
        let hourAgo = now.addingTimeInterval(-3_600), weekAgo = hourAgo.addingTimeInterval(-7 * 86_400)
        var recent = pending, hours: [String: [Date: UInt64]] = [:]
        for entry in usage where entry.date >= weekAgo && entry.date <= now {
            let sent = entry.estimatedSent
            if entry.date > hourAgo {
                for (app, bytes) in sent where bytes > 0 { recent[app, default: 0] += bytes }
            } else if let hour = calendar.dateInterval(of: .hour, for: entry.date)?.start {
                for (app, bytes) in sent where bytes > 0 { hours[app, default: [:]][hour, default: 0] += bytes }
            }
        }
        return recent.compactMap { app, bytes -> UploadAnomaly? in
            guard bytes >= minimumBytes, let past = hours[app], past.count >= 3 else { return nil }
            let usual = Double(past.values.reduce(0, +)) / Double(past.count)
            guard usual > 0, Double(bytes) >= usual * factor else { return nil }
            return UploadAnomaly(app: app, bytes: bytes, ratio: Double(bytes) / usual)
        }.sorted { $0.bytes > $1.bytes }
    }
}
