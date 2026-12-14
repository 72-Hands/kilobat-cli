import CryptoKit
import Foundation
import Testing
@testable import KilobatCore

@MainActor
struct HouseholdContractTests {
    private let peer = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"
    private let home = HouseholdNetwork(key: "home", name: "Home", home: true)

    private final class Keys: HouseholdKeyStore {
        var accounts: [String: SymmetricKey] = [:]
        var staged: () -> Void = {}
        func key(for peer: String) -> SymmetricKey? { accounts[peer] }
        func set(_ key: SymmetricKey, for peer: String) throws { accounts[peer] = key; staged() }
        func remove(_ peer: String) { accounts[peer] = nil }
    }

    private func pairing(me: String) -> HouseholdPairing {
        var (local, hello) = HouseholdPairing.initiator(me: me, name: "Local")
        var remote = HouseholdPairing.responder(me: peer, name: "Peer")
        for commit in remote.receive(hello) {
            for nonce in local.receive(commit) {
                for reveal in remote.receive(nonce) { _ = local.receive(reveal) }
            }
        }
        for confirm in local.confirm() { _ = remote.receive(confirm) }
        for confirm in remote.confirm() { _ = local.receive(confirm) }
        return local
    }

    @Test(arguments: [false, true])
    func failedBookWritePreservesPairingAcrossRestart(replacement: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("household.json")
        let keys = Keys(), originalKey = SymmetricKey(size: .bits256)
        var before = HouseholdBook()
        if replacement {
            before.add(HouseholdPeer(id: peer, name: "Old", network: home.key, networkName: home.name, paired: Date()))
            keys.accounts[peer] = originalKey
        }
        let original = try JSONEncoder().encode(before)
        try original.write(to: file)
        let store = HouseholdStore(directory: folder, keys: keys)
        store.network = { home }
        let session = pairing(me: before.me)
        let newKey = try #require(session.pairKey)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try Data().write(to: file.appendingPathComponent("obstruction"))
        store.complete(session, on: home)
        #expect(store.persistenceError != nil && store.pairing?.phase != .paired)
        #expect(store.book == before)
        #expect(keys.accounts == (replacement ? [peer: originalKey] : [:]))

        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        let restarted = HouseholdStore(directory: folder, keys: keys)
        #expect(restarted.book == before)
        restarted.network = { home }
        restarted.complete(session, on: home)
        let saved = try #require(HouseholdStore.load(directory: folder)?.peer(peer))
        #expect(restarted.pairing?.phase == .paired)
        #expect(keys.accounts == [saved.keyAccount: newKey])
    }

    @Test func aChangeOfNetworkDuringKeyStagingStopsPairing() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = Keys(), store = HouseholdStore(directory: folder, keys: keys)
        var current = home
        store.network = { current }
        keys.staged = { current.key = "another-network" }
        store.complete(pairing(me: store.book.me), on: home)
        #expect(store.pairing?.phase != .paired)
        #expect(store.book.peers.isEmpty && keys.accounts.isEmpty)
        #expect(HouseholdStore.load(directory: folder)?.peers.isEmpty == true)
    }
}
