// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SiloWell",
    defaultLocalization: "ru",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SiloWell", targets: ["SiloWellApp"])
    ],
    targets: [
        .executableTarget(
            name: "SiloWellApp",
            path: "Sources/SiloWellApp",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "SiloWellTests",
            dependencies: ["SiloWellApp"],
            path: "Tests/SiloWellTests"
        )
    ]
)
