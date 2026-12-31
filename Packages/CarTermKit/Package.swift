// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CarTermKit",
    // User-visible text: Chinese originals, English in each module's String Catalog (§9.8).
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TerminalEngine", targets: ["TerminalEngine"]),
        .library(name: "SSHControl", targets: ["SSHControl"]),
        .library(name: "SFTPKit", targets: ["SFTPKit"]),
        .library(name: "SessionCore", targets: ["SessionCore"]),
        .library(name: "Updates", targets: ["Updates"]),
        // carTerm in a phone's browser (technical-design.md §21).
        .library(name: "WebRemote", targets: ["WebRemote"]),
        // For the tool that keeps programs while carTerm is away (technical-design.md §20.2).
        .library(name: "CarTermPTY", targets: ["CarTermPTY"]),
    ],
    dependencies: [
        // Pinned exactly (CLAUDE.md). 2.2.2026112201 == commit 897b6df, upstream ghostty 5ebe501a.
        // Upgrading is a separate change with an IME regression pass.
        .package(url: "https://github.com/Lakr233/libghostty-spm", exact: "2.2.2026112201"),
        // App updates (technical-design.md §9.9). Scripts/dist/trim-sparkle.sh takes out of a
        // release what carTerm does not use.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    ],
    targets: [
        // The only module allowed to import GhosttyKit.
        .target(
            name: "TerminalEngine",
            dependencies: [.product(name: "GhosttyKit", package: "libghostty-spm"), "CarTermPTY"],
            resources: [.process("Resources")]
        ),
        // forkpty for host-managed terminal IO (technical-design.md §4.7).
        .target(name: "CarTermPTY"),
        .target(name: "SSHControl", resources: [.process("Resources")]),
        .target(name: "SFTPKit", resources: [.process("Resources")]),
        .target(name: "SessionCore", dependencies: ["SSHControl", "SFTPKit"], resources: [.process("Resources")]),
        .target(name: "WebRemote", dependencies: ["SessionCore", "SFTPKit"]),
        // The only module that imports Sparkle.
        .target(name: "Updates", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        // Development tool: the app's transfer path from the command line (M2 acceptance).
        .executableTarget(name: "carterm-transfer", dependencies: ["SessionCore", "SFTPKit", "SSHControl"]),
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "TerminalEngineTests", dependencies: ["TerminalEngine", "CarTermPTY", "TestSupport"]),
        .testTarget(name: "SSHControlTests", dependencies: ["SSHControl", "TestSupport"]),
        .testTarget(name: "SFTPKitTests", dependencies: ["SFTPKit", "TestSupport"]),
        .testTarget(name: "SessionCoreTests", dependencies: ["SessionCore", "SFTPKit", "TestSupport"]),
        // Against the service itself (`make service`).
        .testTarget(name: "WebRemoteTests", dependencies: ["WebRemote", "TerminalEngine", "SFTPKit", "TestSupport"]),
    ]
)
