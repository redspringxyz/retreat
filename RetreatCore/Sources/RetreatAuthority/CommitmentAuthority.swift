import Foundation
import RetreatCore
import RetreatIPC

public enum RunningTimeRecording: Sendable {
    case inMemory
    case durable
}

/// One serialized owner of the decision, its durable record and all status
/// snapshots. No suspension point separates the gate from the primary write.
public actor CommitmentAuthority {
    private var machine: CommitmentAuthorityMachine
    private let durableState: DurableCommitmentStore
    private let clock: @Sendable () -> Date
    nonisolated let monotonic: any MonotonicTimeSource
    private let bootID: String?
    private var observers: [UUID: @Sendable (DaemonStatus) -> Void] = [:]
    private var faults: (any EnforcementFaultReporting)?
    private var lastCheckpoint: CommitmentCheckpoint?
    private let instanceID = UUID()
    private let compatibility = DaemonCompatibility()
    private var revision: UInt64 = 0
    public private(set) var validationEpoch: UInt64 = 0
    public private(set) var recovery: CommitmentStateRecovery
    public var hasUnrecoveredCheckpoint: Bool { !recovery.isSound }
    public var hasActiveCommitment: Bool { machine.state.activeCommitment != nil }

    public init(
        durableState: DurableCommitmentStore = .inMemory(),
        clock: @escaping @Sendable () -> Date = { Date() },
        monotonicTimeSource: any MonotonicTimeSource = ContinuousMonotonicTimeSource(),
        bootID: String? = BootClock.bootID
    ) {
        self.durableState = durableState
        self.clock = clock
        self.monotonic = monotonicTimeSource
        self.bootID = bootID
        let restored = Self.restore(
            durableState, at: clock(), reading: monotonicTimeSource.secondsSinceOrigin,
            bootID: bootID)
        self.recovery = restored.recovery
        self.lastCheckpoint = restored.recovery.checkpoint
        self.machine = restored.machine
    }

    /// An anchor is comparable only within its boot. On reboot, preserve the
    /// saved duration and immediately persist a new origin. If time ran out
    /// while the daemon was gone, publish only the expired state.
    private static func restore(
        _ store: DurableCommitmentStore, at now: Date, reading: TimeInterval, bootID: String?
    ) -> (machine: CommitmentAuthorityMachine, recovery: CommitmentStateRecovery) {
        let recovery = store.recover()
        let checkpoint = recovery.checkpoint
        var machine = CommitmentAuthorityMachine(
            state: checkpoint?.state ?? .idle,
            enforcement: recovery.isSound && checkpoint?.state.activeCommitment == nil
                ? .healthy : .degraded(recovery.degradedReason ?? .pathUnverified))
        guard let checkpoint, let active = checkpoint.state.activeCommitment else {
            return (machine, recovery)
        }
        let previous = checkpoint.anchor
        let sameBoot =
            bootID != nil && previous?.bootID == bootID
            && (previous?.continuousSeconds ?? .infinity) <= reading
        if sameBoot, let previous {
            machine.anchor = previous
            machine.consumeRunningTime(reading - previous.continuousSeconds, now: now)
            if machine.state.activeCommitment != nil { return (machine, recovery) }
        } else {
            // A legacy record has no count of elapsed running time. Keep its
            // original extension cap where possible without reducing duration.
            let legacyElapsed = min(
                max(0, checkpoint.writtenAt.timeIntervalSince(active.activatedAt)),
                max(0, CommitmentDuration.maximumSeconds - active.remainingDuration))
            machine.anchor = .init(
                commitmentID: previous?.commitmentID ?? UUID(), bootID: bootID,
                continuousSeconds: reading, elapsed: previous?.elapsed ?? legacyElapsed,
                deadline: reading + active.remainingDuration)
        }
        let updated = CommitmentCheckpoint(
            state: machine.state, writtenAt: now, sequence: checkpoint.sequence + 1,
            lastCommandID: checkpoint.lastCommandID, anchor: machine.anchor, reservation: nil)
        do {
            let mirrored = try store.record(updated)
            return (
                machine, .init(checkpoint: updated, source: mirrored ? .current : .lastKnownGood)
            )
        } catch {
            return (machine, .init(checkpoint: checkpoint, source: .lastKnownGood))
        }
    }

    public func setFaultReporter(_ faults: any EnforcementFaultReporting) {
        self.faults = faults
    }

    @discardableResult
    public func repairDurableState() -> Bool {
        let now = clock()
        let reading = monotonic.secondsSinceOrigin
        if recovery.source == .failedOpen {
            // Never write the apparent idle state over two unreadable records.
            let restored = Self.restore(durableState, at: now, reading: reading, bootID: bootID)
            guard restored.recovery.source != .failedOpen else { return false }
            recovery = restored.recovery
            lastCheckpoint = recovery.checkpoint
            machine = restored.machine
            validationEpoch += 1
            announce(at: now)
            return recovery.isSound
        }
        advance(at: now, reading: reading)
        guard !recovery.isSound else { return true }
        let checkpoint = nextCheckpoint(
            machine, at: now, commandID: lastCheckpoint?.lastCommandID,
            reservation: reservation(at: reading))
        do {
            try durableState.repair(with: checkpoint)
        } catch {
            return false
        }
        recovery = .init(checkpoint: checkpoint, source: .current)
        lastCheckpoint = checkpoint
        return true
    }

    // MARK: - Requests

    public func status() -> DaemonStatus {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        return snapshot(at: now)
    }

    public func activate(
        _ request: ActivationRequest, commandID: UUID? = nil
    ) throws(DaemonError) -> DaemonStatus {
        try apply(commandID: commandID) { (candidate, now, reading) throws(DaemonError) in
            if !hasActiveCommitment {
                guard recovery.isSound else {
                    throw .internalFailure(detail: "Commitment storage needs repair.")
                }
                guard reservation(at: reading) == nil else {
                    throw .internalFailure(detail: "Maintenance is in progress.")
                }
                if let refusal = candidate.readiness.activationRefusal(asOf: now) {
                    throw .enforcementNotValidated(refusal)
                }
            }
            try candidate.activate(request, now: now)
            candidate.anchor = .init(
                commitmentID: UUID(), bootID: bootID, continuousSeconds: reading, elapsed: 0,
                deadline: reading + request.duration.seconds)
        }
    }

    public func strengthen(
        _ addition: ScopeAddition, commandID: UUID? = nil
    ) throws(DaemonError) -> DaemonStatus {
        try apply(commandID: commandID) { (candidate, now, _) throws(DaemonError) in
            try candidate.strengthen(addition, now: now)
        }
    }

    public func extend(
        to newEndTime: ProjectedEndTime, commandID: UUID? = nil
    ) throws(DaemonError) -> DaemonStatus {
        try apply(commandID: commandID) { (candidate, now, _) throws(DaemonError) in
            try candidate.extend(to: newEndTime, now: now)
        }
    }

    private func apply(
        commandID: UUID?,
        _ body: (inout CommitmentAuthorityMachine, Date, TimeInterval) throws(DaemonError) -> Void
    ) throws(DaemonError) -> DaemonStatus {
        let now = clock()
        let reading = monotonic.secondsSinceOrigin
        advance(at: now, reading: reading)
        if let commandID, lastCheckpoint?.lastCommandID == commandID {
            return snapshot(at: now)
        }
        var candidate = machine
        try body(&candidate, now, reading)
        // The check that admitted an activation did not exercise the new
        // publication. Verification belongs to the new environment.
        candidate.invalidateValidation()
        candidate.recordEnforcementHealth(.degraded(.pathUnverified), now: now)
        let checkpoint = nextCheckpoint(candidate, at: now, commandID: commandID)
        let mirrored: Bool
        do {
            mirrored = try persist(checkpoint)
        } catch {
            reportStorageFault(at: now)
            announce(at: now)
            throw .internalFailure(detail: "The Commitment change could not be saved.")
        }
        machine = candidate
        validationEpoch += 1
        if !mirrored { reportStorageFault(at: now) }
        return announce(at: now)
    }

    private func reservation(at reading: TimeInterval) -> CommitmentCheckpoint.Reservation? {
        guard let lease = lastCheckpoint?.reservation,
            lease.isLive(at: reading, bootID: bootID)
        else { return nil }
        return lease
    }

    /// Persist an exclusive, bounded window across daemon replacement.
    public func maintenance(_ request: MaintenanceRequest) throws(DaemonError) -> DaemonStatus {
        let now = clock()
        let reading = monotonic.secondsSinceOrigin
        advance(at: now, reading: reading)
        let existing = reservation(at: reading)
        let next: CommitmentCheckpoint.Reservation?
        switch request {
        case .reserve(let id):
            guard recovery.isSound, !hasActiveCommitment, existing == nil || existing?.id == id
            else {
                throw .internalFailure(
                    detail: "Maintenance requires exclusive, verified idle state.")
            }
            next = .init(
                id: id, bootID: bootID,
                until: reading + CommitmentCheckpoint.Reservation.lifetime)
        case .finish(let id):
            guard let existing else { return snapshot(at: now) }
            guard existing.id == id else {
                throw .internalFailure(detail: "A different maintenance operation is in progress.")
            }
            next = nil
        }
        let checkpoint = nextCheckpoint(
            machine, at: now, commandID: lastCheckpoint?.lastCommandID, reservation: next)
        guard (try? persist(checkpoint)) == true else {
            reportStorageFault(at: now)
            announce(at: now)
            throw .internalFailure(detail: "Could not confirm the maintenance reservation.")
        }
        return snapshot(at: now)
    }

    // MARK: - Health and readiness

    @discardableResult
    public func recordEnforcementHealth(_ enforcement: EnforcementHealthStatus) -> DaemonStatus {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        return setHealth(enforcement, now: now)
    }

    private func setHealth(_ enforcement: EnforcementHealthStatus, now: Date) -> DaemonStatus {
        let previous = machine.enforcement
        let verdict =
            enforcement.isHealthy && !recovery.isSound
            ? .degraded(recovery.degradedReason ?? .recoveringFromCorruption) : enforcement
        machine.recordEnforcementHealth(verdict, now: now)
        return previous == verdict ? snapshot(at: now) : announce(at: now)
    }

    @discardableResult
    public func recordEnforcementHealth(
        _ enforcement: EnforcementHealthStatus, ifCurrent epoch: UInt64
    ) -> Bool {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        guard epoch == validationEpoch else { return false }
        return setHealth(enforcement, now: now).enforcement == enforcement
    }

    public func recordValidation(_ validation: EnforcementValidation, at instant: Date) {
        recordValidation(validation, at: instant, ifCurrent: validationEpoch)
    }

    @discardableResult
    public func recordValidation(
        _ validation: EnforcementValidation, at instant: Date, ifCurrent epoch: UInt64
    ) -> Bool {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        guard epoch == validationEpoch else { return false }
        let before = machine.readiness
        let previous = machine.enforcement
        machine.recordValidation(validation, at: instant, now: now)
        if case .failed(let failure) = validation, hasActiveCommitment,
            machine.enforcement.isHealthy
        {
            machine.recordEnforcementHealth(
                .degraded(EnforcementValidator.degradedReason(for: failure)), now: now)
        }
        if machine.readiness != before || previous != machine.enforcement { announce(at: now) }
        return true
    }

    public func invalidateValidation() {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        validationEpoch += 1
        let before = machine.readiness
        machine.invalidateValidation()
        if before != machine.readiness { announce(at: now) }
    }

    @discardableResult
    public func recordFilterConfigurationIsEnabled(
        _ isEnabled: Bool, failure: FilterConfigurationFailure? = nil
    ) -> DaemonStatus {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        let enabled = isEnabled && failure == nil
        guard
            machine.readiness.filterConfigurationIsEnabled != enabled
                || machine.readiness.configurationFailure != failure
        else {
            return snapshot(at: now)
        }
        validationEpoch += 1
        machine.recordFilterConfigurationIsEnabled(enabled, failure: failure, now: now)
        if hasActiveCommitment && !enabled {
            machine.recordEnforcementHealth(.degraded(.pathUnverified), now: now)
        }
        return announce(at: now)
    }

    public func activationRefusal() -> ActivationValidationRefusal? {
        machine.readiness.activationRefusal(asOf: clock())
    }

    // MARK: - Time

    /// Account from the last anchor regardless of intervening status reads.
    /// Only a checkpoint, wake, or expiry writes to disk.
    func sampleTime(recording: RunningTimeRecording, reproject: Bool) {
        let now = clock()
        let published = advance(
            at: now, reading: monotonic.secondsSinceOrigin, recording: recording)
        if published == nil && reproject && hasActiveCommitment { announce(at: now) }
    }

    @discardableResult
    private func advance(
        at now: Date, reading: TimeInterval, recording: RunningTimeRecording = .inMemory
    ) -> DaemonStatus? {
        guard let anchor = machine.anchor else { return nil }
        let elapsed = reading - anchor.continuousSeconds
        if elapsed < 0 {
            machine.anchor?.continuousSeconds = reading
            if let remaining = machine.state.activeCommitment?.remainingDuration {
                machine.anchor?.deadline = reading + remaining
            }
        } else {
            machine.consumeRunningTime(elapsed, now: now)
        }
        guard recording == .durable || !hasActiveCommitment || elapsed < 0 else { return nil }
        return checkpointTime(at: now)
    }

    @discardableResult
    public func consumeRunningTime(
        _ seconds: TimeInterval, recording: RunningTimeRecording = .durable
    ) -> DaemonStatus {
        let now = clock()
        guard seconds > 0, hasActiveCommitment else { return snapshot(at: now) }
        machine.consumeRunningTime(seconds, now: now)
        if let remaining = machine.state.activeCommitment?.remainingDuration {
            let reading = monotonic.secondsSinceOrigin
            machine.anchor?.continuousSeconds = reading
            machine.anchor?.deadline = reading + remaining
        }
        return recording == .durable || !hasActiveCommitment
            ? checkpointTime(at: now) : snapshot(at: now)
    }

    private func checkpointTime(at now: Date) -> DaemonStatus {
        if !hasActiveCommitment {
            validationEpoch += 1
            machine.invalidateValidation()
        }
        let checkpoint = nextCheckpoint(machine, at: now, commandID: lastCheckpoint?.lastCommandID)
        // Expiry is irreversible, even on a full volume. A restart on this
        // boot also derives expiry from the previously saved anchor.
        if (try? persist(checkpoint)) != true { reportStorageFault(at: now) }
        return announce(at: now)
    }

    @discardableResult
    public func reprojectEndTime() -> DaemonStatus {
        let now = clock()
        return advance(at: now, reading: monotonic.secondsSinceOrigin) ?? announce(at: now)
    }

    @discardableResult
    public func acknowledgeExpiry() -> DaemonStatus {
        let now = clock()
        advance(at: now, reading: monotonic.secondsSinceOrigin)
        guard case .expired = machine.state else { return snapshot(at: now) }
        var candidate = machine
        candidate.acknowledgeExpiry(now: now)
        let checkpoint = nextCheckpoint(
            candidate, at: now, commandID: lastCheckpoint?.lastCommandID,
            reservation: reservation(at: monotonic.secondsSinceOrigin))
        do {
            let mirrored = try persist(checkpoint)
            machine = candidate
            if !mirrored { reportStorageFault(at: now) }
        } catch {
            reportStorageFault(at: now)
        }
        return announce(at: now)
    }

    // MARK: - Durability and observation

    private func nextCheckpoint(
        _ candidate: CommitmentAuthorityMachine, at now: Date, commandID: UUID?,
        reservation: CommitmentCheckpoint.Reservation? = nil
    ) -> CommitmentCheckpoint {
        .init(
            state: candidate.state, writtenAt: now, sequence: (lastCheckpoint?.sequence ?? 0) + 1,
            lastCommandID: commandID, anchor: candidate.anchor, reservation: reservation)
    }

    private func persist(_ checkpoint: CommitmentCheckpoint) throws -> Bool {
        let mirrored = try durableState.record(checkpoint)
        lastCheckpoint = checkpoint
        recovery = .init(checkpoint: checkpoint, source: mirrored ? .current : .lastKnownGood)
        return mirrored
    }

    private func reportStorageFault(at now: Date) {
        recovery = .init(checkpoint: lastCheckpoint, source: .lastKnownGood)
        machine.recordEnforcementHealth(.degraded(.recoveringFromCorruption), now: now)
        if let faults {
            Task { await faults.reportEnforcementFault(.recoveringFromCorruption) }
        }
    }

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

    private func snapshot(at now: Date) -> DaemonStatus {
        revision += 1
        return DaemonStatus(
            observedAt: now, commitment: machine.status(asOf: now).commitment,
            enforcement: machine.enforcement, readiness: machine.readiness,
            daemonInstanceID: instanceID, statusRevision: revision,
            lastCommandID: lastCheckpoint?.lastCommandID, compatibility: compatibility)
    }

    @discardableResult
    private func announce(at now: Date) -> DaemonStatus {
        let status = snapshot(at: now)
        for observer in observers.values { observer(status) }
        return status
    }
}
