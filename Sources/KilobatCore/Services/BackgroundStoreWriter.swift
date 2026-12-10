import Foundation
import os

/// Serial off-main-thread JSON persistence queue shared across KilobatCore stores.
/// Stores capture value snapshots on MainActor and enqueue encoding + atomic writes here,
/// keeping MainActor free of synchronous JSON serialization and APFS atomic-write stalls.
/// Call `flush()` during app termination to guarantee all queued writes reach disk.
public enum BackgroundStoreWriter {
    private static let queue = DispatchQueue(label: "co.seifi.kilobat.store-writer", qos: .utility)
    private static let pendingByPath = OSAllocatedUnfairLock<[String: UUID]>(initialState: [:])

    /// Schedules a custom encoder closure to produce Data and atomically write it off MainActor.
    /// Rapid writes to the same `url` coalesce so stale intermediate snapshots are skipped.
    public static func schedule(
        to url: URL,
        permissions: Int? = nil,
        createDirectory: Bool = true,
        onError: (@Sendable (Error) -> Void)? = nil,
        encode: @escaping @Sendable () throws -> Data
    ) {
        let path = url.path
        let ticket = UUID()
        pendingByPath.withLock { $0[path] = ticket }
        queue.async {
            guard pendingByPath.withLock({ $0[path] == ticket }) else { return }
            defer {
                pendingByPath.withLock { pending in
                    if pending[path] == ticket { pending.removeValue(forKey: path) }
                }
            }
            do {
                if createDirectory {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
                let data = try encode()
                let stillLatest = pendingByPath.withLock { $0[path] == ticket }
                guard stillLatest else { return }
                try data.write(to: url, options: .atomic)
                if let permissions {
                    try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
                }
            } catch {
                onError?(error)
            }
        }
    }

    /// Waits for all queued writes to finish. Called on `applicationWillTerminate` / `shutdown()`.
    public static func flush() {
        queue.sync {}
    }
}
