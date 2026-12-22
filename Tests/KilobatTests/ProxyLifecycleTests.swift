import Darwin
import Foundation
import Testing
@testable import KilobatCore

private struct FixtureError: Error {}

private func checked(_ ok: Bool) throws {
    if !ok { throw FixtureError() }
}

private func listener() throws -> (Int32, String) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    try checked(fd >= 0)
    do {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(address.sin_len)
        try withUnsafeMutablePointer(to: &address) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try checked(bind(fd, $0, size) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &size) == 0)
            }
        }
        return (fd, "127.0.0.1:\(UInt16(bigEndian: address.sin_port))")
    } catch {
        close(fd)
        throw error
    }
}

private func serve(_ fd: Int32, fail: Bool) throws -> Int {
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    try checked(poll(&event, 1, 5000) == 1)
    let client = accept(fd, nil, nil)
    try checked(client >= 0)
    defer { close(client) }
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    var one: Int32 = 1
    try checked(setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0)
    for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
        try checked(setsockopt(client, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
    }
    var request = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while request.range(of: Data("\r\n\r\n".utf8)) == nil {
        let n = recv(client, &buffer, 4096, 0)
        try checked(n > 0 && request.count + n <= 16384)
        request.append(contentsOf: buffer.prefix(n))
    }
    try checked(request.starts(with: "GET /version ".utf8))
    let status = fail ? "503 Unavailable" : "200 OK"
    let body = #"{"version":"fixture"}"#
    let reply = Data("HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
    let n = reply.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
    try checked(n == reply.count)
    return request.count + n
}

struct ProxyLifecycleTests {
    @Test func measuredLifecycle() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let revision = env["KILOBAT_MEASURE_REVISION"], let path = env["KILOBAT_MEASURE_OUTPUT"] else { return }
        let (fd, controller) = try listener()
        defer { close(fd) }
        let api = ClashAPI(controller: controller, secret: nil)
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        let vpn = ExitPath(interface: "utun2", tunnel: true)
        var proxy = vpn
        proxy.owner = TunnelOwner(process: "mihomo", app: "Kumo", proxy: true)
        var bytes = 0, requests = 0, operations = 0, pending = 0
        var samples = [[String: Any]]()
        let start = DispatchTime.now().uptimeNanoseconds
        func sample(_ phase: String) throws {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
            }
            try checked(result == 0)
            var usage = rusage()
            try checked(getrusage(RUSAGE_SELF, &usage) == 0)
            let cpu = (usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
                + Int(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
            let handles = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
            samples.append(["phase": phase, "elapsed_ms": (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000,
                "rss_bytes": info.ri_resident_size, "cpu_ms": cpu,
                "write_bytes": info.ri_diskio_byteswritten, "network_bytes": bytes, "requests": requests,
                "handles": handles, "pending": pending, "operations": operations])
        }
        for (phase, batches) in [("warm", 3), ("idle", 2), ("steady", 20), ("fault", 3), ("restore", 1), ("recovery", 3)] {
            for _ in 0..<batches {
                if phase == "idle" || phase == "recovery" {
                    try await Task.sleep(for: .milliseconds(1100))
                } else {
                    let fail = phase == "fault"
                    for _ in 0..<32 {
                        for _ in 0..<128 {
                            let state = KillSwitchState.evaluate(preferences, pro: true, filterActive: true,
                                exit: fail ? proxy : vpn, armed: true, now: Date(timeIntervalSince1970: Double(operations)))
                            let policy = state.policy()
                            try checked(policy.blocks() == fail)
                            _ = FilterController.policy(preferences, budgetReached: false, killSwitch: policy,
                                                        boot: "fixture", uptime: Double(operations))
                            operations += 1
                        }
                        pending += 1
                        let response = Task.detached { try serve(fd, fail: fail) }
                        let version = try? await api.version()
                        bytes += try await response.value
                        requests += 1
                        pending -= 1
                        try checked(fail ? version == nil : version == "fixture")
                    }
                }
                if phase != "warm" && phase != "restore" { try sample(phase) }
            }
        }
        let report: [String: Any] = ["version": 1, "revision": revision, "platform": "macos",
            "scenarios": [["id": "proxy-lifecycle", "samples": samples]]]
        try JSONSerialization.data(withJSONObject: report).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
