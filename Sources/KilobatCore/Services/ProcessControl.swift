import Foundation
import AppKit
import Darwin

public struct ProcessSelection: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let started: String
}
public enum ProcessControl {
    public static func inspect(pid: Int32) async throws -> ProcessSelection {
        guard pid > 1, pid != getpid() else { throw DiagnosticError(String(localized: "This process cannot be stopped from Kilobat.")) }
        // Direct kernel proc_pidinfo + proc_pidpath lookup (~0.02 ms) instead of spawning /bin/ps.
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else {
            throw DiagnosticError(String(localized: "Process has exited or belongs to another user."))
        }
        let comm = withUnsafePointer(to: &info.pbi_comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
        }
        let name = ProcessOwnership.executablePath(pid: pid) ?? comm
        guard !name.isEmpty else { throw DiagnosticError(String(localized: "Process has exited or belongs to another user.")) }
        let started = "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec)"
        return ProcessSelection(pid: pid, name: name, started: started)
    }
    @MainActor public static func terminate(_ selected: ProcessSelection, force: Bool) async throws {
        let current = try await inspect(pid: selected.pid)
        guard current.started == selected.started, current.name == selected.name else { throw DiagnosticError(String(localized: "Process identity changed. Refresh before trying again.")) }
        if let app = NSRunningApplication(processIdentifier: selected.pid) {
            guard force ? app.forceTerminate() : app.terminate() else { throw DiagnosticError(String(localized: "The application declined to quit.")) }
        } else {
            guard kill(selected.pid, force ? SIGKILL : SIGTERM) == 0 else { throw DiagnosticError(String(cString: strerror(errno))) }
        }
    }
}
