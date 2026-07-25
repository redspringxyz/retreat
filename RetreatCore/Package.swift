// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RetreatCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RetreatCore", targets: ["RetreatCore"]),
        .library(name: "RetreatStorage", targets: ["RetreatStorage"]),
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
        // App-side durable storage for the Website/Group collection and
        // preferences (ticket 0002). Kept out of RetreatCore so the domain
        // model the daemon and content filter link against stays free of
        // file I/O; active Commitment and Scope state is the daemon's
        // (tickets 0003/0006), never this store's.
        .target(
            name: "RetreatStorage",
            dependencies: ["RetreatCore"]
        ),
        .testTarget(
            name: "RetreatStorageTests",
            dependencies: ["RetreatStorage"]
        ),
    ]
)
