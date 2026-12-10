import Foundation
import Darwin

/// One process's bytes since the last sample, split by where they went.
public struct ProcessFlow: Equatable, Sendable {
    public var total = ByteCount()
    public var local = ByteCount()
    /// The local bytes that crossed Wi-Fi or Ethernet, which those interfaces' counters include too.
    public var physicalLocal = ByteCount()
    public var tunnel = ByteCount()
    /// Bytes that went to the Internet over Wi-Fi or Ethernet: neither local nor inside a tunnel.
    public var internet: ByteCount { total - local - tunnel }
}

/// A process as last sampled, kept a little while after it drops out of nettop's rows.
struct SeenProcess {
    var traffic: ProcessTraffic
    var started: Date?
    var at: Date
}

enum TrafficAttribution {
    /// The rate above which process counters are treated as replaced.
    static let ceiling: Double = 2_500_000_000

    /// Bytes since `previous`. A process seen for the first time only sets its baseline, so lifetime traffic
    /// from before monitoring is never imported, unless it started after the last sample: then everything it
    /// moved is new. A reused pid (another start time or name) is a new process; a counter that went backwards
    /// or jumped starts over in that direction. Nil means baseline only.
    static func flow(_ process: ProcessTraffic, started: Date?, previous: SeenProcess?, lastSample: Date, elapsed: TimeInterval,
                     physical: (String) -> Bool, coreDeviceLink: ByteCount? = nil) -> ProcessFlow? {
        // A process that has since exited has no start time; one with a start time where the last sample had none is new.
        let same = previous.map { $0.traffic.process == process.process && (started == nil || $0.started == started) } ?? false
        var flow = ProcessFlow()
        if same, let previous {
            let before = previous.traffic
            flow.total = ByteCount(received: process.received >= before.received ? process.received - before.received : 0,
                                   sent: process.sent >= before.sent ? process.sent - before.sent : 0)
        } else if let started, started > lastSample {
            flow.total = ByteCount(received: process.received, sent: process.sent)
        } else { return nil }
        let limit = ceiling * max(1, elapsed)
        if Double(flow.total.received) > limit { flow.total.received = 0 }
        if Double(flow.total.sent) > limit { flow.total.sent = 0 }
        // Fast path: ~90% of processes moved 0 bytes since the last sample; skip building both connection dictionaries!
        if flow.total.total == 0 { return flow }
        // Even when bytes moved, skip merging dictionaries if no connection is non-internet (unless CoreDevice corroboration is needed).
        let needsConnections = coreDeviceLink != nil || process.connections.contains(where: { $0.route != .internet })
        guard needsConnections else { return flow }
        let old: [String: ConnectionTraffic] = (same ? previous.map { merged($0.traffic.connections) } : nil) ?? [:]
        var direct = ByteCount()
        for (id, connection) in merged(process.connections) {
            if connection.route == .internet && coreDeviceLink == nil { continue }
            // A new socket, or a new one on the same endpoints, moved everything it shows.
            let before = old[id].flatMap { connection.received >= $0.received && connection.sent >= $0.sent ? $0 : nil }
            let bytes = ByteCount(received: connection.received - (before?.received ?? 0), sent: connection.sent - (before?.sent ?? 0))
            switch connection.route {
            case .internet:
                // A continuing Internet socket can corroborate a delta even when reads straddle a sample boundary.
                if before?.route == .internet, before?.interface == connection.interface, physical(connection.interface) { direct += bytes }
            case .tunnel:
                flow.tunnel += bytes
            case .local:
                flow.local += bytes
                if physical(connection.interface) { flow.physicalLocal += bytes }
            }
        }
        // The process row is the authority: sockets that closed between samples only show there.
        flow.local = flow.local.capped(flow.total)
        flow.physicalLocal = flow.physicalLocal.capped(flow.local)
        if let coreDeviceLink {
            // A device tunnel can appear in the non-local remainder too. Without corroboration, its
            // counter cannot establish a large Internet transfer. Keep classified local bytes.
            let unexplained = flow.total - flow.local - direct
            flow.total = flow.total - CoreDeviceAttribution.unverified(unexplained, link: coreDeviceLink)
        }
        flow.tunnel = flow.tunnel.capped(flow.total - flow.local - direct)
        return flow
    }

    /// Two sockets can show the same endpoints, such as unconnected UDP; their bytes add up.
    static func merged(_ connections: [ConnectionTraffic]) -> [String: ConnectionTraffic] {
        var merged: [String: ConnectionTraffic] = [:]
        for connection in connections {
            if let other = merged[connection.id] {
                merged[connection.id] = ConnectionTraffic(id: connection.id, route: connection.route, interface: connection.interface,
                                                          received: other.received + connection.received, sent: other.sent + connection.sent)
            } else { merged[connection.id] = connection }
        }
        return merged
    }

    /// When the process started; nil once it has exited. sysctl answers for other users' processes too, where proc_pidinfo doesn't.
    static func startTime(_ pid: Int32) -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }
}

enum CoreDeviceAttribution {
    static let name = "CoreDeviceService"

    /// Allow for read timing and protocol overhead. Only reject a large, order-of-magnitude
    /// mismatch. Link bytes are a cross-check, not an estimate of the process's share.
    static func unverified(_ bytes: ByteCount, link: ByteCount) -> ByteCount {
        func excluded(_ bytes: UInt64, _ link: UInt64) -> UInt64 {
            bytes / 16 > link && bytes - link >= 100_000_000 ? bytes : 0
        }
        return ByteCount(received: excluded(bytes.received, link.received), sent: excluded(bytes.sent, link.sent))
    }
}
