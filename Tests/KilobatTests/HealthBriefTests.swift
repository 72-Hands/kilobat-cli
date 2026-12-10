import Foundation
import Testing
@testable import KilobatCore

/// Health's one reading: one verdict from one source, one lead, at most two more, red only for an outage, and tiles that
/// read the same snapshot as the findings.
struct HealthBriefTests {
    static let homeRadio = #"{"interface":"en0","ssid":"Home","rssi":-45,"noise":-92,"transmitMbps":866,"channel":149,"band":"5 GHz"}"#
    static func snapshot(_ fields: String, date: Double = 0, radio: String = homeRadio) -> DiagnosticSnapshot {
        let json = #"{"date":\#(date),"radio":"# + radio + #","gateway":"192.168.1.1","dnsServers":["192.168.1.1"],"networkService":"Wi-Fi","#
            + fields + "}"
        return try! JSONDecoder().decode(DiagnosticSnapshot.self, from: Data(json.utf8))
    }
    static let router = #""router":{"host":"192.168.1.1","samples":[4,5,4],"lossPercent":0}"#
    static let good = snapshot(router + #","internet":{"host":"1.1.1.1","samples":[18,20,19],"lossPercent":0},"dnsMilliseconds":20"#)

    @Test func allGoodIsHealthyWithEveryCheckPassing() {
        let brief = HealthBrief.reading(Self.good)
        #expect(brief.verdict == "Healthy")
        #expect(brief.tone == .good)
        #expect(brief.lead == nil && brief.also.isEmpty)
        #expect(!brief.checks.isEmpty && brief.passing == brief.checks.count)
    }

    @Test func noInternetIsTheOnlyRedAndLeads() {
        let down = Self.snapshot(Self.router + #","internet":{"host":"1.1.1.1","samples":[],"lossPercent":100},"secondary":{"host":"8.8.8.8","samples":[],"lossPercent":100},"httpReachable":false"#)
        let brief = HealthBrief.reading(down)
        #expect(brief.tone == .outage)
        #expect(brief.lead?.kind == .noInternet)
        #expect(brief.verdict == "Internet down")
        #expect(HealthReadings.internet(down).valueTone == .outage)
    }

    @Test func blockedPingIsAGreyNoteNotLossOrAVerdict() {
        // Neither ping target answers, HTTPS does and was timed: the tile shows the HTTPS time with a grey note.
        let blocked = Self.snapshot(Self.router + #","internet":{"host":"1.1.1.1","samples":[],"lossPercent":100},"secondary":{"host":"8.8.8.8","samples":[],"lossPercent":100},"httpReachable":true,"https":{"host":"www.cloudflare.com","samples":[41,44,40],"lossPercent":0},"dnsMilliseconds":18"#)
        let brief = HealthBrief.reading(blocked)
        #expect(brief.tone == .good)
        #expect(brief.verdict == "Healthy")
        #expect(brief.notes.contains { $0.kind == .pingBlocked })
        let tile = HealthReadings.internet(blocked)
        #expect(tile.value == "42 ms")
        #expect(tile.noteTone == .note && tile.valueTone != .outage)
        #expect(tile.note?.contains("100") != true)
    }

    @Test func weakSignalIsAmberAndActionable() {
        let weak = Self.snapshot(Self.router + #","internet":{"host":"1.1.1.1","samples":[30,31,29],"lossPercent":0},"dnsMilliseconds":20"#,
                                 radio: #"{"interface":"en0","ssid":"Home","rssi":-80,"noise":-92,"transmitMbps":54,"channel":1,"band":"2.4 GHz"}"#)
        let brief = HealthBrief.reading(weak)
        #expect(brief.tone == .actionable)
        #expect(brief.lead?.kind == .weakSignal)
        #expect(brief.lead?.action == .radar)
    }

    @Test func aDatedCauseTakesTheSymptomsThatFollowedIt() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let update = now.addingTimeInterval(-5 * 86400)
        let cause = HealthIssue(id: "macOS:27.2.1", kind: .macOSUpgrade, tone: .actionable, title: "Started with macOS 27.2.1", evidence: "Download: 11 Mbps → 1.7 Mbps on this network since 5 Dec.",
                                word: "Slow", since: update, cause: "macOS:27.2.1", action: .beforeAfter)
        let ipv6 = HealthBrief.ipv6Issue()
        let software = HealthIssue(id: "pathSoftware", kind: .pathSoftware, tone: .actionable, title: "Check other network software", evidence: "Also in the path: Kilobat’s filter.",
                                   word: "Needs a look", since: update, cause: "macOS:27.2.1")
        let jitter = HealthIssue(id: "jitter", kind: .jitter, tone: .actionable, title: "Unsteady latency", evidence: "Replies vary by 48 ms; calls may stutter.", word: "Unsteady", action: .speedTest)
        let router = HealthIssue(id: "slowRouterLink", kind: .slowRouterLink, tone: .actionable, title: "Slow link to the router", evidence: "The router takes 38 ms to reply; under 20 is usual.", word: "Slow", action: .radar)
        let dns = HealthIssue(id: "dns", kind: .dnsDown, tone: .note, title: "Note", evidence: "", word: "")
        let ping = HealthIssue(id: "ping", kind: .pingBlocked, tone: .note, title: "Ping blocked here", evidence: "", word: "")
        let extra = HealthIssue(id: "extra", kind: .loss, tone: .actionable, title: "Replies going missing", evidence: "", word: "Losing packets", since: now.addingTimeInterval(-30 * 86400))
        let brief = HealthBrief.make(issues: [jitter, ipv6, router, cause, software, ping, dns, extra], checks: [], checked: true, now: now)
        #expect(brief.lead?.id == cause.id)
        #expect(Set(brief.story.map(\.id)) == ["ipv6", "pathSoftware"])
        #expect(brief.also.count == HealthBrief.mostAlso)
        #expect(!brief.also.contains { $0.id == "ipv6" || $0.id == "pathSoftware" })
        #expect(brief.notes.count == 2)
        #expect(brief.verdict.hasPrefix("Slow since "))
        #expect(brief.timeline.count >= 2)
        #expect(brief.tone == .actionable)
    }

    @Test func aNewProblemSaysItsWordAlone() {
        let now = Date()
        let fresh = HealthIssue(id: "jitter", kind: .jitter, tone: .actionable, title: "Unsteady latency", evidence: "", word: "Unsteady", since: now.addingTimeInterval(-120))
        #expect(HealthBrief.make(issues: [fresh], checks: [], checked: true, now: now).verdict == "Unsteady")
    }

    @Test func throughAProxyTheTileTimesHTTPSAndTheProxyIsANote() {
        let json = Self.router + #","internet":{"host":"1.1.1.1","samples":[],"lossPercent":100},"secondary":{"host":"8.8.8.8","samples":[42,113,60,59],"lossPercent":0},"dnsMilliseconds":21,"via":"mihomo (Kumo)","viaProxy":true,"https":{"host":"www.cloudflare.com","samples":[214,236,198,221],"lossPercent":0},"direct":{"host":"223.5.5.5","samples":[17,15,19],"lossPercent":0}"#
        let tunnelled = Self.snapshot(json)
        let brief = HealthBrief.reading(tunnelled)
        #expect(brief.tone == .good)
        #expect(brief.notes.contains { $0.kind == .proxyAdds })
        let tile = HealthReadings.internet(tunnelled)
        #expect(tile.value == "217 ms")
        #expect(tile.noteTone == .note)
    }

    @Test func beforeAndAfterChartsCutAtTheChange() {
        let cut = Date(timeIntervalSince1970: 1_000_000)
        let chart = HealthChart(unit: .mbps, values: [11, 10.8, 1.7, 1.6], cut: 2, before: 10.9, now: 1.6, cutLabel: nil)
        #expect(chart.worse)
        #expect(HealthChart.format(10.9, .mbps) == "11 Mbps")
        let hours = (0..<6).map { day in
            HourlyCheck(hour: cut.addingTimeInterval(Double(day - 3) * 86400), networkKey: "home", networkName: "Home", checks: 60,
                        internetMs: day < 3 ? 20 : 140, routerMs: 4, dnsMs: 15, lossPercent: 0)
        }
        let latency = HealthChart.hourly(hours, network: "home", cut: cut, cutLabel: nil)
        #expect(latency?.before == 20)
        #expect(latency?.now == 140)
        #expect(latency?.worse == true)
    }

    @Test func aStateLastsFromTheFirstSampleThatShowedIt() {
        let now = Date(timeIntervalSince1970: 10_000)
        let samples = (0..<20).map { minute in
            Self.snapshot(Self.router + #","internet":{"host":"1.1.1.1","samples":[\#(minute < 5 ? 20 : 200)],"lossPercent":0},"dnsMilliseconds":20"#,
                          date: now.addingTimeInterval(Double(minute - 20) * 60).timeIntervalSinceReferenceDate)
        }
        let start = HealthBrief.since(samples, network: samples[0].networkKey, now: now) { ($0.line?.average ?? 0) > 120 }
        #expect(start == samples[5].date)
    }
}
