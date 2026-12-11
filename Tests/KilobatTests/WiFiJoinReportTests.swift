import Foundation
import Testing
@testable import KilobatCore

struct WiFiJoinReportTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let bssid = "aa:bb:cc:dd:ee:12"
    let ssid = "Hotel <Guest>"

    @Test func waitsForHotspotToAppearAfterCachedScans() async throws {
        let results: [String?] = [nil, nil, "Hotspot"]
        var scans = results.makeIterator()
        let found = try await WiFiConnection.waitForNetwork(nil, retries: 3, interval: .zero) {
            scans.next() ?? nil
        }
        #expect(found == "Hotspot")
    }

    @Test func stopsScanningWhenTheHotspotDoesNotAppear() async {
        var scans = 0
        await #expect(throws: (any Error).self) {
            let _: String = try await WiFiConnection.waitForNetwork(nil, retries: 3, interval: .zero) {
                scans += 1
                return nil
            }
        }
        #expect(scans == 3)
    }

    private func attempt(stage: WiFiJoinAttempt.Stage, date: Date, bssid: String) -> WiFiJoinAttempt {
        var value = WiFiJoinAttempt(name: ssid, started: date)
        let ap = WiFiJoinAttempt.accessPoint(bssid)
        value.steps = [.init(date: date, stage: .seen, ap: ap), .init(date: date + 1, stage: .joining, ap: ap),
                       .init(date: date + 2, stage: stage, ap: ap, suffix: String(bssid.suffix(5)),
                             domain: stage == .joinFailed ? "com.apple.wifi" : nil, code: stage == .joinFailed ? -3958 : nil)]
        return value
    }

    @Test @MainActor func selectedFailureSurvivesRelaunchAndUnrelatedAttempts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = NetworkJournal(directory: dir)
        let first = attempt(stage: .joinFailed, date: now - 30, bssid: bssid)
        let other = attempt(stage: .joinFailed, date: now - 10, bssid: "11:22:33:44:55:66")
        let selected = attempt(stage: .joinFailed, date: now, bssid: bssid)
        for item in [first, other, selected] { journal.record(item) }
        let reloaded = NetworkJournal(directory: dir)
        #expect(reloaded.joinAttempts.map(\.id) == [first.id, other.id, selected.id])
        let report = reloaded.joinReport(try #require(reloaded.joinAttempts.last))
        #expect(report.name == ssid)
        #expect(report.lines.filter { $0.contains("-3958") }.count == 2)
        #expect(!report.text.contains("55:66"))
        #expect(!report.text.contains(bssid))
        #expect(report.text.contains("ee:12"))
        #expect(report.summary.contains("could not confirm"))
        #expect(report.html.contains("Hotel &lt;Guest&gt;"))
    }

    @Test @MainActor func joinNoticeExpiresAfterOneHourAndKeepsLegacyReport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let legacy = """
        [{
            "id": "\(id.uuidString)",
            "name": "Guest Wi-Fi",
            "started": \(now.timeIntervalSinceReferenceDate),
            "steps": [{"date": \(now.timeIntervalSinceReferenceDate + 1), "stage": "joinFailed", "domain": "com.apple.wifi", "code": -3958}],
            "checks": []
        }]
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("wifi-join-attempts.json"))
        let journal = NetworkJournal(directory: dir)
        #expect(journal.latestJoinNotice(now: now + 3599)?.id == id)
        #expect(journal.latestJoinNotice(now: now + 3600) == nil)
        let failure = try #require(journal.joinAttempts.last)
        #expect(failure.problem)
        #expect(journal.joinReport(failure).text.contains("-3958"))
    }

    @Test @MainActor func dismissalSurvivesRelaunchAndLeavesTheNextFailureVisible() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = NetworkJournal(directory: dir)
        let first = attempt(stage: .joinFailed, date: now, bssid: bssid)
        journal.record(first)
        #expect(journal.latestJoinNotice(now: now + 3)?.id == first.id)
        journal.dismissJoinNotice(first.id)
        #expect(journal.latestJoinNotice(now: now + 3) == nil)

        let reopened = NetworkJournal(directory: dir)
        #expect(reopened.latestJoinNotice(now: now + 4) == nil)
        let recordedFailure = try #require(reopened.joinAttempts.last)
        #expect(recordedFailure.problem)
        #expect(reopened.joinReport(recordedFailure).text == journal.joinReport(first).text)

        let retry = attempt(stage: .joinFailed, date: now + 10, bssid: bssid)
        reopened.record(retry)
        reopened.dismissJoinNotice(first.id)
        #expect(reopened.latestJoinNotice(now: now + 13)?.id == retry.id)
    }

    @Test @MainActor func onlyANewWorkingWiFiAssociationClearsTheNotice() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = NetworkJournal(directory: dir)
        let failure = attempt(stage: .joinFailed, date: now, bssid: bssid)
        journal.record(failure, startingSSID: "Original Wi-Fi")

        func sample(_ name: String, internet: Bool = true, portal: Bool? = false, wired: Bool = false) -> DiagnosticSnapshot {
            let radio = RadioSample.basic(bssid: bssid, ssid: name, interface: "en0", rssi: -54, noise: nil, transmitMbps: nil, channel: 44, band: "5 GHz")
            var sample = DiagnosticSnapshot(date: now + 10, radio: radio, gateway: nil, router: nil,
                                            internet: .init(host: "test", samples: internet ? [8] : [], lossPercent: internet ? 0 : 100),
                                            dnsMilliseconds: nil, dnsServers: [], captivePortal: portal, networkService: nil)
            if wired { sample.wiredInterface = "en5" }
            return sample
        }

        let next = "Another Wi-Fi"
        let associated = now + 5, checkStarted = now + 7
        journal.observeWorkingAssociation(sample("Original Wi-Fi"), associatedAt: associated, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(failure.name), associatedAt: associated, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(next), associatedAt: now - 1, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(next), associatedAt: associated, startedAt: now + 4)
        journal.observeWorkingAssociation(sample(next, internet: false), associatedAt: associated, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(next, portal: true), associatedAt: associated, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(next, portal: nil), associatedAt: associated, startedAt: checkStarted)
        journal.observeWorkingAssociation(sample(next, wired: true), associatedAt: associated, startedAt: checkStarted)
        #expect(journal.latestJoinNotice(now: now + 10)?.id == failure.id)

        let restarted = NetworkJournal(directory: dir)
        restarted.observeWorkingAssociation(sample(next), associatedAt: associated, startedAt: checkStarted)
        #expect(restarted.latestJoinNotice(now: now + 10)?.id == failure.id)
        journal.observeWorkingAssociation(sample(next), associatedAt: associated, startedAt: checkStarted)
        #expect(journal.latestJoinNotice(now: now + 10) == nil)
        #expect(NetworkJournal(directory: dir).latestJoinNotice(now: now + 11) == nil)
        #expect(journal.joinAttempts.last?.problem == true)
    }

    @Test func healthRequiresAJoinedTargetAndAFreshCheckOnItsRadio() {
        var joined = attempt(stage: .joined, date: now, bssid: bssid)
        var radio = RadioSample.basic(bssid: bssid, ssid: ssid, interface: "en0", rssi: -54, noise: nil, transmitMbps: nil, channel: 44, band: "5 GHz")
        func snapshot() -> DiagnosticSnapshot {
            var sample = DiagnosticSnapshot(date: now + 5, radio: radio, gateway: nil, router: nil,
                                            internet: .init(host: "test", samples: [], lossPercent: 100),
                                            dnsMilliseconds: nil, dnsServers: [], networkService: nil)
            sample.radioAddress = LinkAddressState.none
            return sample
        }
        let oldCheck = joined.observe(snapshot(), startedAt: now)
        #expect(!oldCheck)
        var wired = snapshot()
        wired.wiredInterface = "en5"
        let wiredCheck = joined.observe(wired, startedAt: now + 3)
        #expect(!wiredCheck)
        var failed = attempt(stage: .joinFailed, date: now, bssid: bssid)
        let lateJoin = failed.observe(snapshot(), startedAt: now + 3, probesRan: false)
        #expect(lateJoin)
        #expect(failed.checks.last?.internet == nil)
        #expect(failed.checks.last?.dns == nil)
        let lateReport = WiFiJoinReport(attempt: failed, history: [failed], tests: [])
        #expect(lateReport.text.contains("-3958"))
        #expect(lateReport.summary.contains("no usable network address"))
        let targetCheck = joined.observe(snapshot(), startedAt: now + 3)
        #expect(targetCheck)
        let duplicate = joined.observe(snapshot(), startedAt: now + 3)
        #expect(!duplicate)
        radio.bssid = "aa:bb:cc:dd:ee:13"
        let otherRadio = joined.observe(snapshot(), startedAt: now + 3)
        #expect(!otherRadio)
        #expect(joined.problem)
        #expect(WiFiJoinReport(attempt: joined, history: [joined], tests: []).summary.contains("no usable network address"))
    }

    @Test func roundTripThroughHotspotInvalidatesSpeedEvenWhenTheRadioMatchesAgain() {
        let start = WiFiSpeedPath(name: ssid, accessPoint: "radio", revision: 1)
        let returned = WiFiSpeedPath(name: ssid, accessPoint: "radio", revision: 3)
        let context = SpeedTestContext(kind: "Wi-Fi", ssid: ssid)
        #expect(start.verified(endingOn: start, context: context) == "radio")
        #expect(start.verified(endingOn: returned, context: context) == nil)
        #expect(start.verified(endingOn: nil, context: context) == nil)
        #expect(start.verified(endingOn: start, context: SpeedTestContext(kind: "Ethernet", ssid: ssid)) == nil)
    }

    @Test func excludesOtherRoutesOldMeasurementsAndTestsWithoutContinuityProof() {
        let selected = attempt(stage: .joinFailed, date: now, bssid: bssid)
        let ping = PingResult(host: "test", samples: [], lossPercent: nil)
        func test(rate: Double, name: String, ap: String?, changed: Bool? = false, offset: Double = 20) -> SavedSpeedTest {
            SavedSpeedTest(networkKey: "key", networkName: name, networkChanged: changed, verifiedAccessPoint: ap, verifiedStart: now + offset - 2,
                           result: SpeedTestResult(date: now + offset, downloadMbps: rate, uploadMbps: 2, baseline: ping, downloadLoaded: ping,
                                                   uploadLoaded: ping, downloadSeconds: 1, uploadSeconds: 1, transferredBytes: 100))
        }
        let ap = WiFiJoinAttempt.accessPoint(bssid)
        let tests = [test(rate: 34, name: ssid, ap: ap), test(rate: 51, name: "Hotspot", ap: ap),
                     test(rate: 52, name: ssid, ap: "other"), test(rate: 53, name: ssid, ap: nil),
                     test(rate: 54, name: ssid, ap: ap, changed: true), test(rate: 55, name: ssid, ap: ap, offset: -1000)]
        let report = WiFiJoinReport(attempt: selected, history: [selected], tests: tests)
        let speeds = report.lines.filter { $0.contains("Mbps") }
        #expect(speeds.count == 1)
        #expect(speeds.first?.contains("34 Mbps") == true)
        #expect(!report.text.contains("Hotspot"))
        #expect(WiFiJoinAttempt.accessPoint("00:00:00:00:00:00") == nil)
    }
}
