import Foundation
import Network

/// What the daemon needs to know about the network path in front of it, and
/// nothing else.
///
/// Deliberately small. ADR 0018 does not ask Retreat to understand networks; it
/// asks Retreat to notice when the path it validated enforcement through has
/// been replaced by a different one, and to go and check again. Three facts
/// answer that: whether there is a usable path at all, whether a VPN is
/// carrying it, and which interfaces it runs over.
///
/// Held in memory only. None of it is written to the durable record or to any
/// diagnostic that outlives the process — it is network configuration, not
/// browsing, but ADR 0011's habit of keeping nothing is the right one.
public struct NetworkPathSnapshot: Hashable, Sendable {
    /// Whether the path can carry traffic.
    public let isSatisfied: Bool

    /// Whether a VPN interface is part of the path. Retreat does not ban VPNs
    /// (ADR 0018, story 77) — it revalidates when one appears or disappears.
    public let usesVPN: Bool

    /// The interfaces the path runs over, by name.
    public let interfaces: Set<String>

    public init(isSatisfied: Bool, usesVPN: Bool, interfaces: Set<String>) {
        self.isSatisfied = isSatisfied
        self.usesVPN = usesVPN
        self.interfaces = interfaces
    }

    /// Whether moving from `previous` to this path is material enough to
    /// revalidate.
    ///
    /// Any difference in these three facts is material, because any of them can
    /// change whether the content filter sees the traffic: a VPN coming up, a
    /// swap from Wi-Fi to Ethernet, the path going away and returning. What is
    /// deliberately *not* here is everything that changes constantly without
    /// changing enforcement — a DHCP renewal, a new DNS server, a link-quality
    /// hint — because revalidating on those would mean probing the network
    /// every few minutes for the life of a Commitment and calling the result
    /// health.
    public func isMaterialChange(from previous: NetworkPathSnapshot) -> Bool {
        self != previous
    }
}

/// Where the daemon learns that the network path changed.
///
/// A protocol because `NWPathMonitor` needs a real network stack: tests drive
/// the revalidation path by handing over snapshots directly.
public protocol NetworkPathObserving: Sendable {
    /// Every path the Mac has, starting with the current one.
    func pathUpdates() -> AsyncStream<NetworkPathSnapshot>
}

/// The real thing: `NWPathMonitor`, translated into ``NetworkPathSnapshot``.
public struct SystemNetworkPathObserver: NetworkPathObserving {
    private let queue: DispatchQueue

    public init(queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.daemon.path")) {
        self.queue = queue
    }

    public func pathUpdates() -> AsyncStream<NetworkPathSnapshot> {
        let queue = queue
        return AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(Self.snapshot(of: path))
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: queue)
        }
    }

    static func snapshot(of path: NWPath) -> NetworkPathSnapshot {
        NetworkPathSnapshot(
            isSatisfied: path.status == .satisfied,
            // macOS reports VPN tunnels as `.other`; there is no dedicated VPN
            // interface type in `NWInterface.InterfaceType`.
            usesVPN: path.usesInterfaceType(.other),
            interfaces: Set(path.availableInterfaces.map(\.name))
        )
    }
}
