import CryptoKit
import Darwin
import Foundation

enum CLIPage {
    private struct Cursor: Codable {
        let scope: String
        let revision: String
        let offset: Int
    }

    static func make(_ value: Any?, key: String?, cursor: String?, scope: String) throws -> Any? {
        var object = value as? [String: Any] ?? [:]
        let field = value is [Any] ? "items" : (key.flatMap { $0.isEmpty ? nil : $0 } ?? "items")
        let rows = value as? [Any] ?? object[field] as? [Any]
        guard let rows else {
            if cursor != nil { throw CLIError("This result cannot be paged with --cursor.") }
            if value is [String: Any] { object["next_cursor"] = NSNull(); return object }
            return value
        }
        let revision = try digest(rows)
        var offset = 0
        if let cursor {
            guard cursor.count <= 4096, let data = Data(base64Encoded: cursor),
                  let point = try? JSONDecoder().decode(Cursor.self, from: data),
                  point.scope == scope, point.offset >= 0 else {
                throw CLIError("This cursor is invalid for these arguments. Start again without --cursor.")
            }
            guard point.revision == revision, point.offset <= rows.count else {
                throw CLIError("The list changed since the cursor was issued.", status: .conflict,
                               code: "stale_cursor", hint: "kilobat --help")
            }
            offset = point.offset
        }
        let end = min(offset + 100, rows.count)
        object[field] = Array(rows[offset..<end])
        if end < rows.count {
            let next = Cursor(scope: scope, revision: revision, offset: end)
            object["next_cursor"] = try JSONEncoder().encode(next).base64EncodedString()
        } else {
            object["next_cursor"] = NSNull()
        }
        return object
    }
}

func digest(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

enum CLIPaths {
    static var config: URL { directory(override: "KILOBAT_CONFIG_DIR", xdg: "XDG_CONFIG_HOME", fallback: ".config") }
    static var state: URL { directory(xdg: "XDG_STATE_HOME", fallback: ".local/state") }
    static var cache: URL { directory(xdg: "XDG_CACHE_HOME", fallback: ".cache") }

    private static func directory(override: String? = nil, xdg: String, fallback: String) -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let override, let path = environment[override], !path.isEmpty { return URL(fileURLWithPath: path) }
        if let path = environment[xdg], path.hasPrefix("/") { return URL(fileURLWithPath: path).appendingPathComponent("kilobat") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(fallback).appendingPathComponent("kilobat")
    }
}

/// A pending receipt is written before a local action. If the process loses power or its deadline
/// while applying it, another invocation reports unknown outcome instead of applying it again.
final class CLIRequest {
    private let descriptor: Int32
    private let receipt: URL
    private let identity: [String: Any]
    private let command: String
    let replay: [String: Any]?

    @MainActor init(id: String, command: String, args: [String], report: WiFiCLI.SupportReportInvocation? = nil,
                    state: URL = CLIPaths.state) throws {
        guard !id.isEmpty, id.utf8.count <= 128 else { throw CLIError("--request-id needs 1 to 128 bytes.") }
        let root = state.appendingPathComponent("requests", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw CLIError("The request directory must be owned by you with mode 0700.", status: .localIO)
        }
        let file = root.appendingPathComponent(try digest(id))
        let fd = open(file.path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CLIError("Could not open the request lock.", status: .localIO) }
        var ready = false
        defer { if !ready { close(fd) } }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            throw code == EWOULDBLOCK ? CLIError("This request is running.", status: .busy, retryAfter: 1) :
                CLIError("Could not lock the request receipt.", status: .localIO)
        }
        let legacyFingerprint = try digest([command] + args)
        let export = report?.exportIdentity
        let fingerprint = try export.map { try digest([command, "export-v1"] + $0) } ?? legacyFingerprint
        var identity: [String: Any] = ["fingerprint": fingerprint]
        if export != nil { identity["exportVersion"] = 1 }
        let conflict = CLIError("This request ID was used for different arguments.", status: .conflict,
                                code: "request_id_conflict", hint: "kilobat \(command) --help")
        let unknown = CLIError("The previous attempt has an unknown outcome.", status: .deadline,
                               code: "outcome_unknown", hint: "kilobat doctor")
        if FileManager.default.fileExists(atPath: file.path) {
            guard let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                  let savedFingerprint = saved["fingerprint"] as? String else {
                throw CLIError("The request receipt is unreadable.", status: .localIO)
            }
            let status = saved["status"] as? NSNumber
            if saved["exportVersion"] != nil {
                guard saved["exportVersion"] as? Int == 1 else { throw unknown }
                guard export != nil, savedFingerprint == fingerprint else { throw conflict }
            } else {
                if export != nil, status == nil { throw unknown }
                guard savedFingerprint == legacyFingerprint else { throw conflict }
                if let report, let destination = report.destination {
                    // Old receipts prove a destination only through a successful structured result.
                    guard status?.int32Value == CLIExit.success.rawValue,
                          let result = saved["result"] as? [String: Any],
                          result["format"] as? String == report.format,
                          let path = result["path"] as? String, path.hasPrefix("/") else { throw unknown }
                    guard path == destination.path, !report.exportJSON else { throw conflict }
                }
            }
            guard status != nil else { throw unknown }
            replay = saved
        } else {
            try Self.save(identity, at: file)
            replay = nil
        }
        descriptor = fd
        receipt = file
        self.identity = identity
        self.command = command
        ready = true
    }

    deinit { close(descriptor) }

    func complete(result: Any?, failure: CLIError?) throws {
        var value = identity
        value["status"] = failure?.status.rawValue ?? 0
        value["result"] = result ?? NSNull()
        if let failure {
            value["error"] = failure.fields(command: command)
        }
        try Self.save(value, at: receipt)
    }

    private static func save(_ value: [String: Any], at file: URL) throws {
        // The CLI sets an owner-only umask before opening any receipt files.
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        try data.write(to: file, options: .atomic)
    }
}
