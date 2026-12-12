import Foundation
import RetreatCore

/// Optional on the wire so an older daemon can still answer a status request.
/// New operations require an advertised capability before they can be sent.
public struct DaemonCompatibility: Hashable, Sendable, Codable {
    public let minimumProtocolVersion: Int
    public let maximumProtocolVersion: Int
    public let schemaVersion: Int
    public let build: String
    public let capabilities: Set<String>

    public var isCompatibleWithClient: Bool {
        minimumProtocolVersion <= 2 && maximumProtocolVersion >= 2 && schemaVersion == 2
    }

    public init(
        minimumProtocolVersion: Int = 1,
        maximumProtocolVersion: Int = 2,
        schemaVersion: Int = 2,
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
        capabilities: Set<String> = ["commandID", "maintenance"]
    ) {
        self.minimumProtocolVersion = minimumProtocolVersion
        self.maximumProtocolVersion = maximumProtocolVersion
        self.schemaVersion = schemaVersion
        self.build = build
        self.capabilities = capabilities
    }
}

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

    /// Whether a Commitment *could* be started right now: the filter's arming
    /// state and the last end-to-end validation verdict (ADR 0014, ticket
    /// 0007).
    ///
    /// A different question from ``enforcement``, which is about a Commitment
    /// already running. This one is what onboarding renders, what the
    /// activation flow's preview shows, and what the daemon itself checks
    /// before it will accept an `activate` — so that a client which skipped the
    /// check cannot start a Commitment Retreat has not proven it can enforce.
    ///
    /// Defaulted, so a ``DaemonStatus`` written before this field existed
    /// decodes as "never validated" — which refuses activation, the safe
    /// direction.
    public let readiness: EnforcementReadinessReport

    /// Revisions order replies and pushes from a single daemon process.
    public let daemonInstanceID: UUID?
    public let statusRevision: UInt64?
    public let lastCommandID: UUID?
    public let compatibility: DaemonCompatibility?

    public init(
        observedAt: Date,
        commitment: CommitmentStatus,
        enforcement: EnforcementHealthStatus = .healthy,
        readiness: EnforcementReadinessReport = EnforcementReadinessReport(),
        daemonInstanceID: UUID? = nil,
        statusRevision: UInt64? = nil,
        lastCommandID: UUID? = nil,
        compatibility: DaemonCompatibility? = nil
    ) {
        self.observedAt = observedAt
        self.commitment = commitment
        self.enforcement = enforcement
        self.readiness = readiness
        self.daemonInstanceID = daemonInstanceID
        self.statusRevision = statusRevision
        self.lastCommandID = lastCommandID
        self.compatibility = compatibility
    }

    public var isActive: Bool {
        if case .active = commitment { return true }
        return false
    }

    /// Decode older responses without readiness or protocol metadata.
    ///
    /// The daemon outlives the app across an update (ADR 0016 defers the
    /// install, not the daemon), so a running daemon can be answering a client
    /// built before this field existed, or the reverse. A missing field decodes
    /// as "never validated", which refuses activation — the direction where
    /// version skew costs a refusal rather than an unproven Commitment.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        commitment = try container.decode(CommitmentStatus.self, forKey: .commitment)
        enforcement = try container.decode(EnforcementHealthStatus.self, forKey: .enforcement)
        daemonInstanceID = try container.decodeIfPresent(UUID.self, forKey: .daemonInstanceID)
        statusRevision = try container.decodeIfPresent(UInt64.self, forKey: .statusRevision)
        lastCommandID = try container.decodeIfPresent(UUID.self, forKey: .lastCommandID)
        compatibility = try container.decodeIfPresent(DaemonCompatibility.self, forKey: .compatibility)
        readiness =
            try container.decodeIfPresent(EnforcementReadinessReport.self, forKey: .readiness)
            ?? EnforcementReadinessReport()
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
    /// The expiry belongs to this boot's continuous counter, including system sleep.
    public let commitmentID: UUID?
    public let bootID: String?
    public let expiryContinuousSeconds: TimeInterval?

    /// The original activation instant.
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

    /// The latest End Time projected from the unused 24-hour running-time budget.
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
        health: CommitmentHealth,
        commitmentID: UUID? = nil,
        bootID: String? = nil,
        expiryContinuousSeconds: TimeInterval? = nil
    ) {
        self.activatedAt = activatedAt
        self.scopeGeneration = scopeGeneration
        self.scope = scope
        self.remainingDuration = remainingDuration
        self.projectedEndTime = projectedEndTime
        self.latestPermittedEndTime = latestPermittedEndTime
        self.health = health
        self.commitmentID = commitmentID
        self.bootID = bootID
        self.expiryContinuousSeconds = expiryContinuousSeconds
    }

    /// Whether the End Time already sits at the 24-hour boundary, so no
    /// further extension is possible (the UI shows the reason, ui-spec §9).
    public var isAtActivationBoundary: Bool {
        projectedEndTime.date >= latestPermittedEndTime
    }
}
