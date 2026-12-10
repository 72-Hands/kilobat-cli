import Foundation
import Testing
@testable import KilobatCore

struct WiFiChoiceTests {
    private func network(secured: Bool, known: Bool, enterprise: Bool = false) -> WiFiChoice {
        WiFiChoice(id: "x", name: "x", signal: -60, band: "2.4 GHz", secured: secured, enterprise: enterprise, weakSecurity: false, known: known)
    }

    /// A click on an open network such as Shinkansen_Free_Wi-Fi once did nothing: it waited for a password field that never shows.
    @Test func openAndSavedNetworksJoinOnClick() {
        #expect(network(secured: false, known: false).joinsOnClick)
        #expect(network(secured: true, known: true).joinsOnClick)
        #expect(!network(secured: true, known: false).joinsOnClick)
        #expect(!network(secured: true, known: true, enterprise: true).joinsOnClick)
    }

    @Test func temporaryAssociationFailureDoesNotRequestAnotherPassword() {
        let error = NSError(domain: "com.apple.wifi.apple80211API.error", code: -3958)
        let join = WiFiJoinError(name: "Hotel", underlying: error, secured: true, hadPassword: true, typed: true)
        #expect(join.transient)
        #expect(!join.needsPassword)
    }

    @MainActor @Test func theLatestClickWaitsForTheRadioAndSkipsOlderJoins() async {
        let queue = WiFiJoinQueue()
        func network(_ name: String) -> WiFiChoice {
            WiFiChoice(id: name, name: name, signal: -60, band: "5 GHz",
                       secured: true, enterprise: false, weakSecurity: false, known: true)
        }
        let first = network("First"), second = network("Second"), hotspot = network("Hotspot")
        let (events, receipt) = AsyncStream<String>.makeStream()
        var observer = events.makeAsyncIterator()
        var release: CheckedContinuation<Void, Never>?
        queue.submit(first) {
            await withCheckedContinuation { continuation in
                release = continuation
                receipt.yield("CoreWLAN started")
            }
            #expect(Task.isCancelled)
            return (WiFiJoinAttempt(name: first.name), CancellationError())
        } finished: { _ in
            Issue.record("A superseded join should not replace the requested network's result")
        }
        #expect(queue.active?.id == first.id)
        #expect(await observer.next() == "CoreWLAN started")

        queue.submit(second) {
            Issue.record("Only the latest waiting network should start")
            return (WiFiJoinAttempt(name: second.name), nil)
        } finished: { _ in }
        queue.submit(hotspot) {
            #expect(!Task.isCancelled)
            receipt.yield("Hotspot started")
            return (WiFiJoinAttempt(name: hotspot.name), nil)
        } finished: { outcome in
            #expect(outcome.network.id == hotspot.id)
            receipt.finish()
        }
        queue.submit(hotspot) {
            Issue.record("An extra click should not start a duplicate join")
            return (WiFiJoinAttempt(name: hotspot.name), nil)
        } finished: { _ in }

        #expect(queue.active?.id == first.id)
        #expect(queue.waiting?.id == hotspot.id)
        #expect(queue.outcome == nil)
        release?.resume()
        #expect(await observer.next() == "Hotspot started")
        #expect(await observer.next() == nil)
        #expect(queue.active == nil && queue.waiting == nil)
        #expect(queue.outcome?.network.id == hotspot.id)
    }
}
