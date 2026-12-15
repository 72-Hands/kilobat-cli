import Foundation
import Testing
@testable import KilobatCore

/// The menu bar's connection icon: which port it shows and when it carries the VPN shield.
struct ConnectionGlyphTests {
    private func radio(ssid: String? = "Home", rssi: Int? = -55, off: Bool? = nil, security: String? = "WPA3 Personal") -> RadioSample {
        var sample = RadioSample(ssid: ssid, interface: "en0", rssi: rssi, noise: -92, transmitMbps: 866, channel: 36, band: "5 GHz")
        sample.radioOff = off; sample.security = security
        return sample
    }
    private let unjoined = RadioSample(ssid: nil, interface: "en0", rssi: nil, noise: nil, transmitMbps: nil, channel: nil, band: nil)

    @Test func vpnOverWiFiKeepsTheFanAndAddsTheShield() {
        let glyph = ConnectionGlyph.route(exit: ExitPath(interface: "utun4"), radio: radio(), wired: nil, hotspot: false)
        #expect(glyph == ConnectionGlyph(base: .wifi(rssi: -55), badge: .vpn))
        let phone = ConnectionGlyph.route(exit: ExitPath(interface: "utun4"), radio: radio(), wired: nil, hotspot: true)
        #expect(phone == ConnectionGlyph(base: .hotspot, badge: .vpn))
    }

    @Test func vpnLeftOverWithWiFiOffShowsWiFiOffWithoutAShield() {
        var off = unjoined; off.radioOff = true
        let glyph = ConnectionGlyph.route(exit: ExitPath(interface: "utun4"), radio: off, wired: nil, hotspot: false)
        #expect(glyph == ConnectionGlyph(base: .off))
    }

    @Test func vpnLeftOverWithNoNetworkJoinedShowsTheDimmedFan() {
        let glyph = ConnectionGlyph.route(exit: ExitPath(interface: "utun4"), radio: unjoined, wired: nil, hotspot: false)
        #expect(glyph == ConnectionGlyph(base: .idle))
    }

    @Test func vpnOverACableShowsThatCablesPort() {
        var exit = ExitPath(interface: "utun4")
        exit.connectedPorts = ["en7": "Thunderbolt Ethernet", "en5": "iPhone USB"]
        #expect(ConnectionGlyph.route(exit: exit, radio: radio(), wired: "en7", hotspot: false) == ConnectionGlyph(base: .route(symbol: "network"), badge: .vpn))
        #expect(ConnectionGlyph.route(exit: exit, radio: unjoined, wired: "en5", hotspot: false) == ConnectionGlyph(base: .route(symbol: "personalhotspot"), badge: .vpn))
    }

    @Test func openNetworkWarnsOnlyWhileTrafficCrossesIt() {
        let open = radio(security: "Open")
        #expect(ConnectionGlyph.route(exit: ExitPath(interface: "en0", port: "Wi-Fi"), radio: open, wired: nil, hotspot: false).badge == .exposed)
        #expect(ConnectionGlyph.route(exit: ExitPath(interface: "utun4"), radio: open, wired: nil, hotspot: false).badge == .vpn)
    }

    @Test func noRouteFollowsTheRadio() {
        #expect(ConnectionGlyph.route(exit: nil, radio: unjoined, wired: nil, hotspot: false) == ConnectionGlyph(base: .idle))
        var off = unjoined; off.radioOff = true
        #expect(ConnectionGlyph.route(exit: nil, radio: off, wired: nil, hotspot: false) == ConnectionGlyph(base: .off))
    }

    @Test func wifiPortNeverFallsBackToTheGlobeWhenRadioInterfaceIsMissing() {
        let noInterface = RadioSample(ssid: "Home", interface: nil, rssi: -55, noise: -92, transmitMbps: 866, channel: 36, band: "5 GHz")
        let direct = ExitPath(interface: "en0", port: "Wi-Fi")
        #expect(ConnectionGlyph.route(exit: direct, radio: noInterface, wired: nil, hotspot: false) == ConnectionGlyph(base: .wifi(rssi: -55)))
        var tunneled = ExitPath(interface: "utun4")
        tunneled.connectedPorts = ["en0": "Wi-Fi"]
        #expect(ConnectionGlyph.route(exit: tunneled, radio: noInterface, wired: "en0", hotspot: false) == ConnectionGlyph(base: .wifi(rssi: -55), badge: .vpn))
    }

    @Test func busyScanIsAWaitNotAFailure() {
        #expect(WiFiScanBusy.matches(NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))))
        #expect(WiFiScanBusy.matches(WiFiScanBusy()))
        #expect(!WiFiScanBusy.matches(NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))))
        #expect(WiFiScanBusy().errorDescription?.contains("Resource busy") == false)
    }
}
