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

    public init(observedAt: Date, commitment: CommitmentStatus) {
        self.observedAt = observedAt
        self.commitment = commitment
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
