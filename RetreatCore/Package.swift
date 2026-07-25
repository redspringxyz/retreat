// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RetreatCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RetreatCore", targets: ["RetreatCore"]),
        .library(name: "RetreatStorage", targets: ["RetreatStorage"]),
        .library(name: "RetreatIPC", targets: ["RetreatIPC"]),
        .library(name: "RetreatAuthority", targets: ["RetreatAuthority"]),
        .library(name: "RetreatFiltering", targets: ["RetreatFiltering"]),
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
        // The XPC vocabulary shared by the app, the menu bar process and the
        // daemon (ticket 0003): the protocol, its requests and statuses, and
        // the client that speaks it. Linked by presentation processes, which
        // must never link RetreatAuthority — they command, they do not decide.
        .target(
            name: "RetreatIPC",
            dependencies: ["RetreatCore"]
        ),
        .testTarget(
            name: "RetreatIPCTests",
            dependencies: ["RetreatIPC"]
        ),
        // The enforcement mechanism's decidable half (ticket 0005): the
        // evidence-bounded flow-attribution rules, the bounded in-memory name
        // associations, and the daemon→provider Scope delivery. Kept out of
        // the RetreatFilter system-extension target so the rules that decide
        // whether a Commitment holds can be tested by `swift test` instead of
        // only by a signed, approved, human-installed extension.
        .target(
            name: "RetreatFiltering",
            dependencies: ["RetreatCore"]
        ),
        .testTarget(
            name: "RetreatFilteringTests",
            dependencies: ["RetreatFiltering"]
        ),
        // The privileged side: the Commitment authority state machine, its
        // durable checkpoint, the XPC service, and filter arming. Linked only
        // by the RetreatDaemon executable (ADR 0013).
        .target(
            name: "RetreatAuthority",
            dependencies: ["RetreatCore", "RetreatIPC", "RetreatFiltering"]
        ),
        .testTarget(
            name: "RetreatAuthorityTests",
            dependencies: ["RetreatAuthority"]
        ),
    ]
)
