// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-agent",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "SwiftAgent", targets: ["SwiftAgent"]),
        .library(name: "SwiftAgentUI", targets: ["SwiftAgentUI"]),
        .executable(name: "SwiftAgentGallery", targets: ["SwiftAgentGallery"])
    ],
    targets: [
        .target(name: "SwiftAgent"),
        .target(name: "SwiftAgentUI", dependencies: ["SwiftAgent"]),
        .executableTarget(name: "SwiftAgentGallery", dependencies: ["SwiftAgent", "SwiftAgentUI"]),
        .testTarget(name: "SwiftAgentTests", dependencies: ["SwiftAgent"]),
        .testTarget(name: "SwiftAgentUITests", dependencies: ["SwiftAgentUI"]),
        .testTarget(name: "SwiftAgentGalleryTests", dependencies: ["SwiftAgentGallery"])
    ],
    swiftLanguageModes: [.v5]
)
