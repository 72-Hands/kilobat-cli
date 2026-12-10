import Foundation
import SystemConfiguration

/// Tells when the default route or a VPN tunnel changes, the moment macOS records it, so the connection status doesn't
/// wait for the next periodic check.
public final class RouteWatch: @unchecked Sendable {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private weak var owner: RouteWatch?
        private var active = true
        init(_ owner: RouteWatch) { self.owner = owner }
        func invalidate() { lock.withLock { active = false; owner = nil } }
        func fire() {
            let callback: (@Sendable () -> Void)? = lock.withLock {
                guard active else { return nil }
                return owner?.onChange
            }
            callback?()
        }
    }

    private let lock = NSLock()
    private var store: SCDynamicStore?
    private var box: Box?
    private let onChange: @Sendable () -> Void
    private let keys: [String], patterns: [String]
    /// The system proxy's key, for a watcher that only cares when the proxy settings change.
    public static let proxyKeys = ["State:/Network/Global/Proxies"]
    public init(keys: [String] = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"],
                // A tunnel's own address changes when a VPN moves to another server, with the default route staying on it.
                patterns: [String] = ["State:/Network/Interface/(utun|ipsec|ppp)[0-9]+/IPv4"],
                onChange: @escaping @Sendable () -> Void) { self.keys = keys; self.patterns = patterns; self.onChange = onChange }

    var monitoring: Bool { lock.withLock { store != nil } }

    public func start() {
        lock.lock()
        guard store == nil else { lock.unlock(); return }
        let box = Box(self)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().fire()
        }
        let created: SCDynamicStore? = withExtendedLifetime(box) {
            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(box).toOpaque(),
                retain: { pointer in
                    UnsafeRawPointer(Unmanaged<Box>.fromOpaque(pointer).retain().toOpaque())
                },
                release: { pointer in
                    Unmanaged<Box>.fromOpaque(pointer).release()
                },
                copyDescription: nil
            )
            return SCDynamicStoreCreate(nil, "Kilobat route watch" as CFString, callback, &context)
        }
        guard let created else {
            box.invalidate()
            lock.unlock()
            return
        }
        guard SCDynamicStoreSetNotificationKeys(created, keys as CFArray, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(created, .main) else {
            SCDynamicStoreSetNotificationKeys(created, nil, nil)
            SCDynamicStoreSetDispatchQueue(created, nil)
            box.invalidate()
            lock.unlock()
            return
        }
        self.box = box
        store = created
        lock.unlock()
    }

    public func stop() {
        let (current, currentBox): (SCDynamicStore?, Box?) = lock.withLock {
            let existing = (store, box)
            store = nil; box = nil
            return existing
        }
        currentBox?.invalidate()
        guard let current else { return }
        SCDynamicStoreSetNotificationKeys(current, nil, nil)
        SCDynamicStoreSetDispatchQueue(current, nil)
    }

    deinit {
        stop()
    }
}
