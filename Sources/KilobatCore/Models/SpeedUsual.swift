import Foundation

/// A network's usual speed: the middle half and the median of its last tests there, the one figure Speed's gauges,
/// Health and History compare a test with. Needs `minimumTests`; with fewer there is no usual to speak of.
public struct SpeedUsual: Sendable, Equatable {
    /// Tests on the network before there's a usual.
    public static let minimumTests = 5
    /// The most recent tests the usual is made of.
    public static let window = 10

    /// The middle half of the tests (25th to 75th percentile) and their median, in Mbps.
    public struct Range: Sendable, Equatable {
        public let low: Double
        public let median: Double
        public let high: Double
        public init(low: Double, median: Double, high: Double) { self.low = low; self.median = median; self.high = high }

        public enum Standing: Sendable, Equatable { case below, within, above }
        public func standing(_ value: Double) -> Standing { value < low ? .below : value > high ? .above : .within }
        /// How far a value is from the median, in Mbps; positive above it.
        public func gap(_ value: Double) -> Double { value - median }

        init?(_ values: [Double]) {
            let sorted = values.filter { $0.isFinite && $0 >= 0 }.sorted()
            guard !sorted.isEmpty else { return nil }
            low = Self.percentile(sorted, 0.25); median = Self.percentile(sorted, 0.5); high = Self.percentile(sorted, 0.75)
        }
        /// Linear between the two nearest ranks, as spreadsheets count it.
        static func percentile(_ sorted: [Double], _ p: Double) -> Double {
            guard sorted.count > 1 else { return sorted.first ?? 0 }
            let rank = p * Double(sorted.count - 1), lower = Int(rank.rounded(.down)), upper = min(sorted.count - 1, lower + 1)
            return sorted[lower] + (sorted[upper] - sorted[lower]) * (rank - Double(lower))
        }
    }

    public let download: Range
    public let upload: Range
    /// How many tests it's made of, for "middle half of your last 10 tests here".
    public let count: Int
    /// The oldest and newest tests it's made of.
    public let since: Date
    public let until: Date

    /// The tests on `network` that count: finished there, the network unchanged during the test, oldest first.
    public static func tests(_ tests: [SavedSpeedTest], network: String?) -> [SavedSpeedTest] {
        guard let network, network != "unknown" else { return [] }
        return tests.filter { $0.networkKey == network && $0.networkChanged != true && $0.result.downloadMbps > 0 }
            .sorted { $0.result.date < $1.result.date }
    }

    /// The usual on `network` from the last `window` tests before `before` (the test being compared isn't part of its own
    /// usual), or nil with fewer than `minimumTests`.
    public static func make(_ all: [SavedSpeedTest], network: String?, before: Date? = nil) -> SpeedUsual? {
        let recent = Array(tests(all, network: network).filter { before == nil || $0.result.date < before! }.suffix(window))
        guard recent.count >= minimumTests, let first = recent.first, let last = recent.last,
              let download = Range(recent.map(\.result.downloadMbps)), let upload = Range(recent.map(\.result.uploadMbps)) else { return nil }
        return SpeedUsual(download: download, upload: upload, count: recent.count, since: first.result.date, until: last.result.date)
    }

    /// The last `count` tests on `network`, oldest first, for the strip under the gauges.
    public static func recent(_ all: [SavedSpeedTest], network: String?, count: Int = 8) -> [SavedSpeedTest] {
        Array(tests(all, network: network).suffix(count))
    }
}
