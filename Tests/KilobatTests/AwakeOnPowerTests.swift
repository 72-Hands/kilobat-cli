import Foundation
import Testing
@testable import KilobatCore

@MainActor struct AwakeOnPowerTests {
    let start = Date()
    final class Power {
        var state = PowerState(batteryPercent: 80, onAC: false, thermal: "nominal", lowPowerMode: false)
        func plug(_ onAC: Bool) { state = PowerState(batteryPercent: 80, onAC: onAC, thermal: "nominal", lowPowerMode: false) }
    }

    /// The adapter is whatever the test says, and the test reports each switch itself, as the watcher would.
    /// A suite the test names lasts across stores, for a relaunch; the caller removes it.
    private func store(_ power: Power, suite named: String? = nil) -> SessionStore {
        let defaults = named.map { UserDefaults(suiteName: $0)! } ?? FixtureDefaults(product: "Kilobat")
        let sessions = SessionStore(defaults: defaults)
        sessions.probe = FakeProcesses().probe
        sessions.observesWorkspace = false
        sessions.readPower = { power.state }
        sessions.notify = false; sessions.webhook = ""; sessions.keepAwakeForAgents = false
        sessions.allowLidClosed = false; sessions.lidClosedForAwake = false; sessions.keepDisplayOn = false
        return sessions
    }
    private func plug(_ sessions: SessionStore, _ power: Power, _ onAC: Bool, at seconds: TimeInterval) {
        power.plug(onAC); sessions.powerChanged(now: start + seconds)
    }

    @Test func pluggingInStartsItAndUnpluggingEndsIt() {
        let power = Power(), sessions = store(power)
        sessions.awakeOnPower = true
        #expect(sessions.awake == nil && !sessions.holdingAwake)
        plug(sessions, power, true, at: 5)
        #expect(sessions.mode == .indefinite && sessions.awakeByPower && sessions.holdingAwake)
        #expect(sessions.awakeTitle == "While plugged in" && sessions.awake?.title == "While plugged in")
        // Another notification with the adapter still in changes nothing.
        let id = sessions.awake?.id
        sessions.powerChanged(now: start + 6)
        #expect(sessions.awake?.id == id)
        plug(sessions, power, false, at: 10)
        #expect(sessions.awake == nil && !sessions.awakeByPower && !sessions.holdingAwake)
        #expect(sessions.history.first?.ended == "Unplugged" && sessions.history.first?.title == "While plugged in")
        plug(sessions, power, true, at: 15)
        #expect(sessions.awakeByPower)
    }

    @Test func turningItOffWaitsForTheNextPlugIn() {
        let power = Power(), sessions = store(power)
        sessions.awakeOnPower = true
        plug(sessions, power, true, at: 5)
        sessions.stop(now: start + 10)
        #expect(sessions.awake == nil && sessions.powerSuppressed && sessions.history.first?.ended == "Turned off")
        // Not on another notification, and not by turning the setting off and on during this plug-in.
        sessions.powerChanged(now: start + 12)
        sessions.awakeOnPower = false; sessions.awakeOnPower = true
        #expect(sessions.awake == nil)
        plug(sessions, power, false, at: 20)
        plug(sessions, power, true, at: 25)
        #expect(sessions.awakeByPower && !sessions.powerSuppressed)
    }

    @Test func turningItOffLastsAcrossARelaunchOnTheSamePlugIn() {
        let power = Power(), fixture = FixtureDefaults(product: "Kilobat")
        let suite = fixture.domain
        defer { withExtendedLifetime(fixture) {} }
        power.plug(true)
        let first = store(power, suite: suite)
        first.awakeOnPower = true
        #expect(first.awakeByPower)
        first.stop(now: start + 5)
        let second = store(power, suite: suite)
        second.watchPower(now: start + 10)
        #expect(second.awakeOnPower && second.awake == nil && second.powerSuppressed)
        // Launching on battery clears it.
        power.plug(false)
        let third = store(power, suite: suite)
        third.watchPower(now: start + 20)
        #expect(!third.powerSuppressed)
    }

    @Test func launchingOrTurningItOnWhilePluggedInStartsIt() {
        let power = Power(), fixture = FixtureDefaults(product: "Kilobat")
        let suite = fixture.domain
        defer { withExtendedLifetime(fixture) {} }
        power.plug(true)
        UserDefaults(suiteName: suite)!.set(true, forKey: "awake.power")
        let launched = store(power, suite: suite)
        // Reading the setting alone starts nothing, as in the CLI; the app's launch does.
        #expect(launched.awakeOnPower && launched.awake == nil)
        launched.watchPower(now: start)
        #expect(launched.awakeByPower && launched.holdingAwake)

        let turnedOn = store(power)
        turnedOn.awakeOnPower = true
        #expect(turnedOn.awakeByPower && turnedOn.mode == .indefinite)
    }

    @Test func turningTheSettingOffEndsOnlyItsOwnSession() {
        let power = Power(), sessions = store(power)
        power.plug(true)
        sessions.awakeOnPower = true
        sessions.awakeOnPower = false
        #expect(sessions.awake == nil && !sessions.holdingAwake && sessions.history.first?.ended == "Turned off" && !sessions.powerSuppressed)
        sessions.start(.indefinite, now: start + 5)
        sessions.awakeOnPower = true
        sessions.awakeOnPower = false
        #expect(sessions.mode == .indefinite && !sessions.awakeByPower && sessions.holdingAwake)
    }

    @Test func pluggingLeavesEverythingElseAlone() {
        let power = Power(), sessions = store(power)
        sessions.keepAwakeForAgents = true; sessions.allowLidClosed = true
        sessions.awakeOnPower = true
        // A session started by hand on battery is neither replaced by plugging in nor ended by unplugging.
        sessions.start(.indefinite, now: start)
        plug(sessions, power, true, at: 5)
        #expect(sessions.mode == .indefinite && !sessions.awakeByPower)
        plug(sessions, power, false, at: 10)
        #expect(sessions.mode == .indefinite && sessions.history.isEmpty)
        sessions.stop(now: start + 12)
        #expect(!sessions.powerSuppressed)

        // A transfer, a frontmost condition, an agent run and a CLI lid hold, all going when the adapter comes out.
        let keynote = FrontmostCondition(app: "com.apple.Keynote", name: "Keynote", display: true)
        sessions.start(.untilQuiet(app: "com.example.Sync", name: "Sync"), now: start + 15)
        sessions.watchFrontmost(keynote, current: "com.apple.Keynote", now: start + 15)
        sessions.receive(AgentEvent(kind: .working, agent: "claude", session: "s1", time: start + 15))
        sessions.holdLid(owner: getpid(), until: start + 3600, reason: "kilobat awake", now: start + 15)
        plug(sessions, power, true, at: 20)
        plug(sessions, power, false, at: 25)
        #expect(sessions.mode == .untilQuiet(app: "com.example.Sync", name: "Sync") && !sessions.awakeByPower)
        #expect(sessions.frontmost == keynote && sessions.holdingFrontmost)
        #expect(sessions.agents["Claude Code|s1"]?.state == .working && sessions.lidRequest?.reason.contains("kilobat awake") == true)
        #expect(sessions.history.count == 1)

        // With the plugged-in session running beside them, unplugging ends only it.
        sessions.stop(now: start + 30)
        sessions.watchFrontmost(keynote, current: "com.apple.Keynote", now: start + 30)
        plug(sessions, power, true, at: 35)
        #expect(sessions.awakeByPower)
        plug(sessions, power, false, at: 40)
        #expect(sessions.awake == nil && sessions.history.first?.ended == "Unplugged")
        #expect(sessions.frontmost == keynote && sessions.agents.count == 1 && sessions.holdingAwake && sessions.lidRequest != nil)
    }

    @Test func startingASessionByHandTakesItOver() {
        let power = Power(), sessions = store(power)
        sessions.awakeOnPower = true
        plug(sessions, power, true, at: 5)
        sessions.start(.timer(until: start + 3600), now: start + 10)
        #expect(!sessions.awakeByPower && sessions.history.first?.ended == "Replaced")
        plug(sessions, power, false, at: 15)
        #expect(sessions.mode == .timer(until: start + 3600))
    }

    @Test func timerAndDownloadsHandBackToPowerWhenTheyFinish() {
        for mode in [AwakeMode.timer(until: start + 10), .untilQuiet(app: nil, name: "Downloads")] {
            let power = Power(), sessions = store(power)
            sessions.awakeOnPower = true
            sessions.start(mode, now: start)
            sessions.tick(apps: [], interval: 2, now: start + 2)
            plug(sessions, power, true, at: 5)
            sessions.tick(apps: [], interval: 2, now: start + 3600)
            #expect(sessions.awakeByPower && sessions.holdingAwake)
            plug(sessions, power, false, at: 3605)
            #expect(!sessions.holdingAwake)
        }
    }

    @Test func theScreenChoiceApplies() {
        let power = Power(), sessions = store(power)
        sessions.awakeOnPower = true
        plug(sessions, power, true, at: 5)
        #expect(sessions.holdingAwake && !sessions.displayHeld)
        // One screen setting for everything the app keeps awake, the plugged-in session included.
        sessions.keepDisplayOn = true
        #expect(sessions.holdingAwake && sessions.displayHeld)
        sessions.keepDisplayOn = false
        #expect(sessions.holdingAwake && !sessions.displayHeld)
    }

    @Test func holdsLidIndefinitelyOnACRegardlessOfSeparateLidPreference() {
        // Existing user with awake.power saved on and separate lid preferences off.
        let power = Power(), fixture = FixtureDefaults(product: "Kilobat")
        let suite = fixture.domain
        defer { withExtendedLifetime(fixture) {} }
        power.plug(true)
        UserDefaults(suiteName: suite)!.set(true, forKey: "awake.power")
        let existing = store(power, suite: suite), existingRecorder = LidRecorder()
        existing.lid = existingRecorder
        #expect(existing.lidRequest == nil)
        existing.watchPower(now: start)
        #expect(existing.awakeByPower && existing.lidRequest?.isWhilePluggedIn == true)
        #expect(existing.lidRequest?.onlyOnAC == true && existing.lidRequest?.until == .distantFuture)
        #expect(existing.lidRequest?.summary == String(localized: "While plugged in"))
        #expect(existingRecorder.last == existing.lidRequest)

        // Stays requested past 8 hours with no redundant churn.
        let requestCount = existingRecorder.requests.count
        existing.tick(apps: [], interval: 2, now: start + 10 * 3600)
        #expect(existing.lidRequest?.isWhilePluggedIn == true && existingRecorder.requests.count == requestCount)

        // Manual pause clears the lid hold until unplug + replug.
        existing.stop(now: start + 10 * 3600 + 10)
        #expect(existing.powerPaused && existing.lidRequest == nil && existingRecorder.last == nil)
        existing.awakeOnPower = false; existing.awakeOnPower = true
        #expect(existing.lidRequest == nil)
        plug(existing, power, false, at: 10 * 3600 + 20)
        #expect(existing.lidRequest == nil)
        plug(existing, power, true, at: 10 * 3600 + 30)
        #expect(existing.lidRequest?.isWhilePluggedIn == true)

        // Unplug observed on tick (even without powerChanged) clears the hold instead of leaving it stale.
        power.plug(false)
        existing.tick(apps: [], interval: 2, now: start + 10 * 3600 + 40)
        #expect(existing.awake == nil && !existing.holdingForPower && existing.lidRequest == nil && existingRecorder.last == nil)
    }

    @Test func simultaneousManualSessionAndPowerChangesKeepLidHoldAccurate() {
        let power = Power(), sessions = store(power), recorder = LidRecorder()
        sessions.lid = recorder
        sessions.awakeOnPower = true

        // Manual timer on battery does not ask for the lid when allowLidClosed is off.
        sessions.start(.timer(until: start + 3600), now: start)
        #expect(sessions.lidRequest == nil)

        // Plugging in while the manual timer runs adds the AC-only power lid hold immediately.
        plug(sessions, power, true, at: 5)
        #expect(!sessions.awakeByPower && sessions.holdingForPower && sessions.lidRequest?.isWhilePluggedIn == true && sessions.lidRequest?.onlyOnAC == true)

        // Unplugging while the manual timer runs drops the power lid hold immediately without ending the timer.
        plug(sessions, power, false, at: 10)
        #expect(sessions.mode == .timer(until: start + 3600) && sessions.holdingAwake && sessions.lidRequest == nil)

        // Plugging back in and ending only the manual session hands back to power without dropping the lid hold.
        plug(sessions, power, true, at: 15)
        #expect(sessions.lidRequest?.isWhilePluggedIn == true)
        let beforeHandback = recorder.requests.count
        sessions.stopManual(now: start + 20)
        #expect(sessions.awakeByPower && sessions.lidRequest?.isWhilePluggedIn == true && recorder.requests.count == beforeHandback)

        // Turning awakeOnPower off while a manual session is stacked on AC clears the power lid hold immediately.
        sessions.start(.timer(until: start + 3600), now: start + 25)
        #expect(!sessions.awakeByPower && sessions.lidRequest?.isWhilePluggedIn == true)
        sessions.awakeOnPower = false
        #expect(sessions.mode == .timer(until: start + 3600) && sessions.holdingAwake && sessions.lidRequest == nil)

        // Turning it back on while still plugged in with the manual session active restores the power lid hold.
        sessions.awakeOnPower = true
        #expect(!sessions.awakeByPower && sessions.holdingForPower && sessions.lidRequest?.isWhilePluggedIn == true)

        // Turning everything off via stop() while plugged in with a manual session suppresses power and clears the lid hold.
        sessions.stop(now: start + 30)
        #expect(sessions.mode == nil && !sessions.holdingAwake && sessions.powerPaused && sessions.lidRequest == nil)

        // With separate lid-closed awake enabled, unplugging falls back to the manual timer's timed lease.
        plug(sessions, power, false, at: 35)
        sessions.allowLidClosed = true; sessions.lidClosedForAwake = true; sessions.lidOnlyOnAC = false
        sessions.start(.timer(until: start + 1800), now: start + 40)
        plug(sessions, power, true, at: 45)
        #expect(sessions.lidRequest?.isWhilePluggedIn == true && sessions.lidRequest?.onlyOnAC == true)
        plug(sessions, power, false, at: 50)
        #expect(sessions.lidRequest?.isWhilePluggedIn == false && sessions.lidRequest?.onlyOnAC == false && sessions.lidRequest?.until == start + 1800)
    }

    @Test func doesNotGrantUnintendedLidHoldsToAgentsOrCLI() {
        let power = Power(), sessions = store(power)
        sessions.keepAwakeForAgents = true; sessions.allowLidClosed = false; sessions.awakeOnPower = true
        plug(sessions, power, true, at: 5)
        sessions.receive(AgentEvent(kind: .working, agent: "claude", session: "s1", pid: getpid(), time: start + 10))
        #expect(sessions.lidRequest?.isWhilePluggedIn == true && sessions.lidRequest?.reason == SessionStore.pluggedInTitle)
        // CLI/MCP lid holds still require allowLidClosed.
        #expect(sessions.holdLid(owner: getpid(), until: start + 3600, reason: "kilobat awake", now: start + 12) == nil)
        // Unplugging while the agent still works clears the lid hold completely.
        plug(sessions, power, false, at: 15)
        #expect(sessions.holdingForAgents && sessions.holdingAwake && sessions.lidRequest == nil)
        // Pausing plugged-in while the agent still works also clears the lid hold completely.
        plug(sessions, power, true, at: 20)
        #expect(sessions.lidRequest?.isWhilePluggedIn == true)
        sessions.stop(now: start + 25)
        #expect(sessions.holdingForAgents && sessions.holdingAwake && sessions.powerPaused && sessions.lidRequest == nil)

        // When allowLidClosed is on, agent and CLI time limits are not extended by being plugged in.
        let timedPower = Power(), timed = store(timedPower)
        timed.keepAwakeForAgents = true; timed.allowLidClosed = true; timed.lidMaxHours = 1; timed.lidOnlyOnAC = false; timed.awakeOnPower = true
        plug(timed, timedPower, true, at: 0)
        timed.receive(AgentEvent(kind: .working, agent: "claude", session: "s2", pid: getpid(), time: start))
        timed.receive(AgentEvent(kind: .working, agent: "claude", session: "s2", pid: getpid(), time: start + 2 * 3600))
        timed.tick(apps: [], interval: 2, now: start + 2 * 3600)
        // Plugged in still holds indefinitely, but the agent's 1h timed stretch is exhausted and CLI cannot piggyback.
        #expect(timed.holdingForAgents && timed.lidRequest?.isWhilePluggedIn == true && timed.lidRequest?.reason == SessionStore.pluggedInTitle)
        #expect(timed.holdLid(owner: getpid(), until: start + 3 * 3600, reason: "kilobat awake", now: start + 2 * 3600) == nil)
        plug(timed, timedPower, false, at: 2 * 3600 + 10)
        #expect(timed.holdingForAgents && timed.lidRequest == nil)

        // An agent starting after a long power-only stretch still gets its normal timed window on unplug.
        let freshPower = Power(), fresh = store(freshPower)
        fresh.keepAwakeForAgents = true; fresh.allowLidClosed = true; fresh.lidMaxHours = 1; fresh.lidOnlyOnAC = false; fresh.awakeOnPower = true
        plug(fresh, freshPower, true, at: 0)
        fresh.tick(apps: [], interval: 2, now: start + 10 * 3600)
        fresh.receive(AgentEvent(kind: .working, agent: "claude", session: "s3", pid: getpid(), time: start + 10 * 3600))
        plug(fresh, freshPower, false, at: 10 * 3600 + 600)
        #expect(fresh.lidRequest?.isWhilePluggedIn == false && fresh.lidRequest?.until == start + 11 * 3600)
        fresh.receive(AgentEvent(kind: .working, agent: "claude", session: "s3", pid: getpid(), time: start + 11 * 3600))
        fresh.tick(apps: [], interval: 2, now: start + 11 * 3600)
        #expect(fresh.holdingForAgents && fresh.lidRequest == nil)
    }

    @Test func stopManualHandsBackToPowerAndLeavesOtherHolds() {
        let power = Power(), sessions = store(power)
        let keynote = FrontmostCondition(app: "com.apple.Keynote", name: "Keynote", display: false)
        sessions.keepAwakeForAgents = true
        sessions.awakeOnPower = true
        plug(sessions, power, true, at: 5)
        #expect(sessions.holdingForPower && !sessions.powerPaused)

        // Stack a manual timer, a frontmost app, and a working agent on top of While plugged in.
        sessions.start(.timer(until: start + 3600), now: start + 10)
        sessions.watchFrontmost(keynote, current: "com.apple.Keynote", now: start + 10)
        sessions.receive(AgentEvent(kind: .working, agent: "claude", session: "s1", time: start + 10))
        #expect(!sessions.awakeByPower && sessions.holdingForPower && sessions.holdingForAgents && sessions.holdingFrontmost)

        // Ending only the manual hold hands back to While plugged in and leaves frontmost + agents alone.
        sessions.stopManual(now: start + 20)
        #expect(sessions.awakeByPower && sessions.holdingForPower && sessions.holdingFrontmost && sessions.holdingForAgents)
        #expect(sessions.history.first?.ended == "Turned off")

        // Turning off plugged-in marks it paused until unplug; agents still hold awake.
        sessions.stop(now: start + 30)
        #expect(!sessions.holdingForPower && sessions.powerPaused && sessions.holdingForAgents && sessions.holdingAwake)

        // A manual timer started while power is paused does not re-enable plugged-in when ended.
        sessions.receive(AgentEvent(kind: .done, agent: "claude", session: "s1", time: start + 35))
        sessions.tick(apps: [], interval: 2, now: start + 50)
        sessions.start(.timer(until: start + 3600), now: start + 60)
        #expect(!sessions.holdingForPower && sessions.powerPaused && sessions.holdingAwake)
        sessions.stopManual(now: start + 70)
        #expect(!sessions.awakeByPower && !sessions.holdingAwake && sessions.powerPaused)

        // Toggling keepAwakeForAgents updates holdingAwake immediately without waiting for a tick.
        sessions.receive(AgentEvent(kind: .working, agent: "codex", session: "s2", time: start + 80))
        #expect(sessions.holdingForAgents && sessions.holdingAwake)
        sessions.keepAwakeForAgents = false
        #expect(!sessions.holdingForAgents && !sessions.holdingAwake)
        sessions.keepAwakeForAgents = true
        #expect(sessions.holdingForAgents && sessions.holdingAwake)
    }
}
