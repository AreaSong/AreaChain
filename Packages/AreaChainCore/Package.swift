// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AreaChainCore",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11)],
    products: [.library(name: "CoreContracts", targets: ["CoreContracts"])],
    targets: [
        .target(name: "CoreContracts"),
        .testTarget(name: "AreaChainCoreTests", dependencies: ["CoreContracts"], exclude: ["CompileFixtures"])
    ]
)
