import Foundation
import Darwin
import Network
import os
import Testing
@testable import KilobatCore

/// Regression tests for the KilobatCore reliability, concurrency, and networking audit fixes.
struct CoreReliabilityAuditTests {
    // MARK: - Local HTTP test helper

    private final class LoopbackHTTPServer: @unchecked Sendable {
        struct Request: Sendable {
            let raw: String
        }
        private final class State: @unchecked Sendable {
            private let lock = NSLock()
            var recorded: [Request] = []
            var connections: [NWConnection] = []
            func addConnection(_ connection: NWConnection) { lock.withLock { connections.append(connection) } }
            func record(_ request: Request) { lock.withLock { recorded.append(request) } }
            var requests: [Request] { lock.withLock { recorded } }
            func cancelAll() {
                let active = lock.withLock { let all = connections; connections.removeAll(); return all }
                for connection in active { connection.cancel() }
            }
        }
        private let listener: NWListener
        private let queue = DispatchQueue(label: "co.seifi.kilobat.test-http")
        private let state = State()
        let port: UInt16

        var requests: [Request] { state.requests }

        init(handler: @escaping @Sendable (NWConnection, Request) -> Void) async throws {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: params)
            self.listener = listener
            let state = self.state
            let queue = self.queue
            let readyPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
                let once = OSAllocatedUnfairLock(initialState: false)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let resumed = once.withLock { done -> Bool in
                            guard !done else { return false }
                            done = true
                            return true
                        }
                        if resumed, let port = listener.port?.rawValue {
                            continuation.resume(returning: port)
                        }
                    case .failed(let error):
                        let resumed = once.withLock { done -> Bool in
                            guard !done else { return false }
                            done = true
                            return true
                        }
                        if resumed { continuation.resume(throwing: error) }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { connection in
                    state.addConnection(connection)
                    connection.start(queue: queue)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                        let raw = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                        let req = Request(raw: raw)
                        state.record(req)
                        handler(connection, req)
                    }
                }
                listener.start(queue: queue)
            }
            self.port = readyPort
        }

        func stop() {
            listener.cancel()
            state.cancelAll()
        }

        deinit { stop() }
    }

    // MARK: - 1. PingStream EOF, stderr nullDevice, deinit cleanup & CloudGamingStore guard

    @Test func pingStreamDrainsWithoutStderrDeadlockOrEOFSpin() async throws {
        // Write >64 KB to stderr (would block forever if stderr were an unread Pipe) and exit immediately after one line.
        let script = """
        echo '64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=12.5 ms'
        /usr/bin/perl -e 'print STDERR "E" x 131072'
        """
        let stream = PingStream(target: "test", start: Date(), resolve: { $0 }, command: { _ in ("/bin/sh", ["-c", script]) })
        await stream.start()
        // Wait briefly for the short-lived child to exit and deliver its stdout + EOF.
        for _ in 0..<40 {
            if await !stream.isRunning, !(await stream.current()).isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let samples = await stream.stop()
        #expect(await !stream.isRunning)
        #expect(samples.count == 1)
        #expect(samples.first?.ms == 12.5)
    }

    @Test func pingStreamDeinitTerminatesRunningProcess() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-ping-deinit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let script = "echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"

        var pid: Int32 = 0
        do {
            let stream = PingStream(target: "test", start: Date(), resolve: { $0 }, command: { _ in ("/bin/sh", ["-c", script]) })
            await stream.start()
            for _ in 0..<40 {
                if let text = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   let parsed = Int32(text), parsed > 0 {
                    pid = parsed
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(pid > 0)
            #expect(await stream.isRunning)
            // Intentionally drop `stream` without calling `stop()` to verify `deinit` cleanup.
        }

        var exited = false
        for _ in 0..<40 {
            if kill(pid, 0) != 0 && errno == ESRCH {
                exited = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        if !exited && pid > 0 { _ = kill(pid, SIGKILL) }
        #expect(exited)
    }

    // MARK: - 2. HouseholdStore malformed hello must not wedge pairing or leak TCP slot

    @MainActor @Test func householdStoreMalformedHelloDoesNotWedgePairing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-household-audit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HouseholdStore(directory: folder, keys: MemoryHouseholdKeys())
        store.network = { HouseholdNetwork(key: "home", name: "Home", home: true) }
        store.openPairing()
        #expect(store.pairable)

        let server = HouseholdServer(onConnection: { link in
            Task { @MainActor in await store.accept(link) }
        })
        try server.start(name: "audit-test", txt: [:], loopback: true)
        defer { server.stop() }
        let port = try #require(await server.ready())
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)))

        // 1. Send a malformed hello (invalid ID and invalid public key).
        let badLink = try await HouseholdConnection.connect(to: endpoint)
        try await badLink.send(HouseholdMessage(kind: .hello, id: "not-hex", name: "Bad", key: Data([1, 2, 3])))
        let badReply = try await badLink.receive(timeout: 30)
        #expect(badReply.kind == .cancel)
        #expect(badReply.reason == "malformed")
        badLink.cancel()

        // Allow accept's defer to settle.
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.pairing == nil)

        // 2. Send a self-ID hello (also fails immediately in responder.receive).
        let selfLink = try await HouseholdConnection.connect(to: endpoint)
        try await selfLink.send(HouseholdPairing.initiator(me: store.book.me, name: "Self").1)
        let selfReply = try await selfLink.receive(timeout: 30)
        #expect(selfReply.kind == .cancel)
        selfLink.cancel()

        try await Task.sleep(for: .milliseconds(100))
        #expect(store.pairing == nil)

        // 3. A subsequent valid hello must NOT be wedged (previously rejected as "busy" forever).
        let peerID = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3"
        let (initiator, validHello) = HouseholdPairing.initiator(me: peerID, name: "Peer Mac")
        _ = initiator
        let goodLink = try await HouseholdConnection.connect(to: endpoint)
        try await goodLink.send(validHello)
        let commit = try await goodLink.receive(timeout: 30)
        #expect(commit.kind == .commit)
        #expect(store.pairing?.phase == .connecting)
        store.cancelPairing()
        goodLink.cancel()
    }

    // MARK: - 3. ServiceSpeedTest.Download cancellation semantics

    @Test func serviceSpeedTestDownloadEarlyCancellationThrowsImmediately() async {
        let request = URLRequest(url: URL(string: "http://127.0.0.1:1/never")!)
        let task = Task { () throws -> ServiceSpeedTest.Download.Result in
            try await Task.sleep(for: .milliseconds(50))
            return try await ServiceSpeedTest.Download(cap: 1024, deadline: 5).run(request)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func serviceSpeedTestDownloadMidFlightCancellationThrowsCancellationError() async throws {
        let (sentChunk, signalSent) = AsyncStream<Void>.makeStream()
        let server = try await LoopbackHTTPServer { connection, _ in
            let header = "HTTP/1.1 200 OK\r\nContent-Length: 10000000\r\nContent-Type: application/octet-stream\r\n\r\n"
            let body = Data(repeating: 0x41, count: 4096)
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in
                signalSent.yield(())
            })
            // Intentionally keep the connection open without sending the rest.
        }
        defer { server.stop() }

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/stall")!)
        let task = Task {
            try await ServiceSpeedTest.Download(cap: 5_000_000, deadline: 10).run(request)
        }
        for await _ in sentChunk { break }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func serviceSpeedTestDownloadCapReachedSucceeds() async throws {
        let server = try await LoopbackHTTPServer { connection, _ in
            let body = Data(repeating: 0x42, count: 8192)
            let header = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nContent-Type: application/octet-stream\r\n\r\n"
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
        defer { server.stop() }

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/cap")!)
        let result = try await ServiceSpeedTest.Download(cap: 1024, deadline: 5).run(request)
        #expect(result.status == 200)
        #expect(result.bytes >= 1024)
    }

    // MARK: - 4. ForkWatcher deinit FD lifecycle & AgentProcessTree synchronized discovery

    @Test func forkWatcherDeinitAndAgentProcessTreeConcurrentAccess() async {
        // Repeatedly create, watch, and deallocate ForkWatchers so cancel-handler FD close runs cleanly.
        let myPID = getpid()
        for _ in 0..<8 {
            let watcher = ForkWatcher { _, _ in }
            watcher.watch([myPID])
        }

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let fakeSource = ProcessSource(
            all: { [100, 101, 102] },
            entry: { pid in
                switch pid {
                case 100: ProcessEntry(pid: 100, ppid: 1, name: "claude", start: start)
                case 101: ProcessEntry(pid: 101, ppid: 100, name: "zsh", start: start)
                case 102: ProcessEntry(pid: 102, ppid: 1, name: "Finder", start: start)
                default: nil
                }
            },
            children: { pid in pid == 100 ? [101] : [] },
            path: { pid in
                switch pid {
                case 100: "/opt/homebrew/bin/claude"
                case 101: "/bin/zsh"
                case 102: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
                default: nil
                }
            },
            arguments: { _ in nil },
            cwd: { _ in "/tmp" }
        )

        let tree = AgentProcessTree(source: fakeSource, watchForks: false)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    let t = start.addingTimeInterval(Double(i * 10))
                    tree.poll(now: t)
                    tree.discover(now: t.addingTimeInterval(6))
                    _ = tree.owner(pid: 101)
                    _ = tree.owner(pid: 102)
                }
            }
        }
        #expect(tree.discovered)
        #expect(tree.liveRoots.contains { $0.pid == 100 })
        #expect(tree.owner(pid: 101)?.root == AgentProcessTree.key(100, start))
        #expect(tree.owner(pid: 102) == nil)
    }

    // MARK: - 5. RouteWatch stop() and deinit safety

    @Test func routeWatchStopAndDeinitReleaseCleanly() {
        weak var weakWatch: RouteWatch?
        do {
            let watch = RouteWatch(keys: RouteWatch.proxyKeys, patterns: [], onChange: {})
            weakWatch = watch
            #expect(!watch.monitoring)
            watch.start()
            #expect(watch.monitoring)
            watch.stop()
            #expect(!watch.monitoring)
            // Restarting and letting deinit clean up must not retain `self`.
            watch.start()
            #expect(watch.monitoring)
        }
        #expect(weakWatch == nil)
    }

    // MARK: - 6. StarlinkProtocol grpcWeb & H2C.Reader hardening

    @Test func starlinkGrpcWebBlocksRedirectsAndCapsResponseSize() async throws {
        let targetServer = try await LoopbackHTTPServer { connection, _ in
            let body = Data(StarlinkWire.frame([1, 2, 3]))
            let response = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web+proto\r\nContent-Length: \(body.count)\r\n\r\n"
            connection.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { targetServer.stop() }

        let redirectServer = try await LoopbackHTTPServer { connection, _ in
            let response = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(targetServer.port)/SpaceX.API.Device.Device/Handle\r\nContent-Length: 0\r\n\r\n"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { redirectServer.stop() }

        let redirectURL = try #require(URL(string: "http://127.0.0.1:\(redirectServer.port)\(StarlinkWire.path)"))
        do {
            _ = try await StarlinkWire.grpcWeb([0xe2, 0x3e, 0], url: redirectURL, timeout: 3)
            Issue.record("Expected redirect to be rejected")
        } catch let failure as StarlinkWire.Failure {
            #expect(failure.message == "not grpc-web")
        }
        #expect(targetServer.requests.isEmpty)

        // Oversized response body must be rejected cleanly.
        let largeServer = try await LoopbackHTTPServer { connection, _ in
            let body = Data(repeating: 0x55, count: 4096)
            let response = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web+proto\r\nContent-Length: \(body.count)\r\n\r\n"
            connection.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { largeServer.stop() }

        let largeURL = try #require(URL(string: "http://127.0.0.1:\(largeServer.port)\(StarlinkWire.path)"))
        do {
            _ = try await StarlinkWire.grpcWeb([0xe2, 0x3e, 0], url: largeURL, timeout: 3, maxBytes: 1024)
            Issue.record("Expected oversized response to fail")
        } catch let failure as StarlinkWire.Failure {
            #expect(failure.message == "too large")
        }
    }

    @Test func starlinkH2CReaderEnforcesPingLengthAndSizeCaps() {
        // Valid 8-byte PING on stream 0 is ACKed.
        var okReader = H2C.Reader()
        let pingPayload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let ack = okReader.feed(H2C.frame(type: 6, flags: 0, stream: 0, payload: pingPayload))
        #expect(ack == H2C.frame(type: 6, flags: 1, stream: 0, payload: pingPayload))
        #expect(!okReader.failed && !okReader.ended)

        // Malformed PING with != 8 bytes must NOT be echoed and must fail the reader.
        var badLengthReader = H2C.Reader()
        let badLenReply = badLengthReader.feed(H2C.frame(type: 6, flags: 0, stream: 0, payload: [1, 2, 3, 4]))
        #expect(badLenReply.isEmpty && badLengthReader.failed && badLengthReader.ended)

        // Malformed PING on non-zero stream must NOT be echoed and must fail.
        var badStreamReader = H2C.Reader()
        let badStreamReply = badStreamReader.feed(H2C.frame(type: 6, flags: 0, stream: 1, payload: pingPayload))
        #expect(badStreamReply.isEmpty && badStreamReader.failed && badStreamReader.ended)

        // Frame header declaring > maxBufferBytes fails immediately without buffering.
        var hugeFrameReader = H2C.Reader()
        let hugeHeader: [UInt8] = [0x30, 0x00, 0x00, 0, 0, 0, 0, 0, 1] // 3 MB DATA frame header
        _ = hugeFrameReader.feed(hugeHeader)
        #expect(hugeFrameReader.failed && hugeFrameReader.ended && hugeFrameReader.buffer.isEmpty)

        // Accumulated DATA frames exceeding maxBodyBytes fail and clear body.
        var hugeBodyReader = H2C.Reader()
        let chunk = H2C.frame(type: 0, flags: 0, stream: 1, payload: [UInt8](repeating: 0x41, count: 512 * 1024))
        for _ in 0..<5 { _ = hugeBodyReader.feed(chunk) }
        #expect(hugeBodyReader.failed && hugeBodyReader.ended && hugeBodyReader.body.isEmpty && hugeBodyReader.message == nil)
    }

    // MARK: - 7. AgentConnector.writeJSON symlink permissions preservation

    @Test func agentConnectorWriteJSONPreservesSymlinkTargetPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-symlink-perm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appendingPathComponent("dotfiles-settings.json")
        try Data("{\"existing\": true}\n".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)

        let link = dir.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let updated = OrderedJSON.object([.init("existing", .bool(true)), .init("added", .number("1"))])
        try AgentConnector.writeJSON(updated, to: link)

        // Link itself must remain a symlink, and the target must keep 0600 (not the symlink's 0755).
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        let perms = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        let written = try String(contentsOf: target, encoding: .utf8)
        #expect(written.contains("\"added\": 1"))
    }

    // MARK: - 8. ClashAPI & ProxyEnvironment loopback validation, redirect blocking, and size cap

    @Test func clashAPIValidatesLoopbackControllers() async {
        #expect(ClashAPI.validatedController("127.0.0.1:9097") == "127.0.0.1:9097")
        #expect(ClashAPI.validatedController("localhost:9090") == "localhost:9090")
        #expect(ClashAPI.validatedController("[::1]:9097") == "[::1]:9097")

        for bad in [
            "evil.com:9090",
            "192.168.1.5:9090",
            "127.0.0.1@evil.com:9090",
            "127.0.0.1:9090/path",
            "127.0.0.1:9090?foo=bar",
            "127.0.0.1:9090#frag",
            "0.0.0.0.evil.com:9090",
            "127.0.0.1:0",
            "127.0.0.1:70000",
            "127.0.0.1",
            "http://127.0.0.1:9090",
        ] {
            #expect(ClashAPI.validatedController(bad) == nil, "Should reject \(bad)")
        }

        // ProxyEnvironment.clashSettings normalizes loopback shorthands and rejects non-loopback/injection.
        #expect(ProxyEnvironment.clashSettings("external-controller: :9090").controller == "127.0.0.1:9090")
        #expect(ProxyEnvironment.clashSettings("external-controller: 0.0.0.0:9097").controller == "127.0.0.1:9097")
        #expect(ProxyEnvironment.clashSettings("external-controller: [::]:9097").controller == "[::1]:9097")
        #expect(ProxyEnvironment.clashSettings("external-controller: evil.com:9097").controller == nil)
        #expect(ProxyEnvironment.clashSettings("external-controller: 0.0.0.0.evil.com:9097").controller == nil)
        #expect(ProxyEnvironment.clashSettings("external-controller: 127.0.0.1@evil.com:9097").controller == nil)

        // ClashAPI(client) refuses non-loopback controllers, and manual ClashAPI.request refuses them too.
        let remoteClient = ProxyEnvironment.Client(name: "Clash", running: true, controller: "evil.com:9090", secret: "secret")
        #expect(ClashAPI(remoteClient) == nil)
        await #expect(throws: DiagnosticError.self) {
            _ = try await ClashAPI(controller: "evil.com:9090", secret: "secret").request("/version")
        }
    }

    @Test func clashAPIBlocksRedirectsAndCapsResponseBody() async throws {
        let sinkServer = try await LoopbackHTTPServer { connection, _ in
            let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { sinkServer.stop() }

        let redirectServer = try await LoopbackHTTPServer { connection, _ in
            let response = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(sinkServer.port)/steal\r\nContent-Length: 0\r\n\r\n"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { redirectServer.stop() }

        let api = ClashAPI(controller: "127.0.0.1:\(redirectServer.port)", secret: "top-secret-token")
        await #expect(throws: DiagnosticError.self) {
            _ = try await api.request("/version")
        }
        // Redirect must never be followed, so sinkServer never sees the Bearer token.
        #expect(sinkServer.requests.isEmpty)

        // Oversized response must be rejected cleanly.
        let largeServer = try await LoopbackHTTPServer { connection, _ in
            let body = Data(repeating: 0x7b, count: 4096)
            let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\n\r\n"
            connection.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { largeServer.stop() }

        let largeAPI = ClashAPI(controller: "127.0.0.1:\(largeServer.port)", secret: nil)
        await #expect(throws: DiagnosticError.self) {
            _ = try await largeAPI.request("/version", timeout: 3, maxBytes: 1024)
        }
    }

    // MARK: - 9. CommandRunner.run post-exit drain (>256 KB) and safety ceiling (8 MB)

    @Test func commandRunnerDrainsOver256KBWithoutTruncation() async {
        let expected = 400_000
        let result = await CommandRunner.run("/usr/bin/perl", ["-e", "print 'A' x \(expected)"], timeout: 30)
        #expect(result.status == 0)
        #expect(result.output.count == expected)
    }

    @Test func commandRunnerCapsRunawayOutputAtSafetyCeiling() async {
        let cap = 300_000
        let result = await CommandRunner.run("/usr/bin/perl", ["-e", "print 'B' x 1000000"], timeout: 8, maxBytes: cap)
        #expect(result.output.count == cap)
        #expect(CommandRunner.maxOutputBytes == 8 * 1024 * 1024)
    }
}
