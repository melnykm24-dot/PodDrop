// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PodDrop",
    defaultLocalization: "uk",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PodDrop", targets: ["PodDrop"])
    ],
    targets: [
        .executableTarget(
            name: "PodDrop",
            path: "Sources/PodDrop"
        ),
        .testTarget(
            name: "PodDropTests",
            dependencies: ["PodDrop"],
            path: "Tests/PodDropTests"
        )
    ]
)
