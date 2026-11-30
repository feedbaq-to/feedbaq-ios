// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Feedbaq",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "Feedbaq", targets: ["Feedbaq"]),
    ],
    targets: [
        .target(name: "Feedbaq"),
        .testTarget(name: "FeedbaqTests", dependencies: ["Feedbaq"]),
    ]
)
