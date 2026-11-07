// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AreaChainCore",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "CoreContracts", targets: ["CoreContracts"]),
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "ApplicationCore", targets: ["ApplicationCore"])
    ],
    targets: [
        .target(name: "CoreContracts"),
        .target(name: "Domain", dependencies: ["CoreContracts"]),
        .target(name: "ApplicationCore", dependencies: ["CoreContracts", "Domain"]),
        .testTarget(name: "AreaChainCoreTests", dependencies: ["CoreContracts", "Domain", "ApplicationCore"],
                    exclude: ["CompileFixtures"])
    ]
)
