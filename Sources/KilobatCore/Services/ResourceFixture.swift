#if APP_RESOURCE_QA
import Foundation

@_spi(ResourceQA) public enum ResourceFixture {
    @MainActor public static var sampleAwake: (@MainActor @Sendable (Bool) async -> Bool)?

    public static func filter(failed: Bool) -> Bool {
        var preferences = SavedPreferences()
        preferences.killSwitch = true
        var exit = ExitPath(interface: "utun2", tunnel: true)
        if failed { exit.owner = TunnelOwner(process: "mihomo", app: "Kumo", proxy: true) }
        let policy = KillSwitchState.evaluate(preferences, pro: true, filterActive: true, exit: exit, armed: true).policy()
        let rules = FilterController.policy(preferences, budgetReached: false, killSwitch: policy, boot: "fixture", uptime: 1)
        return !rules.isEmpty && policy.blocks() == failed
    }

    public static func power(connected: Bool) -> PowerState {
        PowerState(batteryPercent: 80, onAC: connected, thermal: "nominal", lowPowerMode: false)
    }
}
#endif
