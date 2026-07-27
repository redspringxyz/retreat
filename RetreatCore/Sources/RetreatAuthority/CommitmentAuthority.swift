import Foundation
import RetreatCore
import RetreatIPC

/// Whether a consumption of measured running time is folded into durable state
/// and announced to surfaces, or kept in memory until the next checkpoint.
public enum RunningTimeRecording: Sendable {
    /// The ordinary metronome tick: remaining duration moves in memory only.
    /// Nothing is written and nobody is woken — unless the Commitment ended,
    /// which is never held back.
    case inMemory

    /// Fold everything consumed so far into the durable checkpoint and tell
    /// every surface. The default, so a caller that has not thought about
    /// cadence gets the safe behaviour.
    case durable
}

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
    private let durableState: DurableCommitmentStore
    private let clock: @Sendable () -> Date
    private var observers: [UUID: @Sendable (DaemonStatus) -> Void] = [:]

    /// The last record written, so the next write can carry the next sequence
    /// number without reading the file back.
    private var lastCheckpoint: CommitmentCheckpoint?

    /// Which rung of ADR 0018's ladder start-up landed on.
    ///
    /// ``EnforcementHealthCoordinator`` reads this to decide what the daemon
    /// may claim: a sound recovery restores enforcement and goes healthy, a
    /// fallback enters Degraded and repairs, and a failure to recover anything
    /// fails open. Kept here rather than acted on here, because the authority
    /// holds Commitment rules and the health machine holds health rules.
    public private(set) var recovery: CommitmentStateRecovery

    /// Set when durable state existed at start-up but could not be read.
    public var hasUnrecoveredCheckpoint: Bool { !recovery.isSound }

    /// - Parameters:
    ///   - durableState: the current and last-known-good records. Defaults to
    ///     memory only, so tests and the development loop touch no shared
    ///     files.
    ///   - clock: the wall clock used for activation instants and End Time
    ///     projections. Injected so tests are deterministic; duration
    ///     *accounting* is ticket 0004's, not this clock's.
    public init(
        durableState: DurableCommitmentStore = .inMemory(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.durableState = durableState
        self.clock = clock

        // A daemon that restarts must come back to the same Commitment: the UI
        // going away, or the daemon itself being restarted, cannot weaken
        // enforcement (ADR 0013). When the current record cannot be trusted the
        // ladder hands back the last-known-good copy instead, and the daemon
        // comes up enforcing *that* rather than nothing (ADR 0018, story 67).
        let recovery = durableState.recover()
        self.recovery = recovery
        self.lastCheckpoint = recovery.checkpoint
        self.machine = CommitmentAuthorityMachine(
            state: recovery.checkpoint?.state ?? .idle,
            // Start-up health is not settled here — ``EnforcementHealthCoordinator``
            // settles it — but the *default* is. A daemon that recovered a
            // Commitment has not yet put its Scope back in force, so until the
            // coordinator says otherwise it reports Degraded: no status
            // composed between opening the record and restoring enforcement
            // can claim protection. An idle daemon with sound state has nothing
            // to restore and starts healthy.
            enforcement: recovery.isSound && recovery.checkpoint?.state.activeCommitment == nil
                ? .healthy
                : .degraded(recovery.degradedReason ?? .recoveringFromCorruption)
        )
    }

    /// Where enforcement failures are reported, so a durable write that fails
    /// while a Commitment is running becomes a Degraded status rather than a
    /// silently missing record.
    ///
    /// Set after construction because the coordinator needs the authority to
    /// exist first; the daemon wires the pair together in `main.swift`.
    private var faults: (any EnforcementFaultReporting)?

    public func setFaultReporter(_ faults: any EnforcementFaultReporting) {
        self.faults = faults
    }

    /// Attempts to make durable state sound again — the repair half of
    /// ADR 0018's "continue enforcing and attempt to restore".
    ///
    /// Called by ``EnforcementHealthCoordinator`` while Degraded.
    ///
    /// - Returns: whether the durable record is sound again.
    @discardableResult
    public func repairDurableState() -> Bool {
        if recovery.source == .failedOpen, machine.state.activeCommitment == nil {
            return recoverFromFailOpen()
        }

        // There *is* a Commitment in memory — the last-known-good copy the
        // daemon is already enforcing, plus whatever has happened since — so
        // the repair writes that. It can never reinstate a Scope smaller than
        // the one in force.
        let checkpoint = nextCheckpoint(at: clock())
        do {
            try durableState.repair(with: checkpoint)
        } catch {
            // The volume still will not take a write. Walking the ladder from
            // here would find the *previous* record sitting in the slot,
            // perfectly readable, and report the daemon repaired — while the
            // state actually in force went on not being written down. A
            // Commitment nobody can write is one a restart would lose, so this
            // stays Degraded and the loop keeps trying (ADR 0018, story 72).
            return false
        }

        // Read the ladder again rather than trust the write: a `save` that did
        // not throw is not evidence that what came back is readable, and this
        // is the one place where believing it would let Retreat call itself
        // repaired on a record it has never successfully read.
        let recovered = durableState.recover()

        // A sound ladder only says *something* readable is in the slot. Repaired
        // means the state in memory is the state on the volume, so the record
        // that came back has to be the one just written — anything else is a
        // slot that is being written by something other than this daemon, and
        // calling that repaired would hand issue #8 a silent rollback.
        guard recovered.isSound, recovered.checkpoint == checkpoint else { return false }
        recovery = recovered
        lastCheckpoint = checkpoint
        return true
    }

    /// Retries the ladder from disk after Retreat failed open.
    ///
    /// Deliberately reads before it writes. Having failed open there is no
    /// Commitment in memory, so writing "what is in memory" would put an *idle*
    /// record over the current slot — and the ladder would then happily report
    /// it sound, with the last-known-good copy that might have become readable
    /// again never consulted. That would turn a transient double read failure
    /// into a permanent loss of the Commitment, which is the opposite of story
    /// 68. So the ladder is walked again, and a Commitment it manages to
    /// recover is adopted and announced, putting the Scope back in force.
    private func recoverFromFailOpen() -> Bool {
        let recovered = durableState.recover()
        recovery = recovered

        guard let checkpoint = recovered.checkpoint,
            checkpoint.state.activeCommitment != nil
        else {
            return recovered.isSound
        }

        lastCheckpoint = checkpoint
        machine = CommitmentAuthorityMachine(
            state: checkpoint.state,
            enforcement: machine.enforcement
        )
        // Told to everyone watching, because this is a Commitment coming back:
        // the filter has to be armed and the Scope handed to the provider, and
        // both of those hang off this announcement.
        announce(machine.status(asOf: clock()))
        return recovered.isSound
    }

    // MARK: - Requests

    public func status() -> DaemonStatus {
        machine.status(asOf: clock())
    }

    /// Whether a Commitment is active right now.
    ///
    /// The timing engine's question, answered without reading any clock at all:
    /// ``CommitmentClock`` needs to know whether the running time it just
    /// measured belongs to a Commitment, and asking for a full ``DaemonStatus``
    /// would drag a wall-clock projection into the duration path for no reason.
    public var hasActiveCommitment: Bool {
        machine.state.activeCommitment != nil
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
    public func recordEnforcementHealth(
        _ enforcement: EnforcementHealthStatus
    ) -> DaemonStatus {
        applyWithoutThrowing { machine, now in
            machine.recordEnforcementHealth(enforcement, now: now)
        }
    }

    /// Records the verdict of an end-to-end enforcement validation (ADR 0014,
    /// ticket 0007). Not on the XPC surface: readiness comes from the daemon's
    /// own check, not from a client that could claim to be ready.
    ///
    /// Deliberately not announced to observers. Readiness is not durable state
    /// and not a Commitment change, and the recovery loop records a verdict on
    /// every retry — waking every surface for each one would be noise about a
    /// value they only need when a Commitment is about to start. Surfaces read
    /// it from ``status()`` and from the `validateEnforcement` request they
    /// make on their own cadence.
    public func recordValidation(
        _ validation: EnforcementValidation,
        at instant: Date
    ) {
        _ = applyWithoutThrowing { machine, now in
            machine.recordValidation(validation, at: instant, now: now)
        }
    }

    /// Records whether the filter configuration is enabled.
    @discardableResult
    public func recordFilterConfigurationIsEnabled(_ isEnabled: Bool) -> DaemonStatus {
        applyWithoutThrowing { machine, now in
            machine.recordFilterConfigurationIsEnabled(isEnabled, now: now)
        }
    }

    /// Why a Commitment cannot be started right now, or `nil` when one can.
    ///
    /// Read by ``DaemonXPCService`` before it will accept an `activate`. The
    /// rule itself lives in ``EnforcementReadinessReport`` — a value the app
    /// reads too, so both ends agree on what "recently proven" means.
    public func activationRefusal() -> ActivationValidationRefusal? {
        machine.readiness.activationRefusal(asOf: clock())
    }

    /// Consumes measured running time, expiring the Commitment when nothing is
    /// left. Driven by ``CommitmentClock``, which owns the sleep-aware monotonic
    /// source the seconds are measured with; see
    /// ``CommitmentAuthorityMachine/consumeRunningTime(_:now:)``.
    ///
    /// - Parameter recording: whether this consumption is folded into durable
    ///   state and announced. A second-by-second countdown that wrote a file and
    ///   woke every surface each time would trade real flash wear for no
    ///   guarantee, so the timing engine asks for ``RunningTimeRecording/durable``
    ///   on its own cadence. Expiry is not subject to the cadence: it is a change
    ///   of kind, and it is always written and always announced.
    @discardableResult
    public func consumeRunningTime(
        _ seconds: TimeInterval,
        recording: RunningTimeRecording = .durable
    ) -> DaemonStatus {
        applyWithoutThrowing(recording: recording) { machine, now in
            machine.consumeRunningTime(seconds, now: now)
        }
    }

    /// Re-announces the current status without touching any state — the answer
    /// to a wall-clock change, a time-zone change, or waking from sleep.
    ///
    /// Those events change how much *calendar* sits between now and the End
    /// Time, so the projection must be re-rendered and surfaces told (stories 44
    /// and 46). None of them changes remaining duration, which is why this
    /// method cannot: it recomputes a projection and writes no checkpoint,
    /// because nothing durable happened.
    @discardableResult
    public func reprojectEndTime() -> DaemonStatus {
        let status = machine.status(asOf: clock())
        announce(status)
        return status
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

    /// Everything a change is judged against: the Commitment state that has to
    /// be written down, and the health claim that has to be announced.
    private struct Snapshot: Equatable {
        let state: AuthorityState
        let enforcement: EnforcementHealthStatus
    }

    private var snapshot: Snapshot {
        Snapshot(state: machine.state, enforcement: machine.enforcement)
    }

    private func apply(
        _ body: (inout CommitmentAuthorityMachine, Date) throws(DaemonError) -> DaemonStatus
    ) throws(DaemonError) -> DaemonStatus {
        let now = clock()
        let before = snapshot
        let status = try body(&machine, now)
        return commit(status, changedFrom: before, at: now)
    }

    private func applyWithoutThrowing(
        recording: RunningTimeRecording = .durable,
        _ body: (inout CommitmentAuthorityMachine, Date) -> DaemonStatus
    ) -> DaemonStatus {
        let now = clock()
        let before = snapshot
        let status = body(&machine, now)
        return commit(status, changedFrom: before, at: now, recording: recording)
    }

    /// The next durable record for the state in memory.
    private func nextCheckpoint(at now: Date) -> CommitmentCheckpoint {
        lastCheckpoint?.next(state: machine.state, writtenAt: now)
            ?? CommitmentCheckpoint(state: machine.state, writtenAt: now, sequence: 1)
    }

    /// Makes a state change durable and tells everyone watching — and does
    /// neither when nothing actually changed, so a no-op request cannot look
    /// like a transition.
    ///
    /// - Parameter recording: ``RunningTimeRecording/inMemory`` keeps the change
    ///   in memory — neither written nor announced — for the timing engine's
    ///   routine countdown. It cannot hold back a change of *kind*: a Commitment
    ///   that started or ended is always written and always announced, whatever
    ///   the caller's cadence. Deferring a mere number is safe in one direction
    ///   only, and it is the safe one: an unwritten second is a second a restart
    ///   forgives, so a Commitment can come back marginally longer, never
    ///   shorter.
    private func commit(
        _ status: DaemonStatus,
        changedFrom before: Snapshot,
        at now: Date,
        recording: RunningTimeRecording = .durable
    ) -> DaemonStatus {
        guard snapshot != before else { return status }
        let changedKind =
            (before.state.activeCommitment == nil) != (machine.state.activeCommitment == nil)
        guard recording == .durable || changedKind else { return status }

        // A failed record write must never fail the request: the Commitment is
        // already in force in memory, and refusing the request would be the one
        // outcome that weakens it. It is not swallowed either — a Commitment
        // whose state is not being written down is one a restart would lose, so
        // it is reported as Degraded and the recovery loop starts retrying.
        if machine.state != before.state {
            let checkpoint = nextCheckpoint(at: now)
            do {
                try durableState.record(checkpoint)
                lastCheckpoint = checkpoint
                if !recovery.isSound { recovery = durableState.recover() }
            } catch {
                recovery = CommitmentStateRecovery(
                    checkpoint: lastCheckpoint, source: .lastKnownGood)
                if let faults {
                    // On a Task rather than awaited: `commit` is the tail of
                    // every request, and a request must not be held open on the
                    // health machine's answer.
                    Task { await faults.reportEnforcementFault(.recoveringFromCorruption) }
                }
            }
        }
        announce(status)
        return status
    }

    private func announce(_ status: DaemonStatus) {
        for observer in observers.values { observer(status) }
    }
}
