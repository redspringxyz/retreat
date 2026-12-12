import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// A stand-in Commitment authority for the surfaces that command one, until
/// ticket 0014 installs the daemon and connects ticket 0003's
/// ``XPCCommitmentAuthorityClient``.
///
/// It holds Commitment state in memory and talks to nothing. Swapping it for
/// the real client is a one-line change at the composition root, because every
/// surface only ever sees ``CommitmentAuthorityClient``.
///
/// Its rules deliberately mirror `CommitmentAuthorityMachine`'s rather than
/// being lenient stand-ins: one active Commitment, strictly additive
/// strengthening, extensions measured against the *original* activation
/// boundary. A stub that said yes to something the daemon would refuse would let
/// a surface be built against a promise the product does not make.
@MainActor
@Observable
final class StubCommitmentAuthorityClient: CommitmentAuthorityClient {
    /// What ``status()`` reports and what commands mutate.
    private(set) var currentStatus: DaemonStatus

    /// When set, ``activate(_:)`` throws this instead of activating — the hook
    /// the refused-activation previews and tests use.
    var activationFailure: DaemonError?

    /// When set, ``strengthen(_:)`` throws this — the hook for a refused
    /// strengthening.
    var strengtheningFailure: DaemonError?

    /// When set, ``extend(to:)`` throws this.
    var extensionFailure: DaemonError?

    /// When set, ``validateEnforcement()`` throws this — the hook for the
    /// daemon being unreachable or unverifiable.
    var validationFailure: DaemonError?
    var validationSequence: [EnforcementValidation] = []

    /// Every activation this client was asked for, so a test can assert what
    /// crossed the seam.
    private(set) var activationRequests: [ActivationRequest] = []

    /// Every strengthening, likewise — including the collection snapshot a
    /// Group addition resolved against.
    private(set) var strengthenRequests: [ScopeAddition] = []

    /// Every proposed End Time.
    private(set) var extensionRequests: [ProjectedEndTime] = []

    /// How many times a readiness check was asked for, so a test can assert the
    /// flow re-checks rather than remembering.
    private(set) var validationRequests = 0

    /// How many times the filter configuration was asked to come up now, so a
    /// test can assert onboarding's consent nudge crosses the seam.
    private(set) var armingRequests = 0

    /// When set, ``armFilterConfiguration()`` throws this — the hook for a
    /// daemon that is not reachable, or one from before the operation existed.
    var armingFailure: DaemonError?

    /// How many times this process announced itself as a running user
    /// interface, so a test can assert that a reconnecting session announces
    /// again (ticket 0014).
    private(set) var userInterfaceAnnouncements = 0

    /// How many times the end-of-Commitment acknowledgment was reported, so a
    /// test can assert the dismissal reaches the authority rather than staying
    /// an app-side opinion.
    private(set) var expiryAcknowledgments = 0

    /// When set, ``announceUserInterface()`` throws this — the hook for a
    /// daemon that is not installed.
    var announcementFailure: DaemonError?

    /// When set, ``status()`` throws this — the hook for a daemon that cannot
    /// be reached at the moment something needs to know what is running
    /// (ticket 0015's fail-safe deferral).
    var statusFailure: DaemonError?

    private let clock: @Sendable () -> Date
    private var observers: [UUID: AsyncStream<DaemonStatus>.Continuation] = [:]

    init(
        currentStatus: DaemonStatus = DaemonStatus(observedAt: .now, commitment: .idle),
        activationFailure: DaemonError? = nil,
        clock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.currentStatus = currentStatus
        self.activationFailure = activationFailure
        self.clock = clock
    }

    func status() async throws -> DaemonStatus {
        if let statusFailure { throw statusFailure }
        return currentStatus
    }

    var maintenanceFailure: DaemonError?
    private(set) var maintenanceRequests: [MaintenanceRequest] = []
    private var reservation: UUID?

    func maintenance(_ request: MaintenanceRequest) async throws -> DaemonStatus {
        maintenanceRequests.append(request)
        if let maintenanceFailure { throw maintenanceFailure }
        let snapshot = try await status()
        switch request {
        case .reserve(let id):
            guard !snapshot.isActive, reservation == nil || reservation == id else {
                throw DaemonError.internalFailure(detail: "Maintenance unavailable.")
            }
            reservation = id
        case .finish(let id):
            if reservation == id { reservation = nil }
        }
        return snapshot
    }

    func activate(_ request: ActivationRequest) async throws -> DaemonStatus {
        activationRequests.append(request)
        if reservation != nil { throw DaemonError.internalFailure(detail: "Maintenance in progress.") }
        if let activationFailure { throw activationFailure }
        if case .active(let active) = currentStatus.commitment {
            throw DaemonError.commitmentAlreadyActive(active: active)
        }

        let activatedAt = clock()
        let scope = Scope.resolving(request.selection, from: request.collectionSnapshot)
        guard !scope.domains.isEmpty else { throw DaemonError.scopeResolvedEmpty }

        return publish(
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: activatedAt,
                    scopeGeneration: scope.generation,
                    scope: scope.domains,
                    remainingDuration: request.duration.seconds,
                    projectedEndTime: ProjectedEndTime(
                        projectingFrom: activatedAt,
                        remainingDuration: request.duration.seconds
                    ),
                    latestPermittedEndTime: ActivationBoundary(activatedAt: activatedAt)
                        .latestPermittedEndTime,
                    health: currentStatus.enforcement.health
                )
            ),
            at: activatedAt
        )
    }

    /// Adds Websites, or Groups resolved now, to the active Scope.
    ///
    /// Strictly additive: the result is a verified strict superset of the
    /// current generation, and an addition that would change nothing is refused
    /// rather than minting an identical generation (ADR 0004/0005).
    func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus {
        strengthenRequests.append(addition)
        if let strengtheningFailure { throw strengtheningFailure }
        guard case .active(let active) = currentStatus.commitment else {
            throw DaemonError.noActiveCommitment
        }

        let now = clock()
        let scope = Scope(generation: active.scopeGeneration, domains: active.scope)
        let strengthened: Scope
        do {
            switch addition {
            case .websites(let domains):
                strengthened = try scope.strengthened(byAdding: domains)
            case .selection(let selection, let snapshot):
                strengthened = try scope.strengthened(byResolving: selection, from: snapshot)
            }
        } catch ScopeStrengtheningError.noAdditionalDomains {
            throw DaemonError.strengtheningAddsNoWebsites
        }

        let remaining = remainingDuration(of: active, asOf: now)
        return publish(
            commitment: .active(
                active.with(scope: strengthened, remainingDuration: remaining, asOf: now)
            ),
            at: now
        )
    }

    /// Moves the End Time later, checked against the *original* activation
    /// boundary rather than the latest extension, so repeated extensions cannot
    /// walk past 24 hours (ADR 0004, stories 39–40). An End Time that is not
    /// strictly later is refused: this cannot be used to shorten.
    func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus {
        extensionRequests.append(newEndTime)
        if let extensionFailure { throw extensionFailure }
        guard case .active(let active) = currentStatus.commitment else {
            throw DaemonError.noActiveCommitment
        }

        let now = clock()
        let remaining = remainingDuration(of: active, asOf: now)
        let current = ProjectedEndTime(projectingFrom: now, remainingDuration: remaining)
        let boundary = ObservedCommitment(status: active, observedAt: now).boundary

        switch boundary.rulingForExtension(from: current, to: newEndTime) {
        case .doesNotStrengthen:
            throw DaemonError.extensionDoesNotStrengthen(currentEndTime: current)
        case .exceedsOriginalBoundary(let latestPermittedEndTime):
            throw DaemonError.extensionExceedsActivationBoundary(
                latestPermittedEndTime: latestPermittedEndTime
            )
        case .permitted:
            let extended = newEndTime.date.timeIntervalSince(now)
            return publish(
                commitment: .active(active.with(remainingDuration: extended, asOf: now)),
                at: now
            )
        }
    }

    /// The stub runs no check, so it reports the readiness it was given —
    /// which, by default, is "never validated" (ADR 0014). A stub that answered
    /// "proven" would let an unverified path look verified, which is the one
    /// thing this seam exists to prevent.
    func validateEnforcement() async throws -> DaemonStatus {
        validationRequests += 1
        if let validationFailure { throw validationFailure }
        if !validationSequence.isEmpty {
            let now = clock()
            publish(DaemonStatus(
                observedAt: now, commitment: currentStatus.commitment,
                readiness: EnforcementReadinessReport(
                    filterConfigurationIsEnabled: currentStatus.readiness.filterConfigurationIsEnabled,
                    validation: validationSequence.removeFirst(), validatedAt: now),
                compatibility: currentStatus.compatibility))
        }
        return currentStatus
    }

    /// The stub arms nothing and reports the status it was given: whether the
    /// configuration reads as enabled stays whatever the test or preview set,
    /// exactly as the real reply says nothing about the save's outcome.
    func armFilterConfiguration() async throws -> DaemonStatus {
        armingRequests += 1
        if let armingFailure { throw armingFailure }
        return currentStatus
    }

    /// Mirrors `CommitmentAuthorityMachine.acknowledgeExpiry(now:)`: an expired
    /// tombstone becomes idle, and every other state is left exactly as it was.
    func acknowledgeExpiry() async throws -> DaemonStatus {
        expiryAcknowledgments += 1
        guard case .expired = currentStatus.commitment else { return currentStatus }
        return publish(commitment: .idle, at: clock())
    }

    /// The stub is not connected to anything, so announcing itself does nothing
    /// but record that it happened.
    func announceUserInterface() async throws -> DaemonStatus {
        userInterfaceAnnouncements += 1
        if let announcementFailure { throw announcementFailure }
        return currentStatus
    }

    /// How many status streams are live.
    ///
    /// Exposed because ``statusChanges()`` has to register its continuation on
    /// a hop — the protocol requirement is synchronous and this client is
    /// `@MainActor` — so "the subscription exists" is a state a test has to be
    /// able to wait for before it takes the connection away. The real XPC
    /// client registers under a lock and has no such gap.
    var subscriberCount: Int { observers.count }

    /// Ends every status stream the way a lost connection does, so a test can
    /// drive the reconnection path without a daemon to kill.
    func loseConnection() {
        for observer in observers.values { observer.finish() }
        observers.removeAll()
    }

    /// Pushes status to every live subscriber, the way the daemon does.
    ///
    /// The first element a subscriber sees is the status at subscription time,
    /// and the stream stays open — this client *is* connected to something that
    /// can push again, namely itself, so finishing after one element would be
    /// the stub lying about a capability the real client has.
    nonisolated func statusChanges() -> AsyncStream<DaemonStatus> {
        AsyncStream { continuation in
            Task { @MainActor in
                let id = UUID()
                continuation.onTermination = { _ in
                    Task { @MainActor in self.observers[id] = nil }
                }
                observers[id] = continuation
                continuation.yield(currentStatus)
            }
        }
    }

    // MARK: - Driving the stub

    /// Replaces the whole status and pushes it — how a preview or a test stands
    /// the surfaces up in a state the stub has no command for.
    func publish(_ status: DaemonStatus) {
        currentStatus = status
        for observer in observers.values { observer.yield(status) }
    }

    /// Ends the active Commitment the way running out of duration does, so the
    /// quiet expiry beat can be driven without a timing engine.
    func expire(at instant: Date? = nil) {
        let endedAt = instant ?? clock()
        publish(
            DaemonStatus(
                observedAt: endedAt,
                commitment: .expired(endedAt: endedAt),
                enforcement: currentStatus.enforcement,
                readiness: currentStatus.readiness,
            compatibility: currentStatus.compatibility
            )
        )
    }

    /// Records enforcement health without disturbing the Commitment — the hook
    /// ticket 0011's Degraded surfaces will drive.
    func recordEnforcementHealth(_ enforcement: EnforcementHealthStatus) {
        var commitment = currentStatus.commitment
        if case .active(let active) = commitment {
            commitment = .active(active.with(health: enforcement.health))
        }
        publish(
            DaemonStatus(
                observedAt: currentStatus.observedAt,
                commitment: commitment,
                enforcement: enforcement,
                readiness: currentStatus.readiness,
            compatibility: currentStatus.compatibility
            )
        )
    }

    @discardableResult
    private func publish(commitment: CommitmentStatus, at instant: Date) -> DaemonStatus {
        let status = DaemonStatus(
            observedAt: instant,
            commitment: commitment,
            enforcement: currentStatus.enforcement,
            readiness: currentStatus.readiness,
            compatibility: currentStatus.compatibility
        )
        publish(status)
        return status
    }

    /// The remaining duration decayed from the last observation — the same
    /// arithmetic the daemon's clock does, so the stub cannot hand back time
    /// that has already been consumed.
    private func remainingDuration(of active: ActiveCommitmentStatus, asOf now: Date) -> TimeInterval
    {
        ObservedCommitment(status: active, observedAt: currentStatus.observedAt)
            .remainingDuration(asOf: now)
    }
}

extension ActiveCommitmentStatus {
    /// A copy with one or two things changed.
    ///
    /// Only the fields a *strengthening* may touch are offered — the Scope, the
    /// remaining duration, the health verdict. There is no way through here to
    /// move `activatedAt`, and so no way to move the 24-hour boundary anchored
    /// to it (ADR 0004).
    func with(
        scope: Scope? = nil,
        remainingDuration: TimeInterval? = nil,
        health: CommitmentHealth? = nil,
        asOf now: Date? = nil
    ) -> ActiveCommitmentStatus {
        let remaining = remainingDuration ?? self.remainingDuration
        return ActiveCommitmentStatus(
            activatedAt: activatedAt,
            scopeGeneration: scope?.generation ?? scopeGeneration,
            scope: scope?.domains ?? self.scope,
            remainingDuration: remaining,
            projectedEndTime: now.map {
                ProjectedEndTime(projectingFrom: $0, remainingDuration: remaining)
            } ?? projectedEndTime,
            latestPermittedEndTime: latestPermittedEndTime,
            health: health ?? self.health
        )
    }
}
