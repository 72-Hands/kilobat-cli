import Darwin
import Foundation
import KilobatCore

enum CLIExit: Int32, CaseIterable {
    case success = 0, internalFailure = 1, usage = 2, incompatible = 3, permission = 4
    case unavailable = 5, deadline = 6, localIO = 7, conflict = 8, busy = 75, cancelled = 130

    var code: String {
        switch self {
        case .success: "success"
        case .internalFailure: "internal_error"
        case .usage: "invalid_usage"
        case .incompatible: "incompatible"
        case .permission: "permission_denied"
        case .unavailable: "unavailable"
        case .deadline: "deadline_exceeded"
        case .localIO: "local_io"
        case .conflict: "conflict"
        case .busy: "busy"
        case .cancelled: "cancelled"
        }
    }

    var retryable: Bool { self == .unavailable || self == .busy }
}

struct CLIError: LocalizedError {
    let message: String
    let status: CLIExit
    let code: String
    let hint: String?
    let retryAfter: Int?

    init(_ message: String, status: CLIExit = .usage, code: String? = nil, hint: String? = nil, retryAfter: Int? = nil) {
        self.message = message
        self.status = status
        self.code = code ?? status.code
        self.hint = hint
        self.retryAfter = retryAfter
    }

    var errorDescription: String? { message }

    static func typed(_ error: Error) -> CLIError {
        if let failure = error as? CLIError { return failure }
        if error is CancellationError { return CLIError("Cancelled.", status: .cancelled) }
        if error is WiFiScanBusy {
            return CLIError(error.localizedDescription, status: .busy, retryAfter: 5)
        }
        if error is SpeedTestFailure || error is WiFiJoinError {
            return CLIError(error.localizedDescription, status: .unavailable)
        }
        let underlying = error as NSError
        if underlying.domain == NSURLErrorDomain {
            switch underlying.code {
            case NSURLErrorTimedOut: return CLIError(error.localizedDescription, status: .deadline)
            case NSURLErrorCancelled: return CLIError(error.localizedDescription, status: .cancelled)
            default: return CLIError(error.localizedDescription, status: .unavailable)
            }
        }
        if underlying.domain == NSPOSIXErrorDomain {
            let status: CLIExit
            switch Int32(underlying.code) {
            case EACCES, EPERM: status = .permission
            case EBUSY, EAGAIN: status = .busy
            case ETIMEDOUT: status = .deadline
            case ECANCELED: status = .cancelled
            default: status = .localIO
            }
            return CLIError(error.localizedDescription, status: status)
        }
        if underlying.domain == NSCocoaErrorDomain, (0..<1024).contains(underlying.code) {
            return CLIError(error.localizedDescription, status: .localIO)
        }
        return CLIError(error.localizedDescription, status: .internalFailure)
    }

    func diagnostic(command: String, status: Int32) -> String {
        let details = fields(command: command)
        let title = message.hasPrefix("Unknown command '") ? "Unknown command" :
            self.status == .usage ? "Invalid usage" : "Command failed"
        return Terminal.diagnostic.error(title: title, message: details["message"] as? String ?? "",
                                         suggestion: details["try"] as? String ?? "kilobat --help",
                                         code: code, status: status)
    }

    func fields(command: String) -> [String: Any] {
        var fields: [String: Any] = [
            "code": code, "message": Terminal.oneLine(message), "retryable": status.retryable,
            "try": hint ?? (status == .usage ? "kilobat \(command.isEmpty ? "" : command + " ")--help" : "kilobat doctor")
        ]
        if let retryAfter { fields["retry_after"] = retryAfter }
        return fields
    }
}

enum CLIFormat: String {
    case human, json, jsonl, legacy
}

/// Owns stdout for one CLI invocation. JSON payloads are passed as values or encoded data,
/// while human-only commands can supply a text result without printing around the envelope.
final class CLIOutput: @unchecked Sendable {
    @TaskLocal static var active: CLIOutput?
    let format: CLIFormat
    let command: String
    let options: CLIOptions
    private let lock = NSLock()
    private var text = ""
    private var payload: Any?
    private var writeError: Error?
    private var finished = false
    private var emitted = false
    private var progressShown = false
    private var startedOutput = false
    private var stepsOpen = false

    init(format: CLIFormat, command: String, options: CLIOptions) {
        self.format = format
        self.command = command
        self.options = options
    }

    static var streaming: Bool { active?.format == .jsonl }
    static var machine: Bool { active?.format == .json || streaming }

    static func text(_ value: String = "", terminator: String = "\n") {
        guard let output = active else { Swift.print(Terminal.render(value), terminator: terminator); return }
        output.lock.withLock {
            guard !output.finished else { return }
            output.startedOutput = true
            output.clearProgress()
            if output.format == .json || output.format == .jsonl {
                output.text += Terminal.render(value, styles: false) + terminator
            } else {
                if output.options.requestID != nil { output.text += Terminal.render(value, styles: false) + terminator }
                let line = Terminal.render(value)
                output.write(Data((line + terminator).utf8))
            }
        }
    }

    static func json(_ data: Data) {
        guard let output = active else { Swift.print(String(decoding: data, as: UTF8.self)); return }
        output.lock.withLock {
            guard !output.finished else { return }
            if output.format == .legacy || output.format == .human {
                if output.options.requestID != nil {
                    output.payload = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                }
                output.write(data + Data("\n".utf8))
                return
            }
            do {
                let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                if output.format == .jsonl && output.options.watch {
                    output.write(try envelope(command: output.command, value: value))
                    output.emitted = true
                } else {
                    output.payload = value
                }
            } catch { output.writeError = error }
        }
    }

    static func object(_ value: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        json(data)
    }

    static func diagnostic(_ line: String, essential: Bool = false) {
        guard essential || active?.options.quiet != true else { return }
        if let output = active {
            output.lock.withLock {
                output.clearProgress()
                output.startedOutput = true
                writeDiagnostic(line)
            }
        } else {
            writeDiagnostic(line)
        }
    }

    static func stepLine(_ line: String, replacing rows: Int = 0, open: Bool = false) {
        guard let output = active else { return }
        output.lock.withLock {
            guard !output.finished else { return }
            output.clearProgress()
            output.startedOutput = true
            output.stepsOpen = open
            // Only our own cursor controls bypass terminal text sanitization.
            let clear = String(repeating: "\u{1b}[1A\r\u{1b}[2K", count: rows)
            let message = Terminal.render(line, diagnostic: true)
            try? FileHandle.standardError.write(contentsOf: Data((clear + message + "\n").utf8))
        }
    }

    private static func writeDiagnostic(_ line: String) {
        let message = Terminal.render(line, diagnostic: true)
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }

    /// One progress indicator for slow, interactive commands. Stop before showing their output.
    func progress() -> Task<Void, Never>? {
        guard format == .human, Terminal.interactive, isatty(STDERR_FILENO) == 1, !options.quiet else { return nil }
        return Task {
            do {
                try await Task.sleep(for: .seconds(1))
                var pending = true
                while !Task.isCancelled {
                    let marked = Terminal.dim(pending ? "○" : "●") + " Working…"
                    let line = "\r" + Terminal.render(marked, diagnostic: true) + "\u{1b}[K"
                    let keepGoing = lock.withLock {
                        guard !finished, !startedOutput else { return false }
                        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
                        progressShown = true
                        return true
                    }
                    guard keepGoing else { return }
                    pending.toggle()
                    try await Task.sleep(for: .milliseconds(300))
                }
            } catch {
                return
            }
        }
    }

    /// Called while holding the output lock.
    private func clearProgress() {
        if progressShown {
            try? FileHandle.standardError.write(contentsOf: Data("\r\u{1b}[K".utf8))
            progressShown = false
        }
    }

    static func envelope(command: String, value: Any?, failure: CLIError? = nil) throws -> Data {
        let result: [String: Any] = [
            "schema_version": 1, "command": command, "ok": failure == nil,
            "data": value ?? NSNull(), "error": failure.map { $0.fields(command: command) as Any } ?? NSNull(),
            "support_ref": NSNull()
        ]
        return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)
    }

    func finish(_ error: CLIError? = nil, legacyStatus: Int32? = nil) -> Int32 {
        lock.withLock {
            guard !finished else { return CLIExit.internalFailure.rawValue }
            finished = true
            clearProgress()
            if stepsOpen {
                Self.writeDiagnostic(Terminal.diagnostic.paint(.muted, Terminal.plain ? "|" : "└"))
            }
            var failure = error
            var value = resultValue()
            if let writeError {
                failure = CLIError(writeError.localizedDescription, status: .localIO)
            }
            if format == .json || format == .jsonl {
                do {
                    if failure == nil && (options.page || options.cursor != nil) {
                        value = try CLIPage.make(value, key: options.listKey, cursor: options.cursor, scope: options.pageScope)
                    }
                    if failure != nil || !emitted || value != nil {
                        try FileHandle.standardOutput.write(contentsOf: Self.envelope(command: command, value: value, failure: failure))
                    }
                } catch let problem as CLIError {
                    failure = problem
                    try? FileHandle.standardOutput.write(contentsOf: Self.envelope(command: command, value: nil, failure: problem))
                } catch {
                    failure = CLIError("Could not write the result.", status: .localIO)
                }
            }
            if let failure {
                let status = format == .legacy ? legacyStatus ?? failure.status.rawValue : failure.status.rawValue
                Self.writeDiagnostic(failure.diagnostic(command: command, status: status))
                return status
            }
            return legacyStatus ?? CLIExit.success.rawValue
        }
    }

    func replay(_ value: Any?) throws {
        guard let value, !(value is NSNull) else { return }
        if format == .human || format == .legacy, let result = value as? [String: Any], let text = result["text"] as? String {
            Self.text(text)
        } else {
            try Self.object(value)
        }
    }

    func result() -> Any? {
        lock.withLock { resultValue() }
    }

    private func resultValue() -> Any? {
        if let payload { return payload }
        return text.isEmpty ? nil : ["text": text.trimmingCharacters(in: .newlines)]
    }

    private func write(_ data: Data) {
        guard writeError == nil else { return }
        do { try FileHandle.standardOutput.write(contentsOf: data) }
        catch { writeError = error }
    }
}
