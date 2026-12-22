// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "KilobatCLI",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "kilobat", targets: ["KilobatCLI"])],
    targets: [
        .target(name: "KilobatCore", resources: [.process("Resources")]),
        .executableTarget(name: "KilobatCLI", dependencies: ["KilobatCore"]),
        .target(name: "TestEnvironment", path: "Tests/TestEnvironment", publicHeadersPath: "."),
        .testTarget(name: "KilobatTests", dependencies: ["TestEnvironment", "KilobatCore"])
    ]
)
