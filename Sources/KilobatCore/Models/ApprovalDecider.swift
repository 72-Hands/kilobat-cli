import Foundation

/// Answering the approval window on the person's behalf, from their goal for the profile. Kilobat's own rules decide
/// first. What they leave goes to a decision model, which returns how likely each answer is rather than text, so
/// Kilobat acts only when it's sure enough and leaves the rest to the person: Jev or OpenAI's GPT-6 Luna through
/// OpenRouter's Decisions API with the person's own key, or Apple's on-device model, which nothing leaves.
public enum DeciderProvider: String, CaseIterable, Sendable, Codable {
    case jev, luna, apple
    public static let key = "decider.provider"
    public var title: String {
        switch self {
        case .apple: String(localized: "Apple Intelligence, on this Mac", comment: "Auto-decide provider")
        case .jev: String(localized: "Jev decision model", comment: "Auto-decide provider: TypeSafe's Jev through OpenRouter")
        case .luna: String(localized: "GPT-6 Luna decisions", comment: "Auto-decide provider: OpenAI's decision model through OpenRouter")
        }
    }
    /// Whether what's asked leaves this Mac.
    public var sendsData: Bool { self != .apple }
    /// Jev and Luna share one OpenRouter key.
    public var needsKey: Bool { self != .apple }
    public static let openRouterAccount = "openrouter"
    /// The model OpenRouter's Decisions API is asked for.
    public var model: String {
        switch self { case .apple: "on-device"; case .jev: "~typesafe/jev-latest"; case .luna: "openai/gpt-6-luna-decisions" }
    }
    public static let decisionsURL = URL(string: "https://openrouter.ai/api/alpha/decisions")!
}

public struct DeciderVerdict: Codable, Sendable, Equatable {
    public enum Decision: String, Codable, Sendable { case allow, block, ask }
    public var decision: Decision
    /// One plain sentence, shown in Decided for you.
    public var reason: String
    public init(decision: Decision, reason: String) { self.decision = decision; self.reason = reason }
}

/// One answer Kilobat gave for the person, kept to review and undo.
public struct AutoDecision: Codable, Sendable, Equatable, Identifiable {
    public var id: String { group + "|" + profile }
    public let group: String
    public let title: String
    public let profile: String
    /// Raw profile identifier (`NetworkProfile.rawValue`), so reversing writes to the originating profile.
    public let profileID: String?
    public let allowed: Bool
    public let reason: String
    /// "rules" or the provider's raw value.
    public let by: String
    public let date: Date
    /// The rule keys it saved, to undo exactly what it did.
    public let keys: [String]
    public init(group: String, title: String, profile: String, profileID: String? = nil, allowed: Bool, reason: String, by: String, date: Date = Date(), keys: [String]) {
        self.group = group; self.title = title; self.profile = profile; self.profileID = profileID; self.allowed = allowed; self.reason = reason; self.by = by; self.date = date; self.keys = keys
    }
    public static let logKey = "decider.log"
    public static let maxLog = 200
}

public enum ApprovalDecider {
    /// What Kilobat decides without a model, or nil to ask one. Never allows code whose signature doesn't check out,
    /// and never answers what an agent asked to allow: the person confirms that.
    public static func rules(_ group: ApprovalGroup, requested: String?) -> DeciderVerdict? {
        if group.members.contains(where: { !$0.signatureValid }) {
            return DeciderVerdict(decision: .ask, reason: String(localized: "Its signature isn’t valid, so you decide.", comment: "Auto-decide reason"))
        }
        if let requested, group.members.contains(where: { $0.app == requested || $0.id == requested }) {
            return DeciderVerdict(decision: .ask, reason: String(localized: "An agent asked to allow it, so you confirm.", comment: "Auto-decide reason"))
        }
        if group.section == .needed, group.apple, group.members.allSatisfy(ApprovalGrouping.isApple) {
            return DeciderVerdict(decision: .allow, reason: String(localized: "macOS needs it to work.", comment: "Auto-decide reason"))
        }
        return nil
    }

    /// How sure a decision model must be before Kilobat acts on its own.
    public static let sureEnough = 0.85

    /// One request to a decision model for every group left: the goal as the shared state, and one allow-or-block
    /// question per group, keyed q0, q1… in order.
    public static func decisionsRequest(_ groups: [ApprovalGroup], goal: String, model: String) -> [String: Any] {
        var questions: [String: Any] = [:]
        for (index, group) in groups.enumerated() {
            questions["q\(index)"] = ["type": "choice", "instructions": "Should this be allowed to use the network?\n" + prompt(group),
                                      "criteria": ["allow": "It is something the goal needs, or macOS needs it to keep working.",
                                                   "block": "The goal says to avoid it, or nothing the person relies on needs it."]]
        }
        let state = "A firewall on someone's Mac asks whether apps may use the network. The person's goal, in their words: \"\(goal)\". A wrong block confuses people; a wrong allow costs data."
        return ["model": model, "state": state, "questions": questions]
    }

    /// The decision model's answers by group index: allow or block when it's at least `sureEnough`, otherwise left to
    /// the person.
    public static func parseDecisions(_ json: [String: Any], count: Int, sureEnough: Double = sureEnough) -> [Int: DeciderVerdict] {
        let answers = json["answers"] as? [String: Any] ?? [:]
        var verdicts: [Int: DeciderVerdict] = [:]
        for index in 0..<count {
            guard let answer = answers["q\(index)"] as? [String: Any], let choice = answer["choice"] as? String,
                  let probability = ((answer["probabilities"] as? [String: Any])?[choice] as? NSNumber)?.doubleValue else { continue }
            let percent = Int((probability * 100).rounded())
            if probability >= sureEnough, let decision = DeciderVerdict.Decision(rawValue: choice), decision != .ask {
                verdicts[index] = DeciderVerdict(decision: decision, reason: String(localized: "\(percent)% sure from your goal.", comment: "Decided for you: how sure the decision model was"))
            } else {
                verdicts[index] = DeciderVerdict(decision: .ask, reason: String(localized: "Only \(percent)% sure, so you decide.", comment: "Decided for you: the decision model wasn't sure enough"))
            }
        }
        return verdicts
    }

    public static func instructions(goal: String) -> String {
        """
        You decide whether apps on someone's Mac may use the network, for Kilobat, their firewall. Their goal, in their words:
        "\(goal)"
        For the app or macOS feature described, answer with one JSON object and nothing else:
        {"decision": "allow" | "block" | "ask", "reason": "<one short sentence in plain words for the user>"}
        Allow what their goal needs or what macOS needs to keep working. Block what their goal says to avoid, such as \
        background sync, updates or telemetry when they want to save data. Answer "ask" when you are not sure, when the \
        app is unfamiliar, or when blocking it could break something they rely on that the goal doesn't mention. \
        A wrong block confuses people; a wrong allow costs data. When in doubt, ask.
        """
    }

    /// Whether a model may allow this group on its own. Names, paths and hosts come from the app asking, so an app
    /// could word them to talk a model into allowing it: a model may block anything, but allow only what Kilobat itself
    /// recognises (a macOS feature, Apple's own software, an app in its database). Everything else comes to the person.
    public static func mayAutoAllow(_ group: ApprovalGroup) -> Bool {
        guard group.members.allSatisfy(\.signatureValid) else { return false }
        if group.apple { return group.members.allSatisfy(ApprovalGrouping.isApple) }
        return group.verdict != nil && group.members.allSatisfy { $0.team != nil }
    }

    /// A path without the person's account name: /Users/name/… becomes ~/….
    static func homeless(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 3, parts[1] == "Users" else { return path }
        return "~/" + parts.dropFirst(3).joined(separator: "/")
    }

    /// Text the app asking controls, made safe to quote: one line, no quotes or braces, and short.
    static func clean(_ text: String, max: Int = 80) -> String {
        let flat = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !"\"{}[]<>`".unicodeScalars.contains($0) }
        return String(String(String.UnicodeScalarView(flat)).prefix(max))
    }

    /// The facts about one group, as plain lines. Kilobat's own words (title, summary, verdict) as they are; anything
    /// the app chose itself (process names, path, hosts, developer) cleaned and marked as reported by the app.
    public static func prompt(_ group: ApprovalGroup) -> String {
        var lines = ["Name: \(group.feature != nil || group.verdict != nil ? group.title : clean(group.title))"]
        lines.append(group.apple ? "Part of macOS, signed by Apple." : "Developer (from its signature): \(clean(group.members.first.map { DeveloperName.name(signer: $0.signer, team: $0.team) } ?? "unknown"))")
        if !mayAutoAllow(group) { lines.append("Kilobat doesn't recognise it.") }
        if let verdict = group.verdict { lines.append("Kilobat's verdict: \(verdict.rawValue) (safe = blocking breaks nothing, caution = stops a feature, avoid = macOS needs it)") }
        if let summary = group.summary { lines.append("What it is: \(summary)") }
        if let breaks = group.breaks { lines.append("If blocked: \(breaks)") }
        lines.append("Process names reported by the app: " + group.members.prefix(8).map { clean($0.process, max: 48) }.joined(separator: ", "))
        if let path = group.members.first?.path { lines.append("Path: \(clean(homeless(path), max: 160))") }
        let hosts = Array(Set(group.members.flatMap(\.destinations).compactMap { $0.host ?? $0.address })).sorted().prefix(5).map { clean($0, max: 80) }
        if !hosts.isEmpty { lines.append("Wants to reach: " + hosts.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    /// The model's answer, from the first JSON object in its text; nil when there's none or it doesn't decide.
    public static func parse(_ text: String) -> DeciderVerdict? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let verdict = try? JSONDecoder().decode(DeciderVerdict.self, from: Data(text[start...end].utf8)) else { return nil }
        let reason = verdict.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeciderVerdict(decision: verdict.decision, reason: String(reason.prefix(200)))
    }
}

/// The one question the approval window asks before a long run of apps: what matters most right now. Each answer is a
/// goal in plain words, saved for the profile and editable in Settings.
public enum ApprovalGoalPreset: String, CaseIterable, Sendable {
    case saveData, workOnly, noTelemetry
    public var title: String {
        switch self {
        case .saveData: String(localized: "Save mobile data", comment: "Approval window goal choice")
        case .workOnly: String(localized: "Keep only my work apps", comment: "Approval window goal choice")
        case .noTelemetry: String(localized: "Block trackers and telemetry", comment: "Approval window goal choice")
        }
    }
    /// What it means in practice, in one line under the choice.
    public var detail: String {
        switch self {
        case .saveData: String(localized: "Block sync, updates and telemetry. Keep work apps and messages.", comment: "Approval window goal choice detail")
        case .workOnly: String(localized: "Block everything except your work apps and what macOS needs.", comment: "Approval window goal choice detail")
        case .noTelemetry: String(localized: "Allow your apps. Block analytics, crash reports and ads.", comment: "Approval window goal choice detail")
        }
    }
    public var symbol: String {
        switch self { case .saveData: "antenna.radiowaves.left.and.right"; case .workOnly: "briefcase"; case .noTelemetry: "eye.slash" }
    }
    /// What's saved as the goal, in the person's voice.
    public var goal: String {
        switch self {
        case .saveData: String(localized: "I’m on expensive mobile data. Keep my work apps and messages working; block background sync, updates and telemetry.", comment: "Saved goal for the Save mobile data choice")
        case .workOnly: String(localized: "Only the apps I work with should connect. Block everything else that macOS doesn’t need.", comment: "Saved goal for the Keep only my work apps choice")
        case .noTelemetry: String(localized: "Allow the apps I use. Block analytics, telemetry, crash reports and ads.", comment: "Saved goal for the Block trackers and telemetry choice")
        }
    }
}
