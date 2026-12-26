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
        .target(
            name: "SiftAppModel",
            dependencies: ["SiftCore"],
            path: "Sift/App",
            exclude: ["RootView.swift"]
        ),
        .testTarget(
            name: "SiftCoreTests",
            dependencies: ["SiftCore", "SiftAppModel"],
            path: "SiftTests"
        ),
    ]
)
