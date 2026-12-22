import Foundation
import Testing
@testable import KilobatCore

@MainActor struct AwakeAutomationTests {
    let now = Date()
    private func makeStore() -> SessionStore {
        let s = SessionStore(defaults: FixtureDefaults(product: "Kilobat"))
        s.observesWorkspace = false
        s.probe = FakeProcesses().probe
        s.notify = false
        s.webhook = ""
        s.readPower = { PowerState(batteryPercent: 80, onAC: false, thermal: "nominal", lowPowerMode: false) }
        return s
    }

    @Test func optInAndMissingSignals() {
        var config = AwakeAutomation()
        let input = AwakeInputs(appIDs: ["example"], network: "Home", ssh: true, display: true, busyProcess: "render")
        #expect(config.matches(input, at: now).isEmpty)
        config.enabled = [.app, .wifi, .ssh, .display, .process]
        #expect(config.matches(input, at: now) == [.ssh, .display])
        config.appID = "example"
        config.network = "Home"
        config.process = "render"
        #expect(config.matches(input, at: now) == [.app, .wifi, .ssh, .display, .process])
        #expect(config.matches(AwakeInputs(network: "Home2", busyProcess: "renderer"), at: now).isEmpty)
    }

    @Test func midnightUsesStartingWeekday() throws {
        var config = AwakeAutomation()
        config.enabled = [.schedule]
        config.days = [7]
        config.start = 22 * 60
        config.end = 120
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let saturday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 22)))
        func matches(_ delta: Double) -> Bool { config.matches(.init(), at: saturday + delta, calendar: calendar) == [.schedule] }
        #expect(!matches(-1))
        #expect(matches(0))
        #expect(matches(14399))
        #expect(!matches(14400))
        #expect(!matches(86400))
        config.start = config.end
        #expect(!matches(0))
    }

    @Test func pausingOnlyOneReasonAndRearming() {
        let s = makeStore()
        s.automation.enabled = [.ssh, .display]
        let both = AwakeInputs(ssh: true, display: true)
        s.tick(apps: [], interval: 2, inputs: both)
        #expect(s.activeAutomations == [.ssh, .display])
        #expect(s.assertionReason == "Kilobat: " + AwakeRule.ssh.title)
        s.pauseAutomation(.ssh)
        #expect(s.assertionReason == "Kilobat: " + AwakeRule.display.title)
        s.automation.separateScreen = true
        s.automation.automaticScreen = true
        #expect(s.powerDisplay && s.displayHeld && !s.keepDisplayOn)
        s.automation.automaticScreen = false
        #expect(!s.powerDisplay && !s.displayHeld)
        s.tick(apps: [], interval: 2, inputs: both)
        #expect(s.activeAutomations == [.display])
        #expect(s.lidRequest == nil)
        s.start(.indefinite)
        s.pauseAutomation(.display)
        #expect(s.activeAutomations.isEmpty && s.mode == .indefinite)
        s.stopManual()
        s.tick(apps: [], interval: 2)
        #expect(s.pausedAutomations.isEmpty && !s.holdingAwake)
        s.tick(apps: [], interval: 2, inputs: both)
        #expect(s.activeAutomations == [.ssh, .display])
        s.automation.enabled = []
        #expect(s.activeAutomations.isEmpty && !s.holdingAwake)
    }

    @Test func batteryPauseReleasesManualLidAndAutomaticHolds() {
        let s = makeStore()
        s.automation.enabled = [.ssh]
        s.automation.floor = 30
        s.allowLidClosed = true
        s.lidClosedForAwake = true
        s.start(.indefinite)
        #expect(s.lidRequest != nil)
        s.readPower = { PowerState(batteryPercent: 30, onAC: false, thermal: "nominal", lowPowerMode: false) }
        s.tick(apps: [], interval: 2, inputs: .init(ssh: true))
        #expect(s.batteryPaused && !s.holdingAwake && s.lidRequest == nil && s.activeAutomations.isEmpty)
        s.readPower = { PowerState(batteryPercent: 30, onAC: true, thermal: "nominal", lowPowerMode: false) }
        s.tick(apps: [], interval: 2, inputs: .init(ssh: true))
        #expect(!s.batteryPaused && s.activeAutomations == [.ssh] && s.lidRequest != nil)
        s.stopManual()
        s.tick(apps: [], interval: 2)
    }

    @Test func remindersAreBoundToAnUnexpiredTimer() throws {
        let s = makeStore()
        s.automation.reminder = true
        var warnings = 0
        s.onTimerWarning = { _, _ in warnings += 1 }
        let end = now + 600
        s.start(.timer(until: end), now: now)
        let id = try #require(s.awake?.id)
        for second in [299, 300, 301] { s.tick(apps: [], interval: 2, now: now + Double(second)) }
        #expect(warnings == 1)
        s.extendTimer(id: id, deadline: end, now: now + 302)
        s.extendTimer(id: id, deadline: end, now: now + 303)
        #expect(s.mode == .timer(until: end + 900))
        s.tick(apps: [], interval: 2, now: end + 600)
        #expect(warnings == 2)
        s.extendTimer(id: id, deadline: end + 900, now: end + 900)
        s.tick(apps: [], interval: 2, now: end + 900)
        #expect(s.mode == nil)
        s.start(.timer(until: end + 900), now: now)
        s.extendTimer(id: id, deadline: end + 900, now: now)
        #expect(s.mode == .timer(until: end + 900))
        s.stopManual()
    }

    @Test func pausingPowerPreservesTheForegroundWatch() {
        let s = makeStore()
        s.readPower = { PowerState(batteryPercent: 80, onAC: true, thermal: "nominal", lowPowerMode: false) }
        s.awakeOnPower = true
        s.watchFrontmost(.init(app: "editor", name: "Editor", display: true), current: "editor")
        s.pausePower()
        #expect(s.powerPaused && s.frontmostActive && s.lidRequest == nil)
        s.stopFrontmost()
    }
}
