import Foundation
import Testing
@testable import KilobatCLI
@testable import KilobatCore

struct PublicResourceTests {
    @MainActor @Test func publicToolReferenceMatchesDiscovery() async throws {
        let server = MCPServer(name: "kilobat", title: "Kilobat", version: "test", instructions: MCPCLI.instructions, tools: MCPCLI.tools) { _ in }
        let reply = await server.respond(to: ["jsonrpc": "2.0", "method": "tools/list", "id": 1])
        let result = try #require(reply?["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        #expect(!tools.isEmpty)

        for name in ["set_ask_destinations", "change_settings", "set_profile_goal", "set_destination_rule", "set_blocklist", "watch_route"] {
            let tool = try #require(tools.first { $0["name"] as? String == name })
            let hints = try #require(tool["annotations"] as? [String: Any])
            #expect(hints["readOnlyHint"] as? Bool == false, "\(name) has side effects")
            #expect(hints["destructiveHint"] as? Bool == (name != "watch_route"), "\(name) must report whether it changes settings")
        }

        let readme = try String(contentsOf: RepoFiles.root.appendingPathComponent("README.md"), encoding: .utf8)
        let start = readme.components(separatedBy: "<!-- BEGIN MCP TOOL CATALOGUE -->")
        try #require(start.count == 2)
        let end = start[1].components(separatedBy: "<!-- END MCP TOOL CATALOGUE -->")
        try #require(end.count == 2)
        let rows = try tools.map { tool in
            let name = try #require(tool["name"] as? String)
            let title = try #require(tool["title"] as? String)
            let escapedTitle = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|")
            return "| `\(name)` | \(escapedTitle) |"
        }
        let table = (["", "| Tool | Title |", "| --- | --- |"] + rows + [""]).joined(separator: "\n")
        #expect(end[0] == table, "Rebuild kilobat and run python3 script/test_mcp.py --write-catalog")
    }

    @Test func publicPackageBundlesOfflineLookupData() throws {
        let resource = try #require(GeoIP.resources.first)
        // The first lookup is the SwiftPM module bundle, independent of an installed app.
        #expect(resource.path.contains("KilobatCLI_KilobatCore.bundle"))
        for name in ["countries.deflate", "centroids.json", "oui.deflate", "networks.deflate"] {
            #expect(FileManager.default.fileExists(atPath: resource.appendingPathComponent(name).path), "missing bundled resource: \(name)")
        }
        let dictionary = Explainer(json: try Data(contentsOf: resource.appendingPathComponent("explainer.json")))
        #expect(dictionary.available)
        #expect(dictionary.process(path: "/usr/libexec/nsurlsessiond")?.slug == "nsurlsessiond")
        #expect(dictionary.host("gateway.icloud.com")?.slug == "gateway-icloud-com")
        #expect(GeoIP.shared.available)
        #expect(NetworkOwners.shared.available)
        #expect(NetworkOwners.shared.owner("140.82.121.4") == "github")
        #expect(GeoIP.shared.country("1.1.1.1") != nil)
        #expect(DeviceVendors.shared.vendor(for: "00:1b:63:00:00:01") == "Apple")
    }
}
