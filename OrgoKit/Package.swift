// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OrgoKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "OrgoKit", targets: ["OrgoKit"])],
    targets: [
        .target(name: "OrgoKit"),
        .executableTarget(name: "orgo-probe", dependencies: ["OrgoKit"]),
        .testTarget(name: "OrgoKitTests", dependencies: ["OrgoKit"]),
    ]
)
