import Foundation
import RetreatCore
import RetreatIPC

/// The privileged, in-daemon Commitment authority: one serialized owner of
/// ``CommitmentAuthorityMachine``, a durable checkpoint, and the observers that
/// keep presentation surfaces in step.
///
/// Every request from every process funnels through this actor, which is what
/// makes "exactly one active Commitment" (ADR 0006) a structural property
/// rather than a hopeful check: two apps racing to activate are serialized, and
/// the loser gets ``DaemonError/commitmentAlreadyActive(active:)``.
public actor CommitmentAuthority {
    private var machine: CommitmentAuthorityMachine
    private let checkpointStore: any CommitmentCheckpointStore
    private let clock: @Sendable () -> Date
    private var observers: [UUID: @Sendable (DaemonStatus) -> Void] = [:]

    /// Set when the durable checkpoint existed but could not be read at start-up.
    ///
    /// The authority still comes up — a daemon that refuses to start is worse
    /// than one that starts uncertain — but it must not pretend the idle state
    /// it is reporting is *known* to be true. Turning this flag into the
    /// behaviour ADR 0018 requires (continue from a verified last-known-good
    /// Scope, mark the Commitment Degraded, send exactly one notification,
    /// retry recovery, and fail open only when nothing can be recovered) is
    /// ticket 0006's work, with the persistence protocol itself open in
    /// issue #8. It is surfaced rather than swallowed so 0006 has something to
    /// attach to and this ticket does not quietly encode fail-open as correct.
    public private(set) var hasUnrecoveredCheckpoint: Bool

    /// - Parameters:
    ///   - checkpointStore: durable state. Defaults to memory only, so tests
    ///     and the development loop touch no shared files.
    ///   - clock: the wall clock used for activation instants and End Time
    ///     projections. Injected so tests are deterministic; duration
    ///     *accounting* is ticket 0004's, not this clock's.
    public init(
        checkpointStore: any CommitmentCheckpointStore = InMemoryCommitmentCheckpointStore(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.checkpointStore = checkpointStore
        self.clock = clock
        // A daemon that restarts must come back to the same Commitment: the UI
        // going away, or the daemon itself being restarted, cannot weaken
        // enforcement (ADR 0013).
        do {
            self.machine = CommitmentAuthorityMachine(
                state: try checkpointStore.load()?.state ?? .idle
            )
            self.hasUnrecoveredCheckpoint = false
        } catch {
            self.machine = CommitmentAuthorityMachine(state: .idle)
            self.hasUnrecoveredCheckpoint = true
        }
    }

    // MARK: - Requests

    public func status() -> DaemonStatus {
        machine.status(asOf: clock())
    }

    public func activate(_ request: ActivationRequest) throws(DaemonError) -> DaemonStatus {
        try apply { (machine, now) throws(DaemonError) in
            try machine.activate(request, now: now)
        }
    }

    public func strengthen(_ addition: ScopeAddition) throws(DaemonError) -> DaemonStatus {
        try apply { (machine, now) throws(DaemonError) in
            try machine.strengthen(addition, now: now)
        }
    }

    public func extend(to newEndTime: ProjectedEndTime) throws(DaemonError) -> DaemonStatus {
        try apply { (machine, now) throws(DaemonError) in
            try machine.extend(to: newEndTime, now: now)
        }
    }

    /// Records an enforcement-health verdict (ADR 0018). Not on the XPC
    /// surface: health comes from the daemon's own enforcement components, not
    /// from a client that could claim to be healthy.
    @discardableResult
    public func recordHealth(_ health: CommitmentHealth) throws(DaemonError) -> DaemonStatus {
        try apply { (machine, now) throws(DaemonError) in
            try machine.recordHealth(health, now: now)
        }
    }

    /// Consumes measured running time. Seam for ticket 0004; see
    /// ``CommitmentAuthorityMachine/consumeRunningTime(_:now:)``.
    ///
    /// Nothing in the daemon calls this yet, so a Commitment activated against a
    /// running daemon does not expire on its own: the sleep-aware monotonic
    /// source that drives it is ticket 0004's, and inventing a provisional
    /// wall-clock one here would be exactly the clock-change weakness ADR 0015
    /// exists to prevent.
    @discardableResult
    public func consumeRunningTime(_ seconds: TimeInterval) -> DaemonStatus {
        applyWithoutThrowing { machine, now in machine.consumeRunningTime(seconds, now: now) }
    }

    /// Clears an expired Commitment, returning the authority to idle.
    @discardableResult
    public func acknowledgeExpiry() -> DaemonStatus {
        applyWithoutThrowing { machine, now in machine.acknowledgeExpiry(now: now) }
    }

    // MARK: - Observation

    /// Registers an observer of authority state changes and returns its
    /// registration token. The observer is called for every state change until
    /// it is removed.
    public func addStatusObserver(
        _ observer: @escaping @Sendable (DaemonStatus) -> Void
    ) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    public func removeStatusObserver(_ id: UUID) {
        observers[id] = nil
    }

    // MARK: - Plumbing

    private func apply(
        _ body: (inout CommitmentAuthorityMachine, Date) throws(DaemonError) -> DaemonStatus
    ) throws(DaemonError) -> DaemonStatus {
        let now = clock()
        let before = machine.state
        let status = try body(&machine, now)
        return commit(status, changedFrom: before, at: now)
    }

    private func applyWithoutThrowing(
        _ body: (inout CommitmentAuthorityMachine, Date) -> DaemonStatus
    ) -> DaemonStatus {
        let now = clock()
        let before = machine.state
        let status = body(&machine, now)
        return commit(status, changedFrom: before, at: now)
    }

    /// Makes a state change durable and tells everyone watching — and does
    /// neither when nothing actually changed, so a no-op request cannot look
    /// like a transition.
    private func commit(
        _ status: DaemonStatus,
        changedFrom before: AuthorityState,
        at now: Date
    ) -> DaemonStatus {
        guard machine.state != before else { return status }
        // A failed checkpoint write must never fail the request: the Commitment
        // is already in force in memory, and refusing the request would be the
        // one outcome that weakens it. Durable-write failure handling — retry,
        // last-known-good, Degraded — is ticket 0006's.
        try? checkpointStore.save(CommitmentCheckpoint(state: machine.state, writtenAt: now))
        for observer in observers.values { observer(status) }
        return status
    }
}
