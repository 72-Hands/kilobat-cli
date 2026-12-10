import Foundation

/// How much a Health finding matters, as colour: red only for no internet or an outage now, amber for measurably worse
/// and actionable, grey for notes. Offers (the plane-link check, Find the cause) wear the accent and are no tone.
public enum HealthTone: Int, Comparable, Sendable, Codable {
    case good, note, actionable, outage
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    /// The older three-step reading, for the surfaces that still speak it (Overview's card, widgets).
    public var health: ConnectionHealth {
        switch self { case .good, .note: .good; case .actionable: .degraded; case .outage: .poor }
    }
    /// The CLI's and MCP's word for it.
    public var name: String {
        switch self { case .good: "good"; case .note: "note"; case .actionable: "actionable"; case .outage: "outage" }
    }
}

/// The lead's mini before-and-after chart: a series with the moment things changed marked, and the two numbers it
/// compares.
public struct HealthChart: Sendable, Equatable {
    public enum Unit: String, Sendable { case mbps, ms }
    public var unit: Unit
    public var values: [Double]
    /// Index of the first value after the change; nil when the series has no change in it.
    public var cut: Int?
    public var before: Double
    public var now: Double
    /// Under the cut: "5 Dec · update".
    public var cutLabel: String?
    public init(unit: Unit, values: [Double], cut: Int?, before: Double, now: Double, cutLabel: String?) {
        self.unit = unit; self.values = values; self.cut = cut; self.before = before; self.now = now; self.cutLabel = cutLabel
    }
    /// Higher is better for speed, lower for a round trip.
    public var worse: Bool { unit == .mbps ? now < before : now > before }

    /// "11 Mbps", "38 ms".
    public static func format(_ value: Double, _ unit: Unit) -> String {
        switch unit {
        case .mbps: value >= 10 ? "\(Int(value.rounded())) Mbps" : String(format: "%.1f Mbps", locale: Locale.current, value)
        case .ms: "\(Int(value.rounded())) ms"
        }
    }

    /// Speed tests on one network either side of `cut`, oldest first: nil unless each side has a test.
    public static func speedTests(_ tests: [SavedSpeedTest], network: String?, cut: Date, upload: Bool = false, cutLabel: String?) -> HealthChart? {
        let mine = tests.filter { network == nil || $0.networkKey == network }.sorted { $0.result.date < $1.result.date }.suffix(16)
        let values = mine.map { upload ? $0.result.uploadMbps : $0.result.downloadMbps }
        guard let index = mine.firstIndex(where: { $0.result.date >= cut }), index > mine.startIndex else { return nil }
        let offset = mine.distance(from: mine.startIndex, to: index)
        let before = Array(values[..<offset]), after = Array(values[offset...])
        guard let was = median(before), let now = after.last else { return nil }
        return HealthChart(unit: .mbps, values: Array(values), cut: offset, before: was, now: now, cutLabel: cutLabel)
    }

    /// One network's hourly internet round trips as daily medians, cut at `cut`: nil without a day on each side.
    public static func hourly(_ hours: [HourlyCheck], network: String?, cut: Date, cutLabel: String?, calendar: Calendar = .current) -> HealthChart? {
        let mine = hours.filter { (network == nil || $0.networkKey == network) && $0.internetMs != nil }
        let days = Dictionary(grouping: mine) { calendar.startOfDay(for: $0.hour) }.sorted { $0.key < $1.key }.suffix(14)
        let values = days.compactMap { median($0.value.compactMap(\.internetMs)) }
        guard values.count == days.count, let index = days.firstIndex(where: { $0.key >= calendar.startOfDay(for: cut) }), index > days.startIndex else { return nil }
        let offset = days.distance(from: days.startIndex, to: index)
        guard let was = median(Array(values[..<offset])), let now = values.last else { return nil }
        return HealthChart(unit: .ms, values: values, cut: offset, before: was, now: now, cutLabel: cutLabel)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}

/// One line of the lead's "Before and after" timeline: the update, the drop, IPv6 stopping. No date means now.
public struct HealthEvent: Sendable, Equatable, Identifiable {
    public var id: String
    public var date: Date?
    public var title: String
    public var tone: HealthTone
    public init(id: String, date: Date?, title: String, tone: HealthTone) { self.id = id; self.date = date; self.title = title; self.tone = tone }
}

/// One thing Health found, written to the copy rules: a title of six words or fewer, one sentence of evidence of fifteen
/// words or fewer with its numbers, and one button verb. No instructions: steps live in Find the cause.
public struct HealthIssue: Sendable, Equatable, Identifiable {
    /// In priority order: a lead is the first of the worst tone.
    public enum Kind: String, Sendable, CaseIterable {
        case noInternet, proxyDown, dnsDown, signIn
        case macOSUpgrade, tunnel, pathSoftware, routerSlowing
        case weakSignal, slowRouterLink, slowUpstream, slowProxy, slowDNS, loss, ipv6, jitter, proxyCheck
        case proxyAdds, pingBlocked, ipv6Note, other
        /// Names a cause, so symptoms that started with it join its story.
        public var isCause: Bool { [.macOSUpgrade, .tunnel, .pathSoftware, .routerSlowing].contains(self) }
        /// Symptoms a dated cause takes into its story when they didn't start before it.
        var followsCause: Bool { [.slowUpstream, .slowProxy, .slowDNS, .loss, .ipv6, .pathSoftware].contains(self) }
    }
    /// The one button: a verb the person reads as what happens next.
    public enum Action: String, Sendable {
        case signIn, radar, dns, speedTest, retest, testIPv6, beforeAfter, routerRestarted, proxyCheck, report
    }
    public var id: String
    public var kind: Kind
    public var tone: HealthTone
    public var title: String
    public var evidence: String
    /// The verdict's word when this issue leads: "Slow", "Internet down", "Weak Wi-Fi".
    public var word: String
    /// When it started, when known.
    public var since: Date?
    /// Issues with the same cause share one story: "macOS:27.2.1", "via:mihomo (Kumo)".
    public var cause: String?
    public var action: Action?
    /// The full sentence, for the tooltip and VoiceOver.
    public var help: String
    public var symbol: String
    public var chart: HealthChart?
    /// What this issue adds to a timeline beyond its own title, such as the update being installed.
    public var events: [HealthEvent]

    public init(id: String, kind: Kind, tone: HealthTone, title: String, evidence: String, word: String, since: Date? = nil, cause: String? = nil,
                action: Action? = nil, help: String = "", symbol: String = "exclamationmark.circle", chart: HealthChart? = nil, events: [HealthEvent] = []) {
        self.id = id; self.kind = kind; self.tone = tone; self.title = title; self.evidence = evidence; self.word = word; self.since = since
        self.cause = cause; self.action = action; self.help = help; self.symbol = symbol; self.chart = chart; self.events = events
    }

    var rank: Int { Kind.allCases.firstIndex(of: kind) ?? Kind.allCases.count }
}

/// One of the checks the all-good card counts: "Healthy · all 5 checks pass".
public struct HealthCheck: Sendable, Equatable, Identifiable {
    public var id: String
    public var passed: Bool
    public init(id: String, passed: Bool) { self.id = id; self.passed = passed }
}

/// Health in one reading: one verdict for the header, one lead with the likeliest cause, the issues that joined its
/// story, at most two more under Also seen, and the notes that need nothing (which stay out of the card). Every surface
/// that says how the connection is (the popover's header, the Health tab's dot, Health itself, the CLI) reads this.
public struct HealthBrief: Sendable, Equatable {
    public static let mostAlso = 2
    public var verdict: String
    public var tone: HealthTone
    public var lead: HealthIssue?
    /// Issues that started with the lead or share its cause: told inside the lead, not again below it.
    public var story: [HealthIssue]
    public var also: [HealthIssue]
    public var notes: [HealthIssue]
    public var checks: [HealthCheck]
    /// The lead's timeline, oldest first; empty unless it has at least two moments.
    public var timeline: [HealthEvent]
    public var checked: Bool

    public var issueCount: Int { (lead == nil ? 0 : 1) + also.count }
    public var passing: Int { checks.filter(\.passed).count }

    /// `special` is a verdict that overrides the reading: "Device Wi-Fi".
    public static func make(issues: [HealthIssue], checks: [HealthCheck], checked: Bool, special: String? = nil, now: Date = Date()) -> HealthBrief {
        guard checked else {
            return HealthBrief(verdict: String(localized: "Checking", comment: "Health verdict before the first check"), tone: .good, lead: nil, story: [], also: [], notes: [], checks: [], timeline: [], checked: false)
        }
        if let special {
            return HealthBrief(verdict: special, tone: .note, lead: nil, story: [], also: [], notes: issues.filter { $0.tone == .note }, checks: checks, timeline: [], checked: true)
        }
        let ordered = issues.sorted { ($1.tone, $0.kind.isCause ? 0 : 1, $0.rank) < ($0.tone, $1.kind.isCause ? 0 : 1, $1.rank) }
        let notes = ordered.filter { $0.tone <= .note }
        guard let lead = ordered.first(where: { $0.tone >= .actionable }) else {
            return HealthBrief(verdict: String(localized: "Healthy", comment: "Health verdict: nothing needs the person"), tone: .good, lead: nil, story: [], also: [], notes: notes,
                               checks: checks, timeline: [], checked: true)
        }
        let story = ordered.filter { $0.id != lead.id && $0.tone >= .actionable && belongs($0, to: lead) }
        let joined = Set(story.map(\.id) + [lead.id])
        let also = Array(ordered.filter { $0.tone >= .actionable && !joined.contains($0.id) }.prefix(mostAlso))
        return HealthBrief(verdict: verdict(lead, story: story, now: now), tone: lead.tone, lead: lead, story: story, also: also, notes: notes, checks: checks,
                           timeline: timeline(lead, story: story), checked: true)
    }

    /// Findings that started at the same moment, or share a cause, are one story.
    static func belongs(_ issue: HealthIssue, to lead: HealthIssue) -> Bool {
        if let cause = issue.cause, cause == lead.cause { return true }
        // Every outage at once is one outage: DNS fails because the internet does.
        if lead.tone == .outage && issue.tone == .outage { return true }
        if lead.kind.isCause, let start = lead.since, issue.kind.followsCause {
            return issue.since.map { $0 >= start.addingTimeInterval(-3600) } ?? true
        }
        if let start = lead.since, let since = issue.since, abs(start.timeIntervalSince(since)) <= 900 { return true }
        return false
    }

    /// "Slow since 5 Dec", "Internet down since 01:12", or the lead's word alone while it's new.
    /// Other software in the path names no state of its own: the symptom that joined its story does ("Slow since 5 Dec").
    static func verdict(_ lead: HealthIssue, story: [HealthIssue] = [], now: Date) -> String {
        let symptom = story.first(where: { !$0.kind.isCause })?.word
        let word = lead.kind == .pathSoftware ? (symptom ?? lead.word) : lead.word
        guard let since = lead.since, now.timeIntervalSince(since) >= 20 * 60 else { return word }
        return String(localized: "\(word) since \(when(since, now: now))", comment: "Health verdict: a state and when it started, such as “Slow since 5 Dec” or “Internet down since 01:12”")
    }

    /// A time today, or a day.
    public static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func timeline(_ lead: HealthIssue, story: [HealthIssue]) -> [HealthEvent] {
        guard lead.since != nil || story.contains(where: { $0.since != nil }) else { return [] }
        var events = lead.events
        if events.isEmpty { events.append(HealthEvent(id: lead.id, date: lead.since, title: lead.title, tone: lead.tone)) }
        events += story.map { HealthEvent(id: $0.id, date: $0.since, title: $0.title, tone: $0.tone) }
        // Dated moments in order, then what's true now.
        let dated = events.filter { $0.date != nil }.sorted { $0.date! < $1.date! }
        let result = dated + events.filter { $0.date == nil }
        return result.count >= 2 ? result : []
    }
}

// MARK: The reading's own issues and checks

extension HealthBrief {
    /// The issues one check's reading supports, written to the copy rules. `samples` are the journal's recent checks, for
    /// how long a state has lasted; `outageSince` is the open drop the journal recorded.
    public static func issues(for snapshot: DiagnosticSnapshot, samples: [DiagnosticSnapshot] = [], outageSince: Date? = nil, now: Date = Date()) -> [HealthIssue] {
        if snapshot.setupNetwork != nil { return [] }
        func n(_ value: Double) -> String { Int(value.rounded()).formatted() }
        func lasting(_ test: (DiagnosticSnapshot) -> Bool) -> Date? { HealthBrief.since(samples, network: snapshot.networkKey, now: now, test) }
        let slow = String(localized: "Slow", comment: "Health verdict word: the connection is slow; also read as “Slow since 5 Dec”")
        if snapshot.captivePortal == true {
            let loggedOut = snapshot.portalLoggedOut == true
            return [HealthIssue(id: "signIn", kind: .signIn, tone: .actionable,
                                title: loggedOut ? String(localized: "Logged out by the Wi-Fi", comment: "Health lead title: a hotel or café Wi-Fi's sign-in ran out")
                                                 : String(localized: "Wi-Fi sign-in needed", comment: "Health lead title: a sign-in page is in the way"),
                                evidence: loggedOut ? String(localized: "The sign-in page came back; the internet isn’t down.", comment: "Health evidence")
                                                    : String(localized: "A sign-in page answers in place of the internet.", comment: "Health evidence"),
                                word: String(localized: "Sign-in needed", comment: "Health verdict word"), action: .signIn,
                                help: String(localized: "Opens the network’s login page in your browser"), symbol: "person.crop.circle.badge.exclamationmark")]
        }
        var issues: [HealthIssue] = []
        let routerMs = snapshot.router?.average
        if snapshot.reachability == .down {
            let down = String(localized: "Internet down", comment: "Health verdict: nothing past the router answers")
            let since = outageSince ?? lasting { $0.reachability == .down }
            if snapshot.pingBypassed, let via = snapshot.via {
                issues.append(HealthIssue(id: "proxyDown", kind: .proxyDown, tone: .outage,
                                          title: String(localized: "No HTTPS through \(via)", comment: "Health lead title: HTTPS fails through a proxy such as mihomo (Kumo)"),
                                          evidence: snapshot.direct?.average.map { String(localized: "HTTPS failed every try; the line answers in \(n($0)) ms around it.", comment: "Health evidence; milliseconds") }
                                            ?? String(localized: "HTTPS failed every try, and nothing answered around it.", comment: "Health evidence"),
                                          word: down, since: since, cause: "via:" + via, action: .retest, symbol: "point.3.connected.trianglepath.dotted"))
            } else {
                issues.append(HealthIssue(id: "noInternet", kind: .noInternet, tone: .outage,
                                          title: routerMs != nil ? String(localized: "Nothing past the router answers", comment: "Health lead title: the router replies, the internet doesn't")
                                                                 : String(localized: "No internet", comment: "Health lead title"),
                                          evidence: routerMs.map { String(localized: "The router replies in \(n($0)) ms; nothing past it does.", comment: "Health evidence; milliseconds") }
                                            ?? String(localized: "Neither the router nor the internet replies.", comment: "Health evidence"),
                                          word: down, since: since, cause: snapshot.via.map { "via:" + $0 }, action: .report, symbol: "globe"))
            }
            return issues
        }
        if snapshot.dnsMilliseconds == nil, snapshot.reachability == .up {
            issues.append(HealthIssue(id: "dnsDown", kind: .dnsDown, tone: .outage, title: String(localized: "DNS isn’t answering", comment: "Health lead title"),
                                      evidence: String(localized: "Names don’t resolve, though the internet answers by address.", comment: "Health evidence"),
                                      word: String(localized: "DNS down", comment: "Health verdict word"), since: lasting { $0.dnsMilliseconds == nil && $0.reachability == .up },
                                      action: .dns, symbol: "server.rack"))
        }
        if let radio = snapshot.activeRadioHealth, radio == .poor || radio == .degraded, let rssi = snapshot.radio.rssi {
            let snr = snapshot.radio.snr.map { String(localized: "Signal \(rssi.formatted()) dBm, SNR \($0.formatted()) dB.", comment: "Health evidence: Wi-Fi signal and signal-to-noise ratio") }
                ?? String(localized: "Signal \(rssi.formatted()) dBm.", comment: "Health evidence: Wi-Fi signal")
            issues.append(HealthIssue(id: "weakSignal", kind: .weakSignal, tone: .actionable, title: String(localized: "Weak Wi-Fi signal", comment: "Health finding title"),
                                      evidence: snr, word: String(localized: "Weak Wi-Fi", comment: "Health verdict word"),
                                      since: lasting { $0.activeRadioHealth == .poor || $0.activeRadioHealth == .degraded }, action: .radar, symbol: "wifi.exclamationmark"))
        }
        if let routerMs, routerMs > 20 {
            issues.append(HealthIssue(id: "slowRouterLink", kind: .slowRouterLink, tone: .actionable, title: String(localized: "Slow link to the router", comment: "Health finding title"),
                                      evidence: String(localized: "The router takes \(n(routerMs)) ms to reply; under 20 is usual.", comment: "Health evidence; milliseconds"),
                                      word: slow, since: lasting { ($0.router?.average ?? 0) > 20 }, action: .radar, symbol: "wifi.router"))
        }
        let line = snapshot.line
        if let ms = line?.average, ms > 120, (routerMs ?? 100) < 20 {
            issues.append(HealthIssue(id: "slowUpstream", kind: .slowUpstream, tone: .actionable, title: String(localized: "Slow past the router", comment: "Health finding title"),
                                      evidence: String(localized: "Internet replies take \(n(ms)) ms; the router answers in \(n(routerMs ?? 0)) ms.", comment: "Health evidence; milliseconds"),
                                      word: slow, since: lasting { ($0.line?.average ?? 0) > 120 }, cause: snapshot.via.map { "via:" + $0 }, action: .speedTest, symbol: "globe"))
        }
        if let dns = snapshot.dnsMilliseconds, dns > 150 {
            issues.append(HealthIssue(id: "slowDNS", kind: .slowDNS, tone: .actionable, title: String(localized: "Slow DNS lookups", comment: "Health finding title"),
                                      evidence: String(localized: "A lookup takes \(n(dns)) ms; under 150 is usual.", comment: "Health evidence; milliseconds"),
                                      word: String(localized: "Slow DNS", comment: "Health verdict word"), since: lasting { ($0.dnsMilliseconds ?? 0) > 150 }, action: .dns, symbol: "server.rack"))
        }
        if let jitter = line?.jitter, jitter > 30 {
            issues.append(HealthIssue(id: "jitter", kind: .jitter, tone: .actionable, title: String(localized: "Unsteady latency", comment: "Health finding title"),
                                      evidence: String(localized: "Replies vary by \(n(jitter)) ms; calls may stutter.", comment: "Health evidence; milliseconds"),
                                      word: String(localized: "Unsteady", comment: "Health verdict word"), since: lasting { ($0.line?.jitter ?? 0) > 30 }, action: .speedTest, symbol: "waveform.path.ecg"))
        }
        if snapshot.pingBypassed, let via = snapshot.via, let https = snapshot.https?.average {
            let around = snapshot.direct?.average
            let evidence = around.map { String(localized: "HTTPS takes \(n(https)) ms through it and \(n($0)) ms around it.", comment: "Health evidence; milliseconds") }
                ?? String(localized: "HTTPS takes \(n(https)) ms through it.", comment: "Health finding evidence; the argument is milliseconds")
            if https > DiagnosticSnapshot.slowProxy {
                issues.append(HealthIssue(id: "slowProxy", kind: .slowProxy, tone: .actionable, title: String(localized: "Slow through \(via)", comment: "Health finding title: HTTPS through a proxy such as mihomo (Kumo) is slow"),
                                          evidence: evidence, word: slow, since: lasting { ($0.https?.average ?? 0) > DiagnosticSnapshot.slowProxy }, cause: "via:" + via, action: .retest,
                                          symbol: "point.3.connected.trianglepath.dotted"))
            } else {
                issues.append(HealthIssue(id: "proxyAdds", kind: .proxyAdds, tone: .note, title: String(localized: "Traffic goes through \(via)", comment: "Health finding title: a proxy such as mihomo (Kumo) carries the traffic"),
                                          evidence: evidence, word: slow, cause: "via:" + via, symbol: "point.3.connected.trianglepath.dotted"))
            }
        } else if snapshot.heavyLoss || (line?.lossPercent ?? 0) >= 5, !snapshot.pingUnanswered {
            let loss = ((snapshot.measured.lossPercent ?? 0) / 100).formatted(.percent.precision(.fractionLength(0)))
            issues.append(HealthIssue(id: "loss", kind: .loss, tone: .actionable, title: String(localized: "Replies going missing", comment: "Health finding title: packet loss"),
                                      evidence: String(localized: "\(loss) of test replies were lost.", comment: "Health evidence: packet loss; the argument is a percentage such as 12%"),
                                      word: String(localized: "Losing packets", comment: "Health verdict word"), since: lasting { ($0.line?.lossPercent ?? 0) >= 5 }, action: .retest, symbol: "chart.line.downtrend.xyaxis"))
        }
        if snapshot.pingUnanswered, !snapshot.pingBypassed {
            issues.append(HealthIssue(id: "pingBlocked", kind: .pingBlocked, tone: .note, title: String(localized: "Ping blocked here", comment: "Health note title"),
                                      evidence: String(localized: "The ping target doesn’t reply; HTTPS works.", comment: "Health note evidence"), word: slow, symbol: "info.circle"))
        }
        return issues
    }

    /// The checks the all-good card counts, from the same reading as the tiles.
    public static func checks(for snapshot: DiagnosticSnapshot, ipv6Working: Bool? = nil) -> [HealthCheck] {
        var checks: [HealthCheck] = []
        if let radio = snapshot.activeRadioHealth, radio != .unknown { checks.append(HealthCheck(id: "signal", passed: radio == .good)) }
        if let router = snapshot.router?.average { checks.append(HealthCheck(id: "router", passed: router <= 20)) }
        checks.append(HealthCheck(id: "internet", passed: snapshot.reachability == .up && (snapshot.line?.average ?? 0) <= 120))
        checks.append(HealthCheck(id: "dns", passed: (snapshot.dnsMilliseconds ?? .infinity) <= 150))
        checks.append(HealthCheck(id: "stability", passed: (snapshot.line?.jitter ?? 0) <= 30 && !snapshot.heavyLoss))
        if let ipv6Working { checks.append(HealthCheck(id: "ipv6", passed: ipv6Working)) }
        return checks
    }

    /// When the newest run of samples on this network that pass `test` began, if it has lasted ten minutes or more.
    public static func since(_ samples: [DiagnosticSnapshot], network: String, now: Date = Date(), _ test: (DiagnosticSnapshot) -> Bool) -> Date? {
        var start: Date?
        for sample in samples.reversed() {
            guard sample.networkKey == network, test(sample) else { break }
            start = sample.date
        }
        guard let start, now.timeIntervalSince(start) >= 600 else { return nil }
        return start
    }

    /// The reading on its own, as the CLI and MCP see it: the same verdict and tone the app shows for the same reading,
    /// without the app's history-based findings (a macOS update, other software, the router's trend).
    public static func reading(_ snapshot: DiagnosticSnapshot, ipv6: IPv6Verdict? = nil, now: Date = Date()) -> HealthBrief {
        var found = HealthBrief.issues(for: snapshot, now: now)
        if ipv6 == .advertisedButBroken { found.append(ipv6Issue()) }
        return make(issues: found, checks: checks(for: snapshot, ipv6Working: ipv6.flatMap { verdict -> Bool? in verdict == .working ? true : verdict == .advertisedButBroken ? false : nil }),
                    checked: true, special: snapshot.setupNetwork != nil ? String(localized: "Device Wi-Fi", comment: "Popover title on a printer's or camera's own Wi-Fi, where no internet is expected") : nil, now: now)
    }

    /// IPv6 has an address and route here but doesn't connect, read twice.
    public static func ipv6Issue(since: Date? = nil) -> HealthIssue {
        HealthIssue(id: "ipv6", kind: .ipv6, tone: .actionable, title: String(localized: "IPv6 isn’t connecting", comment: "Health finding title"),
                    evidence: String(localized: "IPv6 failed twice to Cloudflare and Google; IPv4 connects.", comment: "Health evidence"),
                    word: String(localized: "IPv6 failing", comment: "Health verdict word"), since: since, action: .testIPv6,
                    help: String(localized: "This Mac has an IPv6 address and route here, but connections to Cloudflare and Google over IPv6 didn’t go through, twice in a row. A connection to Cloudflare over IPv4 did.",
                                 comment: "Health finding tooltip: what was measured when IPv6 doesn’t connect, with no advice"),
                    symbol: "network")
    }
}

// MARK: The tiles, from the same reading

/// One of Health's four tiles: a value, a muted line under it and an optional note, each with its tone. The tiles and the
/// issues read the same snapshot, so they can't disagree: blocked ping is a grey note beside the HTTPS time, never loss.
public struct HealthTile: Sendable, Equatable {
    public var value: String
    public var valueTone: HealthTone
    public var detail: String
    public var detailTone: HealthTone
    public var note: String?
    public var noteTone: HealthTone
    public var noteHelp: String
    public init(value: String, valueTone: HealthTone = .good, detail: String, detailTone: HealthTone = .note, note: String? = nil, noteTone: HealthTone = .note, noteHelp: String = "") {
        self.value = value; self.valueTone = valueTone; self.detail = detail; self.detailTone = detailTone; self.note = note; self.noteTone = noteTone; self.noteHelp = noteHelp
    }
}

public enum HealthReadings {
    static func ms(_ value: Double?) -> String { value.map { "\(Int($0.rounded())) ms" } ?? "—" }

    public static func router(_ snapshot: DiagnosticSnapshot?) -> HealthTile {
        let average = snapshot?.router?.average
        return HealthTile(value: ms(average), valueTone: (average ?? 0) > 20 ? .actionable : .good,
                          detail: snapshot?.gateway ?? String(localized: "No gateway found"))
    }

    public static func internet(_ snapshot: DiagnosticSnapshot?) -> HealthTile {
        guard let snapshot else { return HealthTile(value: "—", detail: String(localized: "Jitter \(ms(nil))")) }
        if snapshot.reachability == .down {
            return HealthTile(value: String(localized: "No reply", comment: "Health › Internet tile: nothing past the router answers"), valueTone: .outage,
                              detail: snapshot.router?.average != nil ? String(localized: "The router answers", comment: "Health › Internet tile") : String(localized: "No gateway found"),
                              note: String(localized: "HTTPS and ping both fail", comment: "Health › Internet tile"), noteTone: .outage)
        }
        if snapshot.pingBypassed {
            let core = snapshot.via.map { $0.components(separatedBy: " (").first ?? $0 } ?? String(localized: "the proxy", comment: "Stands in for a proxy app's name mid-sentence")
            let https = snapshot.https?.average
            return HealthTile(value: ms(https), valueTone: (https ?? 0) > DiagnosticSnapshot.slowProxy ? .actionable : .good,
                              detail: String(localized: "HTTPS round trip", comment: "Health › Internet: the figure is an HTTPS request's round trip, not a ping"),
                              note: https == nil ? nil : String(localized: "Ping doesn’t pass through \(core)", comment: "Health › Internet: a proxy such as mihomo carries the traffic and doesn't pass ping on"),
                              noteHelp: String(localized: "\(snapshot.via ?? core) carries this Mac’s traffic. Its tunnel answers or drops ping itself, so Kilobat times HTTPS through it instead.", comment: "Tooltip; the argument is a proxy such as mihomo (Kumo)"))
        }
        let measured = snapshot.measured
        if snapshot.pingUnanswered {
            // The ping targets are silent while the internet answers: the HTTPS time stands in, with a grey note.
            let blocked = String(localized: "Ping blocked; HTTPS works", comment: "Health › Internet: ping got no reply but the internet answered over HTTPS")
            let help = String(localized: "The ping targets didn’t reply, but HTTPS did. Some networks block ping; that isn’t packet loss.", comment: "Tooltip")
            if let https = snapshot.https?.average {
                return HealthTile(value: ms(https), detail: String(localized: "HTTPS round trip", comment: "Health › Internet: the figure is an HTTPS request's round trip, not a ping"),
                                  note: blocked, noteHelp: help)
            }
            if let average = measured.average {
                return HealthTile(value: ms(average), valueTone: average > 120 ? .actionable : .good, detail: String(localized: "Jitter \(ms(measured.jitter))"), note: blocked, noteHelp: help)
            }
            return HealthTile(value: String(localized: "Reachable", comment: "Health › Internet tile: the internet answers over HTTPS but there's no time to show"),
                              detail: String(localized: "Over HTTPS", comment: "Health › Internet tile"), note: blocked, noteHelp: help)
        }
        let loss = measured.lossPercent
        let lossText = loss.map { $0.formatted(.percent.scale(1).precision(.fractionLength(0))) } ?? "—"
        return HealthTile(value: ms(measured.average), valueTone: (measured.average ?? 0) > 120 ? .actionable : .good,
                          detail: String(localized: "Jitter \(ms(measured.jitter))"), detailTone: (measured.jitter ?? 0) > 30 ? .actionable : .note,
                          note: String(localized: "Packet loss \(lossText)", comment: "Health › Internet: the share of test pings that got no reply"), noteTone: (loss ?? 0) >= 5 ? .actionable : .note,
                          noteHelp: String(localized: "Share of test pings to the internet that got no reply. A few percent causes stutters; some networks block ping, which also shows as loss."))
    }
}
