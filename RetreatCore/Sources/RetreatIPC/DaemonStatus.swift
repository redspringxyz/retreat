import Foundation
import RetreatCore

/// Everything a presentation surface needs to render one consistent truth
/// about the active Commitment (ADR 0006, 0013): the daemon's whole answer to
/// "what is happening right now?".
public struct DaemonStatus: Hashable, Sendable, Codable {
    /// The instant the daemon composed this status. Projections inside it are
    /// relative to this instant.
    public let observedAt: Date

    public let commitment: CommitmentStatus

    /// Whether Retreat can verify that it is enforcing what it says it is, and
    /// why not when it cannot (ADR 0018).
    ///
    /// Reported alongside the Commitment rather than only inside it, because
    /// the two questions come apart at the worst moment: when no valid Scope
    /// can be recovered at all, there is no Commitment to mark Degraded and
    /// Retreat still must not claim protection. An idle
    /// ``CommitmentStatus`` with a ``DegradedReason/failedOpen`` enforcement
    /// status is exactly that case, and it is the honest shape for it.
    ///
    /// When a Commitment *is* active this agrees with
    /// ``ActiveCommitmentStatus/health`` by construction — both are written
    /// from the same verdict — so a surface may read whichever is closer to
    /// hand.
    public let enforcement: EnforcementHealthStatus

    public init(
        observedAt: Date,
        commitment: CommitmentStatus,
        enforcement: EnforcementHealthStatus = .healthy
    ) {
        self.observedAt = observedAt
        self.commitment = commitment
        self.enforcement = enforcement
    }

    public var isActive: Bool {
        if case .active = commitment { return true }
        return false
    }
}

/// The daemon's Commitment state as seen from outside.
public enum CommitmentStatus: Hashable, Sendable, Codable {
    /// No Commitment. A Commitment may be started.
    case idle

    /// Exactly one Commitment is running — Retreat permits no more than one
    /// (ADR 0006).
    case active(ActiveCommitmentStatus)

    /// The most recent Commitment has ended and its enforcement is over.
    ///
    /// Reported so a reopening surface can show the one quiet "Your Commitment
    /// has ended." line before returning to Idle. It carries no statistics of
    /// any kind (ADR 0011) and is cleared by the next activation.
    case expired(endedAt: Date)
}

/// The inspectable state of the one active Commitment.
public struct ActiveCommitmentStatus: Hashable, Sendable, Codable {
    /// The original activation instant. The 24-hour boundary is anchored here
    /// forever, whatever extensions happen later.
    public let activatedAt: Date

    /// The current Scope generation; incremented by each strengthening.
    public let scopeGeneration: Int

    /// Every domain in Scope, so the UI can show the full inspectable list
    /// (ui-spec §9) without holding its own copy of the Scope.
    public let scope: Set<Domain>

    /// Seconds of running time left. **This is the firm number.**
    public let remainingDuration: TimeInterval

    /// The End Time as projected from ``DaemonStatus/observedAt``. A
    /// projection: powered-off time does not consume remaining duration, so it
    /// can move later (ADR 0015).
    public let projectedEndTime: ProjectedEndTime

    /// The latest End Time any extension may reach: original activation + 24h.
    /// Surfaced so the UI can show the boundary, and say *why* extension is
    /// unavailable once it is reached, rather than hiding the control.
    public let latestPermittedEndTime: Date

    /// Whether Retreat can currently verify that the full Scope is enforced.
    /// Degraded is an honesty state, not an off state (ADR 0018).
    public let health: CommitmentHealth

    public init(
        activatedAt: Date,
        scopeGeneration: Int,
        scope: Set<Domain>,
        remainingDuration: TimeInterval,
        projectedEndTime: ProjectedEndTime,
        latestPermittedEndTime: Date,
        health: CommitmentHealth
    ) {
        self.activatedAt = activatedAt
        self.scopeGeneration = scopeGeneration
        self.scope = scope
        self.remainingDuration = remainingDuration
        self.projectedEndTime = projectedEndTime
        self.latestPermittedEndTime = latestPermittedEndTime
        self.health = health
    }

    /// Whether the End Time already sits at the 24-hour boundary, so no
    /// further extension is possible (the UI shows the reason, ui-spec §9).
    public var isAtActivationBoundary: Bool {
        projectedEndTime.date >= latestPermittedEndTime
    }
}
