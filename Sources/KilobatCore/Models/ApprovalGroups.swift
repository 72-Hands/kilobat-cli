import Foundation

/// One thing a person recognises, made of several macOS processes: iCloud Drive is bird, Find My is findmydeviced.
/// The approval window asks about the feature once instead of about each process, and an answer covers every process
/// the feature is known to run, including ones that haven't asked yet.
public struct ApprovalFeature: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// What it is, in one sentence.
    public let summary: String
    /// What stops if it's blocked, in one sentence.
    public let breaks: String
    public let symbol: String
    /// Explainer process slugs.
    public let members: [String]
}

public enum ApprovalFeatures {
    public static let all: [ApprovalFeature] = [
        ApprovalFeature(id: "icloud-drive", title: String(localized: "iCloud Drive", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Syncs the files in iCloud Drive, Desktop and Documents with iCloud.", comment: "Approval group summary"),
                        breaks: String(localized: "Files stop syncing until it’s allowed; what’s already on this Mac still opens.", comment: "Approval group: what blocking breaks"),
                        symbol: "icloud", members: ["bird"]),
        ApprovalFeature(id: "icloud-photos", title: String(localized: "iCloud Photos", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Uploads and downloads your photo library and shared albums.", comment: "Approval group summary"),
                        breaks: String(localized: "Photos stop syncing between your devices. Often the biggest user of data.", comment: "Approval group: what blocking breaks"),
                        symbol: "photo.on.rectangle", members: ["cloudphotod", "mstreamd", "mediaanalysisd"]),
        ApprovalFeature(id: "icloud-keychain", title: String(localized: "iCloud Keychain and passwords", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Syncs passwords and passkeys, and checks saved passwords against known leaks.", comment: "Approval group summary"),
                        breaks: String(localized: "New passwords stop reaching your other devices. Little data.", comment: "Approval group: what blocking breaks"),
                        symbol: "key", members: ["cloudkeychainproxy", "secd", "protectedcloudkeysyncing", "passwordbreachagent"]),
        ApprovalFeature(id: "icloud-sync", title: String(localized: "iCloud sync for apps", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Keeps Contacts, Calendars, Reminders, Safari, Shortcuts, Screen Time and other apps in step across your devices.", comment: "Approval group summary"),
                        breaks: String(localized: "Changes stop syncing until it’s allowed; each app keeps working on this Mac.", comment: "Approval group: what blocking breaks"),
                        symbol: "arrow.triangle.2.circlepath.icloud",
                        members: ["cloudd", "cksharingmanagementd", "icloudwebd", "biomesyncd", "safaribookmarkssyncagent", "contactsd", "calaccessd", "remindd",
                                  "siriactionsd", "screentimeagent"]),
        ApprovalFeature(id: "find-my", title: String(localized: "Find My", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Reports where this Mac is, so you can find, lock or erase it.", comment: "Approval group summary"),
                        breaks: String(localized: "A lost Mac can’t be located or locked while it’s blocked. Little data.", comment: "Approval group: what blocking breaks"),
                        symbol: "location.circle", members: ["findmydeviced"]),
        ApprovalFeature(id: "messages-facetime", title: String(localized: "Messages and FaceTime", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "iMessage, FaceTime and phone calls through your iPhone.", comment: "Approval group summary"),
                        breaks: String(localized: "Messages and calls on this Mac stop until it’s allowed.", comment: "Approval group: what blocking breaks"),
                        symbol: "message", members: ["imagent", "identityservicesd", "callservicesd", "avconferenced"]),
        ApprovalFeature(id: "push", title: String(localized: "Push notifications", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "One quiet connection to Apple that every app’s notifications arrive through.", comment: "Approval group summary"),
                        breaks: String(localized: "No app gets notifications, and iMessage and Find My stop. Uses very little data.", comment: "Approval group: what blocking breaks"),
                        symbol: "bell", members: ["apsd"]),
        ApprovalFeature(id: "siri", title: String(localized: "Siri and suggestions", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Siri, Spotlight and Safari suggestions, and Look Up.", comment: "Approval group summary"),
                        breaks: String(localized: "Siri and online suggestions stop; searching files on this Mac still works.", comment: "Approval group: what blocking breaks"),
                        symbol: "sparkle.magnifyingglass", members: ["assistantd", "parsecd", "siriknowledged", "suggestd"]),
        ApprovalFeature(id: "apple-intelligence", title: String(localized: "Apple Intelligence", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Writing tools, summaries and requests sent to Apple’s Private Cloud Compute.", comment: "Approval group summary"),
                        breaks: String(localized: "Features that need Apple’s servers stop; ones that run on this Mac keep working.", comment: "Approval group: what blocking breaks"),
                        symbol: "apple.intelligence", members: ["generativeexperiencesd", "privatecloudcomputed", "intelligenceplatformd"]),
        ApprovalFeature(id: "app-store-media", title: String(localized: "App Store, Music and TV", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "App downloads and updates, your media library, Apple News and the account behind them.", comment: "Approval group summary"),
                        breaks: String(localized: "App Store downloads and streaming stop; apps already installed still open.", comment: "Approval group: what blocking breaks"),
                        symbol: "bag", members: ["appstoreagent", "amsaccountsd", "amplibraryagent", "itunescloudd", "newsd", "managedappdistributiond", "adprivacyd"]),
        ApprovalFeature(id: "macos-updates", title: String(localized: "macOS updates and downloads", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "macOS updates, security fixes, and system downloads such as dictation and fonts.", comment: "Approval group summary"),
                        breaks: String(localized: "Updates and security fixes wait. Safe to hold on mobile data for a while; allow them on Wi-Fi.", comment: "Approval group: what blocking breaks"),
                        symbol: "arrow.down.circle", members: ["softwareupdated", "mobileassetd", "assetcache"]),
        ApprovalFeature(id: "diagnostics", title: String(localized: "Diagnostics and analytics", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Crash reports, usage analytics and ad privacy reports sent to Apple.", comment: "Approval group summary"),
                        breaks: String(localized: "Nothing you use. Apple gets fewer reports.", comment: "Approval group: what blocking breaks"),
                        symbol: "chart.bar", members: ["analyticsd", "cloudtelemetryd", "diagnosticspushd", "reportcrash"]),
        ApprovalFeature(id: "nearby", title: String(localized: "AirDrop, Handoff and AirPlay", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Finds and talks to your other Apple devices nearby.", comment: "Approval group summary"),
                        breaks: String(localized: "AirDrop, Handoff, Universal Clipboard and AirPlay stop. Mostly local traffic.", comment: "Approval group: what blocking breaks"),
                        symbol: "dot.radiowaves.left.and.right", members: ["sharingd", "rapportd", "wifip2pd", "airplayxpchelper", "remotepairingd"]),
        ApprovalFeature(id: "maps-location", title: String(localized: "Maps and location", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Finds where this Mac is for the apps you allowed, and syncs Maps.", comment: "Approval group summary"),
                        breaks: String(localized: "Maps, weather and time zone by location get less accurate.", comment: "Approval group: what blocking breaks"),
                        symbol: "map", members: ["locationd", "routined", "mapspushd", "mapssyncd"]),
        ApprovalFeature(id: "home-wallet", title: String(localized: "Home and Wallet", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "HomeKit accessories, Apple Pay and Wallet passes.", comment: "Approval group summary"),
                        breaks: String(localized: "Home control from this Mac and Apple Pay stop.", comment: "Approval group: what blocking breaks"),
                        symbol: "house", members: ["homed", "passd"]),
        ApprovalFeature(id: "sharing-servers", title: String(localized: "File and screen sharing", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Lets other computers reach this Mac’s shared folders, screen or Remote Login.", comment: "Approval group summary"),
                        breaks: String(localized: "Other computers can’t connect to this Mac. Nothing changes for you on mobile data.", comment: "Approval group: what blocking breaks"),
                        symbol: "rectangle.on.rectangle", members: ["smbd", "netbiosd", "screensharingd", "sshd"]),
        ApprovalFeature(id: "macos-core", title: String(localized: "Core macOS networking and security", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Wi-Fi, DNS, the clock, Wi-Fi sign-in pages, VPNs, certificate and malware checks, and sign-in to your Apple Account.", comment: "Approval group summary"),
                        breaks: String(localized: "Websites, VPNs, Wi-Fi sign-in and app launches fail in confusing ways. Keep it allowed.", comment: "Approval group: what blocking breaks"),
                        symbol: "gearshape.2",
                        members: ["airportd", "configd", "mdnsresponder", "captiveagent", "nesessionmanager", "timed", "trustd", "syspolicyd", "xprotectd", "akd",
                                  "networkserviceproxy", "symptomsd", "fileproviderd", "nsurlsessiond", "webkit-networking", "controlcenter", "chronod"]),
        ApprovalFeature(id: "device-management", title: String(localized: "Device management", comment: "Approval group: a macOS feature"),
                        summary: String(localized: "Your organisation’s management of this Mac, and Classroom.", comment: "Approval group summary"),
                        breaks: String(localized: "Your organisation may lock you out of work apps. Ask your IT team first.", comment: "Approval group: what blocking breaks"),
                        symbol: "building.2", members: ["mdmclient", "studentd"]),
    ]

    private static let bySlug: [String: ApprovalFeature] = {
        var map: [String: ApprovalFeature] = [:]
        for feature in all { for slug in feature.members { map[slug] = feature } }
        return map
    }()
    public static func feature(for slug: String) -> ApprovalFeature? { bySlug[slug] }
    public static func feature(id: String) -> ApprovalFeature? { all.first { $0.id == id } }
}

/// The waiting apps as a person decides about them: one row per feature or per app, however many processes ask.
public struct ApprovalGroup: Identifiable, Sendable, Equatable {
    public enum Section: Int, Sendable, Comparable, CaseIterable {
        /// macOS or the Mac's security needs it.
        case needed
        /// Blocking breaks nothing you rely on.
        case safe
        /// Blocking stops a feature you may use.
        case yourCall
        /// Not in Kilobat's list.
        case unknown
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .needed: String(localized: "Keep allowed", comment: "Approval window section: macOS needs these")
            case .safe: String(localized: "Safe to block", comment: "Approval window section")
            case .yourCall: String(localized: "Your call", comment: "Approval window section: blocking stops a feature you may use")
            case .unknown: String(localized: "Not in Kilobat’s list", comment: "Approval window section: no built-in description")
            }
        }
        public var key: String {
            switch self { case .needed: "needed"; case .safe: "safe"; case .yourCall: "your-call"; case .unknown: "unknown" }
        }
    }

    /// "feature:<id>", "owner:<bundle ID>" or the app's own rule key.
    public let id: String
    public let title: String
    public let summary: String?
    public let breaks: String?
    public let verdict: ExplainerVerdict?
    public let feature: ApprovalFeature?
    /// Part of macOS, which Allow Apple software lets through.
    public let apple: Bool
    /// The app bundle the processes belong to, for its icon and an owner rule.
    public let bundlePath: String?
    public let ownerBundleID: String?
    public var members: [PendingApproval]
    public var section: Section {
        switch verdict { case .avoid: .needed; case .safe: .safe; case .caution: .yourCall; case nil: .unknown }
    }
    public var requests: Int { members.reduce(0) { $0 + $1.requests } }

    /// Every rule key a lasting answer saves: the processes that asked, every process the feature is known to run,
    /// and the owning app, whose helpers follow it later too.
    public func ruleKeys(explainer: Explainer) -> [String] {
        var keys = members.map(\.app)
        if let feature {
            for slug in feature.members { keys += explainer.process(slug: slug)?.ids ?? [] }
        }
        if let ownerBundleID, !apple { keys.append(ProfileRuleIdentity.owner(ownerBundleID)) }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }
}

public enum ApprovalGrouping {
    /// Software Apple ships with macOS, as the approval sees it: a valid signature by Apple's own certificate and no
    /// developer Team ID.
    public static func isApple(_ approval: PendingApproval) -> Bool {
        guard approval.signatureValid, approval.team == nil else { return false }
        if approval.signer == "Software Signing" || approval.signer?.hasPrefix("Apple") == true { return true }
        let path = approval.path ?? ""
        return approval.app.hasPrefix("com.apple.") && (path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/Library/Apple/"))
    }

    /// Prompts about apps (not about one new site), grouped: features first by what macOS needs, then apps.
    public static func groups(_ pending: [PendingApproval], explainer: Explainer = .shared, displayName: (String) -> String = { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }) -> [ApprovalGroup] {
        var order: [String] = []
        var built: [String: ApprovalGroup] = [:]
        for approval in pending where approval.site == nil {
            let apple = isApple(approval)
            let candidate = explainer.process(name: approval.process, path: approval.path, identifier: approval.app)
            // Never trust a built-in description or macOS feature on process name/identifier alone: Apple entries need
            // an Apple-anchored signature, and third-party entries need a valid developer-signed binary.
            let known: ExplainerProcess? = candidate.flatMap { entry in
                if ApprovalFeatures.feature(for: entry.slug) != nil || entry.maker == "Apple" || entry.ids.contains(where: { $0.hasPrefix("com.apple.") }) {
                    return apple ? entry : nil
                }
                return approval.signatureValid && approval.team != nil ? entry : nil
            }
            let bundle = approval.path.flatMap(ProcessOwnership.outerApplication(in:))
            let id: String, group: ApprovalGroup
            if apple, let known, let feature = ApprovalFeatures.feature(for: known.slug) {
                id = "feature:" + feature.id
                group = ApprovalGroup(id: id, title: feature.title, summary: feature.summary, breaks: feature.breaks, verdict: nil, feature: feature,
                                      apple: apple, bundlePath: nil, ownerBundleID: nil, members: [])
            } else if let bundle, !apple, let owner = ProfileRuleIdentity.bundleID(at: bundle) {
                id = "owner:" + owner
                group = ApprovalGroup(id: id, title: displayName(bundle), summary: known?.summary, breaks: known?.block, verdict: known?.verdict, feature: nil,
                                      apple: false, bundlePath: bundle, ownerBundleID: owner, members: [])
            } else {
                id = approval.app
                group = ApprovalGroup(id: id, title: known?.name ?? (bundle.map(displayName) ?? approval.process), summary: known?.summary, breaks: known?.block,
                                      verdict: known?.verdict, feature: nil, apple: apple, bundlePath: bundle, ownerBundleID: nil, members: [])
            }
            if built[id] == nil { built[id] = group; order.append(id) }
            built[id]?.members.append(approval)
        }
        // A feature is safe to block only when every process in it is, and needed only when every one is (or it's the
        // core of macOS); anything mixed is the person's call, with the feature's own words on what stops.
        let groups = order.compactMap { id -> ApprovalGroup? in
            guard var group = built[id] else { return nil }
            if let feature = group.feature {
                let verdicts = feature.members.compactMap { explainer.process(slug: $0)?.verdict }
                let verdict: ExplainerVerdict? = feature.id == "macos-core" ? .avoid : verdicts.isEmpty ? nil
                    : verdicts.allSatisfy { $0 == .safe } ? .safe : verdicts.allSatisfy { $0 == .avoid } ? .avoid : .caution
                group = ApprovalGroup(id: group.id, title: group.title, summary: group.summary, breaks: group.breaks, verdict: verdict, feature: feature,
                                      apple: group.members.allSatisfy(isApple), bundlePath: nil, ownerBundleID: nil, members: group.members)
            }
            return group
        }
        return groups.sorted { ($0.section, -$0.requests) < ($1.section, -$1.requests) }
    }
}

/// What to paste into an AI agent that has Kilobat's MCP server: short, because the server gives it the details and
/// the rules for deciding.
public enum AgentPrompt {
    public static func approvals(waiting: Int, profile: String) -> String {
        String(localized: """
        Kilobat, my Mac's firewall, is asking whether \(waiting) apps and services may connect, in my \(profile) profile. Use Kilobat's MCP server: call get_approval_guide first, then list_approvals, and help me decide. Explain in plain words what each one is and what stops working if I block it, suggest an answer for each, and ask me before you allow or block anything.
        """, comment: "Prompt copied for the user's AI agent; a count and a profile name")
    }

    public static func troubleshoot(profile: String) -> String {
        String(localized: """
        Something on my Mac isn't working, and Kilobat, my Mac's firewall, may be blocking it. My profile is \(profile). Use Kilobat's MCP server: call get_approval_guide first, then list_blocked_connections and list_rules, find what Kilobat blocked that could cause it, explain it in plain words, and ask me before you allow anything.
        """, comment: "Prompt copied for the user's AI agent when something stopped working; a profile name")
    }
}

/// The rules an agent follows when it helps someone answer Kilobat's prompts, returned by MCP's get_approval_guide.
/// English, as the rest of the MCP server: the agent rewords it in the user's language.
public enum ApprovalGuide {
    public static let text = """
    You are helping someone who is not an expert decide which apps may use the network. Be brief and plain.
    1. Start from the user's goal. If there is none, ask one question (what must keep working, and is data expensive right now?) and save the answer with set_profile_goal.
    2. Work group by group, never process by process. Each group's `apps` are answered together: call decide_approval once per app id in it.
    3. keep-allowed: macOS needs these (networking, certificates, sign-in). Recommend allowing them. If many are `apple`, suggest set_new_app_mode allow_apple on instead, which covers all of macOS at once.
    4. safe: blocking breaks nothing the user relies on (analytics, crash reports, file sharing servers). Recommend blocking.
    5. your-call: say in one line what stops working (`breaks`) and recommend based on the goal. On expensive mobile data, iCloud Photos, macOS updates, the App Store and cloud backup are the big users; Push notifications, Find My and iCloud Keychain use very little.
    6. unknown: call explain_connection with the app id, look at the signer and path. An app the user installed and named in their goal: allow. Unsigned or unfamiliar code: block. Otherwise ask.
    7. Show the user your proposal as a short list (allow / block, one reason each) and wait for their yes before deciding. A block applies at once; an allow opens a confirmation in Kilobat's window that the user clicks.
    8. Prefer `duration` forever for clear cases and `hour` when unsure, so a wrong guess fixes itself.
    If something stopped working: list_blocked_connections shows what Kilobat blocked and when; match it to the app the user named, explain, and with their yes allow it with set_app_rule (or decide_approval if it is waiting).
    """
}

@MainActor extension FilterController {
    /// Answers every process in a group. A lasting answer also saves rules for the feature's other known processes and
    /// the owning app, so they don't ask later; once only releases what's waiting. Returns the rule keys saved.
    @discardableResult
    public func decide(_ group: ApprovalGroup, allowed: Bool, duration: ApprovalDuration, store: TrafficStore, automatic: Bool = false, explainer: Explainer = .shared) -> [String] {
        let waiting = Set(group.members.map(\.app))
        for member in group.members { decide(member, allowed: allowed, duration: duration, store: store) }
        guard duration != .once else { return [] }
        let keys = group.ruleKeys(explainer: explainer)
        let extraKeys = keys.filter { !waiting.contains($0) }
        if !extraKeys.isEmpty {
            // Batch all extra rule writes into a single preferences mutation instead of N disk saves + N filter syncs.
            let teamsBlocked = allowed ? TeamsRuleEnforcement.blockedAppSet() : []
            var prefs = store.preferences
            let profileKey = prefs.profile.rawValue
            let expires = Date().addingTimeInterval(60 * 60)
            var changed = false
            for key in extraKeys where !teamsBlocked.contains(key) {
                changed = true
                if duration == .hour {
                    var temp = prefs.temporaryRules ?? [:]
                    temp["\(profileKey)|\(key)"] = TemporaryRule(allowed: allowed, expires: expires)
                    prefs.temporaryRules = temp
                } else {
                    prefs.saveAppRule(key, allowed: allowed, profile: profileKey, automatic: automatic)
                    let temporaryKey = "\(profileKey)|\(key)"
                    if !automatic || !key.hasPrefix("owner:") || prefs.temporaryRules?[temporaryKey]?.allowed != false {
                        prefs.temporaryRules?.removeValue(forKey: temporaryKey)
                    }
                }
            }
            if changed { store.preferences = prefs }
        }
        return keys
    }
}
