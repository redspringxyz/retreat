import Foundation
import RetreatIPC

/// Schedules checkpoints and expiry. The authority owns the continuous clock
/// anchor, so sleep between activation and this task's first run counts too.
public actor CommitmentClock {
    public struct Cadence: Sendable {
        public let tickInterval: Duration
        public let checkpointInterval: TimeInterval
        public let sleepGapThreshold: TimeInterval
        public let wallClockJumpTolerance: TimeInterval

        public init(
            tickInterval: Duration = .seconds(60),
            checkpointInterval: TimeInterval = 60,
            sleepGapThreshold: TimeInterval = 10,
            wallClockJumpTolerance: TimeInterval = 2
        ) {
            self.tickInterval = tickInterval
            self.checkpointInterval = checkpointInterval
            self.sleepGapThreshold = sleepGapThreshold
            self.wallClockJumpTolerance = wallClockJumpTolerance
        }

        public static let daemon = Cadence()
    }

    private let authority: CommitmentAuthority
    private let wallClock: @Sendable () -> Date
    private let cadence: Cadence
    private let projectionInvalidations: any ProjectionInvalidationSource
    private var lastReading: TimeInterval
    private var lastCheckpoint: TimeInterval
    private var lastClockOffset: TimeInterval
    private var observer: UUID?
    private var scheduled: Task<Void, Never>?
    private var invalidationTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    public init(
        authority: CommitmentAuthority,
        wallClock: @escaping @Sendable () -> Date = { Date() },
        cadence: Cadence = .daemon,
        projectionInvalidations: any ProjectionInvalidationSource =
            SystemProjectionInvalidationSource()
    ) {
        self.authority = authority
        self.wallClock = wallClock
        self.cadence = cadence
        self.projectionInvalidations = projectionInvalidations
        let reading = authority.monotonic.secondsSinceOrigin
        lastReading = reading
        lastCheckpoint = reading
        lastClockOffset = wallClock().timeIntervalSinceReferenceDate - reading
    }

    public func start() async {
        guard invalidationTask == nil else { return }
        let events = projectionInvalidations.invalidations()
        let generation = self.generation
        invalidationTask = Task { [weak self] in
            for await _ in events {
                await self?.timeChanged(generation: generation)
            }
        }
        let token = await authority.addStatusObserver { [weak self] status in
            Task { await self?.schedule(status, generation: generation) }
        }
        guard generation == self.generation else {
            await authority.removeStatusObserver(token)
            return
        }
        observer = token
        schedule(await authority.status(), generation: generation)
    }

    public func stop() async {
        generation += 1
        invalidationTask?.cancel()
        invalidationTask = nil
        scheduled?.cancel()
        scheduled = nil
        if let token = observer {
            observer = nil
            await authority.removeStatusObserver(token)
        }
    }

    private func timeChanged(generation: UInt64) async {
        guard self.generation == generation else { return }
        lastClockOffset =
            wallClock().timeIntervalSinceReferenceDate - authority.monotonic.secondsSinceOrigin
        await authority.sampleTime(recording: .inMemory, reproject: true)
    }

    /// No idle polling. An active timer is never moved later by a readiness
    /// update, extension, or repeated observation of the same Commitment.
    private var lastRevision: UInt64 = 0
    private var scheduledFor: UUID?

    private func schedule(_ status: DaemonStatus, generation: UInt64) {
        guard generation == self.generation, let revision = status.statusRevision,
            revision > lastRevision
        else { return }
        lastRevision = revision
        guard case .active(let active) = status.commitment else {
            scheduled?.cancel()
            scheduled = nil
            scheduledFor = nil
            return
        }
        if scheduled != nil, scheduledFor == active.commitmentID { return }
        scheduled?.cancel()
        scheduledFor = active.commitmentID
        let reading = authority.monotonic.secondsSinceOrigin
        let remaining =
            active.expiryContinuousSeconds.map { $0 - reading } ?? active.remainingDuration
        let interval = min(
            cadence.tickInterval,
            .seconds(
                max(
                    0,
                    min(
                        remaining, lastCheckpoint + cadence.checkpointInterval - reading))))
        scheduled = Task { [weak self] in
            do {
                try await Task.sleep(for: interval)
            } catch { return }
            await self?.timerFired(generation: generation)
        }
    }

    private func timerFired(generation: UInt64) async {
        guard generation == self.generation, !Task.isCancelled else { return }
        scheduled = nil
        await tick()
        schedule(await authority.status(), generation: generation)
    }

    /// Used by the scheduler and by deterministic wake/clock-change tests.
    public func tick() async {
        let reading = authority.monotonic.secondsSinceOrigin
        let offset = wallClock().timeIntervalSinceReferenceDate - reading
        let gap = reading - lastReading
        let durable =
            gap < 0 || gap >= cadence.sleepGapThreshold
            || reading - lastCheckpoint >= cadence.checkpointInterval
        let reproject = abs(offset - lastClockOffset) > cadence.wallClockJumpTolerance
        lastReading = reading
        lastClockOffset = offset
        if durable { lastCheckpoint = reading }
        await authority.sampleTime(recording: durable ? .durable : .inMemory, reproject: reproject)
    }
}
