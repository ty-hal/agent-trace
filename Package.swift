// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentTrace",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "AgentTrace",
            path: "Sources/AgentTrace",
            resources: [
                .copy("Resources/antigravity.pdf"),
                .copy("Resources/claude.pdf"),
                .copy("Resources/codex.pdf"),
                .copy("Resources/opencode.pdf"),
                .copy("Resources/vercel.pdf"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]),
        .testTarget(
            name: "AgentTraceTests",
            dependencies: ["AgentTrace"],
            path: "Tests/AgentTraceTests",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]),
    ])
