import Foundation
import Testing

/// Settings › Notifications' presets and group switches write through one function, read here as text: they may
/// silence a notification but never turn a feature off (call, remote session, stream or cloud gaming reports).
struct NotificationPresetTests {
    private static let page = RepoFiles.root.appendingPathComponent("Sources/Kilobat/Views/NotificationSettingsPage.swift")

    @Test(.enabled(if: RepoFiles.has("Sources/Kilobat/Views/NotificationSettingsPage.swift"))) func presetsNeverTurnAFeatureOff() throws {
        let text = try String(contentsOf: Self.page, encoding: .utf8)
        let start = try #require(text.range(of: "private func write(_ alert: NotificationAlert, _ on: Bool)"))
        let end = try #require(text.range(of: "/// A switch moved by hand", range: start.upperBound..<text.endIndex))
        let write = String(text[start.upperBound..<end.lowerBound])
        for feature in ["calls.enabled", "remote.enabled", "streams.enabled", "games.enabled", "callMode"] {
            #expect(!write.contains(feature), "a preset or group switch writes \(feature), a feature switch")
        }
        #expect(write.contains("remote.notify = on"), "remote sessions' banner is their notify switch")
    }
}
