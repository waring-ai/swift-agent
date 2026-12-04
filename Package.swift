// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-agent",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "SwiftAgent", targets: ["SwiftAgent"]),
        .library(name: "SwiftAgentUI", targets: ["SwiftAgentUI"])
    ],
    targets: [
        .target(name: "SwiftAgent"),
        .target(name: "SwiftAgentUI", dependencies: ["SwiftAgent"]),
        .testTarget(name: "SwiftAgentTests", dependencies: ["SwiftAgent"]),
        .testTarget(name: "SwiftAgentUITests", dependencies: ["SwiftAgentUI"])
    ],
    swiftLanguageModes: [.v5]
)
