// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tactra",
    defaultLocalization: "ru",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Tactra", targets: ["TactraApp"])
    ],
    targets: [
        .executableTarget(
            name: "TactraApp",
            path: "Sources/TactraApp",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "TactraTests",
            dependencies: ["TactraApp"],
            path: "Tests/TactraTests"
        )
    ]
)
