import Foundation

struct CLIBuildVersion {
    let commit: String
    let date: String

    var fields: [String: String] {
        ["version": KilobatCLI.version, "commit": commit, "date": date]
    }

    static func load() -> Self {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let folder = executable.deletingLastPathComponent()
        let directories = folder.lastPathComponent == "Helpers"
            ? [folder, folder.deletingLastPathComponent().appendingPathComponent("Resources")]
            : [folder]
        for directory in directories {
            if let data = try? String(contentsOf: directory.appendingPathComponent("kilobat-build.txt"), encoding: .utf8),
               let version = parse(data) { return version }
        }
        // A plain SwiftPM build has no stamp, and the checkout can change after compilation.
        return Self(commit: "unknown", date: "unknown")
    }

    private static func parse(_ text: String) -> Self? {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, parts[0].range(of: #"^[0-9a-f]{7,40}$"#, options: .regularExpression) != nil,
              parts[1].range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return Self(commit: parts[0], date: parts[1])
    }
}
