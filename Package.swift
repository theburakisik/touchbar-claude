// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TouchBarClaude",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "touchbar-claude", targets: ["App"]),
        .executable(name: "touchbar-claude-hook", targets: ["Hook"]),
    ],
    targets: [
        .target(name: "TouchBarClaudeCore"),
        .executableTarget(name: "Hook", dependencies: ["TouchBarClaudeCore"]),
        .executableTarget(name: "App", dependencies: ["TouchBarClaudeCore"]),
        .testTarget(name: "TouchBarClaudeCoreTests", dependencies: ["TouchBarClaudeCore"]),
    ]
)
