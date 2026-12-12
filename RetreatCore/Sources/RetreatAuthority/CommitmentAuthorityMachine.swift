import Foundation
import RetreatCore
import RetreatIPC

/// The Commitment authority's rules, as a value type.
///
/// This is where "the daemon is the sole local authority" is actually written
/// down (issue #15, ADR 0013/0017): exactly one active Commitment, activation
/// while active routed into strengthening, Scope resolved here from a snapshot
/// the app supplied, extensions measured against the original 24-hour boundary.
/// The UI cannot reach these rules from the other side — it can only send the
/// requests in ``DaemonOperation``.
///
/// Keeping the rules in a plain `struct` means every one of them is testable
/// in-process, with no XPC, no launchd, and no clock of its own: callers pass
/// `now`. ``CommitmentAuthority`` wraps this with durability and observers.
public struct CommitmentAuthorityMachine: Sendable {
    public private(set) var state: AuthorityState

    /// Only the daemon supplies a continuous-time origin. The pure machine
    /// also accepts legacy commitments that have no elapsed-time metadata.
    var anchor: CommitmentCheckpoint.Anchor?

    private func boundary(for commitment: Commitment, at now: Date) -> ActivationBoundary {
        guard let anchor else { return commitment.boundary }
        return ActivationBoundary(activatedAt: now.addingTimeInterval(-anchor.elapsed))
    }

    /// Whether Retreat can verify that the Scope is enforced, and why not when
    /// it cannot.
    ///
    /// Not part of ``AuthorityState`` and deliberately not durable: health is a
    /// claim about *right now*, and a claim about right now that survived a
    /// restart would be the one lie ADR 0018 exists to prevent. A restarting
    /// daemon re-establishes it by walking the recovery ladder.
    public private(set) var enforcement: EnforcementHealthStatus

    /// Whether a Commitment could be *started* right now (ADR 0014, ticket
    /// 0007).
    ///
    /// Deliberately not durable, for the same reason ``enforcement`` is not: it
    /// is a claim about the network path in front of this Mac at this moment,
    /// and one that survived a restart would be a claim about a path that may
    /// no longer exist. A restarted daemon has validated nothing until it runs
    /// the check again, and refuses activation until then — the safe direction,
    /// because the cost is a refusal rather than an unproven Commitment.
    public private(set) var readiness: EnforcementReadinessReport

    public init(
        state: AuthorityState = .idle,
        enforcement: EnforcementHealthStatus = .healthy,
        readiness: EnforcementReadinessReport = EnforcementReadinessReport()
    ) {
        self.enforcement = enforcement
        self.readiness = readiness
        // A Commitment restored from a durable record carries the health it had
        // when it was written, which is a claim about a daemon that no longer
        // exists. The live verdict wins, so the two can never disagree — and a
        // record written while healthy cannot make a restarting daemon look
        // healthy before it has restored anything.
        if case .active(var commitment) = state {
            commitment.health = enforcement.health
            self.state = .active(commitment)
        } else {
            self.state = state
        }
    }

    // MARK: - Inspection

    /// The whole truth about the authority as of `now`.
    public func status(asOf now: Date) -> DaemonStatus {
        DaemonStatus(
            observedAt: now,
            commitment: commitmentStatus(asOf: now),
            enforcement: enforcement,
            readiness: readiness
        )
    }

    private func commitmentStatus(asOf now: Date) -> CommitmentStatus {
        switch state {
        case .idle:
            .idle
        case .active(let commitment):
            .active(activeStatus(for: commitment, asOf: now))
        case .expired(let endedAt):
            .expired(endedAt: endedAt)
        }
    }

    func activeStatus(for commitment: Commitment, asOf now: Date) -> ActiveCommitmentStatus {
        ActiveCommitmentStatus(
            activatedAt: commitment.activatedAt,
            scopeGeneration: commitment.scope.generation,
            scope: commitment.scope.domains,
            remainingDuration: commitment.remainingDuration,
            projectedEndTime: commitment.projectedEndTime(asOf: now),
            latestPermittedEndTime: boundary(for: commitment, at: now).latestPermittedEndTime,
            health: commitment.health,
            commitmentID: anchor?.commitmentID,
            bootID: anchor?.bootID,
            expiryContinuousSeconds: anchor?.deadline
        )
    }

    // MARK: - Activation

    /// Starts the one permitted Commitment.
    ///
    /// The Scope is resolved **here**, from the snapshot in the request, and
    /// only the result is kept (ADR 0005): the daemon never reads the app's
    /// collection store, at activation or afterwards, so no later collection
    /// edit can reach an active Scope.
    ///
    /// - Throws: ``DaemonError/commitmentAlreadyActive(active:)`` when one is
    ///   already running — the signal the app turns into a strengthen flow
    ///   rather than a second Commitment (ADR 0006, story 30).
    @discardableResult
    public mutating func activate(
        _ request: ActivationRequest,
        now: Date
    ) throws(DaemonError) -> DaemonStatus {
        if case .active(let existing) = state {
            throw .commitmentAlreadyActive(active: activeStatus(for: existing, asOf: now))
        }

        let scope = Scope.resolving(request.selection, from: request.collectionSnapshot)
        guard !scope.domains.isEmpty else { throw .scopeResolvedEmpty }

        // A Commitment starting on a daemon that already cannot verify
        // enforcement is Degraded from its first instant. Refusing the
        // activation outright might be better still, but which failures refuse
        // and which merely degrade is part of the state machine **issue #9**
        // owns; what this ticket will not do is let a new Commitment launder a
        // known-bad enforcement path into a healthy-looking status.
        state = .active(
            Commitment(
                activatedAt: now,
                duration: request.duration,
                scope: scope,
                health: enforcement.health
            )
        )
        return status(asOf: now)
    }

    // MARK: - Strengthening

    /// Adds Websites — or Groups resolved at this moment — to the active Scope.
    ///
    /// Strictly additive: the new Scope generation is a verified strict superset
    /// of the previous one (ADR 0004, 0005; stories 35–37). Groups resolve
    /// against the snapshot supplied *now*, so a Group whose membership changed
    /// since activation contributes its current Websites and nothing is ever
    /// taken away.
    @discardableResult
    public mutating func strengthen(
        _ addition: ScopeAddition,
        now: Date
    ) throws(DaemonError) -> DaemonStatus {
        guard case .active(var commitment) = state else { throw .noActiveCommitment }

        do {
            switch addition {
            case .websites(let domains):
                try commitment.strengthen(byAdding: domains)
            case .selection(let selection, let snapshot):
                try commitment.strengthen(byResolving: selection, from: snapshot)
            }
        } catch ScopeStrengtheningError.noAdditionalDomains {
            throw DaemonError.strengtheningAddsNoWebsites
        } catch {
            // Anything else is a Scope failure this version does not know
            // about; say so rather than telling the user their Websites were
            // already in Scope.
            throw DaemonError.internalFailure(detail: "Scope could not be strengthened.")
        }

        state = .active(commitment)
        return status(asOf: now)
    }

    // MARK: - Extension

    /// Moves the End Time later.
    ///
    /// Validated with ``RetreatCore/ActivationBoundary`` against the *original*
    /// activation instant, never against the latest extension, so repeated
    /// extensions cannot walk a v1 Commitment past 24 hours (ADR 0004,
    /// stories 39–40). An End Time that is not strictly later is refused: this
    /// operation cannot be used to shorten (story 32).
    ///
    /// The stored quantity is remaining duration — the firm number — so the
    /// target End Time is converted here and re-projected afterwards.
    @discardableResult
    public mutating func extend(
        to newEndTime: ProjectedEndTime,
        now: Date
    ) throws(DaemonError) -> DaemonStatus {
        guard case .active(var commitment) = state else { throw .noActiveCommitment }

        let current = commitment.projectedEndTime(asOf: now)
        switch boundary(for: commitment, at: now).rulingForExtension(from: current, to: newEndTime) {
        case .permitted:
            commitment.remainingDuration = newEndTime.date.timeIntervalSince(now)
            if let sample = anchor?.continuousSeconds {
                anchor?.deadline = sample + commitment.remainingDuration
            }
            state = .active(commitment)
            return status(asOf: now)
        case .doesNotStrengthen:
            throw .extensionDoesNotStrengthen(currentEndTime: current)
        case .exceedsOriginalBoundary(let latestPermittedEndTime):
            throw .extensionExceedsActivationBoundary(
                latestPermittedEndTime: latestPermittedEndTime
            )
        }
    }

    // MARK: - Health

    /// Records the enforcement-health verdict (ADR 0018).
    ///
    /// Health is evidence reported *into* the authority, not a judgement it
    /// makes: ``EnforcementHealthCoordinator`` owns the machine that decides
    /// it, and the *complete* state machine — every onboarding, arming and
    /// incompatibility transition — remains the open decision in **issue #9**.
    ///
    /// Recording Degraded never shortens or shrinks anything: enforcement of
    /// whatever can be enforced continues, and recovery is attempted until the
    /// End Time. It is accepted while idle too, because the worst case — no
    /// valid Scope recovered at all — has no Commitment to attach itself to and
    /// still must not be reported as healthy.
    @discardableResult
    public mutating func recordEnforcementHealth(
        _ enforcement: EnforcementHealthStatus,
        now: Date
    ) -> DaemonStatus {
        self.enforcement = enforcement
        if case .active(var commitment) = state {
            commitment.health = enforcement.health
            state = .active(commitment)
        }
        return status(asOf: now)
    }

    // MARK: - Readiness (ticket 0007)

    /// Records the verdict of an end-to-end enforcement validation.
    ///
    /// Like health, this is evidence reported *into* the authority rather than
    /// a judgement it makes: ``EnforcementValidator`` runs the check and this
    /// files the answer, so `status()` and the activation gate read one value
    /// instead of each forming an opinion.
    @discardableResult
    public mutating func recordValidation(
        _ validation: EnforcementValidation,
        at instant: Date,
        now: Date
    ) -> DaemonStatus {
        readiness = EnforcementReadinessReport(
            filterConfigurationIsEnabled: readiness.filterConfigurationIsEnabled,
            validation: validation,
            validatedAt: instant,
            configurationFailure: readiness.configurationFailure
        )
        return status(asOf: now)
    }

    mutating func invalidateValidation() {
        readiness = EnforcementReadinessReport(
            filterConfigurationIsEnabled: readiness.filterConfigurationIsEnabled,
            configurationFailure: readiness.configurationFailure)
    }

    /// A changed configuration invalidates evidence from the previous one.
    ///
    /// Named for what it records. It was `recordFilterArming`, and the caller
    /// passed it the state the daemon had just asked for — an intention filed
    /// as a fact, which is how a session macOS had already refused came to be
    /// reported as enforcement (issue #88).
    @discardableResult
    public mutating func recordFilterConfigurationIsEnabled(
        _ isEnabled: Bool, failure: FilterConfigurationFailure? = nil,
        now: Date
    ) -> DaemonStatus {
        let enabled = isEnabled && failure == nil
        if readiness.filterConfigurationIsEnabled != enabled || readiness.configurationFailure != failure {
            readiness = EnforcementReadinessReport(
                filterConfigurationIsEnabled: enabled, configurationFailure: failure)
        }
        return status(asOf: now)
    }

    // MARK: - Duration accounting seam

    /// Consumes `seconds` of measured running time, expiring the Commitment
    /// when nothing is left.
    ///
    /// **Seam for ticket 0004.** This method only subtracts what it is told to
    /// subtract. Where the number comes from — a sleep-aware monotonic source,
    /// what happens across power-off, why wall-clock and time-zone changes can
    /// never reduce it — is the timing engine's problem, and the daemon
    /// skeleton deliberately schedules no duration accounting of its own yet.
    ///
    /// Non-positive values are ignored: nothing may *add* remaining duration
    /// through this path except a deliberate extension.
    @discardableResult
    public mutating func consumeRunningTime(
        _ seconds: TimeInterval,
        now: Date
    ) -> DaemonStatus {
        guard seconds > 0, case .active(var commitment) = state else { return status(asOf: now) }

        commitment.remainingDuration -= seconds
        anchor?.elapsed += seconds
        anchor?.continuousSeconds += seconds
        if commitment.remainingDuration <= 0 {
            anchor = nil
            state = .expired(endedAt: now)
        } else {
            state = .active(commitment)
        }
        return status(asOf: now)
    }

    // MARK: - Expiry

    /// Clears an expired Commitment, returning the authority to idle.
    ///
    /// Called once a surface has shown the quiet end-of-Commitment
    /// acknowledgement, and implied by the next activation. Nothing is
    /// retained: no summary, no streak, no history (ADR 0011).
    @discardableResult
    public mutating func acknowledgeExpiry(now: Date) -> DaemonStatus {
        if case .expired = state { state = .idle }
        return status(asOf: now)
    }
}
