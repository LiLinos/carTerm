// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "S2SFTP",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "s2sftp", targets: ["s2sftp"]),
    ],
    targets: [
        .target(name: "SFTPCore"),
        .executableTarget(name: "s2sftp", dependencies: ["SFTPCore"]),
        .testTarget(name: "SFTPCoreTests", dependencies: ["SFTPCore"]),
    ]
)
