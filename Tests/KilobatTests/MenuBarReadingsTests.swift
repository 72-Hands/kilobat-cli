import Foundation
import Testing
@testable import KilobatCore

struct MenuBarReadingsTests {
    @Test func anEmptyOrderIsTheBuiltInOne() {
        #expect(MenuBarReadings.order(nil) == MenuBarReadings.names)
        #expect(MenuBarReadings.order("") == ["download", "upload", "latency", "speed", "vpn", "budget", "game"], "the order the menu bar always had")
        #expect(MenuBarReadings.stored(MenuBarReadings.names) == "", "the built-in order is stored as nothing, so it stays a default")
    }

    @Test func aStoredOrderIsCleanedAndCompleted() {
        #expect(MenuBarReadings.order("latency, vpn,latency,nonsense") == ["latency", "vpn", "download", "upload", "speed", "budget", "game"])
        #expect(MenuBarReadings.stored(["game", "download"]) == "game,download,upload,latency,speed,vpn,budget")
    }

    @Test func shownReadingsGoFirstAndHiddenOnesKeepTheirPlace() {
        let order = MenuBarReadings.order("vpn,download")
        #expect(MenuBarReadings.arranged(shown: ["latency", "vpn"], in: order) == ["latency", "vpn", "download", "upload", "speed", "budget", "game"])
    }

    @Test func movingStopsAtTheEnds() {
        let shown = ["download", "latency", "vpn"]
        #expect(MenuBarReadings.moving("latency", by: -1, in: shown) == ["latency", "download", "vpn"])
        #expect(MenuBarReadings.moving("vpn", by: 1, in: shown) == shown)
        #expect(MenuBarReadings.moving("download", by: -5, in: shown) == shown)
        #expect(MenuBarReadings.moving("game", by: 1, in: shown) == shown, "a hidden reading doesn't move")
    }

    @Test func aSettingsFileCarriesOnlyKnownNames() {
        #expect(MenuBarReadings.valid(""))
        #expect(MenuBarReadings.valid("game,download"))
        #expect(!MenuBarReadings.valid("game,game"))
        #expect(!MenuBarReadings.valid("download,,upload"))
        #expect(!MenuBarReadings.valid("clock"))
    }
}
