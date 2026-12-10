import Foundation
import Observation
import Testing
import os
@testable import KilobatCore

/// Settings › Networks: the list's kinds and subtitles, any network's budget, and the window's network chip.
@MainActor
struct NetworkDirectoryTests {
    private func store() -> TrafficStore {
        let store = TrafficStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("kilobat-networks-\(UUID().uuidString)"), startMonitoring: false)
        store.networkKey = "sample-home"; store.networkName = "Home Fibre"
        store.networkSessions = ["sample-phone": NetworkSession(name: "Sam’s iPhone"), "sample-cafe": NetworkSession(name: "Café do Bairro"),
                                 "sample-hidden": NetworkSession(name: "Wi-Fi", identified: false)]
        return store
    }

    @Test func aRoleFollowsWhatIsMostTelling() {
        #expect(NetworkDirectory.role(pack: true, hotspot: true, metered: true, home: true, signIn: false) == .pack)
        #expect(NetworkDirectory.role(pack: false, hotspot: true, metered: true, home: false, signIn: false) == .hotspot)
        #expect(NetworkDirectory.role(pack: false, hotspot: false, metered: true, home: true, signIn: false) == .home)
        #expect(NetworkDirectory.role(pack: false, hotspot: false, metered: true, home: false, signIn: true) == .metered)
        #expect(NetworkDirectory.role(pack: false, hotspot: false, metered: false, home: false, signIn: true) == .signIn)
        #expect(NetworkDirectory.role(pack: false, hotspot: false, metered: false, home: false, signIn: false) == .other)
    }

    @Test func theSubtitleSaysKindAndCost() {
        #expect(NetworkListing(id: "a", name: "Home", role: .home).subtitle == "Home · unlimited")
        #expect(NetworkListing(id: "b", name: "Phone", role: .hotspot, metered: true).subtitle == "Hotspot · metered")
        #expect(NetworkListing(id: "c", name: "Home", role: .home, budgetGB: 50).subtitle == "Home · 50 GB budget")
        #expect(NetworkListing(id: "d", name: "Router", role: .pack, metered: true, packName: "Portugal eSIM").subtitle == "Data pack · Portugal eSIM")
        #expect(NetworkListing(id: "e", name: "Office", role: .metered, metered: true).subtitle == "Metered")
    }

    @Test func theCurrentNetworkComesFirstThenTheMostRecent() {
        let now = Date()
        let list = NetworkDirectory.sorted([NetworkListing(id: "old", name: "A", lastSeen: now.addingTimeInterval(-86_400)), NetworkListing(id: "never", name: "B"),
                                            NetworkListing(id: "new", name: "C", lastSeen: now), NetworkListing(id: "here", name: "D", current: true)])
        #expect(list.map(\.id) == ["here", "new", "old", "never"])
    }

    @Test func theListHasEveryNetworkKilobatCanTellApart() {
        let store = store()
        store.preferences.setCost(.metered, for: "sample-phone")
        store.preferences.setCost(.unmetered, for: "sample-gone")
        let list = store.networkListings(facts: NetworkDirectory.Facts(home: ["sample-home"], hotspots: ["sample-phone"]))
        #expect(!list.contains { $0.id == "sample-hidden" }, "a network Kilobat can't tell apart has no settings of its own")
        #expect(list.first { $0.id == "sample-phone" }?.subtitle == "Hotspot · metered")
        #expect(list.first { $0.id == "sample-gone" }?.name == "Network not seen lately")
        #expect(list.first { $0.id == "sample-cafe" }?.role == .other)
    }

    @Test func anotherNetworksBudgetIsKeptUnderItsKey() {
        let store = store()
        store.setBudgetMode(.alert, on: "sample-phone")
        store.setBudgetLimitGB(12, on: "sample-phone")
        store.setBudgetCycle(BudgetCycle(period: .monthly, anchor: 3), on: "sample-phone")
        #expect(store.budgetMode(on: "sample-phone") == .alert)
        #expect(store.preferences.networkLimits?["sample-phone"] == 12)
        #expect(store.budgetCycle(on: "sample-phone").period == .monthly)
        #expect(store.budgetMode(on: "sample-home") == .off, "the current network's is untouched")
        #expect(store.preferences.limitGB == 5)
        store.setBudgetCycle(BudgetCycle(), on: "sample-phone")
        #expect(store.preferences.networkCycles?["sample-phone"] == nil, "a total budget leaves no entry")
        // The current network's goes through the live fields.
        store.setBudgetMode(.block, on: "sample-home")
        store.setBudgetLimitGB(40, on: "sample-home")
        #expect(store.budgetMode == .block && store.preferences.limitGB == 40)
        #expect(store.networkListings().first { $0.id == "sample-phone" }?.budgetGB == 12)
    }

    @Test func aCachedListStillObservesHistoryAndOrdersNewSightings() {
        let store = store()
        let now = Date()
        store.previewNetwork(key: "sample-home", name: "Home Fibre")
        store.usage = [
            UsageEntry(date: now - 60, received: 1, sent: 0, apps: [:], networkKey: "sample-phone"),
            UsageEntry(date: now - 30, received: 1, sent: 0, apps: [:], networkKey: "sample-cafe")
        ]
        #expect(store.networkListings().map(\.id) == ["sample-home", "sample-cafe", "sample-phone"])

        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.networkListings()
        } onChange: {
            changed.withLock { $0 = true }
        }
        store.usage.append(UsageEntry(date: now, received: 1, sent: 0, apps: [:], networkKey: "sample-phone"))

        #expect(changed.withLock { $0 })
        #expect(store.networkListings().map(\.id) == ["sample-home", "sample-phone", "sample-cafe"])
    }

    @Test func theChipNamesTheWiFiOrHowTheMacIsConnected() {
        func chip(connected: Bool = true, ssid: String? = nil, wired: Bool = false, hotspot: HotspotKind? = nil, metered: Bool = false, vpn: Bool = false, low: Bool = false, hide: Bool = false) -> NetworkChipLabel {
            NetworkChipLabel(connected: connected, ssid: ssid, wired: wired, hotspot: hotspot, metered: metered, vpn: vpn, low: low, hideName: hide)
        }
        #expect(chip(ssid: "Example Home").text == "Example Home")
        #expect(!chip(ssid: "Example Home").warns)
        #expect(chip(ssid: "Example Home", hide: true).text == "Wi-Fi", "a hidden name says only Wi-Fi")
        #expect(chip().text == "Wi-Fi", "a name macOS hides says only Wi-Fi")
        #expect(chip(ssid: "Sam’s iPhone", hotspot: .iPhone, metered: true).text == "iPhone hotspot · metered")
        #expect(chip(hotspot: .iPhone, metered: true).warns)
        #expect(chip(wired: true).text == "Ethernet")
        #expect(chip(vpn: true).text == "Wi-Fi · via VPN")
        #expect(chip(ssid: "Example Home", metered: true).accessibility == "Network: Example Home, metered")
        #expect(chip(ssid: "Example Home", low: true).warns, "a budget running low turns it amber")
        #expect(chip(connected: false, ssid: "Example Home").text == "Offline")
        #expect(chip(ssid: "Office", hotspot: .metered, metered: true).text == "Office", "a metered network that isn't a phone keeps its name")
    }
}
