// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CarTermKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TerminalEngine", targets: ["TerminalEngine"]),
        .library(name: "SSHControl", targets: ["SSHControl"]),
        .library(name: "SFTPKit", targets: ["SFTPKit"]),
        .library(name: "SessionCore", targets: ["SessionCore"]),
    ],
    dependencies: [
        // Pinned exactly (CLAUDE.md). 2.2.2026112201 == commit 897b6df, upstream ghostty 5ebe501a.
        // Upgrading is a separate change with an IME regression pass.
        .package(url: "https://github.com/Lakr233/libghostty-spm", exact: "2.2.2026112201"),
    ],
    targets: [
        // The only module allowed to import GhosttyKit.
        .target(
            name: "TerminalEngine",
            dependencies: [.product(name: "GhosttyKit", package: "libghostty-spm")]
        ),
        .target(name: "SSHControl"),
        .target(name: "SFTPKit"),
        .target(name: "SessionCore", dependencies: ["SSHControl", "SFTPKit"]),
        // Development tool: the app's transfer path from the command line (M2 acceptance).
        .executableTarget(name: "carterm-transfer", dependencies: ["SessionCore", "SFTPKit", "SSHControl"]),
        .testTarget(name: "TerminalEngineTests", dependencies: ["TerminalEngine"]),
        .testTarget(name: "SSHControlTests", dependencies: ["SSHControl"]),
        .testTarget(name: "SFTPKitTests", dependencies: ["SFTPKit"]),
        .testTarget(name: "SessionCoreTests", dependencies: ["SessionCore", "SFTPKit"]),
    ]
)
