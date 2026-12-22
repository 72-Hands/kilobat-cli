import Foundation

public enum AwakeRule: String, Codable, CaseIterable, Identifiable, Sendable {
    case app, wifi, ssh, display, process, schedule
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .app: String(localized: "While an app is running")
        case .wifi: String(localized: "On Wi-Fi")
        case .ssh: String(localized: "During SSH sessions")
        case .display: String(localized: "With an external display")
        case .process: String(localized: "While a process is busy")
        case .schedule: String(localized: "Schedule")
        }
    }
}

public struct AwakeInputs: Sendable, Equatable {
    public var appIDs: Set<String>
    public var network: String?
    public var ssh: Bool
    public var display: Bool
    public var busyProcess: String?
    public init(appIDs: Set<String> = [], network: String? = nil, ssh: Bool = false, display: Bool = false, busyProcess: String? = nil) {
        self.appIDs = appIDs
        self.network = network
        self.ssh = ssh
        self.display = display
        self.busyProcess = busyProcess
    }
}

public struct AwakeAutomation: Codable, Equatable, Sendable {
    public var enabled: Set<AwakeRule> = []
    public var appID = ""
    public var appName = ""
    public var network = ""
    public var process = ""
    public var days: Set<Int> = [2, 3, 4, 5, 6]
    public var start = 540
    public var end = 1020
    public var floor = 0
    public var reminder = false
    public var separateScreen = false
    public var agentScreen = false
    public var downloadScreen = false
    public var automaticScreen = false
    public init() {}

    public func matches(_ input: AwakeInputs, at date: Date, calendar: Calendar = .current) -> [AwakeRule] {
        AwakeRule.allCases.filter { rule in
            guard enabled.contains(rule) else { return false }
            switch rule {
            case .app: return !appID.isEmpty && input.appIDs.contains(appID)
            case .wifi: return !network.isEmpty && input.network == network
            case .ssh: return input.ssh
            case .display: return input.display
            case .process: return !process.isEmpty && input.busyProcess == process
            case .schedule:
                guard start != end else { return false }
                let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
                guard let day = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return false }
                let time = hour * 60 + minute
                if time < end && end < start { return days.contains(day == 1 ? 7 : day - 1) }
                return days.contains(day) && time >= start && (start > end || time < end)
            }
        }
    }
}
