// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RetreatCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RetreatCore", targets: ["RetreatCore"])
    ],
    targets: [
        .target(
            name: "RetreatCore",
            resources: [.copy("Resources/public_suffix_list.dat")]
        ),
        .testTarget(
            name: "RetreatCoreTests",
            dependencies: ["RetreatCore"]
        ),
    ]
)
