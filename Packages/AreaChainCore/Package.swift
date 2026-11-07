// swift-tools-version: 6.0
import PackageDescription

var probeProducts: [Product] = []
var probeTargets: [Target] = []
#if os(macOS)
probeProducts = [.executable(name: "TaskStoreProcessProbe", targets: ["TaskStoreProcessProbe"])]
probeTargets = [.executableTarget(name: "TaskStoreProcessProbe", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "LocalData",
    .product(name: "GRDB", package: "GRDB.swift")])]
#endif

let package = Package(
    name: "AreaChainCore",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "CoreContracts", targets: ["CoreContracts"]),
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "ApplicationCore", targets: ["ApplicationCore"]),
        .library(name: "LocalData", targets: ["LocalData"])
    ] + probeProducts,
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0")],
    targets: [
        .target(name: "CoreContracts"),
        .target(name: "Domain", dependencies: ["CoreContracts"]),
        .target(name: "ApplicationCore", dependencies: ["CoreContracts", "Domain"]),
        .target(name: "LocalData", dependencies: ["CoreContracts", "Domain", "ApplicationCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "AreaChainCoreTests", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "LocalData",
                    .product(name: "GRDB", package: "GRDB.swift")],
                    exclude: ["CompileFixtures"])
    ] + probeTargets
)
