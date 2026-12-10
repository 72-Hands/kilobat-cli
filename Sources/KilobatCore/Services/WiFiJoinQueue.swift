import Observation

/// The Wi-Fi menu can close while CoreWLAN is associating. Keep its latest join request alive across opens.
@MainActor @Observable
public final class WiFiJoinQueue {
    public struct Outcome {
        public let network: WiFiChoice
        public let attempt: WiFiJoinAttempt
        public let error: (any Error)?
    }

    private struct Request {
        let network: WiFiChoice
        let connect: @MainActor () async -> (WiFiJoinAttempt, (any Error)?)
        let finished: @MainActor (Outcome) -> Void
    }

    public private(set) var active: WiFiChoice?
    public private(set) var outcome: Outcome?
    public var waiting: WiFiChoice? { next?.network }
    private var next: Request?
    @ObservationIgnored private var task: Task<Void, Never>?

    public init() {}

    public func dismissOutcome() { outcome = nil }

    public func submit(_ network: WiFiChoice, connect: @escaping @MainActor () async -> (WiFiJoinAttempt, (any Error)?),
                       finished: @escaping @MainActor (Outcome) -> Void) {
        guard network.id != (waiting ?? active)?.id else { return }
        outcome = nil
        let request = Request(network: network, connect: connect, finished: finished)
        if active != nil {
            next = request
            // CoreWLAN may still be inside a blocking call. Skip its retries and wait for the call to return.
            task?.cancel()
        } else {
            start(request)
        }
    }

    private func start(_ request: Request) {
        active = request.network
        task = Task { [weak self] in
            let (attempt, error) = await request.connect()
            guard let self else { return }
            if let next {
                self.next = nil
                start(next)
            } else {
                task = nil
                active = nil
                let result = Outcome(network: request.network, attempt: attempt, error: error)
                outcome = result
                request.finished(result)
            }
        }
    }
}
