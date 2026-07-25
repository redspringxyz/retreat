import Foundation

/// Why Retreat cannot currently verify that the full Scope is being enforced.
///
/// Three causes, because ADR 0018 names three failures and the user-facing
/// difference between them is real: Retreat is repairing its own state, Retreat
/// cannot confirm enforcement through the network path in front of it, or
/// Retreat has nothing valid left to enforce and has stopped blocking. All
/// three are Degraded — an honesty state, never an off state — and none of them
/// is a lever the user can pull to weaken a Commitment (ui-spec §11).
public enum DegradedReason: String, Hashable, Sendable, Codable, CaseIterable {
    /// Current Commitment state could not be read and Retreat is continuing
    /// from a verified last-known-good copy while it repairs (story 67).
    case recoveringFromCorruption

    /// The network path changed materially — a VPN came up, an interface
    /// changed — and revalidation through the new path did not pass
    /// (stories 75–76).
    case pathUnverified

    /// Nothing valid could be recovered, so Retreat is not blocking. It fails
    /// open rather than risk blocking all external traffic, says so, and keeps
    /// trying until the End Time (stories 69–70, 72).
    case failedOpen
}

/// The daemon's whole answer to "is the Scope actually being enforced?".
///
/// Two values only, matching ``CommitmentHealth``: Retreat has verified
/// enforcement, or it has not and can say why. There is deliberately no
/// "probably fine" in between — status language reflects evidence, not
/// optimism (ui-spec §2).
public enum EnforcementHealthStatus: Hashable, Sendable, Codable {
    case healthy
    case degraded(DegradedReason)

    public var health: CommitmentHealth {
        switch self {
        case .healthy: .healthy
        case .degraded: .degraded
        }
    }

    public var isHealthy: Bool { self == .healthy }

    /// Why enforcement is unverified, or `nil` when it is verified.
    public var degradedReason: DegradedReason? {
        guard case .degraded(let reason) = self else { return nil }
        return reason
    }
}
