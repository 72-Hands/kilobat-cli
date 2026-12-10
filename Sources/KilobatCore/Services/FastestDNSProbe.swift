import Foundation
import Network

/// Asks one resolver about one name, and times a TCP connection: what a quiet run is made of. Tests pass their own.
public protocol DNSProbing: Sendable {
    func lookup(_ name: String, server: String) async -> DNSLookup
    /// Milliseconds to open a TCP connection to `address` on port 443, nil when it didn't open within two seconds.
    func connect(_ address: String) async -> Double?
}

/// Direct UDP DNS queries straight at the resolver's address (zero subprocess spawns, no Mac cache or system DNS)
/// and Network.framework for TCP connects. Plain DNS over UDP, as networksetup's servers are used.
public struct SystemDNSProbe: DNSProbing {
    private static let queue = DispatchQueue(label: "co.seifi.kilobat.dns-probe", qos: .utility, attributes: .concurrent)
    public init() {}
    public func lookup(_ name: String, server: String) async -> DNSLookup {
        guard DNSAddress.valid(server), ExpertTools.validHost(name) else { return DNSLookup(ms: nil, status: nil) }
        let id = UInt16.random(in: 1...UInt16.max)
        let query = ConnectionProbe.dnsQuery(name, id: id)
        let connection = NWConnection(host: NWEndpoint.Host(server), port: 53, using: .udp)
        let start = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<DNSLookup, Never>) in
            let once = OnceLookup(continuation)
            let timeoutItem = DispatchWorkItem { once.finish(DNSLookup(ms: nil, status: nil)); connection.cancel() }
            once.setTimeout(timeoutItem)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: query, completion: .contentProcessed { error in
                        if error != nil { once.finish(DNSLookup(ms: nil, status: nil)); connection.cancel(); return }
                        connection.receiveMessage { content, _, _, recvError in
                            let elapsed = Date().timeIntervalSince(start) * 1000
                            connection.cancel()
                            guard recvError == nil, let data = content, data.count >= 12 else {
                                once.finish(DNSLookup(ms: nil, status: nil)); return
                            }
                            once.finish(Self.parsePacket(data, id: id, ms: elapsed))
                        }
                    })
                case .failed, .waiting:
                    once.finish(DNSLookup(ms: nil, status: nil)); connection.cancel()
                default: break
                }
            }
            connection.start(queue: Self.queue)
            Self.queue.asyncAfter(deadline: .now() + 2, execute: timeoutItem)
        }
    }
    private static func parsePacket(_ data: Data, id: UInt16, ms: Double) -> DNSLookup {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, UInt16(bytes[0]) << 8 | UInt16(bytes[1]) == id, bytes[2] & 0x80 != 0 else {
            return DNSLookup(ms: nil, status: nil)
        }
        let status: String = switch bytes[3] & 0x0f {
        case 0: "NOERROR"
        case 1: "FORMERR"
        case 2: "SERVFAIL"
        case 3: "NXDOMAIN"
        case 4: "NOTIMP"
        case 5: "REFUSED"
        default: "ERROR"
        }
        let addresses = (status == "NOERROR" ? ConnectionProbe.dnsAnswers(data, id: id) : nil)?.filter(DNSAddress.valid) ?? []
        return DNSLookup(ms: ms, status: status, addresses: addresses)
    }
    public func connect(_ address: String) async -> Double? {
        guard DNSAddress.valid(address) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(address), port: 443, using: .tcp)
        let start = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Double?, Never>) in
            let once = Once(continuation)
            let timeoutItem = DispatchWorkItem { once.finish(nil); connection.cancel() }
            once.setTimeout(timeoutItem)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.finish(Date().timeIntervalSince(start) * 1000); connection.cancel()
                case .failed, .waiting: once.finish(nil); connection.cancel()
                default: break
                }
            }
            connection.start(queue: Self.queue)
            Self.queue.asyncAfter(deadline: .now() + 2, execute: timeoutItem)
        }
    }
    private final class Once: @unchecked Sendable {
        private var continuation: CheckedContinuation<Double?, Never>?
        private var timeout: DispatchWorkItem?
        private let lock = NSLock()
        init(_ continuation: CheckedContinuation<Double?, Never>) { self.continuation = continuation }
        func setTimeout(_ item: DispatchWorkItem) {
            lock.lock()
            if continuation == nil { lock.unlock(); item.cancel() } else { timeout = item; lock.unlock() }
        }
        func finish(_ value: Double?) {
            lock.lock(); let pending = continuation; continuation = nil; let timer = timeout; timeout = nil; lock.unlock()
            timer?.cancel()
            pending?.resume(returning: value)
        }
    }
    private final class OnceLookup: @unchecked Sendable {
        private var continuation: CheckedContinuation<DNSLookup, Never>?
        private var timeout: DispatchWorkItem?
        private let lock = NSLock()
        init(_ continuation: CheckedContinuation<DNSLookup, Never>) { self.continuation = continuation }
        func setTimeout(_ item: DispatchWorkItem) {
            lock.lock()
            if continuation == nil { lock.unlock(); item.cancel() } else { timeout = item; lock.unlock() }
        }
        func finish(_ value: DNSLookup) {
            lock.lock(); let pending = continuation; continuation = nil; let timer = timeout; timeout = nil; lock.unlock()
            timer?.cancel()
            pending?.resume(returning: value)
        }
    }
}

/// One quiet run: each candidate on its own, side by side.
public enum FastestDNSMeter {
    /// About two dozen small UDP queries per resolver and a few TCP handshakes (no data) to CDN addresses: a few kilobytes.
    public static func run(candidates: [DNSResolverChoice], networkServers: [String], probe: DNSProbing, date: Date = Date(),
                           missingName: String = FastestDNS.missingName(), pause: Duration = .milliseconds(40)) async -> DNSRun {
        struct Partial: Sendable { var run: DNSResolverRun; var cdn: [String: String] }
        let partials = await withTaskGroup(of: Partial?.self) { group in
            for candidate in candidates {
                guard let server = candidate.isNetwork ? networkServers.first : candidate.servers.first else { continue }
                group.addTask {
                    var first: [Double] = [], again: [Double] = [], queries = 0, failures = 0
                    for name in FastestDNS.domains {
                        guard !Task.isCancelled else { return nil }
                        for repeated in [false, true] {
                            let answer = await probe.lookup(name, server: server)
                            queries += 1
                            if answer.answered, let ms = answer.ms { if repeated { again.append(ms) } else { first.append(ms) } } else { failures += 1 }
                            try? await Task.sleep(for: pause)
                        }
                    }
                    let missing = await probe.lookup(missingName, server: server)
                    var cdn: [String: String] = [:]
                    for name in FastestDNS.cdnDomains {
                        if let address = await probe.lookup(name, server: server).addresses.first { cdn[name] = address }
                        try? await Task.sleep(for: pause)
                    }
                    let run = DNSResolverRun(id: candidate.id, server: server, firstMs: first, repeatMs: again, queries: queries, failures: failures,
                                             rewritesMissing: missing.status == "NOERROR" && !missing.addresses.isEmpty)
                    return Partial(run: run, cdn: cdn)
                }
            }
            var all: [Partial] = []
            for await partial in group { if let partial { all.append(partial) } }
            return all
        }
        // Each unique CDN address once, best of two connects; probe up to 4 distinct hosts concurrently so unreachable IPs don't stall for 60s.
        let addresses = Set(partials.flatMap { $0.cdn.values }).sorted()
        let connect: [String: Double] = await withTaskGroup(of: (String, Double?).self) { group in
            var nextIndex = 0
            let limit = min(4, addresses.count)
            while nextIndex < limit {
                let address = addresses[nextIndex]
                nextIndex += 1
                group.addTask {
                    var best: Double?
                    for _ in 0..<2 { if let ms = await probe.connect(address) { best = min(best ?? ms, ms) } }
                    return (address, best)
                }
            }
            var results: [String: Double] = [:]
            while let (address, best) = await group.next() {
                if let best { results[address] = best }
                if nextIndex < addresses.count {
                    let nextAddress = addresses[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        var best: Double?
                        for _ in 0..<2 { if let ms = await probe.connect(nextAddress) { best = min(best ?? ms, ms) } }
                        return (nextAddress, best)
                    }
                }
            }
            return results
        }
        func times(_ partial: Partial) -> [String: Double] { partial.cdn.compactMapValues { connect[$0] } }
        let network = partials.first { $0.run.id == DNSResolverChoice.network.id }.map(times) ?? [:]
        let order = candidates.map(\.id)
        let resolvers = partials.map { partial -> DNSResolverRun in
            var run = partial.run
            if run.id != DNSResolverChoice.network.id { run.cdnExcessMs = FastestDNS.cdnExcess(candidate: times(partial), network: network) }
            return run
        }.sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
        return DNSRun(date: date, resolvers: resolvers)
    }
}

/// What the switch reads from the Mac. Tests pass their own.
public protocol DNSSystem: Sendable {
    /// The service's manual DNS servers; empty when it uses the network's own.
    func serviceServers(_ service: String) async -> [String]
    func verifiedServiceServers(_ service: String) async -> [String]?
    /// The network's own resolvers from DHCP on `interface`.
    func dhcpServers(interface: String) async -> [String]
    /// A profile, an encrypted-DNS app or a DNS proxy decides lookups.
    func managed() async -> Bool
    /// The default route's gateway now.
    func gateway() async -> String?
}

public extension DNSSystem {
    func verifiedServiceServers(_ service: String) async -> [String]? { await serviceServers(service) }
}

public struct SystemDNS: DNSSystem {
    public init() {}
    public func serviceServers(_ service: String) async -> [String] {
        await verifiedServiceServers(service) ?? []
    }
    public func verifiedServiceServers(_ service: String) async -> [String]? {
        guard !service.isEmpty, !service.hasPrefix("-") else { return nil }
        let result = await CommandRunner.run("/usr/sbin/networksetup", ["-getdnsservers", service], timeout: 4)
        guard result.status == 0 else { return nil }
        return DNSHelperRequest.verifiedServers(result.output)
    }
    public func dhcpServers(interface: String) async -> [String] {
        guard interface.range(of: #"^[a-z]+[0-9]+$"#, options: .regularExpression) != nil else { return [] }
        return Self.dhcpServers(await CommandRunner.run("/usr/sbin/ipconfig", ["getpacket", interface], timeout: 3).output)
    }
    public func managed() async -> Bool { ManagedDNS.present() }
    public func gateway() async -> String? {
        DiagnosticProbe.matches(#"gateway:\s+([^\s]+)"#, in: await CommandRunner.run("/sbin/route", ["-n", "get", "default"], timeout: 3).output).first
    }
    /// `ipconfig getpacket en0`: "domain_name_server (ip_mult): {192.168.1.1, 192.168.1.2}".
    public static func dhcpServers(_ output: String) -> [String] {
        guard let list = DiagnosticProbe.matches(#"domain_name_server \(ip_mult\): \{([^}]*)\}"#, in: output).first else { return [] }
        return list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter(DNSAddress.valid)
    }
}

/// Changes a service's DNS for the switch. In the app, Kilobat's helper; nil-equivalent `available` false without it.
@MainActor public protocol DNSApplying: AnyObject {
    var available: Bool { get }
    /// Empty `servers` puts automatic DNS back.
    func apply(servers: [String], service: String) async throws
    func apply(servers: [String], service: String, expecting: [String]) async throws
}
public extension DNSApplying {
    func apply(servers: [String], service: String, expecting: [String]) async throws {
        try await apply(servers: servers, service: service)
    }
}
