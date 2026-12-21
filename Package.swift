// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-agent",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "SwiftAgent", targets: ["SwiftAgent"]),
        .library(name: "SwiftAgentUI", targets: ["SwiftAgentUI"]),
        .library(name: "SwiftAgentCodeMode", targets: ["SwiftAgentCodeMode"]),
        // The Code Mode runner SwiftAgentCodeMode starts for each script; apps embed it beside their executable.
        .executable(name: "swift-agent-ocaml", targets: ["SwiftAgentOCamlRunner"]),
        .executable(name: "SwiftAgentGallery", targets: ["SwiftAgentGallery"])
    ],
    targets: [
        .target(name: "SwiftAgent"),
        .target(name: "SwiftAgentUI", dependencies: ["SwiftAgent"]),
        .target(
            name: "SwiftAgentCodeMode",
            dependencies: ["SwiftAgent"],
            resources: [.copy("Resources/toplevel.js")],
            linkerSettings: [.linkedFramework("JavaScriptCore")]
        ),
        .executableTarget(name: "SwiftAgentOCamlRunner", dependencies: ["SwiftAgentCodeMode"]),
        .executableTarget(name: "SwiftAgentGallery", dependencies: ["SwiftAgent", "SwiftAgentUI"]),
        .testTarget(name: "SwiftAgentTests", dependencies: ["SwiftAgent"]),
        .testTarget(name: "SwiftAgentUITests", dependencies: ["SwiftAgentUI"]),
        .testTarget(name: "SwiftAgentGalleryTests", dependencies: ["SwiftAgentGallery"]),
        // Depends on the runner so it is built beside the tests, which run scripts with it.
        .testTarget(name: "SwiftAgentCodeModeTests", dependencies: ["SwiftAgentCodeMode", "SwiftAgentOCamlRunner"])
    ],
    swiftLanguageModes: [.v5]
)
