// swift-tools-version: 6.0
import PackageDescription

var probeProducts: [Product] = []
var probeTargets: [Target] = []
var probeTestDependencies: [Target.Dependency] = []
#if os(macOS)
probeTestDependencies = ["TaskStoreProcessProbe"]
probeProducts = [.executable(name: "TaskStoreProcessProbe", targets: ["TaskStoreProcessProbe"])]
probeTargets = [.executableTarget(name: "TaskStoreProcessProbe", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "LocalData",
    "CoreDataCandidate", "TaskStoreCoding",
    .product(name: "GRDB", package: "GRDB.swift")])]
#endif

let package = Package(
    name: "AreaChainCore",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11)],
    products: [
        .library(name: "CoreContracts", targets: ["CoreContracts"]),
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "ApplicationCore", targets: ["ApplicationCore"]),
        .library(name: "LocalData", targets: ["LocalData"]),
        .library(name: "CoreDataCandidate", targets: ["CoreDataCandidate"])
    ] + probeProducts,
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.0")],
    targets: [
        .target(name: "CoreContracts"),
        .target(name: "Domain", dependencies: ["CoreContracts"]),
        .target(name: "ApplicationCore", dependencies: ["CoreContracts", "Domain"]),
        .target(name: "TaskStoreCoding", dependencies: ["CoreContracts", "Domain", "ApplicationCore"]),
        .target(name: "LocalData", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "TaskStoreCoding",
            .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "CoreDataCandidate", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "TaskStoreCoding"]),
        .testTarget(name: "AreaChainCoreTests", dependencies: ["CoreContracts", "Domain", "ApplicationCore", "LocalData",
                    "CoreDataCandidate", "TaskStoreCoding",
                    .product(name: "GRDB", package: "GRDB.swift")] + probeTestDependencies,
                    exclude: ["CompileFixtures"])
    ] + probeTargets
)
