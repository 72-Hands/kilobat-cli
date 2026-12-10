import Foundation

/// Any network's budget, cost and pack, for Settings › Networks. The current network keeps its budget in the live
/// `limitGB` and `budgetCycle` (copied per network on every change); other networks' sit in `networkLimits` and
/// `networkCycles` until the Mac joins them again.
public extension TrafficStore {
    func budgetMode(on network: String) -> NetworkBudgetMode { preferences.budgetMode(for: network) }
    func budgetLimitGB(on network: String) -> Double { network == networkKey ? preferences.limitGB : preferences.networkLimits?[network] ?? 5 }
    func budgetCycle(on network: String) -> BudgetCycle { network == networkKey ? budgetCycle : preferences.networkCycles?[network] ?? BudgetCycle() }

    func setBudgetMode(_ mode: NetworkBudgetMode, on network: String) {
        guard network != "unknown" else { return }
        if network == networkKey { setBudgetMode(mode); return }
        preferences.setBudgetMode(mode, for: network)
    }

    func setBudgetLimitGB(_ gb: Double, on network: String) {
        guard network != "unknown" else { return }
        if network == networkKey { preferences.limitGB = gb; return }
        preferences.networkLimits = (preferences.networkLimits ?? [:]).merging([network: gb]) { $1 }
    }

    /// A repeating budget's period and alerts; the default cycle (a total budget) leaves no entry.
    func setBudgetCycle(_ cycle: BudgetCycle, on network: String) {
        guard network != "unknown" else { return }
        let stored: BudgetCycle? = cycle == BudgetCycle() ? nil : cycle
        if network == networkKey { preferences.budgetCycle = stored; return }
        var cycles = preferences.networkCycles ?? [:]
        cycles[network] = stored
        preferences.networkCycles = cycles.isEmpty ? nil : cycles
    }

    /// The pack counting on a network now.
    func pack(on network: String, now: Date = Date()) -> DataPack? {
        network == networkKey ? currentPack : DataPacks.owner(of: network, name: networkName(of: network), at: now, in: dataPacks)
    }

    /// Whether Kilobat treats a network as metered: the current one as it acts now; another by its cost, or, on
    /// Automatic, by a running pack or a hotspot macOS flagged there.
    func isMetered(_ network: String, hotspot: Bool = false, now: Date = Date()) -> Bool {
        if network == networkKey { return metered }
        switch preferences.cost(of: network) {
        case .metered: return true
        case .unmetered: return false
        case .automatic: return hotspot || pack(on: network, now: now) != nil || networkSessions[network].map { hotspotNames.contains($0.name) } == true
        }
    }

    /// Every network Kilobat can tell apart: seen in history, given a cost, budget, profile or DNS choice, or known
    /// from `facts` (home networks, sign-in pages). The current network first.
    func networkListings(facts: NetworkDirectory.Facts = .init(), now: Date = Date()) -> [NetworkListing] {
        var names = knownNetworks
        let configured = [preferences.networkCost?.keys.map { $0 }, preferences.networkBudgetModes?.keys.map { $0 }, preferences.networkProfiles?.keys.map { $0 },
                          preferences.networkFastestDNS?.keys.map { $0 }].compactMap { $0 }.flatMap { $0 } + Array(facts.home)
        for key in configured where names[key] == nil && key != "unknown" && networkSessions[key]?.identified != false {
            names[key] = key == networkKey ? networkName : facts.names[key] ?? String(localized: "Network not seen lately")
        }
        let seen = networkUsageDates().last
        let hotspotSet = Set(hotspotNames)
        // The same packs are eligible for every saved network. Sort once, preferring the first saved pack on ties.
        let activePacks = dataPacks.filter { $0.active(at: now) }.sorted { $0.start > $1.start }
        let livePack = currentPack
        let listings = names.map { key, name -> NetworkListing in
            let pack = key == networkKey ? livePack : activePacks.first { $0.networks.matches(key: key, name: networkSessions[key]?.name) }
            let hotspot = facts.hotspots.contains(key)
            let isSavedHotspot = key != networkKey && networkSessions[key].map { hotspotSet.contains($0.name) } == true
            let metered: Bool
            if key == networkKey {
                metered = self.metered
            } else {
                switch preferences.cost(of: key) {
                case .metered: metered = true
                case .unmetered: metered = false
                case .automatic: metered = hotspot || pack != nil || isSavedHotspot
                }
            }
            let mode = budgetMode(on: key)
            return NetworkListing(id: key, name: name, current: key == networkKey,
                                  role: NetworkDirectory.role(pack: pack != nil, hotspot: hotspot || isSavedHotspot,
                                                              metered: metered, home: facts.home.contains(key), signIn: facts.signIn.contains(key)),
                                  metered: metered, budgetGB: pack == nil && mode != .off ? budgetLimitGB(on: key) : nil, packName: pack?.name,
                                  lastSeen: key == networkKey ? nil : seen[key])
        }
        return NetworkDirectory.sorted(listings)
    }
}
