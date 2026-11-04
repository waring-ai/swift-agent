// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-agent",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SwiftAgent", targets: ["SwiftAgent"])
    ],
    targets: [
        .target(name: "SwiftAgent"),
        .testTarget(name: "SwiftAgentTests", dependencies: ["SwiftAgent"])
    ],
    swiftLanguageModes: [.v5]
)
