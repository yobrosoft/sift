// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "SiftCore", targets: ["SiftCore"]),
    ],
    targets: [
        .target(
            name: "SiftCore",
            path: "SiftCore"
        ),
        .testTarget(
            name: "SiftCoreTests",
            dependencies: ["SiftCore"],
            path: "SiftTests"
        ),
    ]
)
