import AppKit
import Foundation

/// Lets the CLI read what only the running app can see. macOS hides Wi-Fi names from processes
/// without Location permission, and the filter state lives in the app, so the CLI asks the app.
/// A request carries a whitelisted action name and a reply ID; the few actions that take arguments check them.
public enum AppRelay {
    public static let appBundleID = "co.seifi.kilobat"
    public static let actions: Set<String> = ["scan", "connection", "approvals", "decide", "agent", "bluetooth", "bluetooth-audio", "lid", "updaters", "power", "uploads", "household", "nodes", "stream", "router", "verdict", "local-reach", "casting", "cloud-gaming", "history", "connection-log"]
    /// An action may carry arguments after a `|`, such as `decide|allow|com.example.App`.
    static func known(_ action: String) -> Bool { actions.contains(String(action.prefix { $0 != "|" })) }
    static let request = Notification.Name("co.seifi.kilobat.relay.request")
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kilobat/relay")
    }

    public static var appRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID).isEmpty }

    /// Asks the running app and waits for its reply. Returns nil when the app is not running or does not answer in time.
    /// Writes the action into the user-only (0700) relay directory so sandboxed apps cannot forge requests and
    /// arguments are never broadcast in cleartext over DistributedNotificationCenter.
    public static func ask(_ action: String, timeout: Duration = .seconds(8)) async -> Data? {
        guard known(action), appRunning else { return nil }
        let id = UUID().uuidString
        let requestFile = directory.appendingPathComponent("req-" + id + ".txt")
        let reply = directory.appendingPathComponent(id + ".json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(action.utf8).write(to: requestFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: requestFile.path)
        } catch { return nil }
        defer { try? FileManager.default.removeItem(at: requestFile) }
        DistributedNotificationCenter.default().postNotificationName(request, object: id, userInfo: nil, deliverImmediately: true)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let data = try? Data(contentsOf: reply) {
                try? FileManager.default.removeItem(at: reply)
                return data
            }
            // Agent hooks wait for this, so the reply is checked often.
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    private static func pruneStaleFiles(olderThan age: TimeInterval = 60) {
        let fm = FileManager.default, cutoff = Date().addingTimeInterval(-age)
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files {
            if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// App side: answers requests with `handler`, which returns JSON for an action.
    @MainActor public static func serve(_ handler: @escaping @MainActor (String) async -> Data?) -> NSObjectProtocol {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Replies the CLI gave up on.
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: file) }
        return DistributedNotificationCenter.default().addObserver(forName: request, object: nil, queue: .main) { note in
            guard let object = note.object as? String, let id = UUID(uuidString: object) else { return }
            let requestFile = directory.appendingPathComponent("req-" + id.uuidString + ".txt")
            guard let raw = try? Data(contentsOf: requestFile), raw.count <= 65_536 else { return }
            try? FileManager.default.removeItem(at: requestFile)
            let action = String(decoding: raw, as: UTF8.self)
            guard known(action) else { return }
            Task { @MainActor in
                pruneStaleFiles()
                guard let data = await handler(action) else { return }
                let file = directory.appendingPathComponent(id.uuidString + ".json")
                try? data.write(to: file, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }
}
