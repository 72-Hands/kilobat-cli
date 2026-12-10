import Foundation
import Darwin

/// Timings for a Mac whose traffic goes through a proxy's TUN (mihomo, sing-box, Surge). Ping is no reading there: the
/// proxy's own network stack answers or drops ICMP and finishes TCP handshakes on the Mac. So the path apps use is timed
/// over HTTPS, where the reply has to come back through the proxy, and the line on its own with TCP handshakes bound to
/// the physical interface (IP_BOUND_IF, as the leak test does), which go around the tunnel.
public enum PathProbe {
    /// Cloudflare's trace page: a few hundred bytes, already what the public-address lookup asks.
    public static let httpsURL = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    /// Public addresses for the direct timing, one of them reachable in each region: Cloudflare, Google, Quad9, AliDNS.
    public static let directTargets4 = ["1.1.1.1", "8.8.8.8", "9.9.9.9", "223.5.5.5"]

    /// `count` HTTPS requests in a row on one connection, each timed from the request leaving to the first byte back,
    /// so the handshakes don't count. Loss is the share of requests that failed. About 2 KB in all.
    public static func https(count: Int = 4, url: URL = httpsURL, timeout: Double = 4) async -> PingResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout; configuration.timeoutIntervalForResource = timeout + 1
        configuration.httpShouldSetCookies = false; configuration.urlCache = nil; configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var samples: [Double] = [], failed = 0
        for index in 0..<count {
            let timing = Timing()
            var request = URLRequest(url: url); request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (_, response) = try await session.data(for: request, delegate: timing)
                guard (response as? HTTPURLResponse).map({ (200..<500).contains($0.statusCode) }) == true, let ms = timing.milliseconds else { failed += 1; continue }
                samples.append(ms)
            } catch {
                failed += 1
                // The first request failing is enough: the rest would only wait out their timeouts.
                if index == 0 { failed = count; break }
            }
        }
        return PingResult(host: url.host ?? "https", samples: samples, lossPercent: Double(failed) / Double(count) * 100)
    }

    private final class Timing: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var value: Double?
        var milliseconds: Double? { lock.lock(); defer { lock.unlock() }; return value }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let last = metrics.transactionMetrics.last, let sent = last.requestStartDate, let first = last.responseStartDate else { return }
            lock.lock(); value = first.timeIntervalSince(sent) * 1000; lock.unlock()
        }
    }

    /// TCP handshakes on 443 to each target, bound to `interface`, `rounds` times; the target with the lowest median
    /// stands for the line. Nil when none answered.
    public static func direct(interface: String, targets: [String] = directTargets4, rounds: Int = 3) async -> PingResult? {
        var results: [String: [Double]] = [:]
        for _ in 0..<rounds {
            await withTaskGroup(of: (String, Double?).self) { group in
                for host in targets { group.addTask { (host, connect(host: host, port: 443, interface: interface, timeout: 2)) } }
                for await (host, ms) in group { if let ms { results[host, default: []].append(ms) } }
            }
        }
        func median(_ values: [Double]) -> Double { let sorted = values.sorted(); return sorted[sorted.count / 2] }
        guard let best = results.filter({ !$0.value.isEmpty }).min(by: { median($0.value) < median($1.value) }) else { return nil }
        return PingResult(host: best.key, samples: best.value, lossPercent: Double(rounds - best.value.count) / Double(rounds) * 100)
    }

    /// One TCP handshake to an address on `port`, bound to `interface` when given: milliseconds, or nil when it didn't
    /// connect within `timeout`. The connection is closed at once; nothing is sent.
    public static func connect(host: String, port: UInt16, interface: String?, timeout: Double) -> Double? {
        guard let bytes = AddressRange.parse(host) else { return nil }
        let v6 = bytes.count == 16
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        if let interface {
            var index = if_nametoindex(interface)
            guard index != 0 else { return nil }
            let bound = v6 ? setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
                           : setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
            guard bound == 0 else { return nil }
        }
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1 else { return nil }
        let started = DispatchTime.now()
        var result: Int32
        if v6 {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); address.sin6_family = sa_family_t(AF_INET6); address.sin6_port = port.bigEndian
            withUnsafeMutableBytes(of: &address.sin6_addr) { $0.copyBytes(from: bytes) }
            result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian
            withUnsafeMutableBytes(of: &address.sin_addr) { $0.copyBytes(from: bytes) }
            result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { return nil }
            var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&poller, 1, Int32(timeout * 1000)) == 1 else { return nil }
            var error: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { return nil }
        }
        return Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
    }

    /// What the proxy hop adds: HTTPS through the tunnel against the line's own round trip. Nil without both, or when
    /// the difference is too small to mention.
    public static func added(https: PingResult?, direct: PingResult?) -> Double? {
        guard let through = https?.average, let line = direct?.average else { return nil }
        let added = through - line
        return added >= 20 ? added : nil
    }
}
