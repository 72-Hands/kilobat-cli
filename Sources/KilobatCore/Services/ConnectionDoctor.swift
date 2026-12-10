import Foundation
import Darwin
import Network
import os

/// One layer of a connection check.
public struct DoctorStep: Codable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, warning, failed, skipped }
    public var id: String { layer }
    public let layer: String
    public let status: Status
    public let detail: String
    /// What the verdict reads from a step beyond its layer and status, kept apart from `detail`, which is translated. Not encoded.
    enum Cue: Sendable { case redirectLoop, privateResolver, privateSilent, namedProxy, publicResolves, vpn, stale, refused, proxyOnly, guessedProvider }
    var cues: Set<Cue> = []
    private enum CodingKeys: String, CodingKey { case layer, status, detail }

    /// A cue, or for a step made without cues, the English words that carry it.
    func says(_ cue: Cue, _ words: String, prefix: Bool = false) -> Bool {
        cues.contains(cue) || (prefix ? detail.hasPrefix(words) : detail.contains(words))
    }

    /// The layer's name as shown; `layer` stays English, since verdicts, the CLI and JSON key on it.
    public var title: String {
        switch layer {
        case "Network": String(localized: "Network", comment: "Connection check layer")
        case "Interface": String(localized: "Interface", comment: "Connection check layer")
        case "Proxy": String(localized: "Proxy", comment: "Connection check layer")
        case "App proxy": String(localized: "App proxy", comment: "Connection check layer")
        case "Proxy app": String(localized: "Proxy app", comment: "Connection check layer: the proxy app, such as Clash, and its nodes")
        case "App setting": String(localized: "App setting", comment: "Connection check layer")
        case "DNS": "DNS"
        case "Kilobat rules": String(localized: "Kilobat rules", comment: "Connection check layer")
        case "IPv4", "IPv6": layer
        case "Redirect IPv4": String(localized: "Redirect IPv4", comment: "Connection check layer")
        case "Redirect IPv6": String(localized: "Redirect IPv6", comment: "Connection check layer")
        case "Other networks": String(localized: "Other networks", comment: "Connection check layer")
        case "Secure connection": String(localized: "Secure connection", comment: "Connection check layer")
        case "Request": String(localized: "Request", comment: "Connection check layer")
        case "Server": String(localized: "Server", comment: "Connection check layer")
        case "Redirects": String(localized: "Redirects", comment: "Connection check layer")
        case "Direct path": String(localized: "Direct path", comment: "Connection check layer")
        case "Open connections": String(localized: "Open connections", comment: "Connection check layer")
        case "Transfer": String(localized: "Transfer", comment: "Connection check layer")
        case "Context": String(localized: "Context", comment: "Connection check layer")
        case "Provider": String(localized: "Provider", comment: "Connection check layer")
        case "Status page": String(localized: "Status page", comment: "Connection check layer: the service's public status page")
        case "Wi-Fi sign-in": String(localized: "Wi-Fi sign-in", comment: "Connection check layer: a hotel or café Wi-Fi's sign-in page")
        case "Network block": String(localized: "Network block", comment: "Connection check layer: whether the network the Mac is on blocks the site")
        case "Region": String(localized: "Region", comment: "Connection check layer: whether the service refuses by where the connection appears to be")
        case "Sources": String(localized: "Sources", comment: "Connection check layer: what public reports expect in this country. Not a live measurement.")
        case "Local Network": String(localized: "Local Network", comment: "Connection check layer: macOS's Local Network permission for an app")
        case "Network software": String(localized: "Network software", comment: "Connection check layer: other products' filters, proxies and security software on this Mac")
        default: layer
        }
    }
}

/// One request of a redirect chain, as shown: no query values or password in `url`.
public struct DoctorHop: Codable, Sendable, Equatable {
    public let url: String
    public let host: String
    public let method: String
    public let status: Int?
    public let error: String?
}

/// The app whose request failed, as installed: its name and bundle version.
public struct DoctorClient: Codable, Sendable, Equatable {
    /// A bundle ID, or process:<name>.
    public let id: String
    public let name: String
    public let version: String?
}

/// The path this check's request took: the app's own proxy, the proxy in its environment, the system proxy, or direct.
/// `untested` names an app setting that changes the app's path but that Kilobat can't read or send a request through.
public struct DoctorPath: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case appProxy, environmentProxy, systemProxy, direct }
    public let kind: Kind
    /// host:port, never a password.
    public let proxy: String?
    public var untested: String? = nil
}

/// Why something can't connect: each layer from the Mac's own link to the server's answer, and the first that broke.
/// `target` and every detail leave out query values and passwords; the request itself keeps them.
/// `date` is when this check ran; `failedAt` is when the app failed, when the person says so.
public struct DoctorReport: Codable, Sendable {
    public let target: String
    public let host: String
    public let app: String?
    public var verdict: String
    public var next: String
    public var steps: [DoctorStep]
    public var hops: [DoctorHop] = []
    public let date: Date
    public var client: DoctorClient? = nil
    /// The method this check sent: HEAD, or a one-byte GET when the server refuses HEAD. Nil when no request was sent.
    public var method: String? = nil
    public var path: DoctorPath? = nil
    public var failedAt: Date? = nil
    /// What the status pages of the host's or app's services said, when they map to one Kilobat knows.
    public var services: [ServiceStatus]? = nil
    /// A block on this network, or the service refusing this region, when the measurements show one.
    public var block: NetworkBlock? = nil
    /// What public reports expect for this country and target. Never a live verdict, and never a replacement for `block`.
    public var expected: ExpectedRestrictions.Note? = nil
    /// Other software in this Mac's network path, Kilobat's own filter included, read when the check ran.
    public var software: PathSoftware? = nil
    public var ok: Bool { !steps.contains { $0.status == .failed } }
}

/// Walks the layers in order: local network and interface, proxies, DNS, Kilobat's own rules, TCP and TLS over IPv4
/// and IPv6 separately, then the exact request through the app's path and every redirect hop, and what the app has open now.
/// Every probe runs in this process, so a strict profile can't block it.
/// It checks from this Mac only; a container, VM, remote machine or a provider's servers have their own path, and `context` says so.
public enum ConnectionDoctor {
    public struct Policy: @unchecked Sendable {
        public let preferences: SavedPreferences
        public let filterActive: Bool
        public let budgetReached: Bool
        /// The current network's effective cost, which decides whether updaters are paused.
        public let metered: Bool
        /// The VPN kill switch as the app last gave it to the filter.
        public let killSwitch: KillSwitchPolicy
        /// Protection's switches and lists, as the filter has them.
        public let protection: ProtectionSettings
        public let index: ProtectionIndex?
        /// The current network's key, so a block check can name the kind of network (home, public Wi-Fi) from what Kilobat learned.
        public var networkKey: String?
        public init(preferences: SavedPreferences, filterActive: Bool, budgetReached: Bool, metered: Bool = false, killSwitch: KillSwitchPolicy = KillSwitchPolicy(),
                    protection: ProtectionSettings = ProtectionSettings(), index: ProtectionIndex? = nil, networkKey: String? = nil) {
            self.preferences = preferences; self.filterActive = filterActive; self.budgetReached = budgetReached; self.metered = metered; self.killSwitch = killSwitch
            self.protection = protection; self.index = index; self.networkKey = networkKey
        }
    }

    /// Where the failing code runs, when it isn't on this Mac. `provider` is a hosted service whose own servers make the request.
    public enum Context: String, CaseIterable, Sendable { case container, vm, remote, provider }

    /// A hosted service whose requests come from its own servers, not the Mac it's set up on.
    /// `claim` keeps to what `docs` said when read (`checked`); `route` is another option those docs list, when they list one.
    struct Provider: Sendable, Equatable {
        let name: String
        let apps: Set<String>
        let feature: String
        let claim: String
        let route: String?
        let docs: String
        let checked: String
        var servers: String { String(localized: "\(name)’s servers") }
    }

    static let providers = [
        Provider(name: "Warp", apps: ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview"], feature: String(localized: "custom inference endpoint"),
                 claim: String(localized: "requests to a custom inference endpoint go through Warp’s servers, so the endpoint needs a public URL"),
                 route: String(localized: "your own OpenAI, Anthropic or Google key, which Warp’s docs list as another option"),
                 docs: "https://docs.warp.dev/agents/inference/custom-inference-endpoint/", checked: "Oct 2026"),
    ]

    static func provider(for app: String?) -> Provider? { app.flatMap { app in providers.first { $0.apps.contains(app) } } }

    /// An app's own setting that changes the path its requests take, which Kilobat can't read or send a request through.
    /// `reports` keeps to what the cited thread said, dated: user reports, not a confirmed cause or fix.
    struct AppSetting: Sendable, Equatable {
        let name: String
        let apps: Set<String>
        let domains: [String]
        let setting: String
        let reports: String
        let source: String
        let dated: String
        func covers(_ host: String) -> Bool { domains.contains { host == $0 || host.hasSuffix("." + $0) } }
    }

    static let appSettings = [
        AppSetting(name: "LM Studio", apps: ["ai.elementlabs.lmstudio", "process:LM Studio"], domains: ["huggingface.co", "hf.co"],
                   setting: String(localized: "Hugging Face proxy setting"),
                   reports: String(localized: "users reported large model downloads timing out until they turned that proxy off, some after restarting the app; one said the switch shows only with Developer mode on"),
                   source: "lmstudio-bug-tracker#1031", dated: "Mar–Aug 2026"),
    ]

    /// The known setting of this app that covers any of these hosts (the target or a redirect, such as a CDN).
    static func appSetting(for app: String?, hosts: [String]) -> AppSetting? {
        guard let app, let setting = appSettings.first(where: { $0.apps.contains(app) }) else { return nil }
        return hosts.contains { setting.covers($0.lowercased()) } ? setting : nil
    }

    /// Where to look, citing the reports and their date; Kilobat never changes another app's settings.
    static func settingAdvice(_ setting: AppSetting) -> String {
        String(localized: "Check \(setting.name)’s \(setting.setting). In \(setting.source) (\(setting.dated)), \(setting.reports). Those are user reports, not a confirmed fix, and Kilobat doesn’t change \(setting.name)’s settings.")
    }

    static func appSettingStep(_ setting: AppSetting, path: DoctorPath?) -> DoctorStep {
        let went = switch path?.kind {
        case .appProxy?, .environmentProxy?: String(localized: "\(setting.name) has its own \(setting.setting), which Kilobat can’t read or send a request through, so this check went through the proxy below.")
        case .systemProxy?: String(localized: "\(setting.name) has its own \(setting.setting), which Kilobat can’t read or send a request through, so this check went through the system proxy.")
        default: String(localized: "\(setting.name) has its own \(setting.setting), which Kilobat can’t read or send a request through, so this check went directly.")
        }
        return DoctorStep(layer: "App setting", status: .skipped, detail: went + " "
                          + String(localized: "In \(setting.source) (\(setting.dated)), \(setting.reports). Those are user reports, not a confirmed cause."))
    }

    /// The path in words, as verdicts and steps name it.
    public static func via(_ path: DoctorPath, app: String?) -> String {
        let proxy = path.proxy ?? "?"
        return switch (path.kind, app) {
        case (.appProxy, let app?): String(localized: "\(app)’s own proxy (\(proxy))")
        case (.appProxy, nil): String(localized: "the app’s own proxy (\(proxy))")
        case (.environmentProxy, let app?): String(localized: "\(app)’s proxy (\(proxy))")
        case (.environmentProxy, nil): String(localized: "the app’s proxy (\(proxy))")
        case (.systemProxy, _): String(localized: "the system proxy (\(proxy))")
        case (.direct, _): String(localized: "a direct connection")
        }
    }

    private struct LockedISO: @unchecked Sendable { let formatter: ISO8601DateFormatter }
    private static let isoPlain = OSAllocatedUnfairLock(initialState: LockedISO(formatter: ISO8601DateFormatter()))
    private static let isoFractional: OSAllocatedUnfairLock<LockedISO> = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return OSAllocatedUnfairLock(initialState: LockedISO(formatter: f))
    }()

    /// A time the person gives for the failure: ISO 8601, or HH:MM today (yesterday when that's still ahead). Nil for a future time.
    public static func failureTime(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        var date = isoPlain.withLock { $0.formatter.date(from: text) }
        if date == nil { date = isoFractional.withLock { $0.formatter.date(from: text) } }
        if date == nil {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]),
                  let today = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now) else { return nil }
            date = today > now ? calendar.date(byAdding: .day, value: -1, to: today) : today
        }
        return date.flatMap { $0 > now.addingTimeInterval(60) ? nil : $0 }
    }

    /// TCP, then TLS for https, over one IP version.
    struct FamilyProbe: Sendable, Equatable {
        var tcp: ConnectionProbe.Attempt
        var tls: ConnectionProbe.Attempt?
        var ok: Bool { tcp.outcome == .connected && (tls == nil || tls?.outcome == .connected) }
    }

    /// `proxy` is a proxy address the app uses by its own setting, which Kilobat can't read; the request goes through it.
    /// `failedAt` is when the app failed, as the person says; it's recorded, and a passing check made later says it can't see that moment.
    /// `appError` is the error the app got, as the person or agent pastes it: a service's own regional refusal is recognised from it.
    public static func run(_ target: String, app: String? = nil, proxy: String? = nil, context: Context? = nil, policy: Policy? = nil, failedAt: Date? = nil,
                           appError: String? = nil) async -> DoctorReport {
        let report = await checks(target, app: app, proxy: proxy, context: context, policy: policy, failedAt: failedAt, appError: appError)
        guard !report.steps.isEmpty else { return report }
        // Run independent post-checks (proxy app, captive portal, service status pages, path software) concurrently.
        let services = ServiceTriggers.services(for: report)
        async let proxyReport = withProxyApp(report)
        async let portalCheck: PortalCheck? = report.ok ? nil : await CaptivePortal.check(timeout: 4)
        async let serviceStatuses: [ServiceStatus] = services.isEmpty ? [] : await ServiceStatusChecker.shared.check(services)
        async let softwareTask = PathSoftware.current()

        var merged = await proxyReport
        if let foundPortal = await portalCheck {
            merged = await withPortal(merged, check: foundPortal)
        }
        let statuses = await serviceStatuses
        if !statuses.isEmpty {
            merged = withServiceStatus(merged, statuses: statuses)
        }
        let checked = await withBlockCheck(merged, target: target, policy: policy, appError: appError)
        return withSoftware(withExpected(checked), await softwareTask)
    }

    /// The layers a filter, proxy or security agent on this Mac can break: a failure there, or a whole Mac offline.
    static let softwareLayers: Set<String> = ["Network", "DNS", "IPv4", "IPv6", "Secure connection", "Request", "Redirect IPv4", "Redirect IPv6", "Redirects"]

    /// Other software in the path, as one more layer when the check failed where it could be the cause: its suspects
    /// and the test the person runs, added to what to do next. Never a verdict: Kilobat can't see inside another product.
    static func withSoftware(_ report: DoctorReport, _ software: PathSoftware, now: Date = Date()) -> DoctorReport {
        var report = report
        report.software = software
        // A block, a sign-in page or macOS's Local Network permission already explain it.
        guard report.block == nil, report.steps.first(where: { $0.layer == "Wi-Fi sign-in" }) == nil,
              !report.steps.contains(where: { $0.layer == "Local Network" && $0.status != .skipped }),
              let failed = report.steps.first(where: { $0.status == .failed }), softwareLayers.contains(failed.layer),
              // A refusal is the server's own answer: the connection got there.
              !failed.says(.refused, "refused the connection"),
              let advice = software.failureAdvice(now: now) else { return report }
        report.steps.append(DoctorStep(layer: "Network software", status: .warning, detail: advice.detail))
        report.next += " " + advice.test
        return report
    }

    /// Why a block check doesn't apply, or nil when it does. A sign-in page, Kilobat's own rules, a request made elsewhere,
    /// this Mac's own proxy or tunnel, split DNS and an outage the status page reports each explain a failure better.
    enum BlockCheck: Equatable { case network, region }
    static func blockChecks(_ report: DoctorReport, appError: String? = nil) -> Set<BlockCheck> {
        func step(_ layer: String) -> DoctorStep? { report.steps.first { $0.layer == layer } }
        guard step("Wi-Fi sign-in") == nil, step("Kilobat rules")?.status != .failed, step("Context") == nil, step("Provider") == nil else { return [] }
        if let worst = report.services?.map(\.state).max(), worst >= .partialOutage { return [] }
        var checks: Set<BlockCheck> = []
        let answered = report.hops.last?.status
        if appError.flatMap(RegionRefusal.match) != nil || [400, 403, 451].contains(answered ?? 0)
            || report.hops.contains(where: { hop in RegionRefusal.match(hop.url) != nil }) { checks.insert(.region) }
        if let failed = report.steps.first(where: { $0.status == .failed }), ["DNS", "IPv4", "IPv6", "Secure connection", "Request"].contains(failed.layer),
           !(failed.layer == "DNS" && failed.says(.privateResolver, "private resolver")) { checks.insert(.network) }
        return checks
    }

    /// The block check, as one more layer that leads the verdict when it finds something. Its DNS-over-HTTPS question goes
    /// only to the person's trusted resolver, and only here, while a failure is diagnosed.
    static func withBlockCheck(_ report: DoctorReport, target: String, policy: Policy?, appError: String?) async -> DoctorReport {
        let checks = blockChecks(report, appError: appError)
        guard !checks.isEmpty, let url = requestURL(target.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host?.lowercased() else { return report }
        let service = ServiceTriggers.services(for: report).first
        let status = service.flatMap { service in report.services?.first { $0.id == service.id } }
        async let place = NetworkBlockCheck.place(networkKey: policy?.networkKey)
        async let tunnel = NetworkBlockCheck.vpn()
        async let scutil = CommandRunner.run("/usr/sbin/scutil", ["--dns"], timeout: 3)
        let context = BlockContext(serviceID: service?.id, service: service?.name, status: status.flatMap { $0.state == .unknown ? nil : $0.state },
                                   statusSentence: status?.sentence(notYou: false), scopedResolver: ConnectionProbe.resolver(for: host, in: await scutil.output)?.domain != nil,
                                   vpn: await tunnel, place: await place)
        var found: NetworkBlock?
        if checks.contains(.region) {
            let who = BlockContext(serviceID: context.serviceID, service: service?.owner ?? service?.name, status: context.status, vpn: context.vpn, place: context.place)
            found = await NetworkBlockCheck.region(url, context: who, appError: appError)
            if found != nil { found?.service = service?.name }
        }
        if found == nil, checks.contains(.network) {
            let resolver = TrustedResolver.chosen(policy?.preferences ?? storedPreferences())
            found = await NetworkBlockCheck.run(host: host, https: url.scheme != "http", port: url.port ?? (url.scheme == "http" ? 80 : 443), context: context, resolver: resolver)
        }
        guard let found else { return report }
        return withBlock(report, found)
    }

    /// A guide note when the Mac's time zone country and this target match the snapshot. Verdict, next and block stay as measured.
    static func withExpected(_ report: DoctorReport, guide: ExpectedRestrictions.File? = try? ExpectedRestrictions.load(), country: String? = NetworkBlockCheck.timeZoneCountry()) -> DoctorReport {
        guard let guide, let country else { return report }
        let services = ServiceTriggers.services(for: report)
        let hosts = [report.host] + services.flatMap { $0.hosts + $0.endpoints }
        guard let note = ExpectedRestrictions.note(in: guide, country: country, countryBasis: "time_zone", target: report.host, serviceIDs: services.map(\.id), hosts: hosts) else { return report }
        var copy = report
        copy.expected = note
        copy.steps.append(DoctorStep(layer: "Sources", status: .skipped, detail: note.sentence))
        return copy
    }

    /// The finding as a layer, the verdict and what to do next.
    static func withBlock(_ report: DoctorReport, _ block: NetworkBlock) -> DoctorReport {
        var report = report
        report.block = block
        report.steps.append(DoctorStep(layer: block.state == .blocked ? "Network block" : "Region", status: .failed, detail: block.evidence.joined(separator: " ")))
        report.verdict = block.summary
        report.next = block.next
        return report
    }

    /// The saved preferences, read without the app (the CLI, an intent). Nil when there are none.
    static func storedPreferences() -> SavedPreferences? {
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kilobat/preferences.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SavedPreferences.self, from: $0) }.map { var preferences = $0; preferences.settleProfiles(); return preferences }
    }

    /// A failed check behind the Wi-Fi's sign-in page: that page is the cause, not DNS, the secure connection or the server.
    static func withPortal(_ report: DoctorReport, check: PortalCheck? = nil) async -> DoctorReport {
        guard !report.ok else { return report }
        let found: PortalCheck
        if let check { found = check } else { found = await CaptivePortal.check(timeout: 4) }
        guard found.state == .portal else { return report }
        let page = found.host.map { String(localized: "The sign-in page at \($0) answers for every website until you sign in.", comment: "Connection check: a hotel or café Wi-Fi's sign-in page; the argument is its host") }
            ?? String(localized: "A sign-in page answers for every website until you sign in.", comment: "Connection check: a hotel or café Wi-Fi's sign-in page")
        return DoctorReport(target: report.target, host: report.host, app: report.app, verdict: String(localized: "The Wi-Fi’s sign-in page is in the way."),
                            next: String(localized: "Sign in on the network’s page (kilobat portal open), then try again."),
                            steps: [DoctorStep(layer: "Wi-Fi sign-in", status: .failed, detail: page)] + report.steps,
                            hops: report.hops, date: report.date, client: report.client, method: report.method, path: report.path, failedAt: report.failedAt)
    }

    /// When the host or the app belongs to a service with a public status page, what that page says, as one more layer.
    /// An outage there leads the verdict unless what failed is this Mac's own; a green page is said as such, never guessed past.
    static func withServiceStatus(_ report: DoctorReport, checker: ServiceStatusChecker = .shared) async -> DoctorReport {
        let services = ServiceTriggers.services(for: report)
        guard !services.isEmpty else { return report }
        return withServiceStatus(report, statuses: await checker.check(services))
    }

    static func withServiceStatus(_ report: DoctorReport, statuses: [ServiceStatus]) -> DoctorReport {
        guard !statuses.isEmpty else { return report }
        var report = report
        report.services = statuses
        let beyond = ServiceTriggers.pointsBeyondThisMac(report)
        for status in statuses {
            let state: DoctorStep.Status = status.state == .unknown ? .skipped : status.problem ? .warning : .ok
            report.steps.append(DoctorStep(layer: "Status page", status: state, detail: status.sentence(notYou: false)))
        }
        guard let worst = statuses.filter(\.problem).max(by: { $0.state < $1.state }) else { return report }
        // Maintenance on a request that works is a note, not the answer.
        if beyond, worst.state != .maintenance || !report.ok {
            let follow = String(localized: "It’s on \(worst.service)’s side, so there’s nothing to fix on this Mac. Follow the status page for updates: \(worst.page.absoluteString)", comment: "Connection check; the arguments are a service such as Slack and its status page")
            report.next = follow + " " + String(localized: "This Mac’s own check: \(report.verdict)", comment: "Connection check; the argument is the check's verdict, such as “The server is having problems.”")
            report.verdict = worst.sentence(notYou: true)
        } else {
            report.next += " " + String(localized: "Separately: \(worst.sentence(notYou: false))", comment: "Connection check: a status page's word after this Mac's own problem; the argument is like “Slack reports problems on its side — Messaging delays”")
        }
        return report
    }

    /// When a proxy app with a readable API runs, its mode and how its current nodes answer, as one more layer.
    /// A failed request with a node that doesn't answer points at the node, not the site.
    static func withProxyApp(_ report: DoctorReport) async -> DoctorReport {
        let environment = await ProxyEnvironment.current()
        guard let client = environment.running.first(where: { $0.controller != nil }), let api = ClashAPI(client),
              let groups = try? await api.groups() else { return report }
        async let configsTask = try? api.configs()
        let activeGroups = Array(groups.prefix(3).compactMap { group -> (Int, String, String)? in
            guard let node = group.now, node != "DIRECT" else { return nil }
            return (0, group.name, node)
        })
        let nodes: [(group: String, node: String, delay: Int?)] = await withTaskGroup(of: (Int, String, String, Int?).self) { group in
            for (index, item) in activeGroups.enumerated() {
                group.addTask { (index, item.1, item.2, await api.delay(item.2)) }
            }
            var measured: [(Int, String, String, Int?)] = []
            for await result in group { measured.append(result) }
            return measured.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2, $0.3) }
        }
        let configs = await configsTask
        let mode = configs?.mode ?? client.mode, tun = configs?.tun ?? client.tun
        let dead = nodes.filter { $0.delay == nil }
        var detail = switch mode {
        case "rule": String(localized: "\(client.name) in rule mode", comment: "A proxy app, such as Clash Verge, in the mode where each connection follows its rules")
        case "global": String(localized: "\(client.name) in global mode", comment: "A proxy app, such as Clash Verge, in the mode where everything goes through one proxy")
        case "direct": String(localized: "\(client.name) in direct mode", comment: "A proxy app, such as Clash Verge, in the mode where nothing goes through a proxy")
        case let mode?: String(localized: "\(client.name) in \(mode) mode", comment: "A proxy app, such as Clash Verge, and its mode keyword")
        case nil: client.name
        }
        if tun == true { detail = String(localized: "\(detail), TUN on", comment: "A proxy app and its mode; its TUN mode, which captures all traffic, is on") }
        if nodes.isEmpty { detail = String(localized: "\(detail); no proxy node is selected, so traffic goes direct.", comment: "A proxy app and its mode come first") }
        else {
            let answers = nodes.map { node in node.delay.map { String(localized: "\(node.group) uses \(node.node): \($0) ms", comment: "A proxy group, the node it uses and how fast the node answered") }
                ?? String(localized: "\(node.group) uses \(node.node): no answer", comment: "A proxy group and the node it uses, which didn’t answer") }
            detail = String(localized: "\(detail). \(answers.joined(separator: "; ")).", comment: "A proxy app and its mode, then each proxy group’s node and how fast it answered")
        }
        var report = report
        report.steps.append(DoctorStep(layer: "Proxy app", status: dead.isEmpty ? .ok : .warning, detail: detail))
        if !report.ok, let node = dead.first {
            report.next = String(localized: "\(node.node) in \(client.name) doesn’t answer, so requests sent through it fail. Pick another node in its \(node.group) group, or update the subscription. \(report.next)", comment: "A proxy node, such as HK-01, the proxy app and the node’s group; the check’s usual next step follows")
        }
        return report
    }

    static func checks(_ target: String, app: String? = nil, proxy: String? = nil, context: Context? = nil, policy: Policy? = nil, failedAt: Date? = nil,
                       appError: String? = nil) async -> DoctorReport {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = requestURL(trimmed), let host = url.host, ExpertTools.validHost(host) else {
            return DoctorReport(target: requestURL(trimmed).map(ConnectionProbe.redacted) ?? trimmed, host: trimmed, app: app, verdict: String(localized: "That doesn’t look like a website or host."), next: String(localized: "Enter a domain such as example.com or a full https:// address."), steps: [], date: Date())
        }
        let shown = ConnectionProbe.redacted(url)
        if let proxy, ConnectionProbe.endpoint(proxy) == nil {
            return DoctorReport(target: shown, host: host, app: app, verdict: String(localized: "That proxy doesn’t look like an address."), next: String(localized: "Enter it as the app shows it, such as http://127.0.0.1:7890 or socks5://127.0.0.1:1080."), steps: [], date: Date())
        }
        let port = url.port ?? (url.scheme == "http" ? 80 : 443), https = url.scheme == "https"
        let provider = provider(for: app), client = app.map(ConnectionProbe.client)
        var note = contextStep(context, host: host, url: shown, provider: provider)

        // The Mac's own link.
        let path = await ConnectionProbe.currentPath()
        let physical = path.availableInterfaces.filter { [.wifi, .wiredEthernet, .cellular].contains($0.type) }
            .reduce(into: [NWInterface]()) { list, interface in if !list.contains(where: { $0.name == interface.name }) { list.append(interface) } }
        guard path.status == .satisfied, let primary = path.availableInterfaces.first else {
            return report(shown, host, app, [DoctorStep(layer: "Network", status: .failed, detail: String(localized: "This Mac has no route to the internet."))] + [note].compactMap { $0 },
                          client: client, failedAt: failedAt)
        }
        let routerPing = Self.routerPing(path.gateways, interface: primary.name)
        let gateway = routerPing?.address
        async let router = answers(routerPing)
        async let system = ConnectionProbe.systemProxy(for: url)
        async let resolvers = CommandRunner.run("/usr/sbin/scutil", ["--dns"], timeout: 3)
        async let environment = appEnvironment(app)
        async let named = answers(proxy: proxy)
        async let running = openConnections(app)

        let started = Date()
        let addresses = await resolve(host)
        let dnsMs = Int(Date().timeIntervalSince(started) * 1000)
        let resolver = ConnectionProbe.resolver(for: host.lowercased(), in: await resolvers.output)
        note = contextStep(context, host: host, url: shown, provider: provider, addresses: addresses, resolver: resolver)

        let network: DoctorStep = switch (await router, gateway) {
        case (true?, let gateway?): DoctorStep(layer: "Network", status: .ok, detail: String(localized: "Online; the router at \(gateway) answers."))
        case (false?, let gateway?): DoctorStep(layer: "Network", status: .warning, detail: String(localized: "Online, but the router at \(gateway) didn’t answer a ping. Some routers ignore pings."))
        default: DoctorStep(layer: "Network", status: .ok, detail: String(localized: "Online."))
        }
        let systemProxy = await system
        var environmentProxy: Bool?
        let appEnvironment = await environment
        if case .found(_, let values)? = appEnvironment, let proxy = ConnectionProbe.environmentProxy(values, for: url), !proxy.bypassed,
           let endpoint = ConnectionProbe.endpoint(proxy.value) {
            environmentProxy = await ConnectionProbe.open(host: endpoint.host, port: endpoint.port, timeout: 3).outcome == .connected
        }
        let owner: String? = if let client { client.name } else if case .found(let name, _)? = appEnvironment { name } else { nil }
        let namedAnswers = await named
        let proxySteps = [proxyStep(systemProxy), proxy.map { namedProxyStep($0, app: owner, system: systemProxy.proxy, answers: namedAnswers) }
                          ?? appProxyStep(appEnvironment, app: app, url: url, system: systemProxy.proxy, answers: environmentProxy)].compactMap { $0 }
        // The path the app's own requests take: a proxy the person names, else the one in its environment, else the system's.
        // A proxy that needs a password only gets checked for an answer; Kilobat doesn't send passwords.
        let environmentRoute: String? = if proxy == nil, case .found(_, let values)? = appEnvironment, environmentProxy == true,
            let found = ConnectionProbe.environmentProxy(values, for: url), values[found.variable] == found.value { found.value } else { nil }
        let taken: DoctorPath = if let proxy, namedAnswers == true, ConnectionProbe.redacted(proxy) == proxy { DoctorPath(kind: .appProxy, proxy: at(proxy)) }
            else if let environmentRoute { DoctorPath(kind: .environmentProxy, proxy: at(environmentRoute)) }
            else if let system = systemProxy.proxy { DoctorPath(kind: .systemProxy, proxy: system) } else { DoctorPath(kind: .direct, proxy: nil) }
        let route: (via: String, proxy: String?)? = switch taken.kind {
        case .appProxy: (via(taken, app: owner), proxy)
        case .environmentProxy: (via(taken, app: owner), environmentRoute)
        case .systemProxy: (via(taken, app: owner), nil)
        case .direct: nil
        }
        let fallback = ConnectionProbe.Link(primary, expensive: path.isExpensive)
        let underlying = physical.first.map { ConnectionProbe.Link($0, expensive: path.isExpensive) }

        // DNS, and when it fails, whether a private resolver or the Mac's own DNS is at fault.
        guard !addresses.isEmpty else {
            let literal = AddressRange.parse(host) != nil
            async let open = literal ? nil : ConnectionProbe.directLookup(host)
            async let split = literal ? nil : privateLookup(host, resolver)
            let failure = dnsFailure(host, resolver: resolver, private: await split, public: await open)
            return report(shown, host, app, [network, interfaceStep(fallback, underlying: underlying)] + proxySteps + [failure, note].compactMap { $0 },
                          client: client, path: taken, failedAt: failedAt)
        }

        // TCP and TLS over IPv4 and IPv6 separately, and over each interface when there's more than one.
        let v4 = addresses.filter { !$0.contains(":") }, v6 = addresses.filter { $0.contains(":") }
        async let four = path.supportsIPv4 && !v4.isEmpty ? probe(host, port: port, version: .v4, tls: https) : nil
        async let six = path.supportsIPv6 && !v6.isEmpty ? probe(host, port: port, version: .v6, tls: https) : nil
        async let compared = physical.count > 1 ? compare(host, port: port, over: physical) : []
        // Through a VPN, the same connection pinned to the network port shows whether the tunnel or the network fails.
        async let bypass = pinned(host, port: port, to: fallback.vpn ? physical.first : nil)
        let (ipv4, ipv6) = await (four, six)
        let families = [ipv4, ipv6].compactMap { $0 }
        let reached = families.contains { $0.tcp.outcome == .connected }, direct = families.contains(where: \.ok)
        let used = families.lazy.compactMap(\.tcp.link).first ?? fallback

        let encrypted: String? = switch families.compactMap(\.tcp.dnsProtocol).first {
        case .https?: "DNS over HTTPS"
        case .tls?: "DNS over TLS"
        default: nil
        }
        let found = addresses.prefix(3).joined(separator: ", ")
        let lookup = switch (resolver?.description, encrypted) {
        case let (resolver?, encrypted?): String(localized: "\(host) → \(found) in \(dnsMs) ms from \(resolver) over \(encrypted)")
        case let (resolver?, nil): String(localized: "\(host) → \(found) in \(dnsMs) ms from \(resolver)")
        case let (nil, encrypted?): String(localized: "\(host) → \(found) in \(dnsMs) ms over \(encrypted)")
        case (nil, nil): String(localized: "\(host) → \(found) in \(dnsMs) ms")
        }
        let dns = DoctorStep(layer: "DNS", status: dnsMs > 300 ? .warning : .ok,
                             detail: dnsMs > 300 ? String(localized: "\(lookup), which is slow.") : String(localized: "\(lookup).", comment: "A DNS lookup's result, ending the sentence"))
        var steps = [network, interfaceStep(used, source: families.lazy.compactMap(\.tcp.source).first, underlying: underlying)] + proxySteps + [dns]
        if let policy { steps.append(rules(host: host, port: String(port), app: app, policy: policy)) }
        steps.append(familyStep("IPv4", ipv4, host: host, port: port, available: path.supportsIPv4))
        steps.append(familyStep("IPv6", ipv6, host: host, port: port, available: path.supportsIPv6))
        if let others = comparisonStep(await compared, reached: reached) { steps.append(others) }

        // TLS and HTTP, through the system's own path, proxy included.
        let secure = families.lazy.compactMap { probe -> String? in
            guard probe.tcp.outcome == .connected, let tls = probe.tls else { return nil }
            return switch tls.outcome {
            case .connected: nil
            case .tlsFailed(let message), .failed(let message): message
            default: String(localized: "it didn’t finish within 5 seconds")
            }
        }.first
        // The exact request through the app's path, redirects followed one hop at a time.
        let web = ["http", "https"].contains(url.scheme ?? "")
        var hops: [ConnectionProbe.Hop] = []
        if !direct, route == nil, let secure {
            steps.append(DoctorStep(layer: "Secure connection", status: .failed, detail: String(localized: "The secure connection failed: \(secure). A proxy, VPN or network filter may be intercepting it.")))
        } else if web, direct || route != nil {
            hops = await ConnectionProbe.fetch(url, through: route?.proxy)
            steps += requestSteps(hops)
        }
        func answered(_ hop: ConnectionProbe.Hop?) -> Bool { if case .status? = hop?.answer { true } else { false } }

        // The host a redirect ends at gets its own IPv4 and IPv6 check: a download can start at one server and fail at its CDN.
        var final: (host: String, port: Int, addresses: [String])?
        if hops.count > 1, let last = hops.last, let name = last.url.host, name.lowercased() != host.lowercased() {
            let found = await resolve(name), finalPort = last.url.port ?? (last.url.scheme == "http" ? 80 : 443), secure = last.url.scheme == "https"
            final = (name, finalPort, found)
            async let f4 = path.supportsIPv4 && found.contains { !$0.contains(":") } ? probe(name, port: finalPort, version: .v4, tls: secure) : nil
            async let f6 = path.supportsIPv6 && found.contains { $0.contains(":") } ? probe(name, port: finalPort, version: .v6, tls: secure) : nil
            let (r4, r6) = await (f4, f6)
            if !found.isEmpty && path.supportsIPv4 { steps.append(familyStep("Redirect IPv4", r4, host: name, port: finalPort, available: true, named: true)) }
            if !found.isEmpty && path.supportsIPv6 { steps.append(familyStep("Redirect IPv6", r6, host: name, port: finalPort, available: true, named: true)) }
        }
        // Through a proxy that answers, a failing direct connection isn't the app's path.
        if route != nil {
            if answered(hops.first) { steps = viaProxy(steps, layers: ["IPv4", "IPv6"]) }
            if hops.count > 1, answered(hops.last) { steps = viaProxy(steps, layers: ["Redirect IPv4", "Redirect IPv6"]) }
        }

        // The direct path against the VPN or proxy path, which can keep using a network the Mac has left.
        var paths: [(via: String, direct: Bool?, through: Bool?, vpn: Bool)] = []
        if let route { paths.append((route.via, direct, hops.isEmpty ? nil : answered(hops.first), false)) }
        if used.vpn, let bypass = await bypass { paths.append((String(localized: "the VPN (\(used.name))"), bypass.outcome == ConnectionProbe.Attempt.Outcome.connected, reached, true)) }
        let leftovers = ConnectionProbe.leftovers(ConnectionProbe.interfaceAddresses(), active: Set(path.availableInterfaces.map(\.name)))
        let routes = paths.compactMap { pathStep(via: $0.via, over: underlying, direct: $0.direct, through: $0.through, leftovers: leftovers, vpn: $0.vpn) }
        if let step = routes.first(where: { $0.status == .failed }) ?? routes.first { steps.append(step) }

        // An app setting that changes its path, which this check can't take.
        if let setting = appSetting(for: app, hosts: [host] + hops.compactMap(\.url.host)) {
            steps.insert(appSettingStep(setting, path: taken), at: min(steps.count, 2 + proxySteps.count))
        }

        // What the app has open to this host, or to the proxy it goes through, against the fresh connection this check makes;
        // a second look a few seconds after the first says whether bytes still arrive.
        if let running = await running {
            let wait = 3 - Date().timeIntervalSince(running.at)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            let later = await OpenConnections.sample(pids: Set(running.pids)), seconds = Int(Date().timeIntervalSince(running.at).rounded())
            let relay: (host: String, port: Int, addresses: [String])? = if let proxy = route?.proxy, let endpoint = ConnectionProbe.endpoint(proxy) {
                (endpoint.host, endpoint.port, await resolve(endpoint.host))
            } else { nil }
            let targets: [(host: String, port: Int, addresses: [String])] = [final, (host, port, addresses), relay].compactMap { $0 }
            let matched = targets.lazy.map { target in (target, later.filter { target.addresses.contains($0.address.lowercased()) }) }.first { !$0.1.isEmpty }
            if case let (target, open)? = matched {
                let fresh = await ConnectionProbe.open(host: target.host, port: target.port).address
                steps.append(existingStep(running.name, host: target.host, open: open, fresh: fresh))
                let earlier = running.open.filter { target.addresses.contains($0.address.lowercased()) }
                if let transfer = transferStep(running.name, host: target.host, earlier: earlier, now: open, seconds: seconds) { steps.append(transfer) }
            } else {
                steps.append(existingStep(running.name, host: final?.host ?? host, open: [], fresh: nil))
            }
        }

        // Local Network access, for a device on this network: this check's own attempt against what the app got.
        var localWords: (step: DoctorStep, verdict: String?, next: String)?
        if let local = addresses.first(where: LocalNetworkCheck.isLocal) ?? (LocalNetworkCheck.isLocal(host) ? host : nil) {
            let own = families.map(\.tcp), appOpen = steps.contains { $0.layer == "Open connections" && $0.status != .skipped }
            if let finding = LocalNetworkCheck.judge(local: local, isGateway: local == gateway, selfDenied: own.contains(where: \.localNetworkDenied),
                                                     selfInstant: own.contains(where: \.unreachableAtOnce), selfConnected: reached,
                                                     app: app, appError: appError, appOpen: appOpen) {
                let words = LocalNetworkCheck.words(finding, app: client.flatMap { $0.name == $0.id ? nil : $0.name }, host: host)
                steps.insert(words.step, at: steps.firstIndex { $0.layer == "IPv4" || $0.layer == "IPv6" } ?? steps.count)
                localWords = words
            }
        }

        // Nothing shown keeps a query value or password, even in an error message that quotes the URL.
        let urls = [url] + hops.map(\.url)
        let shownSteps = (steps + [note].compactMap { $0 }).map { DoctorStep(layer: $0.layer, status: $0.status, detail: ConnectionProbe.scrubbed($0.detail, urls), cues: $0.cues) }
        let shownHops = hops.map { hop in
            let status: Int? = if case .status(let code) = hop.answer { code } else { nil }
            return DoctorHop(url: ConnectionProbe.redacted(hop.url), host: hop.url.host ?? "", method: hop.method, status: status,
                             error: status == nil ? ConnectionProbe.scrubbed(describe(hop.answer), urls) : nil)
        }
        let over = route.map { String(localized: "over \(used.label) through \($0.via)") } ?? String(localized: "over \(used.label)")
        var checked = report(shown, host, app, shownSteps, hops: shownHops, over: over, client: client, path: taken, failedAt: failedAt)
        if let localWords {
            if let verdict = localWords.verdict { checked.verdict = verdict; checked.next = localWords.next } else { checked.next += " " + localWords.next }
        }
        return checked
    }

    /// The URL to request, exactly as given, path and query included; a bare host becomes https://host.
    static func requestURL(_ target: String) -> URL? {
        guard let url = URL(string: target.contains("://") ? target : "https://" + target) else { return nil }
        // Every check compares the scheme with "http" and "https"; `Https://` is what a phone's keyboard writes.
        guard let scheme = url.scheme, scheme != scheme.lowercased() else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = scheme.lowercased()
        return components?.url ?? url
    }

    /// "host:port" of a proxy URL, without its password.
    static func at(_ proxy: String) -> String {
        ConnectionProbe.endpoint(proxy).map { "\($0.host):\($0.port)" } ?? ConnectionProbe.redacted(proxy)
    }

    static func answers(proxy: String?) async -> Bool? {
        guard let proxy, let endpoint = ConnectionProbe.endpoint(proxy) else { return nil }
        return await ConnectionProbe.open(host: endpoint.host, port: endpoint.port, timeout: 3).outcome == .connected
    }

    /// The app's open connections, and when they were sampled, for a second look later.
    static func openConnections(_ app: String?) async -> (name: String, pids: [Int32], open: [OpenDestination], at: Date)? {
        guard let app else { return nil }
        let running = ConnectionProbe.processes(of: app)
        guard !running.pids.isEmpty else { return nil }
        let open = await OpenConnections.sample(pids: Set(running.pids))
        return (running.name, running.pids, open, Date())
    }

    /// Direct IPv4 or IPv6 failures kept as warnings, when the app goes through a proxy that works.
    static func viaProxy(_ steps: [DoctorStep], layers: Set<String>) -> [DoctorStep] {
        steps.map { step in
            guard layers.contains(step.layer), step.status == .failed else { return step }
            return DoctorStep(layer: step.layer, status: .warning, detail: step.detail + " " + String(localized: "Requests through the proxy don’t take this path."), cues: step.cues)
        }
    }

    static func pinned(_ host: String, port: Int, to interface: NWInterface?) async -> ConnectionProbe.Attempt? {
        guard let interface else { return nil }
        return await ConnectionProbe.open(host: host, port: port, interface: interface)
    }

    /// Asks a split-DNS resolver directly, to tell a silent private resolver from a name it doesn't know.
    static func privateLookup(_ host: String, _ resolver: ConnectionProbe.Resolver?) async -> [String]? {
        guard let resolver, resolver.domain != nil else { return nil }
        return await ConnectionProbe.directLookup(host, server: resolver.server)
    }

    /// The router to ping, and with what: an IPv4 router with ping when there is one; otherwise an IPv6 one with
    /// ping6, which needs the interface for a link-local (fe80::) address.
    static func routerPing(_ gateways: [NWEndpoint], interface: String?) -> (address: String, tool: String, arguments: [String])? {
        for case .hostPort(let host, _) in gateways {
            if case .ipv4 = host, let address = ConnectionProbe.address(.hostPort(host: host, port: 0)) {
                return (address, "/sbin/ping", ["-c", "1", "-t", "2", address])
            }
        }
        for case .hostPort(let host, _) in gateways {
            if case .ipv6 = host, let address = ConnectionProbe.address(.hostPort(host: host, port: 0)) {
                let target = address.lowercased().hasPrefix("fe80") && interface != nil ? address + "%" + interface! : address
                return (address, "/sbin/ping6", ["-c", "1", target])
            }
        }
        return nil
    }

    static func answers(_ ping: (address: String, tool: String, arguments: [String])?) async -> Bool? {
        guard let ping else { return nil }
        return await CommandRunner.run(ping.tool, ping.arguments, timeout: 3).status == 0
    }

    static func probe(_ host: String, port: Int, version: NWProtocolIP.Options.Version, tls: Bool) async -> FamilyProbe {
        let tcp = await ConnectionProbe.open(host: host, port: port, version: version)
        guard tls, tcp.outcome == .connected else { return FamilyProbe(tcp: tcp) }
        return FamilyProbe(tcp: tcp, tls: await ConnectionProbe.open(host: host, port: port, version: version, tls: true))
    }

    static func compare(_ host: String, port: Int, over interfaces: [NWInterface]) async -> [(ConnectionProbe.Link, ConnectionProbe.Attempt)] {
        await withTaskGroup(of: (Int, ConnectionProbe.Link, ConnectionProbe.Attempt).self) { group in
            for (index, interface) in interfaces.enumerated() {
                group.addTask {
                    let attempt = await ConnectionProbe.open(host: host, port: port, interface: interface)
                    return (index, attempt.link ?? ConnectionProbe.Link(interface, expensive: false), attempt)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
    }

    /// The app's environment, or this process's own when no app is named and it sets a proxy (an agent's shell, say).
    static func appEnvironment(_ app: String?) -> ConnectionProbe.Environment? {
        if let app { return ConnectionProbe.environment(of: app) }
        let own = ProcessInfo.processInfo.environment
        return ConnectionProbe.proxyKeys.contains { own[$0] != nil } ? .found(name: "kilobat", values: own) : nil
    }

    // MARK: Steps

    static func interfaceStep(_ link: ConnectionProbe.Link, source: String? = nil, underlying: ConnectionProbe.Link?) -> DoctorStep {
        if link.vpn {
            let through = underlying.map { String(localized: "Through a VPN (\(link.name)) on \($0.label).") } ?? String(localized: "Through a VPN (\(link.name)).")
            return DoctorStep(layer: "Interface", status: .warning, detail: through + " " + String(localized: "It can block or reroute this connection."))
        }
        let leaves = source.map { String(localized: "Connections leave through \(link.label) from \($0).") } ?? String(localized: "Connections leave through \(link.label).")
        return DoctorStep(layer: "Interface", status: .ok, detail: leaves
                          + (link.expensive ? " " + String(localized: "macOS marks it metered, as it does a phone hotspot; carrier networks sometimes break IPv6 or block ports.") : ""))
    }

    static func proxyStep(_ system: ConnectionProbe.SystemProxy) -> DoctorStep {
        // `pac` is a redacted URL, or "set as a script" for a script set inline.
        let script = system.pac == "set as a script"
        if system.pacFailed {
            return DoctorStep(layer: "Proxy", status: .warning, detail: String(localized: "A PAC file is set (\(system.pac ?? "")), but it couldn’t be loaded. Apps may connect directly or fail."))
        }
        if let proxy = system.proxy {
            let sends = system.pac.map { script ? String(localized: "The PAC script sends this address through \(proxy).") : String(localized: "The PAC file at \($0) sends this address through \(proxy).") }
                ?? String(localized: "A system proxy is set (\(proxy)).")
            return DoctorStep(layer: "Proxy", status: .warning, detail: sends + " " + String(localized: "It can block or reroute this connection."))
        }
        return DoctorStep(layer: "Proxy", status: .ok, detail: system.pac.map { script ? String(localized: "The PAC script sends this address direct.") : String(localized: "The PAC file at \($0) sends this address direct.") }
                          ?? String(localized: "No system proxy for this address."))
    }

    /// Whether the app's environment sets a different proxy from the system, as command-line tools read it.
    static func appProxyStep(_ environment: ConnectionProbe.Environment?, app: String?, url: URL, system: String?, answers: Bool?) -> DoctorStep? {
        switch environment {
        case nil, .unreadable?: return nil
        case .notRunning?:
            let name = app.map { $0.hasPrefix("process:") ? String($0.dropFirst(8)) : $0 } ?? String(localized: "The app")
            return DoctorStep(layer: "App proxy", status: .skipped, detail: String(localized: "\(name) isn’t running, so its proxy settings weren’t checked."))
        case .found(let name, let values)?:
            guard let proxy = ConnectionProbe.environmentProxy(values, for: url) else {
                return system.map { DoctorStep(layer: "App proxy", status: .warning, detail: String(localized: "\(name) sets no proxy variables, but the system uses \($0). Tools that ignore the system proxy, as most command-line tools do, connect directly.")) }
                    ?? DoctorStep(layer: "App proxy", status: .ok, detail: String(localized: "\(name) sets no proxy variables, and the system uses no proxy."))
            }
            let variable = proxy.variable, value = proxy.value
            if proxy.bypassed {
                return DoctorStep(layer: "App proxy", status: system == nil ? .ok : .warning, detail: system.map { String(localized: "\(name) skips its proxy for this host (\(variable)); the system uses \($0).") }
                                  ?? String(localized: "\(name) skips its proxy for this host (\(variable)); the system uses none."))
            }
            let at = ConnectionProbe.endpoint(value).map { "\($0.host):\($0.port)" } ?? value
            if answers == false { return DoctorStep(layer: "App proxy", status: .failed, detail: String(localized: "\(name) uses \(variable)=\(value) from its environment, but nothing answers at \(at).")) }
            if system?.lowercased() == at.lowercased() { return DoctorStep(layer: "App proxy", status: .ok, detail: String(localized: "\(name) uses \(variable)=\(value) from its environment, the same proxy as the system.")) }
            return DoctorStep(layer: "App proxy", status: .warning, detail: system.map { String(localized: "\(name) uses \(variable)=\(value) from its environment; the system uses \($0).") }
                              ?? String(localized: "\(name) uses \(variable)=\(value) from its environment; the system uses none."))
        }
    }

    /// A proxy the person says the app uses, from the app's own settings.
    static func namedProxyStep(_ proxy: String, app: String?, system: String?, answers: Bool?) -> DoctorStep {
        let address = at(proxy), owner = app ?? String(localized: "The app")
        if answers == false { return DoctorStep(layer: "App proxy", status: .failed, detail: String(localized: "\(owner) uses its own proxy at \(address), as you said, but nothing answers there."), cues: [.namedProxy]) }
        let through = " " + (ConnectionProbe.redacted(proxy) == proxy ? String(localized: "The request below goes through it.") : String(localized: "It needs a password, so Kilobat only checked that it answers."))
        if system?.lowercased() == address.lowercased() {
            return DoctorStep(layer: "App proxy", status: .ok, detail: String(localized: "\(owner) uses its own proxy at \(address), as you said, the same proxy as the system.") + through, cues: [.namedProxy])
        }
        let other = system.map { String(localized: "\(owner) uses its own proxy at \(address), as you said; the system uses \($0), so a browser or speed test takes another path.") }
            ?? String(localized: "\(owner) uses its own proxy at \(address), as you said; the system uses none, so a browser or speed test takes another path.")
        return DoctorStep(layer: "App proxy", status: .warning, detail: other + through, cues: [.namedProxy])
    }

    /// `named` puts the host before the address, for a host other than the one asked about.
    static func familyStep(_ layer: String, _ probe: FamilyProbe?, host: String, port: Int, available: Bool, named: Bool = false) -> DoctorStep {
        let family = layer.replacingOccurrences(of: "Redirect ", with: "")
        guard available else { return DoctorStep(layer: layer, status: .skipped, detail: String(localized: "This network has no \(family).")) }
        guard let probe, probe.tcp.outcome != .noAddress else { return DoctorStep(layer: layer, status: .skipped, detail: String(localized: "\(host) has no \(family) address.")) }
        let address = probe.tcp.address.map { named ? String(localized: "\(host) at \($0)") : $0 } ?? host
        switch probe.tcp.outcome {
        case .connected: break
        case .refused: return DoctorStep(layer: layer, status: .failed, detail: String(localized: "\(address) refused the connection on port \(port)."), cues: [.refused])
        case .timedOut: return DoctorStep(layer: layer, status: .failed, detail: String(localized: "No answer from \(address) on port \(port) within 5 seconds."))
        case .failed(let message), .tlsFailed(let message): return DoctorStep(layer: layer, status: .failed, detail: String(localized: "Couldn’t connect to \(address): \(message)."))
        case .noAddress: break
        }
        let ms = probe.tcp.ms
        switch probe.tls?.outcome {
        case nil: return DoctorStep(layer: layer, status: .ok, detail: String(localized: "\(address): connected in \(ms) ms."))
        case .connected?: return DoctorStep(layer: layer, status: .ok, detail: String(localized: "\(address): connected in \(ms) ms, secure connection in \(probe.tls?.ms ?? 0) ms."))
        case .tlsFailed(let message)?, .failed(let message)?:
            return DoctorStep(layer: layer, status: .failed, detail: String(localized: "\(address): connected in \(ms) ms, but the secure connection failed: \(message)."))
        default: return DoctorStep(layer: layer, status: .failed, detail: String(localized: "\(address): connected in \(ms) ms, but the secure connection didn’t finish within 5 seconds."))
        }
    }

    /// The same connection pinned to each interface, when the Mac has more than one (Wi-Fi and a tethered iPhone, say).
    static func comparisonStep(_ results: [(ConnectionProbe.Link, ConnectionProbe.Attempt)], reached: Bool) -> DoctorStep? {
        guard results.count > 1 else { return nil }
        let works = results.filter { $0.1.outcome == .connected }.map(\.0.label), fails = results.filter { $0.1.outcome != .connected }.map(\.0.label)
        if !reached, !works.isEmpty {
            let over = works.spokenList()
            return DoctorStep(layer: "Other networks", status: .warning, detail: fails.isEmpty ? String(localized: "It connects over \(over) when it skips the VPN.")
                              : String(localized: "It connects over \(over), but not over \(fails.spokenList(or: true))."))
        }
        return DoctorStep(layer: "Other networks", status: .ok, detail: results.map { link, attempt in
            attempt.outcome == .connected ? String(localized: "\(link.label) connects in \(attempt.ms) ms") : String(localized: "\(link.label) doesn’t connect")
        }.joined(separator: "; ") + ".")
    }

    /// A failed lookup, told apart: a private resolver that doesn't answer, the Mac's DNS against 1.1.1.1, or a name nobody knows.
    static func dnsFailure(_ host: String, resolver: ConnectionProbe.Resolver?, private answer: [String]?, public open: [String]?) -> DoctorStep {
        func failed(_ detail: String, _ cues: Set<DoctorStep.Cue> = []) -> DoctorStep { DoctorStep(layer: "DNS", status: .failed, detail: detail, cues: cues) }
        if let resolver, let domain = resolver.domain {
            let server = resolver.server
            switch answer {
            case nil:
                return failed(String(localized: "\(host) goes to \(server), the private resolver for \(domain), and it doesn’t answer.")
                              + (open == nil ? "" : " " + String(localized: "Public DNS works.")), [.privateResolver, .privateSilent])
            case let found? where !found.isEmpty:
                let known = found.prefix(2).joined(separator: ", ")
                return failed(String(localized: "\(host) goes to \(server), the private resolver for \(domain), which knows it (\(known)), but macOS didn’t get the answer."), [.privateResolver])
            default: return failed(String(localized: "\(host) goes to \(server), the private resolver for \(domain), which doesn’t know it."), [.privateResolver])
            }
        }
        return switch (open, resolver?.server) {
        case let (found?, server?) where !found.isEmpty:
            failed(String(localized: "\(host) didn’t resolve with your DNS (\(server)), but 1.1.1.1 resolves it to \(found.prefix(2).joined(separator: ", "))."), [.publicResolves])
        case let (found?, nil) where !found.isEmpty: failed(String(localized: "\(host) didn’t resolve with your DNS, but 1.1.1.1 resolves it to \(found.prefix(2).joined(separator: ", "))."), [.publicResolves])
        case let ([]?, server?): failed(String(localized: "\(host) didn’t resolve with your DNS (\(server)) or at 1.1.1.1."))
        case ([]?, nil): failed(String(localized: "\(host) didn’t resolve with your DNS or at 1.1.1.1."))
        default: failed(String(localized: "\(host) didn’t resolve to an address."))
        }
    }

    /// The direct path against the VPN or proxy path. A tunnel that fails while the direct path works is the tunnel's
    /// problem; `leftovers` are addresses still held by network ports macOS no longer uses, which a tunnel may keep using.
    /// `vpn` says `via` is the VPN rather than a proxy.
    static func pathStep(via: String, over link: ConnectionProbe.Link?, direct: Bool?, through: Bool?, leftovers: [String], vpn: Bool = false) -> DoctorStep? {
        guard let direct, let through else { return nil }
        let over = link?.label, tunnel: Set<DoctorStep.Cue> = vpn ? [.vpn] : []
        switch (direct, through) {
        case (true, false):
            let fails = over.map { String(localized: "Direct connections over \($0) work; through \(via) they fail.") } ?? String(localized: "Direct connections work; through \(via) they fail.")
            let left = leftovers.isEmpty ? "" : " " + (leftovers.count == 1 ? String(localized: "\(leftovers[0]) still has an address from a network that’s no longer in use.")
                : String(localized: "\(leftovers.spokenList()) still have addresses from a network that’s no longer in use."))
            return DoctorStep(layer: "Direct path", status: .failed, detail: fails + left, cues: tunnel.union(leftovers.isEmpty ? [] : [.stale]))
        case (true, true):
            return DoctorStep(layer: "Direct path", status: .ok, detail: over.map { String(localized: "Direct connections over \($0) work, and so do connections through \(via).") }
                              ?? String(localized: "Direct connections work, and so do connections through \(via)."), cues: tunnel)
        case (false, true):
            return DoctorStep(layer: "Direct path", status: .ok, detail: over.map { String(localized: "Through \(via) it works; direct connections over \($0) don’t. Company networks often allow only their proxy.") }
                              ?? String(localized: "Through \(via) it works; direct connections don’t. Company networks often allow only their proxy."), cues: tunnel.union([.proxyOnly]))
        case (false, false):
            return DoctorStep(layer: "Direct path", status: .warning, detail: over.map { String(localized: "Connections fail both directly over \($0) and through \(via).") }
                              ?? String(localized: "Connections fail both directly and through \(via)."), cues: tunnel)
        }
    }

    static func serverStep(_ answer: ConnectionProbe.Answer) -> DoctorStep {
        switch answer {
        case .secureFailed(let message):
            return DoctorStep(layer: "Secure connection", status: .failed, detail: String(localized: "The secure connection failed: \(message) A proxy, VPN or network filter may be intercepting it."))
        case .failed(let message), .closed(let message): return DoctorStep(layer: "Request", status: .failed, detail: message)
        case .status(let code):
            let (status, detail): (DoctorStep.Status, String) = switch code {
            case 200..<400: (.ok, String(localized: "The server answered (HTTP \(code))."))
            case 401, 403: (.warning, String(localized: "The server answered but refused access (HTTP \(code)). The network is fine; it wants a login, a key or permission."))
            case 407: (.failed, String(localized: "A proxy wants credentials (HTTP 407)."))
            case 429: (.warning, String(localized: "The server is rate limiting you (HTTP 429). Wait before retrying."))
            case 500..<600: (.failed, String(localized: "The server has a problem of its own (HTTP \(code))."))
            default: (.warning, String(localized: "The server answered with HTTP \(code)."))
            }
            return DoctorStep(layer: "Server", status: status, detail: detail, cues: [401, 403, 429].contains(code) ? [.refused] : [])
        }
    }

    /// The final answer, and with redirects, each hop by host. A hop that fails is named: the first server can answer while the one it sends you to doesn't.
    static func requestSteps(_ hops: [ConnectionProbe.Hop]) -> [DoctorStep] {
        guard let last = hops.last else { return [] }
        var answer = serverStep(last.answer)
        if let head = last.head {
            if case .status(let code) = last.answer, (200..<400).contains(code) {
                answer = DoctorStep(layer: "Server", status: .ok, detail: String(localized: "The server refuses HEAD requests but answers GET (HTTP \(code))."))
            } else {
                answer = DoctorStep(layer: answer.layer, status: answer.status, detail: String(localized: "The server refuses HEAD requests (\(describe(head))), and GET fails too.") + " " + answer.detail, cues: answer.cues)
            }
        }
        guard hops.count > 1 else { return [answer] }
        let chain = hops.map { "\($0.url.host ?? "?") (\(describe($0.answer)))" }.joined(separator: " → "), target = last.url.host ?? String(localized: "another host")
        if last.location != nil { return [DoctorStep(layer: "Redirects", status: .failed, detail: String(localized: "More than \(hops.count - 1) redirects: \(chain)."), cues: [.redirectLoop])] }
        if answer.status == .failed { return [DoctorStep(layer: "Redirects", status: .failed, detail: String(localized: "This address redirects to \(target), which fails: \(chain).")), answer] }
        return [DoctorStep(layer: "Redirects", status: .ok, detail: chain + "."), answer]
    }

    static func describe(_ answer: ConnectionProbe.Answer) -> String {
        switch answer {
        case .status(let code): "HTTP \(code)"
        case .secureFailed(let message), .closed(let message), .failed(let message): message.hasSuffix(".") ? String(message.dropLast()) : message
        }
    }

    /// The app's open connections to the host against the fresh one this check made: one opened earlier can use the other IP version
    /// or another server, and a fresh check can't see how it's doing.
    static func existingStep(_ name: String, host: String, open: [OpenDestination], fresh: String?) -> DoctorStep {
        let watch = " " + String(localized: "A fresh check can’t see how an open connection is doing; watch it in \(name)’s bandwidth panel or with kilobat bandwidth \"\(name)\".")
        guard !open.isEmpty else { return DoctorStep(layer: "Open connections", status: .skipped, detail: String(localized: "\(name) has no connection open to \(host)’s current addresses.")) }
        func family(_ address: String) -> String { address.contains(":") ? "IPv6" : "IPv4" }
        let count = open.reduce(0) { $0 + $1.connections }, families = Set(open.map { family($0.address) }).sorted()
        let list = open.prefix(3).map { "\($0.address) (\(family($0.address)), ↓ \(TrafficFormat.bytes($0.received)))" }.joined(separator: ", ")
        var detail = count == 1 ? String(localized: "\(name) has a connection open to \(host): \(list).") : String(localized: "\(name) has \(count) connections open to \(host): \(list).")
        var status = DoctorStep.Status.ok
        if let fresh, !families.contains(family(fresh)) {
            status = .warning
            detail += " " + String(localized: "It uses \(families.spokenList()); this check’s fresh connection chose \(family(fresh)) (\(fresh)), so the results here may not be what the app sees.")
        } else if let fresh, !open.contains(where: { $0.address == fresh }) {
            detail += " " + String(localized: "This check’s fresh connection reached another server (\(fresh)).")
        }
        return DoctorStep(layer: "Open connections", status: status, detail: detail + watch)
    }

    /// Whether bytes still arrive on the app's open connections to the host, from two samples `seconds` apart. Only connections
    /// open in both are compared. A quiet connection can be a stalled download or a finished one kept open, so quiet is never finished.
    static func transferStep(_ name: String, host: String, earlier: [OpenDestination], now: [OpenDestination], seconds: Int) -> DoctorStep? {
        let pairs = now.compactMap { after in earlier.first { $0.address == after.address && $0.connections == after.connections }.map { (before: $0, after: after) } }
        guard !pairs.isEmpty, seconds > 0 else { return nil }
        let arrived = pairs.reduce(UInt64(0)) { $0 + ($1.after.received > $1.before.received ? $1.after.received - $1.before.received : 0) }
        let total = pairs.reduce(UInt64(0)) { $0 + $1.after.received }
        // Under 1 KB/s is keep-alives and stragglers, not a download moving.
        if arrived >= UInt64(seconds) * 1024 {
            return DoctorStep(layer: "Transfer", status: .ok, detail: String(localized: "\(name) is receiving from \(host): ↓ \(TrafficFormat.bytes(arrived)) in \(seconds) seconds."))
        }
        let since = TrafficFormat.bytes(total)
        let quiet = arrived == 0 ? String(localized: "\(name)’s open connection to \(host) received nothing in \(seconds) seconds (↓ \(since) since it opened), so the transfer went quiet.")
            : String(localized: "\(name)’s open connection to \(host) received only \(TrafficFormat.bytes(arrived)) in \(seconds) seconds (↓ \(since) since it opened), so the transfer went quiet.")
        return DoctorStep(layer: "Transfer", status: .warning, detail: quiet + " "
                          + String(localized: "That can be a stalled download, or a finished one whose connection is still open; Kilobat can’t tell which, so this doesn’t mean the download finished."))
    }

    /// A note that these checks ran on the Mac, when the code that fails runs somewhere else or the name looks like it lives there.
    /// A known provider picked as the app gets its note without `context`, worded as an if: Warp also runs commands on the Mac.
    static func contextStep(_ context: Context?, host: String, url: String, provider: Provider? = nil, addresses: [String] = [],
                            resolver: ConnectionProbe.Resolver? = nil) -> DoctorStep? {
        let inside = looksInternal(host)
        guard let place = context ?? (provider != nil ? .provider : inside ? .container : nil) else { return nil }
        // Quoted so a shell doesn't read the query's ? and [redacted] as a pattern.
        let url = url.contains("?") ? "'\(url)'" : url
        let machine: String, command: String
        switch place {
        case .container: (machine, command) = (String(localized: "A container has its own network, DNS and proxy."), "docker run --rm " + (inside ? "--network <network> " : "") + "curlimages/curl -sv \(url)")
        case .vm: (machine, command) = (String(localized: "A VM has its own network, DNS and proxy."), "curl -sv \(url)")
        case .remote: (machine, command) = (String(localized: "A remote machine has its own network, DNS and proxy."), "ssh <host> curl -sv \(url)")
        case .provider: return providerStep(provider, declared: context == .provider, reach: privateReach(host, addresses: addresses, resolver: resolver))
        }
        var detail = [context == nil ? String(localized: "\(host) looks like a name inside a container or cluster network.") : nil, String(localized: "These checks ran on this Mac."), machine]
        if place == .container && ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) {
            detail.append(String(localized: "Inside a container, localhost is the container itself; use host.docker.internal to reach the Mac."))
        }
        detail.append(String(localized: "Check from there: \(command)"))
        return DoctorStep(layer: "Context", status: .skipped, detail: detail.compactMap { $0 }.joined(separator: " "))
    }

    /// The provider's servers make the request, so this Mac's success doesn't carry over; a private target is out of their reach.
    /// Nothing here is measured from the provider's side.
    static func providerStep(_ provider: Provider?, declared: Bool, reach: String?) -> DoctorStep {
        let servers = provider?.servers ?? String(localized: "the provider’s servers")
        let claim = provider.map { declared ? String(localized: "\($0.name)’s docs (\($0.checked)) say \($0.claim).")
            : String(localized: "If this is \($0.name)’s \($0.feature): \($0.name)’s docs (\($0.checked)) say \($0.claim).") }
            ?? String(localized: "The provider’s servers make this request, not this Mac.")
        let cues: Set<DoctorStep.Cue> = provider != nil && !declared ? [.guessedProvider] : []
        guard let reach else {
            return DoctorStep(layer: "Provider", status: .skipped, detail: claim + " " + String(localized: "These checks ran on this Mac; Kilobat can’t test from \(servers), so whether they reach it is unknown."), cues: cues)
        }
        return DoctorStep(layer: "Provider", status: declared ? .failed : .warning, detail: claim + " " + String(localized: "\(reach), so \(servers) can’t reach it.") + " "
                          + String(localized: "These checks ran on this Mac; Kilobat can’t test from \(servers)."), cues: cues)
    }

    /// Why only this Mac or its private networks can reach the host, in words; nil for a public name or address.
    static func privateReach(_ host: String, addresses: [String], resolver: ConnectionProbe.Resolver?) -> String? {
        let name = host.lowercased()
        /// Whether a private address is this Mac itself; nil for a public one.
        func loopback(_ address: String) -> Bool? {
            guard let bytes = AddressRange.parse(address), GeoIP.isPrivate(bytes) else { return nil }
            return bytes[0] == 127 || bytes == [UInt8](repeating: 0, count: 15) + [1]
        }
        if name == "localhost" || name.hasSuffix(".localhost") { return String(localized: "\(host) is this Mac itself") }
        if AddressRange.parse(name) != nil { return loopback(name).map { $0 ? String(localized: "\(host) is this Mac itself") : String(localized: "\(host) is a private address") } }
        if let (address, mac) = addresses.lazy.compactMap({ address in loopback(address).map { (address, $0) } }).first {
            return mac ? String(localized: "\(host) resolves to \(address), this Mac itself") : String(localized: "\(host) resolves to \(address), a private address")
        }
        if let resolver, resolver.domain != nil { return String(localized: "\(host) resolves only through private DNS (\(resolver.server))") }
        if !name.contains(".") || [".local", ".lan", ".home.arpa", ".internal", ".ts.net"].contains(where: name.hasSuffix) { return String(localized: "\(host) is a name only private networks know") }
        return nil
    }

    /// Single-label names and cluster or container suffixes, which resolve only inside their own network.
    static func looksInternal(_ host: String) -> Bool {
        let host = host.lowercased()
        guard AddressRange.parse(host) == nil, host != "localhost" else { return false }
        return !host.contains(".") || [".internal", ".cluster.local", ".svc", ".docker"].contains { host.hasSuffix($0) }
    }

    /// The same decision the filter makes for this host and app (`FilterPolicy`), in words.
    /// Kilobat's own rules, Protection or kill switch stop this host (for any app), as the filter would decide it now.
    public static func kilobatBlocks(_ host: String, policy: Policy) -> Bool {
        policy.filterActive && rules(host: host, port: "443", app: nil, policy: policy).status == .failed
    }

    static func rules(host: String, port: String, app: String?, policy: Policy) -> DoctorStep {
        let preferences = policy.preferences, profile = preferences.profile.title
        let enforced = policy.filterActive ? "" : " " + String(localized: "The network filter is off, so it isn’t enforced right now.")
        var rules = FilterPolicy(FilterController.policy(preferences, budgetReached: policy.budgetReached, metered: policy.metered, killSwitch: policy.killSwitch))
        rules.resolveRequiredVPN(live: policy.killSwitch)
        rules.protection = policy.protection
        // An address typed as the target is matched as the remote address, as the filter would see it.
        let address = AddressRange.parse(host) != nil ? host : nil
        let decision = rules.decide(.init(app: app, process: app?.replacingOccurrences(of: "process:", with: "") ?? "", host: host, address: address, port: port),
                                    appleSigned: { app?.hasPrefix("com.apple.") == true }, index: policy.index)
        let blocked: DoctorStep.Status = policy.filterActive ? .failed : .warning
        func step(_ status: DoctorStep.Status, _ detail: String) -> DoctorStep {
            DoctorStep(layer: "Kilobat rules", status: status, detail: detail + (status == .ok ? "" : enforced))
        }
        switch decision.reason {
        case .filterOff, .unrestricted: return step(.ok, String(localized: "The Unrestricted profile allows everything."))
        case .killSwitch: return step(blocked, String(localized: "Your VPN is down, and Kilobat’s VPN kill switch blocks new connections until it’s back. Reconnect the VPN, or allow traffic for 5 minutes from Kilobat’s menu."))
        case .killSwitchExempt: return step(.ok, String(localized: "Your VPN is down and the kill switch blocks other apps, but this one is let through so the VPN can reconnect."))
        case .killSwitchPaused, .siteAllowed: return step(.ok, String(localized: "Nothing in Kilobat blocks this."))
        case .connectionRule(let rule): return rule.allowed ? step(.ok, String(localized: "A connection rule allows this.")) : step(blocked, String(localized: "A connection rule in \(profile) blocks this."))
        case .blocklist(let entry): return step(blocked, String(localized: "\(host) matches \(entry) on your blocklist."))
        case .protection(let detail): return step(blocked, ProtectionText.doctor(detail))
        case .temporaryRule(let rule):
            let until = rule.expires.formatted(date: .omitted, time: .shortened)
            return rule.allowed ? step(.ok, String(localized: "A temporary rule allows this app until \(until).")) : step(blocked, String(localized: "A temporary rule blocks this app until \(until)."))
        case .budget: return step(blocked, String(localized: "This network’s data budget is used up, which stops new connections."))
        case .quota: return step(blocked, String(localized: "This app used up its data limit, which stops its new connections until the limit starts over."))
        case .updaterPaused(let name):
            return step(blocked, String(localized: "\(name) is an updater, and Kilobat pauses updaters while this network is metered. Allow it for a while, or turn off pausing updaters."))
        case .syncPaused(let name):
            return step(blocked, String(localized: "\(name) syncs files, and Kilobat pauses cloud sync while this network is metered. It catches up on its own on an unmetered network. Allow it for a while, or turn off pausing cloud sync."))
        case .networkRestriction: return step(blocked, decision.reason.summary)
        case .inheritedRule(_, let allowed): return step(allowed ? .ok : blocked, decision.reason.summary)
        case .appRule(let allowed): return allowed ? step(.ok, String(localized: "This app is allowed in the \(profile) profile.")) : step(blocked, String(localized: "This app is blocked in the \(profile) profile."))
        case .recentDecision(let allowed): return allowed ? step(.ok, String(localized: "You allowed this app when asked.")) : step(blocked, String(localized: "You blocked this app when asked."))
        case .appleSoftware: return step(.ok, String(localized: "Apple software is allowed in \(profile)."))
        case .askNewApps: return step(.warning, String(localized: "Kilobat asks before this app’s first connection. Answer in the approval window."))
        case .newAppDefault(let allowed):
            return allowed ? step(.ok, String(localized: "Nothing in Kilobat blocks this app here.")) : step(blocked, String(localized: "New apps are blocked in \(profile), and this app has no rule."))
        case .noAppRule: return step(.ok, String(localized: "Nothing in Kilobat blocks this."))
        case .subscribedList(let entry, let list): return step(blocked, String(localized: "\(host) matches \(entry) on \(list), a blocklist you subscribed to. Allow the site in Settings › Protection if it’s a mistake."))
        case .teamRule(_, let allowed):
            return allowed ? step(.ok, String(localized: "Everything from this app’s developer is allowed in \(profile)."))
                           : step(blocked, String(localized: "Everything from this app’s developer is blocked in \(profile)."))
        case .askNewDestination: return step(.warning, String(localized: "This app asks before it reaches a new destination. Answer in the approval window."))
        }
    }

    /// The verdict covers this request from this Mac over the path tested (`over`, such as "over Wi-Fi (en0)"), nothing wider.
    /// When the app has a setting this check can't take, or its request went through its own proxy and failed, the verdict
    /// says whether the network works apart from whether the app's request does.
    static func report(_ target: String, _ host: String, _ app: String?, _ steps: [DoctorStep], hops: [DoctorHop] = [], over: String? = nil,
                       client: DoctorClient? = nil, path taken: DoctorPath? = nil, failedAt: Date? = nil, date: Date = Date()) -> DoctorReport {
        func step(_ layer: String) -> DoctorStep? { steps.first { $0.layer == layer } }
        // An app that isn't installed has only its bundle ID; a known one keeps its name.
        let setting = appSetting(for: app, hosts: [host] + hops.map(\.host)), known = client.flatMap { $0.name == $0.id ? nil : $0.name } ?? setting?.name
        let name = known ?? String(localized: "the app")
        var taken = taken
        if let setting { taken?.untested = "\(setting.name)’s \(setting.setting)" }
        let ownRoute = taken.flatMap { [.appProxy, .environmentProxy].contains($0.kind) ? via($0, app: known) : nil }
        let failed = steps.first { $0.status == .failed }, routed = step("Provider")
        // A declared provider's note stands in for the Context note; a guessed one ("If this is …") doesn't.
        let context = step("Context") ?? routed.flatMap { $0.status == .skipped && !$0.says(.guessedProvider, "If ", prefix: true) ? $0 : nil }
        let provider = provider(for: app), servers = provider?.servers ?? String(localized: "the provider’s servers")
        // Options that work wherever the request comes from: never a tunnel or exposure made for the person, never SSH into the provider.
        let route = provider?.route ?? String(localized: "a route the provider supports for private endpoints, if it has one")
        let options = String(localized: "Point it at an endpoint you control with a public address, behind HTTPS and a key, or use \(route). This Mac’s DNS, firewall or VPN settings won’t change it.")
            + (provider.map { " " + String(localized: "Source: \($0.name)’s docs (\($0.checked)), \($0.docs)") } ?? "")
        let detour = step("Interface")?.status == .warning || step("Proxy")?.status == .warning
        let path = over.map { " " + $0 } ?? "", redirect = hops.count > 1 ? hops.last?.host ?? String(localized: "another server") : String(localized: "another server")
        // Whether the code may run somewhere these checks didn't reach.
        var elsewhere = false
        let (verdict, next): (String, String)
        let tunnel = step("Direct path").flatMap { $0.status == .failed ? $0 : nil }
        func broken(_ layer: String) -> String {
            layer == "IPv6"
                ? String(localized: "Apps that prefer IPv6 can hang or keep reconnecting. In System Settings › Network, open this network’s Details › TCP/IP and set Configure IPv6 to Link-local only, or ask the network owner to fix IPv6.")
                : String(localized: "Apps that use IPv4 can hang or keep reconnecting. Reconnect to the network, or ask the network owner to fix IPv4.")
        }
        let elsewhereNext = String(localized: "The first server answers; the one it sends you to doesn’t. Try another network, or turn off a VPN or filter that may block it.")
        switch failed?.layer {
        case "Network": (verdict, next) = (String(localized: "Your Mac isn’t connected."), String(localized: "Check Wi-Fi or the cable, then try again."))
        case "Provider": (verdict, next) = (String(localized: "This works from this Mac\(path), but \(servers) can’t reach a private address."), options)
        case let layer? where tunnel != nil && !["DNS", "Kilobat rules"].contains(layer) && ownRoute != nil && !tunnel!.says(.vpn, "through the VPN ("):
            let own = String(localized: "So \(name)’s own path stops it, not this Mac’s connection.")
            (verdict, next) = (String(localized: "The network is fine: direct connections work. This request through \(ownRoute!) fails."), own + " " + (setting.map(settingAdvice)
                ?? String(localized: "Check that proxy, or \(name)’s proxy setting, then try again. Kilobat doesn’t change another app’s settings.")))
        case let layer? where tunnel != nil && !["DNS", "Kilobat rules"].contains(layer):
            (verdict, next) = (String(localized: "Direct connections work; traffic through the VPN or proxy fails."), tunnel!.says(.stale, "no longer in use")
                ? String(localized: "It may still be using the network you left. Restart its tunnel or the proxy app, then try again.")
                : String(localized: "Restart its tunnel or the proxy app, or check the app’s own proxy setting, then try again."))
        case "Redirects" where failed?.says(.redirectLoop, "More than", prefix: true) == true:
            (verdict, next) = (String(localized: "This address redirects too many times."), String(localized: "The redirects loop or run too deep. Check the address, or get a fresh link if it expires."))
        case let layer? where ["Redirects", "Redirect IPv4", "Redirect IPv6"].contains(layer):
            if let family = ["IPv6", "IPv4"].first(where: { step("Redirect " + $0)?.status == .failed }) {
                let other = family == "IPv4" ? "IPv6" : "IPv4"
                (verdict, next) = step("Redirect " + other)?.status == .ok
                    ? (String(localized: "This address redirects to \(redirect), which works over \(other) but not \(family)."), broken(family))
                    : (String(localized: "This address redirects to \(redirect), which can’t be reached from here."), elsewhereNext)
            } else if step("Server")?.status == .failed {
                (verdict, next) = (String(localized: "This address redirects to \(redirect), which has a problem."), String(localized: "The network gets there; that server answered with an error of its own. Try again later."))
            } else {
                (verdict, next) = (String(localized: "This address redirects to \(redirect), which fails."), elsewhereNext)
            }
        case "DNS" where failed?.says(.privateResolver, "private resolver") == true:
            let answers = failed?.says(.privateSilent, "doesn’t answer") == true
            (verdict, next) = (answers ? String(localized: "Private DNS isn’t answering.") : String(localized: "The private resolver can’t resolve it."), answers
                ? String(localized: "Reconnect the VPN or tool that provides it (a company VPN, Tailscale or NetBird, say), then try again.")
                : String(localized: "Check the name, and that this Mac is allowed to see it on that private network."))
        case "App proxy": (verdict, next) = (String(localized: "The app’s proxy isn’t answering."), failed?.says(.namedProxy, "as you said") == true
            ? String(localized: "Start that proxy, or check the proxy setting in the app.")
            : String(localized: "Start the proxy it points to, or remove the variable from the app’s environment (often set in a shell profile), then restart the app."))
        case "DNS" where failed?.says(.publicResolves, "1.1.1.1 resolves") == true:
            (verdict, next) = (String(localized: "Your DNS server can’t resolve it."), String(localized: "Switch DNS to Cloudflare or Google in the Connection tab, or ask the network owner."))
        case "DNS":
            elsewhere = true
            (verdict, next) = (context == nil ? String(localized: "The name doesn’t resolve.") : String(localized: "The name doesn’t resolve on this Mac."),
                               String(localized: "Check the spelling. If other sites work, switch DNS to Cloudflare or Google in the Connection tab and try again."))
        case "Kilobat rules": (verdict, next) = (String(localized: "Kilobat is blocking it."), String(localized: "Allow the app or remove the rule in Connections › Rules, or switch profile."))
        case let layer? where layer == "IPv4" || layer == "IPv6":
            let other = layer == "IPv4" ? "IPv6" : "IPv4"
            if step(other)?.status == .ok {
                (verdict, next) = (String(localized: "\(other) works, but \(layer) is broken for this host."), broken(layer))
            } else if step("Secure connection")?.status == .failed {
                (verdict, next) = (String(localized: "Something is interfering with the secure connection."), String(localized: "Try with the VPN, proxy or other network filters off."))
            } else if let others = step("Other networks"), others.status == .warning {
                (verdict, next) = (String(localized: "The server can’t be reached over this network."), others.detail + " " + String(localized: "Switch to it, or ask the owner of this network what blocks it."))
            } else {
                elsewhere = true
                (verdict, next) = (String(localized: "The server can’t be reached."), detour ? String(localized: "Try with the VPN or proxy off. If it still fails, the server or a firewall on the way is refusing it.")
                                   : String(localized: "The server may be down or a firewall on the way blocks it. Try another network to tell which."))
            }
        case "Secure connection": (verdict, next) = (String(localized: "Something is interfering with the secure connection."), String(localized: "Try with the VPN, proxy or other network filters off."))
        case "Server": (verdict, next) = (String(localized: "The server is having problems."), String(localized: "The network gets there; the server answered with an error of its own. Try again later."))
        case "Request":
            elsewhere = true
            (verdict, next) = (String(localized: "The request failed."), String(localized: "Try again; if it keeps failing, try another network."))
        case .some, .none:
            if routed?.status == .warning {
                (verdict, next) = (provider.map { String(localized: "This works from this Mac\(path), but if \($0.name) makes the request from its servers, they can’t reach a private address.") }
                                   ?? String(localized: "This works from this Mac\(path), but if the provider makes the request from its servers, they can’t reach a private address."), options)
            } else if let server = steps.first(where: { $0.layer == "Server" && $0.status == .warning }) {
                let refused = server.says(.refused, "refused access") || server.says(.refused, "rate limiting")
                (verdict, next) = refused
                    ? (String(localized: "This Mac reaches the server\(path), but it refuses this request."), String(localized: "It wants a login, a key or a slower pace. Some servers limit by address or region, so another network can get another answer."))
                    : (String(localized: "This Mac reaches the server\(path), but it answered with an error."), String(localized: "Check the address, including its path and query, or try the site’s home page."))
            } else if let quiet = step("Transfer"), quiet.status == .warning {
                // A quiet transfer is never reported as finished.
                (verdict, next) = (setting == nil ? String(localized: "This request works from this Mac\(path) right now, but \(name)’s open transfer went quiet.")
                                   : String(localized: "The network reaches \(host) from this Mac\(path) right now, but \(name)’s open transfer went quiet."),
                                   String(localized: "Quiet isn’t finished: Kilobat can’t tell a stalled download from a completed one. Check the download in \(name); if it stopped, pause and resume it there.")
                                   + (setting.map { " " + settingAdvice($0) } ?? ""))
            } else if let setting {
                (verdict, next) = (String(localized: "The network reaches \(host) from this Mac\(path) right now, but this check didn’t go through \(name)’s \(setting.setting)."),
                                   String(localized: "So it doesn’t show the request works in \(name).") + " " + settingAdvice(setting))
            } else if let direct = step("Direct path"), direct.status == .ok, direct.says(.proxyOnly, "Through ", prefix: true) {
                (verdict, next) = (String(localized: "This request works through the proxy, not directly."), String(localized: "Apps that use that proxy reach it; apps that connect directly, as many command-line tools do, fail here. Point those at the proxy with HTTPS_PROXY, or ask the network owner."))
            } else if step("Open connections")?.status == .warning {
                (verdict, next) = (String(localized: "This request works from this Mac\(path) right now, but the app’s open connection takes another path."), String(localized: "A transfer that stays slow or stuck may do better on a new connection: pause and resume it, or restart it in the app."))
            } else if step("App proxy")?.status == .warning {
                (verdict, next) = (String(localized: "This request works from this Mac\(path) right now."), String(localized: "The app’s proxy differs from the system’s, so a browser or speed test doesn’t take the app’s path. If the app still can’t connect, check its proxy setting."))
            } else {
                elsewhere = true
                (verdict, next) = (String(localized: "This request works from this Mac\(path) right now."), String(localized: "That covers this request on this path only. If the app still fails, it may take another path: its own proxy setting (check it with kilobat why --proxy), a sandbox, or a container or remote machine."))
            }
        }
        var after = ""
        if let failedAt, !steps.contains(where: { $0.status == .failed }), date.timeIntervalSince(failedAt) > 60 {
            after = " " + String(localized: "This check ran after \(name) failed at \(failedAt.formatted(date: .omitted, time: .shortened)), so it can’t show what happened then.")
        }
        return DoctorReport(target: target, host: host, app: app, verdict: verdict, next: (elsewhere ? context?.detail ?? next : next) + after, steps: steps, hops: hops, date: date,
                            client: client, method: hops.first?.method, path: taken, failedAt: failedAt)
    }

    /// The system resolver's answer, or nothing after `timeout`: a silent DNS server would otherwise hold the check for
    /// the resolver's own limit (about 30 s).
    static func resolve(_ host: String, timeout: Double = 8) async -> [String] {
        await first(of: { lookup(host) }, or: [], after: timeout)
    }

    /// What `work` gives, or `fallback` once `seconds` pass; work still running then finishes on its own.
    static func first<T: Sendable>(of work: @escaping @Sendable () async -> T, or fallback: T, after seconds: Double) async -> T {
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { continuation.resume(returning: fallback) }
            }
            Task.detached(priority: .userInitiated) {
                let value = await work()
                if once.claim() { timer.cancel(); continuation.resume(returning: value) }
            }
        }
    }
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    private static func lookup(_ host: String) -> [String] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &info) == 0 else { return [] }
        defer { freeaddrinfo(info) }
        var addresses: [String] = [], cursor = info
        while let entry = cursor {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self); if !addresses.contains(address) { addresses.append(address) }
            }
            cursor = entry.pointee.ai_next
        }
        return addresses
    }
}

extension Sequence where Element == String {
    /// A list in the app's language. English as Kilobat writes it, without a serial comma: "A, B and C".
    func spokenList(or: Bool = false) -> String {
        let items = Array(self), language = Bundle.main.preferredLocalizations.first ?? "en"
        guard !language.hasPrefix("en") else {
            return items.count < 2 ? items.first ?? "" : items.dropLast().joined(separator: ", ") + (or ? " or " : " and ") + items[items.count - 1]
        }
        return items.formatted(.list(type: or ? .or : .and).locale(Locale(identifier: language)))
    }
}
