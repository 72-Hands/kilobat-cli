import Foundation

/// How the connection was in each slice of History's chart (a day, an hour, five minutes): an outage from the network
/// journal, slow when the hourly checks or the health checks found a slow or lossy line for a good part of it, or fine.
/// Unknown where Kilobat has no checks there.
public enum HistoryQuality: String, Sendable, Equatable {
    case fine, slow, outage, unknown

    /// An hour or a check is slow at this round trip to the internet, in ms, or this much ping loss, in percent.
    public static let slowMs = 150.0
    public static let lossyPercent = 5.0

    /// One value per slice. `networks` keeps only those networks' records; nil keeps all.
    public static func slices(_ slices: [DateInterval], events: [NetworkEvent], hourly: [HourlyCheck], samples: [DiagnosticSnapshot],
                              networks: Set<String>? = nil, now: Date = Date()) -> [HistoryQuality] {
        guard !slices.isEmpty else { return [] }
        func kept(_ key: String?) -> Bool { networks.map { set in key.map(set.contains) ?? false } ?? true }
        var outages = events.compactMap { event -> (start: Date, end: Date)? in
            guard event.kind == CreditTally.unreachable && kept(event.networkKey) else { return nil }
            return (event.start, event.end ?? now)
        }
        if outages.count > 1 { outages.sort { $0.start < $1.start } }
        var hours: [(date: Date, end: Date, isSlow: Bool)] = []
        hours.reserveCapacity(hourly.count)
        var hoursSorted = true
        var prevHourDate = Date.distantPast
        for hour in hourly where kept(hour.networkKey) {
            if hour.hour < prevHourDate { hoursSorted = false }
            prevHourDate = hour.hour
            let isSlow = (hour.internetMs ?? 0) >= slowMs || (hour.lossPercent ?? 0) >= lossyPercent
            hours.append((hour.hour, hour.hour.addingTimeInterval(3_600), isSlow))
        }
        if !hoursSorted { hours.sort { $0.date < $1.date } }
        var checks: [(date: Date, isSlow: Bool)] = []
        checks.reserveCapacity(samples.count)
        var checksSorted = true
        var prevCheckDate = Date.distantPast
        for check in samples where kept(check.networkKey) {
            if check.date < prevCheckDate { checksSorted = false }
            prevCheckDate = check.date
            let isSlow = (check.line?.average ?? 0) >= slowMs || (check.measured.lossPercent ?? 0) >= lossyPercent
            checks.append((check.date, isSlow))
        }
        if !checksSorted { checks.sort { $0.date < $1.date } }

        // Check whether slices are in non-decreasing start order so we can sweep in O(S + E + H + C).
        var slicesSorted = true
        for i in 1..<slices.count where slices[i].start < slices[i - 1].start { slicesSorted = false; break }

        func judgeSlice(_ slice: DateInterval, outageStart: Int, hourStart: Int, checkStart: Int) -> HistoryQuality {
            // Outage check: start < slice.end && end > slice.start
            var oi = outageStart
            while oi < outages.count && outages[oi].start < slice.end {
                if outages[oi].end > slice.start { return .outage }
                oi += 1
            }
            // Hourly check: slice.contains(hour.date) || (hour.date < slice.start && hour.end > slice.start)
            // Note DateInterval.contains(d) is (slice.start <= d && d <= slice.end).
            var counted = 0, slow = 0
            var hi = hourStart
            while hi < hours.count && hours[hi].date <= slice.end {
                let h = hours[hi]
                if h.date >= slice.start || h.end > slice.start {
                    counted += 1
                    if h.isSlow { slow += 1 }
                }
                hi += 1
            }
            if counted == 0 {
                var ci = checkStart
                while ci < checks.count && checks[ci].date <= slice.end {
                    if checks[ci].date >= slice.start {
                        counted += 1
                        if checks[ci].isSlow { slow += 1 }
                    }
                    ci += 1
                }
            }
            guard counted > 0 else { return .unknown }
            return slow * 4 >= counted || slow >= 2 ? .slow : .fine
        }

        if slicesSorted {
            // Precompute prefix max end for outages so left pointer skips only outages that cannot overlap any future slice.
            var result: [HistoryQuality] = []
            result.reserveCapacity(slices.count)
            var outageIdx = 0
            var hourIdx = 0
            var checkIdx = 0
            for slice in slices {
                while outageIdx < outages.count && outages[outageIdx].end <= slice.start { outageIdx += 1 }
                while hourIdx < hours.count && hours[hourIdx].end <= slice.start { hourIdx += 1 }
                while checkIdx < checks.count && checks[checkIdx].date < slice.start { checkIdx += 1 }
                result.append(judgeSlice(slice, outageStart: outageIdx, hourStart: hourIdx, checkStart: checkIdx))
            }
            return result
        }

        // Unsorted slices fallback: binary search lower bounds.
        func lowerBound<T>(_ array: [T], target: Date, key: (T) -> Date) -> Int {
            var low = 0, high = array.count
            while low < high {
                let mid = (low + high) >> 1
                if key(array[mid]) < target { low = mid + 1 } else { high = mid }
            }
            return low
        }
        return slices.map { slice in
            let hi = lowerBound(hours, target: slice.start.addingTimeInterval(-3_600), key: \.date)
            let ci = lowerBound(checks, target: slice.start, key: \.date)
            return judgeSlice(slice, outageStart: 0, hourStart: hi, checkStart: ci)
        }
    }
}

public extension DigestInput {
    /// Only what happened on `networks`: their outages, checks, tests, calls and usage. For History's insight card when
    /// a network is picked.
    mutating func scope(to networks: Set<String>) {
        events = events.filter { $0.networkKey.map(networks.contains) ?? false }
        samples = samples.filter { networks.contains($0.networkKey) }
        usage = usage.filter { $0.networkKey.map(networks.contains) ?? false }
        speedTests = speedTests.filter { networks.contains($0.networkKey) }
        calls = calls.filter { $0.networkKey.map(networks.contains) ?? false }
        starlink = []
        scopedStarlink = nil
    }
}
