import Foundation
import Observation

/// Records destination history (see `DestinationHistory`) from the per-connection rows nettop already reports every
/// second, for the apps the person chose. Nothing is recorded while it's off or without Pro, and nothing leaves the Mac.
@MainActor @Observable public final class DestinationHistoryStore {
    public private(set) var records: [DestinationRecord] = []
    /// Which apps to keep; nil is off. The app reads it from preferences.
    @ObservationIgnored public var settings: () -> DestinationHistorySettings? = { nil }
    /// Whether it may record: the app records with Pro.
    @ObservationIgnored public var allowed: () -> Bool = { false }
    /// Names the Kilobat filter saw apps ask for, by address. Empty without the filter.
    @ObservationIgnored public var names: () -> [String: String] = { [:] }
    /// The app a process belongs to, as usage history names it.
    @ObservationIgnored public var resolve: (ProcessTraffic) -> DestinationApp? = { _ in nil }
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var index: [String: Int] = [:]
    /// Each process's connections at the last sample, by pid and name, so only new bytes count.
    @ObservationIgnored private var previous: [String: (app: DestinationApp, sample: SocketSample)] = [:]
    @ObservationIgnored private var lastSettings: DestinationHistorySettings?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var lastPersist = Date.distantPast
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private var previewing = false
    @ObservationIgnored public var calendar = Calendar.current
    /// Nothing on screen shows destination history: rows keep recording, views aren't told until visible.
    @ObservationIgnored public var viewsAreHidden: () -> Bool = { false }
    @ObservationIgnored private var heldBack = false

    /// `directory` nil keeps everything in memory, as the tests do.
    public init(directory: URL? = nil, now: Date = Date()) {
        file = directory?.appendingPathComponent(DestinationHistory.fileName)
        if let file, let saved = DestinationHistoryFile.load(file) { records = saved.records }
        if DestinationHistory.prune(&records, now: now, calendar: calendar) { dirty = true; persist(now: now, force: true) }
        lastPrune = now
    }

    public var recording: Bool { allowed() && settings()?.isOn == true }

    /// One nettop sample. A process seen for the first time only sets its baseline, as in usage history.
    public func consume(_ snapshot: TrafficSnapshot) {
        let now = snapshot.timestamp
        guard !previewing else { return }
        let quiet = viewsAreHidden()
        if !quiet && heldBack { heldBack = false; withMutation(keyPath: \.records) {} }
        if abs(now.timeIntervalSince(lastPrune)) >= 3_600 {
            lastPrune = now
            if DestinationHistory.prune(&records, now: now, calendar: calendar) { index = [:]; dirty = true }
        }
        guard allowed(), let settings = settings(), settings.isOn else {
            if !previous.isEmpty { previous = [:] }
            persist(now: now)
            return
        }
        // Re-enable a previously excluded app at a fresh baseline, even if it was absent
        // during the gap. Apps that remained selected keep counting uninterrupted.
        if lastSettings != settings {
            previous = previous.filter { settings.keeps($0.value.app) }
            lastSettings = settings
        }
        var namesCache: [String: String]?
        var seen: [String: (app: DestinationApp, sample: SocketSample)] = [:]
        var changed = false
        for process in snapshot.processes where !process.connections.isEmpty {
            guard let app = resolve(process), settings.keeps(app) else { continue }
            let key = "\(process.pid)|\(process.process)"
            let current = SocketSample(process, at: now, includeLocal: false)
            seen[key] = (app, current)
            guard let before = previous[key], before.app == app else { continue }
            current.changes(since: before.sample) { id, delta, _ in
                guard delta != ByteCount(), let endpoint = AgentNetworkLogStore.endpoint(id) else { return }
                if namesCache == nil { namesCache = names() }
                let host = namesCache?[endpoint.address].flatMap(HostName.normalize) ?? endpoint.address
                DestinationHistory.add(app: app.name, host: host, address: endpoint.address, received: delta.received, sent: delta.sent, at: now,
                                       to: &_records, index: &index, calendar: calendar)
                changed = true
            }
        }
        if !previous.isEmpty || !seen.isEmpty {
            previous = previous.filter { (0..<30).contains(now.timeIntervalSince($0.value.sample.at)) }.merging(seen) { $1 }
        }
        if changed {
            dirty = true
            if quiet { heldBack = true } else { withMutation(keyPath: \.records) {} }
        }
        persist(now: now)
    }

    /// An app's sites over the last 30 days, most data first.
    public func totals(app: String, now: Date = Date()) -> [DestinationTotal] { DestinationHistory.totals(records, app: app, now: now, calendar: calendar) }

    /// Clears a period or forgets a site (see `HistoryEraser`), and saves at once. Returns how many rows went.
    @discardableResult public func erase(_ action: HistoryAction, now: Date = Date()) throws -> Int {
        var updated = records
        let removed = HistoryEraser.apply(action, to: &updated, now: now, calendar: calendar)
        if removed > 0 || action == .clear(.all) { try replace(with: updated, now: now) }
        return removed
    }

    /// Removes everything kept for one app.
    @discardableResult public func forget(app: String, now: Date = Date()) throws -> Int {
        var updated = records
        let removed = DestinationHistory.forget(app: app, in: &updated)
        if removed > 0 { try replace(with: updated, now: now) }
        return removed
    }

    private func replace(with updated: [DestinationRecord], now: Date) throws {
        if let file, !previewing {
            // Finish earlier saves before deleting. Keep the visible rows if the deletion fails.
            try Self.writer.sync { try DestinationHistoryFile(records: updated).save(to: file) }
        }
        records = updated; index = [:]
        dirty = false; lastPersist = now
    }

    /// Every minute while something changed; encoding happens off the main thread, in order.
    public func persist(now: Date = Date(), force: Bool = false) {
        guard let file, dirty, !previewing, force || now < lastPersist || now.timeIntervalSince(lastPersist) >= 60 else { return }
        dirty = false; lastPersist = now
        let saved = DestinationHistoryFile(records: records)
        let write: @Sendable () -> Void = { [weak self] in
            do { try saved.save(to: file) }
            catch { Task { @MainActor [weak self] in self?.dirty = true } }
        }
        if force { Self.writer.sync(execute: write) } else { Self.writer.async(execute: write) }
    }
    public func shutdown() {
        persist(force: true)
        Self.writer.sync {}
    }

    private nonisolated static let writer = DispatchQueue(label: "co.seifi.kilobat.destination-history-write", qos: .utility)

    #if DEBUG
    /// Sample rows for the debug snapshot; nothing from this Mac is recorded or saved while they show.
    public func preview(_ records: [DestinationRecord]) {
        previewing = true
        self.records = records
    }
    #endif
}
