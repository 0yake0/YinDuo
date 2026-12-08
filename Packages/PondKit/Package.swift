// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PondKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PondKit", targets: ["PondKit"]),
        .executable(name: "PondSnapshot", targets: ["PondSnapshot"]),
    ],
    targets: [
        .target(name: "PondKit", resources: [.copy("Assets")]),
        .executableTarget(name: "PondSnapshot", dependencies: ["PondKit"]),
    ]
)
