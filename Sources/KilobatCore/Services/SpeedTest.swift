import Foundation

public struct SpeedTestUpdate: Sendable {
    public enum Phase: String, Sendable { case latency, download, upload, complete }
    public let phase: Phase
    public let fraction: Double
    public let megabits: Double?
    public let bytes: Int
    public var baseline: PingResult? = nil
}

/// Why a speed test ended without a result, as far as the person needs to know.
public enum SpeedTestFailureKind: Equatable, Sendable { case offline, serverUnreachable, interrupted, cancelled }

/// What the test server itself answered wrong, typed so the classifier doesn't read message text.
enum SpeedTestServerError: LocalizedError, Equatable {
    case badSize
    case http(Int)
    var errorDescription: String? {
        switch self {
        case .badSize: String(localized: "The server returned an unexpected transfer size. Test discarded.")
        case .http(let status): String(localized: "The test server returned HTTP \(status). Try again.")
        }
    }
}

public enum SpeedTest {
    /// The URL errors that, with the internet working, mean this one server can't be reached (or was blocked on the way).
    static let unreachableCodes: Set<URLError.Code> = [.cannotFindHost, .cannotConnectToHost, .timedOut, .networkConnectionLost, .secureConnectionFailed, .dnsLookupFailed]

    /// Whether a failed test is the connection, the test server, or a drop partway. Rules, in order:
    /// 1. Cancelled (`CancellationError`, `URLError.cancelled`): `.cancelled`.
    /// 2. Any bytes moved: `.interrupted`. A slow link that moved bytes is a number or a drop, never "server unreachable".
    /// 3. Internet known down: `.offline`.
    /// 4. Internet known up and a connect/DNS/TLS/timeout `URLError`, a bad transfer size or an HTTP status: `.serverUnreachable`.
    /// 5. Internet known up, anything else: `.interrupted`.
    /// 6. Internet unknown: `.offline`; never `.serverUnreachable`, since nothing shows the rest of the internet works.
    /// `internetReachable` must come from checks that don't use the test host.
    public static func failureKind(error: any Error, internetReachable: Bool?, bytesTransferred: Int) -> SpeedTestFailureKind {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        if bytesTransferred > 0 { return .interrupted }
        guard internetReachable == true else { return .offline }
        if let error = error as? URLError { return unreachableCodes.contains(error.code) ? .serverUnreachable : .interrupted }
        return error is SpeedTestServerError ? .serverUnreachable : .interrupted
    }

    /// The plain line for a failure the person can act on or stop worrying about; nil to show the error itself.
    public static func failureMessage(_ kind: SpeedTestFailureKind) -> String? {
        switch kind {
        case .serverUnreachable: String(localized: "Kilobat’s speed test server (Cloudflare) can’t be reached from this network. Your connection itself is working.", comment: "Speed test failure: the test server is blocked or down while other sites answer")
        case .offline: String(localized: "The connection is down, so the speed test couldn’t run.", comment: "Speed test failure: no internet")
        case .interrupted, .cancelled: nil
        }
    }

    /// Connections the parallel test opens at once.
    public static let parallelStreams = 4

    public static func preferredStreams(in defaults: UserDefaults) -> Int {
        defaults.object(forKey: "speedStreams") as? Int == 1 ? 1 : parallelStreams
    }

    /// Bounded to 64 MB down + 16 MB up, shared across streams. Short tests explicitly report inconclusive bloat.
    /// `streams` 1 is one HTTPS request at a time; more open that many at once, as most speed-test sites do.
    public static func run(maximumBytes: Int = 80_000_000, streams: Int = 1, updates: @escaping @Sendable (SpeedTestUpdate) -> Void = { _ in }, progress: @escaping @Sendable (String) -> Void) async throws -> SpeedTestResult {
        let streams = min(max(streams, 1), 8)
        updates(SpeedTestUpdate(phase: .latency, fraction: 0, megabits: nil, bytes: 0))
        progress(String(localized: "Measuring idle latency…"))
        async let exit = ExitPath.current()
        async let radio = DiagnosticProbe().radio()
        let baseline = await DiagnosticProbe.ping("1.1.1.1", count: 5)
        try Task.checkCancellation()
        updates(SpeedTestUpdate(phase: .latency, fraction: 1, megabits: nil, bytes: 0, baseline: baseline))
        var context = SpeedTestContext(exit: await exit, radio: await radio)
        if !IPv6Probe.hasIPv4Route() { context.noIPv4Route = true }
        let before = InterfaceCounters.read()
        try Task.checkCancellation()
        progress(streams == 1 ? String(localized: "Measuring download and loaded latency…") : String(localized: "Measuring download over \(streams) connections and loaded latency…"))
        // Stop loaded-latency ping immediately when the transfer ends instead of waiting out all 20 packets (~5s tail).
        let downPing = Task { await DiagnosticProbe.ping("1.1.1.1", count: 20) }
        let down: (bytes: Int, seconds: Double, dataCenter: String?)
        do {
            down = try await transfer(upload: false, cap: max(1, maximumBytes * 4 / 5), streams: streams, updates: updates)
        } catch {
            downPing.cancel()
            throw error
        }
        downPing.cancel()
        let downloadLoaded = trim(await downPing.value, duration: down.seconds)
        try Task.checkCancellation()
        progress(streams == 1 ? String(localized: "Measuring upload and loaded latency…") : String(localized: "Measuring upload over \(streams) connections and loaded latency…"))
        let upPing = Task { await DiagnosticProbe.ping("1.1.1.1", count: 20) }
        let up: (bytes: Int, seconds: Double, dataCenter: String?)
        do {
            up = try await transfer(upload: true, cap: max(1, maximumBytes / 5), streams: streams, downloadRate: Double(down.bytes) / down.seconds, updates: updates)
        } catch {
            upPing.cancel()
            throw error
        }
        upPing.cancel()
        let uploadLoaded = trim(await upPing.value, duration: up.seconds)
        updates(SpeedTestUpdate(phase: .complete, fraction: 1, megabits: nil, bytes: down.bytes + up.bytes))
        if let before, let after = InterfaceCounters.read() { context.otherBytes = otherBytes(before: before, after: after, test: down.bytes + up.bytes) }
        var result = SpeedTestResult(date: Date(), downloadMbps: Double(down.bytes) * 8 / down.seconds / 1_000_000,
                                     uploadMbps: Double(up.bytes) * 8 / up.seconds / 1_000_000,
                                     baseline: baseline, downloadLoaded: downloadLoaded, uploadLoaded: uploadLoaded,
                                     downloadSeconds: down.seconds, uploadSeconds: up.seconds,
                                     transferredBytes: down.bytes + up.bytes)
        result.streams = streams
        result.server = (down.dataCenter ?? up.dataCenter).map { "Cloudflare " + $0 } ?? "Cloudflare"
        result.context = context
        return result
    }

    /// Upload alone, in Mbps: up to eight seconds and `maximumBytes`, for the check before going live.
    public static func upload(maximumBytes: Int, streams: Int = 1) async throws -> Double {
        let up = try await transfer(upload: true, cap: max(1, maximumBytes), streams: min(max(streams, 1), 8), updates: { _ in })
        guard up.bytes > 0 else { throw DiagnosticError(String(localized: "The upload test sent nothing.")) }
        return Double(up.bytes) * 8 / up.seconds / 1_000_000
    }

    /// Download alone, in Mbps: up to `seconds` and `maximumBytes`, for the Bluetooth and AirDrop comparison.
    public static func download(maximumBytes: Int, seconds: Double = 8, streams: Int = 1) async throws -> Double {
        let down = try await transfer(upload: false, cap: max(1, maximumBytes), streams: min(max(streams, 1), 8), seconds: seconds, updates: { _ in })
        guard down.bytes > 0 else { throw DiagnosticError(String(localized: "The download test received nothing.")) }
        return Double(down.bytes) * 8 / down.seconds / 1_000_000
    }

    /// The smallest request an upload starts with on a link known to be slow.
    static let smallestChunk = 8_000
    /// The first request's size for each stream. An upload after a slow download starts with about a quarter second
    /// of the download's rate, so it can finish inside the time limit even where upload is far slower than download.
    static func firstChunk(upload: Bool, streams: Int, downloadBytesPerSecond: Double?) -> Int {
        if !upload { return 2_000_000 }
        let usual = max(64_000, 128_000 / max(1, streams))
        guard upload, let rate = downloadBytesPerSecond, rate > 0 else { return usual }
        return min(usual, max(smallestChunk, Int(rate * 0.25)))
    }
    /// What a request that ran out of time counts for. A download's bytes arrived and are measured; an upload's
    /// progress is what the system buffered, not what reached the server, so it counts nothing.
    static func timedOutBytes(upload: Bool, moved: Int, wanted: Int) -> Int {
        upload ? 0 : min(max(0, moved), wanted)
    }

    /// What the network ports carried during the test beyond the test itself. Physical ports only, so a VPN's tunnel isn't counted twice.
    static func otherBytes(before: [String: ByteCount], after: [String: ByteCount], test: Int) -> Int {
        let moved = after.reduce(UInt64(0)) { total, entry in
            guard InterfaceCounters.physical(entry.key, scope: "external", wifi: []), let start = before[entry.key] else { return total }
            return total + (entry.value - start).total
        }
        return max(0, Int(clamping: moved) - test)
    }

    /// "8a1b2c3d4e5f6789-FRA" → "FRA".
    static func dataCenter(_ ray: String) -> String? {
        guard let dash = ray.lastIndex(of: "-") else { return nil }
        let code = ray[ray.index(after: dash)...]
        return code.count == 3 && code.allSatisfy(\.isLetter) ? code.uppercased() : nil
    }

    /// How Kilobat's test measures, and why another speed test can show a different number.
    public static func method(streams: Int?) -> String {
        let how = (streams ?? 1) > 1
            ? String(localized: "\(streams!) HTTPS connections at once to Cloudflare’s nearest data center, 8 seconds each way and at most 80 MB in all.")
            : String(localized: "One HTTPS connection at a time to Cloudflare’s nearest data center, 8 seconds each way and at most 80 MB.")
        return how + " " + String(localized: "Latency is a ping to 1.1.1.1 before and during the transfers.")
    }
    public static let otherTests = String(localized: "Speedtest by Ookla, fast.com and macOS’s networkQuality open several connections at once, pick their own servers and run until the speed settles, so on fast or distant links they usually show more than one connection gets. One connection is closer to what a single download gets; several are closer to what the link can carry. Run both here to see how much that matters on your connection.")

    private static func trim(_ ping: PingResult, duration: Double) -> PingResult {
        guard let offsets = ping.sampleOffsets, offsets.count == ping.samples.count else {
            return PingResult(host: ping.host, samples: [], lossPercent: nil)
        }
        let samples = zip(ping.samples, offsets).filter { latency, offset in offset + latency / 1000 <= duration }.map(\.0)
        return PingResult(host: ping.host, samples: samples, lossPercent: nil)
    }

    /// The streams share one byte budget and one progress total.
    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var reserved = 0
        private var completed = 0
        private var inFlight: [Int: Int] = [:]
        let cap: Int
        init(cap: Int) { self.cap = cap }
        /// Up to `wanted` bytes of what's left of the budget; nil once it's spent.
        func reserve(_ wanted: Int) -> Int? {
            lock.withLock {
                let count = min(wanted, cap - reserved)
                guard count > 0 else { return nil }
                reserved += count; return count
            }
        }
        func progress(_ stream: Int, _ bytes: Int) -> Int { lock.withLock { inFlight[stream] = bytes; return completed + inFlight.values.reduce(0, +) } }
        func complete(_ stream: Int, _ bytes: Int) { lock.withLock { inFlight[stream] = 0; completed += bytes } }
    }

    /// Shared immutable payload reused across upload chunks instead of allocating fresh 1 MB Data buffers per POST.
    private static let uploadPayload = Data(repeating: 0xA5, count: 1_000_000)
    private static func uploadBody(count: Int) -> Data {
        count <= uploadPayload.count ? uploadPayload.prefix(count) : Data(repeating: 0xA5, count: count)
    }

    private static func transfer(upload: Bool, cap: Int, streams: Int, seconds limit: Double = 8, downloadRate: Double? = nil, updates: @escaping @Sendable (SpeedTestUpdate) -> Void) async throws -> (bytes: Int, seconds: Double, dataCenter: String?) {
        let sampler = SpeedSampler(), tally = Tally(cap: cap)
        let start = Date()
        let phase: SpeedTestUpdate.Phase = upload ? .upload : .download
        updates(SpeedTestUpdate(phase: phase, fraction: 0, megabits: nil, bytes: 0))
        let (bytes, dataCenter) = try await withThrowingTaskGroup(of: (Int, String?, URLError?).self) { group in
            for stream in 0..<streams {
                group.addTask {
                    let transport = SpeedTransfer()
                    let deadline = DispatchWorkItem { transport.expire() }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, limit - Date().timeIntervalSince(start)), execute: deadline)
                    defer { deadline.cancel(); transport.close() }
                    let first = firstChunk(upload: upload, streams: streams, downloadBytesPerSecond: downloadRate)
                    var bytes = 0, chunk = min(first, max(1, cap / streams)), timedOut: URLError?
                    while Date().timeIntervalSince(start) < limit, let count = tally.reserve(chunk) {
                        try Task.checkCancellation()
                        let url = URL(string: "https://speed.cloudflare.com/\(upload ? "__up" : "__down?bytes=\(count)&nonce=\(UUID().uuidString)")")!
                        var request = URLRequest(url: url)
                        request.cachePolicy = .reloadIgnoringLocalCacheData
                        request.timeoutInterval = 10
                        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                        if upload {
                            request.httpMethod = "POST"
                            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                        }
                        let received: Int
                        do {
                            received = try await transport.request(request, body: upload ? uploadBody(count: count) : nil) { current in
                                let total = tally.progress(stream, current)
                                if let rate = sampler.sample(bytes: total) {
                                    let fraction = min(0.99, max(Date().timeIntervalSince(start) / limit, Double(total) / Double(cap)))
                                    updates(SpeedTestUpdate(phase: phase, fraction: fraction, megabits: rate, bytes: total))
                                }
                            }
                        } catch let error as URLError where error.code == .timedOut || (error.code == .cancelled && !Task.isCancelled) {
                            // A link too slow for this request: count what a download did bring, and stop this stream here.
                            let partial = timedOutBytes(upload: upload, moved: transport.moved, wanted: count)
                            tally.complete(stream, partial)
                            bytes += partial
                            timedOut = URLError(.timedOut)
                            break
                        }
                        guard received == count else { throw SpeedTestServerError.badSize }
                        tally.complete(stream, received)
                        bytes += received
                        let elapsed = max(0.001, Date().timeIntervalSince(start))
                        chunk = min(upload ? 1_000_000 : 4_000_000, max(upload ? min(first, 64_000) : first, Int(Double(bytes) / elapsed * 0.5)))
                    }
                    return (bytes, transport.dataCenter, timedOut)
                }
            }
            var total = 0, dataCenter: String?, failure: URLError?
            for try await (bytes, center, timedOut) in group { total += bytes; dataCenter = dataCenter ?? center; failure = failure ?? timedOut }
            guard total > 0 else { throw failure ?? URLError(.timedOut) }
            return (total, dataCenter)
        }
        let seconds = max(0.001, Date().timeIntervalSince(start))
        updates(SpeedTestUpdate(phase: phase, fraction: 1, megabits: Double(bytes) * 8 / seconds / 1_000_000, bytes: bytes))
        return (bytes, seconds, dataCenter)
    }
}
