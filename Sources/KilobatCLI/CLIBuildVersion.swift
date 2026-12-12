import Foundation
import KilobatCore

struct CLIBuildVersion {
    let commit: String
    let date: String

    var fields: [String: String] {
        ["version": KilobatCLI.version, "commit": commit, "date": date]
    }

    static func load() async -> Self {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let folder = executable.deletingLastPathComponent()
        let directories = folder.lastPathComponent == "Helpers"
            ? [folder, folder.deletingLastPathComponent().appendingPathComponent("Resources")]
            : [folder]
        for directory in directories {
            if let data = try? String(contentsOf: directory.appendingPathComponent("kilobat-build.txt"), encoding: .utf8),
               let version = parse(data) { return version }
        }
        // SwiftPM source builds have no packaging step. Only look in the checkout that contains
        // the executable, never the user's working directory.
        var parent = folder
        for _ in 0..<6 {
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent("Sources/KilobatCLI/KilobatCLI.swift").path) {
                let result = await CommandRunner.run("/usr/bin/git", ["-C", parent.path, "log", "-1", "--format=%h %cs"], timeout: 2)
                if result.status == 0, let version = parse(result.output) { return version }
            }
            parent.deleteLastPathComponent()
        }
        return Self(commit: "unknown", date: "unknown")
    }

    private static func parse(_ text: String) -> Self? {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, parts[0].range(of: #"^[0-9a-f]{7,40}$"#, options: .regularExpression) != nil,
              parts[1].range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return Self(commit: parts[0], date: parts[1])
    }
}
