import Foundation
import Testing
@testable import KilobatCore

/// The popover's app order, its usual speed, its signal score and History's quality strip.
struct PopoverReadingsTests {
    private struct Row { let id: String; var total: UInt64; var active: Bool }
    private func ids(_ rows: [Row]) -> [String] { rows.map(\.id) }

    @Test func appsSortByTotalNeverByRate() {
        let rows = [Row(id: "zoom", total: 400, active: true), Row(id: "safari", total: 1_200, active: false), Row(id: "dropbox", total: 640, active: true)]
        #expect(ids(AppListOrder.cumulative(rows, id: \.id, total: \.total)) == ["safari", "dropbox", "zoom"])
        // Active is the same order with idle apps left out.
        #expect(ids(AppListOrder.active(rows, id: \.id, total: \.total, active: \.active)) == ["dropbox", "zoom"])
        // Equal totals fall back to the id, so arrival order never matters.
        let tied = [Row(id: "b", total: 5, active: true), Row(id: "a", total: 5, active: true)]
        #expect(ids(AppListOrder.cumulative(tied, id: \.id, total: \.total)) == ["a", "b"])
    }

    @Test func openListHoldsPositionsAndOnlyInsertsOrRemoves() {
        let order = AppListOrder()
        var rows = [Row(id: "safari", total: 1_200, active: true), Row(id: "dropbox", total: 640, active: true), Row(id: "zoom", total: 400, active: true)]
        func pass() -> [String] { ids(order.frozen(AppListOrder.active(rows, id: \.id, total: \.total, active: \.active), id: \.id)) }
        #expect(pass() == ["safari", "dropbox", "zoom"])
        // Zoom overtakes Dropbox and Safari while the list is open: no row moves.
        rows[2].total = 2_000
        #expect(pass() == ["safari", "dropbox", "zoom"])
        // A new app comes in where the total order puts it, after the row before it there.
        rows.append(Row(id: "music", total: 1_000, active: true))
        #expect(pass() == ["safari", "music", "dropbox", "zoom"])
        // Dropbox goes idle and leaves Active; the others keep their places.
        rows[1].active = false
        #expect(pass() == ["safari", "music", "zoom"])
        // Back again, it returns to where it was.
        rows[1].active = true
        #expect(pass() == ["safari", "music", "dropbox", "zoom"])
        // Every pass the same while nothing comes or goes, however the totals move.
        for step in 0..<20 {
            for index in rows.indices { rows[index].total += UInt64((step * 37 + index * 101) % 500) }
            #expect(pass() == ["safari", "music", "dropbox", "zoom"])
        }
        // Opened again, the list takes the total order afresh.
        order.reset()
        #expect(pass() == ids(AppListOrder.cumulative(rows, id: \.id, total: \.total)))
    }

    @Test func newRowAtTheTopGoesFirst() {
        let order = AppListOrder()
        var rows = [Row(id: "b", total: 50, active: true), Row(id: "c", total: 10, active: true)]
        _ = order.frozen(AppListOrder.cumulative(rows, id: \.id, total: \.total), id: \.id)
        rows.append(Row(id: "a", total: 90, active: true))
        #expect(ids(order.frozen(AppListOrder.cumulative(rows, id: \.id, total: \.total), id: \.id)) == ["a", "b", "c"])
    }

    private func test(_ network: String, _ daysAgo: Double, _ down: Double, _ up: Double, changed: Bool = false) throws -> SavedSpeedTest {
        let ping = #"{"host":"t","samples":[14,15],"lossPercent":0}"#
        let json = #"{"id":"\#(UUID().uuidString)","networkKey":"\#(network)","networkName":"Home","networkChanged":\#(changed),"result":{"date":\#(Date(timeIntervalSinceReferenceDate: 800_000_000).addingTimeInterval(-daysAgo * 86_400).timeIntervalSinceReferenceDate),"downloadMbps":\#(down),"uploadMbps":\#(up),"baseline":\#(ping),"downloadLoaded":\#(ping),"uploadLoaded":\#(ping),"downloadSeconds":8,"uploadSeconds":8,"transferredBytes":1}}"#
        return try JSONDecoder().decode(SavedSpeedTest.self, from: Data(json.utf8))
    }

    @Test func usualNeedsFiveTestsHereAndLeavesTheShownTestOut() throws {
        let four = try [10.0, 8, 6, 4].map { try test("home", $0, 400, 40) }
        #expect(SpeedUsual.make(four, network: "home") == nil)
        let tests = try [test("home", 20, 395, 38), test("home", 17, 398, 37), test("home", 14, 402, 38), test("home", 11, 405, 39),
                         test("home", 8, 410, 39), test("home", 5, 415, 40), test("home", 2, 421, 41),
                         test("cafe", 1, 30, 5), test("home", 1.5, 900, 90, changed: true), test("home", 0, 288, 36)]
        let usual = try #require(SpeedUsual.make(tests, network: "home", before: tests.last?.result.date))
        // The seven tests before today's, not the café's and not the one where the network changed.
        #expect(usual.count == 7)
        #expect(usual.download.low == 400)
        #expect(usual.download.median == 405)
        #expect(usual.download.high == 412.5)
        #expect(usual.download.standing(288) == .below)
        #expect(usual.download.gap(288) == -117)
        #expect(usual.download.standing(405) == .within)
        #expect(usual.download.standing(500) == .above)
        // The strip's last tests here, oldest first.
        #expect(SpeedUsual.recent(tests, network: "home", count: 3).map(\.result.downloadMbps) == [415, 421, 288])
    }

    @Test func signalScoreAndWordShareOneScale() {
        #expect(SignalQuality.score(-40) == 100)
        #expect(SignalQuality.score(-90) == 0)
        #expect(SignalQuality(rssi: -43) == .excellent)
        #expect(SignalQuality(rssi: -51) == .good)
        #expect(SignalQuality(rssi: -67) == .fair)
        #expect(SignalQuality(rssi: -78) == .poor)
        let radio = RadioSample.basic(ssid: "Home", interface: "en0", rssi: -43, noise: -92, transmitMbps: 600, channel: 36, band: "5 GHz")
        #expect(radio.score == 94)
        #expect(radio.quality == .excellent)
    }

    @Test func qualityStripMarksOutagesAndSlowSlices() {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let days = (0..<3).map { DateInterval(start: start.addingTimeInterval(Double($0) * 86_400), duration: 86_400) }
        let outage = NetworkEvent(start: start.addingTimeInterval(3_600), end: start.addingTimeInterval(4_000), network: "Home", kind: "Unreachable",
                                  detail: "", routerChecks: 5, routerAnswered: 5, networkKey: "home")
        func hour(_ day: Int, _ h: Int, ms: Double) -> HourlyCheck {
            HourlyCheck(hour: start.addingTimeInterval(Double(day) * 86_400 + Double(h) * 3_600), networkKey: "home", networkName: "Home", checks: 60, internetMs: ms, routerMs: 3, dnsMs: 10, lossPercent: 0)
        }
        let hourly = [hour(1, 9, ms: 24), hour(1, 18, ms: 200), hour(1, 19, ms: 210), hour(1, 20, ms: 24)]
        #expect(HistoryQuality.slices(days, events: [outage], hourly: hourly, samples: [], now: start) == [.outage, .slow, .unknown])
        #expect(HistoryQuality.slices(days, events: [outage], hourly: hourly, samples: [], networks: ["cafe"], now: start) == [.unknown, .unknown, .unknown])
    }

    @Test func cleanScriptErrorStripsAppleScriptWrapper() {
        #expect(NetworkTools.cleanScriptError("0:117: execution error: User cancelled. (-128)\n") == "User cancelled.")
        #expect(NetworkTools.cleanScriptError("36:92: execution error: Permission denied (-10004)") == "Permission denied")
        #expect(NetworkTools.cleanScriptError("Plain error") == "Plain error")
    }
}
