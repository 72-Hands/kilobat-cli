import Foundation
import Testing
@testable import KilobatCore

struct UsageFileTests {
    @MainActor @Test func implausibleCoreDeviceHistoryIsCorrectedBeforeRollupAndPreservedOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(), calendar = Calendar.current, name = "CoreDeviceService"
        let hour = try #require(calendar.dateInterval(of: .hour, for: now.addingTimeInterval(-2 * 86_400))).start
        let inflated = UsageEntry(date: hour.addingTimeInterval(10), received: 4_096, sent: 2_048,
                                  apps: [name: 50_030_817_912, "Browser": 1_024], networkKey: "home",
                                  appsSent: [name: 1_750_673_052, "Browser": 512], localBytes: 1_498, appsLocal: [name: 1_498], unattributed: 0)
        let valid = UsageEntry(date: hour.addingTimeInterval(20), received: 80_000, sent: 20_000,
                               apps: [name: 70_000], networkKey: "home", appsSent: [name: 10_000], unattributed: 0)
        let fallback = UsageEntry(date: hour.addingTimeInterval(30), received: 0, sent: 0,
                                  apps: [name: 500_000_000], networkKey: "home", appsSent: [name: 0])
        let tail = UsageEntry(date: hour.addingTimeInterval(40), received: 2_048, sent: 2_048,
                              apps: [name: 1_000_001_024], networkKey: "home", appsSent: [name: 1_024], unattributed: 0)
        let file = folder.appendingPathComponent(UsageFile.name)
        let original = try JSONEncoder().encode([inflated, valid, fallback])
        try original.write(to: file)
        try UsageFile.append(tail, directory: folder)
        let tailFile = folder.appendingPathComponent(UsageFile.tail), originalTail = try Data(contentsOf: tailFile)

        let store = TrafficStore(directory: folder, startMonitoring: false)
        let rolled = try #require(store.usage.first)
        #expect(store.usage.count == 1)
        #expect(rolled.received == 86_144 && rolled.sent == 24_096)
        #expect(rolled.apps == [name: 500_071_024, "Browser": 1_024])
        #expect(rolled.appsSent == [name: 11_024, "Browser": 512])
        #expect(rolled.localBytes == 1_498 && rolled.appsLocal == [name: 1_498])
        let excluded = ByteCount(received: 49_280_144_860, sent: 1_750_673_052)
        #expect(rolled.excludedCoreDeviceBytes == excluded)
        let summary = UsageSummary(store.usage, days: 8, now: now)
        #expect(summary.topApps.first?.bytes == 500_071_024 && summary.localBytes == 1_498)
        let period = BandwidthPeriod.history(store.usage, app: name, range: .day, now: hour)
        #expect(period.received == 500_060_000 && period.sent == 11_024)
        #expect(try Data(contentsOf: file) == original)
        #expect(try Data(contentsOf: tailFile) == originalTail)

        // A normal rewrite can roll up the rows, but retains the excluded original counters
        // and never re-evaluates the mixed bucket as a fresh outlier.
        store.startTime = { _ in nil }
        store.consume(TrafficSnapshot(timestamp: now, processes: [ProcessTraffic(pid: 123456, process: "Browser", received: 0, sent: 0)]))
        store.consume(TrafficSnapshot(timestamp: now.addingTimeInterval(1), processes: [ProcessTraffic(pid: 123456, process: "Browser", received: 200, sent: 0)]))
        store.flush(at: now.addingTimeInterval(3_601))
        store.shutdown()
        let persisted = try JSONDecoder().decode([UsageEntry].self, from: Data(contentsOf: file))
        #expect(persisted.first?.excludedCoreDeviceBytes == excluded)
        let reopened = TrafficStore(directory: folder, startMonitoring: false)
        #expect(reopened.usage.first?.apps == rolled.apps)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func row(_ at: TimeInterval, _ bytes: UInt64) -> UsageEntry {
        UsageEntry(date: Date(timeIntervalSinceReferenceDate: at), received: bytes, sent: 0, apps: [:], networkKey: "n")
    }

    @Test func appendedRowsReadBackAfterTheWholeFile() throws {
        let dir = try folder()
        try JSONEncoder().encode([row(100, 1)]).write(to: dir.appendingPathComponent(UsageFile.name))
        try UsageFile.append(row(200, 2), directory: dir)
        try UsageFile.append(row(300, 3), directory: dir)
        #expect(UsageFile.read(dir).map(\.received) == [1, 2, 3])
    }

    @Test func aTailWithoutAWholeFileStillReads() throws {
        let dir = try folder()
        try UsageFile.append(row(200, 2), directory: dir)
        #expect(UsageFile.read(dir).map(\.received) == [2])
    }

    @Test func rowsAlreadyInTheWholeFileAreNotCountedTwice() throws {
        let dir = try folder()
        try UsageFile.append(row(100, 1), directory: dir)
        try UsageFile.append(row(200, 2), directory: dir)
        // A crash after saving the whole file, before clearing the tail.
        try JSONEncoder().encode([row(100, 1), row(200, 2)]).write(to: dir.appendingPathComponent(UsageFile.name))
        try UsageFile.append(row(300, 3), directory: dir)
        #expect(UsageFile.read(dir).map(\.received) == [1, 2, 3])
    }

    @Test func aLineCutShortByACrashIsSkipped() throws {
        let dir = try folder()
        try UsageFile.append(row(200, 2), directory: dir)
        let handle = try FileHandle(forWritingTo: dir.appendingPathComponent(UsageFile.tail))
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"date\":3".utf8)); try handle.close()
        #expect(UsageFile.read(dir).map(\.received) == [2])
        try UsageFile.append(row(300, 3), directory: dir)
        #expect(UsageFile.read(dir).map(\.received) == [2, 3])
    }

    @Test func removingTheTailLeavesTheWholeFile() throws {
        let dir = try folder()
        try JSONEncoder().encode([row(100, 1)]).write(to: dir.appendingPathComponent(UsageFile.name))
        try UsageFile.append(row(200, 2), directory: dir)
        UsageFile.removeTail(directory: dir)
        #expect(UsageFile.read(dir).map(\.received) == [1])
    }
}
