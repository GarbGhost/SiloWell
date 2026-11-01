// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tactra",
    defaultLocalization: "ru",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Tactra", targets: ["SiloWellApp"])
    ],
    targets: [
        .executableTarget(
            name: "SiloWellApp",
            path: "Sources/SiloWellApp",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "TactraTests",
            dependencies: ["SiloWellApp"],
            path: "Tests/TactraTests"
        )
    ]
)
