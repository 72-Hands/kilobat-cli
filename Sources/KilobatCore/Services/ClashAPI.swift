import Foundation

/// Read-only access to a Clash-compatible API (mihomo, Clash Verge, ClashX, Mihomo Party, FlClash, sing-box's
/// clash_api): which rule and proxy each connection took, the proxy groups, and how fast a node answers.
public struct ClashAPI: Sendable {
    public let controller: String
    let secret: String?

    public static let maxResponseBytes = 8 * 1024 * 1024

    public init(controller: String, secret: String?) { self.controller = controller; self.secret = secret }
    public init?(_ client: ProxyEnvironment.Client) {
        guard let raw = client.controller, let controller = Self.validatedController(raw) else { return nil }
        self.init(controller: controller, secret: client.secret)
    }

    /// Normalizes a local controller address (`host:port`) and rejects anything that isn't loopback with a valid port.
    public static func validatedController(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(where: { "@/?#\\".contains($0) || $0.isWhitespace || $0.isNewline || ($0.asciiValue ?? 128) < 32 }) else { return nil }
        let host: String
        let portText: String
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let after = trimmed.index(after: close)
            guard after < trimmed.endIndex, trimmed[after] == ":" else { return nil }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).lowercased()
            portText = String(trimmed[trimmed.index(after: after)...])
        } else {
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            host = String(parts[0]).lowercased()
            portText = String(parts[1])
        }
        guard !portText.isEmpty, portText.allSatisfy(\.isASCII), portText.allSatisfy(\.isNumber),
              let port = Int(portText), (1...65_535).contains(port) else { return nil }
        switch host {
        case "127.0.0.1": return "127.0.0.1:\(port)"
        case "localhost": return "localhost:\(port)"
        case "::1": return "[::1]:\(port)"
        default: return nil
        }
    }

    public struct Connection: Sendable, Equatable {
        public let host: String
        public let destination: String
        public let sourcePort: String
        public let processPath: String
        public let rule: String
        public let rulePayload: String
        /// Outermost first, as Clash lists them: the node actually used, then the groups that chose it.
        public let chains: [String]
        public let upload: UInt64
        public let download: UInt64
        public var node: String { chains.first ?? "" }
        public var direct: Bool { node == "DIRECT" }
        public var rejected: Bool { node.hasPrefix("REJECT") }
    }

    public struct Group: Codable, Sendable, Equatable {
        public let name: String
        public let type: String
        /// The node the group uses now.
        public let now: String?
        public let size: Int
    }

    func request(_ path: String, timeout: TimeInterval = 4, maxBytes: Int = maxResponseBytes) async throws -> Data {
        guard let hostPort = Self.validatedController(controller),
              let url = URL(string: "http://" + hostPort + path) else { throw DiagnosticError("The proxy app's API address isn't valid.") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let secret, !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
        let fetcher = BoundedFetch(maxBytes: maxBytes)
        let (data, response) = try await fetcher.run(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw DiagnosticError("The proxy app's API wants a secret Kilobat couldn't read.") }
        guard (200..<300).contains(status) else { throw DiagnosticError("The proxy app's API answered HTTP \(status).") }
        return data
    }

    private final class Transport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        static let shared = Transport()
        static let standard = session(resourceTimeout: 5)
        static let diagnostics = session(resourceTimeout: 60)

        private static func session(resourceTimeout: TimeInterval) -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForResource = resourceTimeout
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.connectionProxyDictionary = [:]
            return URLSession(configuration: configuration, delegate: shared, delegateQueue: nil)
        }
        private let lock = NSLock()
        private var active = [ObjectIdentifier: BoundedFetch]()

        func attach(_ owner: BoundedFetch, to task: URLSessionTask) {
            lock.withLock { active[ObjectIdentifier(task)] = owner }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let owner = lock.withLock({ active[ObjectIdentifier(dataTask)] }) else {
                completionHandler(.cancel)
                return
            }
            owner.urlSession(session, dataTask: dataTask, didReceive: response, completionHandler: completionHandler)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let owner = lock.withLock { active[ObjectIdentifier(dataTask)] }
            owner?.urlSession(session, dataTask: dataTask, didReceive: data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let owner = lock.withLock { active.removeValue(forKey: ObjectIdentifier(task)) }
            owner?.urlSession(session, task: task, didCompleteWithError: error)
        }
    }

    /// Ephemeral fetch that refuses HTTP redirects (so Bearer tokens can't leak) and caps body bytes.
    private final class BoundedFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int
        private var data = Data()
        private var response: URLResponse?
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        private var task: URLSessionDataTask?
        private var finished = false
        private var oversized = false
        private var userCancelled = false
        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func run(_ request: URLRequest) async throws -> (Data, URLResponse) {
            if Task.isCancelled { throw CancellationError() }
            let session = request.timeoutInterval == 4 ? Transport.standard : Transport.diagnostics
            let deadline: Task<Void, Error>? = request.timeoutInterval == 4 ? nil : Task { [weak self] in
                try await Task.sleep(for: .seconds(request.timeoutInterval + 1))
                self?.expire()
            }
            defer { deadline?.cancel() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let taskToStart: URLSessionDataTask? = lock.withLock {
                        guard !finished, !userCancelled, !Task.isCancelled else {
                            finished = true
                            userCancelled = true
                            return nil
                        }
                        self.continuation = continuation
                        let created = session.dataTask(with: request)
                        Transport.shared.attach(self, to: created)
                        self.task = created
                        return created
                    }
                    guard let taskToStart else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    taskToStart.resume()
                }
            } onCancel: { cancel() }
        }

        private func expire() {
            let active = lock.withLock { task }
            finish(.failure(URLError(.timedOut)))
            active?.cancel()
        }

        private func cancel() {
            let (taskToCancel, waiting): (URLSessionDataTask?, CheckedContinuation<(Data, URLResponse), Error>?) = lock.withLock {
                userCancelled = true
                let active = task
                task = nil
                guard !finished else { return (active, nil) }
                finished = true
                let waiting = continuation
                continuation = nil
                return (active, waiting)
            }
            taskToCancel?.cancel()
            waiting?.resume(throwing: CancellationError())
        }

        private func finish(_ outcome: Swift.Result<(Data, URLResponse), Error>) {
            let waiting: CheckedContinuation<(Data, URLResponse), Error>? = lock.withLock {
                guard !finished else { return nil }
                finished = true
                defer { continuation = nil; task = nil }
                return continuation
            }
            waiting?.resume(with: outcome)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let tooLarge: Bool = lock.withLock {
                self.response = response
                if response.expectedContentLength > Int64(maxBytes) {
                    oversized = true
                    return true
                }
                return false
            }
            if tooLarge {
                completionHandler(.cancel)
                finish(.failure(DiagnosticError("The proxy app's API response was too large.")))
            } else {
                completionHandler(.allow)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let tooLarge: Bool = lock.withLock {
                guard !finished else { return false }
                if data.count + chunk.count > maxBytes {
                    oversized = true
                    data.removeAll(keepingCapacity: false)
                    return true
                }
                data.append(chunk)
                return false
            }
            if tooLarge {
                dataTask.cancel()
                finish(.failure(DiagnosticError("The proxy app's API response was too large.")))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let snapshot: (Bool, Bool, Data, URLResponse?) = lock.withLock { (userCancelled, oversized, data, response) }
            if snapshot.0 { finish(.failure(CancellationError())) }
            else if snapshot.1 { finish(.failure(DiagnosticError("The proxy app's API response was too large."))) }
            else if let error { finish(.failure(error)) }
            else if let response = snapshot.3 { finish(.success((snapshot.2, response))) }
            else { finish(.failure(DiagnosticError("The proxy app's API didn't answer."))) }
        }
    }

    public func version() async throws -> String {
        let value = try JSONSerialization.jsonObject(with: try await request("/version")) as? [String: Any]
        return (value?["version"] as? String) ?? "unknown"
    }

    /// Mode and TUN as the running core reports them, which may differ from its config file.
    public func configs() async throws -> (mode: String?, tun: Bool?) {
        let value = try JSONSerialization.jsonObject(with: try await request("/configs")) as? [String: Any]
        let tun = (value?["tun"] as? [String: Any])?["enable"] as? Bool
        return ((value?["mode"] as? String)?.lowercased(), tun)
    }

    /// The core's own HTTP and SOCKS ports, for matching connections to apps.
    public func ports() async throws -> [String] {
        let value = try JSONSerialization.jsonObject(with: try await request("/configs")) as? [String: Any] ?? [:]
        return ["mixed-port", "port", "socks-port"].compactMap { (value[$0] as? NSNumber)?.intValue }.filter { $0 > 0 }.map(String.init)
    }

    public func connections() async throws -> [Connection] {
        try Self.connections(try await request("/connections"))
    }

    public static func connections(_ data: Data) throws -> [Connection] {
        let value = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((value?["connections"] as? [[String: Any]]) ?? []).map { item in
            let meta = item["metadata"] as? [String: Any] ?? [:]
            func string(_ key: String) -> String { (meta[key] as? String) ?? (meta[key] as? NSNumber)?.stringValue ?? "" }
            let host = string("host").isEmpty ? string("sniffHost") : string("host")
            let destination = [string("remoteDestination"), string("destinationIP")].first { !$0.isEmpty } ?? ""
            return Connection(host: host.isEmpty ? destination : host, destination: destination, sourcePort: string("sourcePort"),
                              processPath: string("processPath"), rule: (item["rule"] as? String) ?? "", rulePayload: (item["rulePayload"] as? String) ?? "",
                              chains: (item["chains"] as? [String]) ?? [],
                              upload: (item["upload"] as? NSNumber)?.uint64Value ?? 0, download: (item["download"] as? NSNumber)?.uint64Value ?? 0)
        }
    }

    /// Selector and automatic groups with the node each uses now; single nodes are left out.
    public func groups() async throws -> [Group] {
        let value = try JSONSerialization.jsonObject(with: try await request("/proxies")) as? [String: Any]
        let proxies = value?["proxies"] as? [String: [String: Any]] ?? [:]
        let kinds: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay"]
        return proxies.compactMap { name, item in
            guard let type = item["type"] as? String, kinds.contains(type), name != "GLOBAL" || proxies.count < 3 else { return nil }
            return Group(name: name, type: type, now: item["now"] as? String, size: (item["all"] as? [Any])?.count ?? 0)
        }.sorted { $0.name < $1.name }
    }

    /// Milliseconds for one request through `node` to a small, fast page; nil when it times out.
    public func delay(_ node: String, url: String = "https://www.gstatic.com/generate_204", timeout: Int = 5000) async -> Int? {
        let name = node.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? node
        let target = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?:/"))) ?? url
        guard let data = try? await request("/proxies/\(name)/delay?url=\(target)&timeout=\(timeout)", timeout: Double(timeout) / 1000 + 2),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (value["delay"] as? NSNumber)?.intValue
    }
}

/// Which app took which route through a proxy: Clash's connections, matched to apps by executable path or, for a
/// system-proxy connection where the core can't see the app, by the local port the app connected from.
public struct ProxyRoute: Codable, Sendable, Equatable {
    public let app: String
    public let host: String
    public let rule: String
    public let node: String
    public let group: String?
    public let upload: UInt64
    public let download: UInt64

    /// `lsof -iTCP -sTCP:ESTABLISHED` lines from this Mac: the app process behind each 127.0.0.1 source port.
    public static func owners(_ lsof: String, proxyPorts: Set<String>) -> [String: (pid: Int32, command: String)] {
        var owners: [String: (pid: Int32, command: String)] = [:]
        for line in lsof.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 9, let pid = Int32(columns[1]) else { continue }
            let name = columns.count >= 10 ? columns[columns.count - 2] : columns[columns.count - 1]
            let parts = name.split(separator: "-").map(String.init)
            guard parts.count >= 2, let source = parts[0].split(separator: ":").last, let target = parts.last?.split(separator: ":").last else { continue }
            // The app's side of a connection to the proxy port, not the proxy's side of the same connection.
            if parts[0].hasPrefix("127.0.0.1:") || parts[0].hasPrefix("[::1]:"), proxyPorts.contains(String(target).replacingOccurrences(of: ">", with: "")) {
                owners[String(source)] = (pid, String(columns[0]).replacingOccurrences(of: "\\x20", with: " "))
            }
        }
        return owners
    }

    public static func routes(_ connections: [ClashAPI.Connection], owners: [String: (pid: Int32, command: String)],
                              name: (String) -> String = { ProxyRoute.appName(path: $0) }) -> [ProxyRoute] {
        connections.map { connection in
            let app: String
            if !connection.processPath.isEmpty { app = name(connection.processPath) }
            else if let owner = owners[connection.sourcePort] {
                app = ProcessOwnership.applicationPath(pid: owner.pid).map { name($0) } ?? owner.command
            } else { app = "Unknown app" }
            let rule = connection.rulePayload.isEmpty ? connection.rule : connection.rule + "," + connection.rulePayload
            return ProxyRoute(app: app, host: connection.host, rule: rule, node: connection.node,
                              group: connection.chains.count > 1 ? connection.chains.last : nil, upload: connection.upload, download: connection.download)
        }
    }

    /// "Telegram" from /Applications/Telegram.app/Contents/MacOS/Telegram; the file name for anything else.
    public static func appName(path: String) -> String {
        // The outermost bundle, so a helper inside an app counts as the app.
        if let range = path.range(of: ".app/") ?? path.range(of: ".app", options: [.backwards, .anchored]) {
            let bundle = String(path[..<range.lowerBound])
            return (bundle as NSString).lastPathComponent
        }
        return (path as NSString).lastPathComponent
    }
}
