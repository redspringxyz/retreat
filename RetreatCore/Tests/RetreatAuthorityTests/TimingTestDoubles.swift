import Foundation
import RetreatCore
import RetreatIPC

@testable import RetreatAuthority

/// A monotonic source the test moves by hand.
///
/// Nothing in these tests depends on real elapsed time, which is the only way
/// to assert things like "eight hours of sleep consumed eight hours" in a test
/// suite that runs in milliseconds.
final class FakeMonotonicTimeSource: MonotonicTimeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval
    private let advancePerRead: TimeInterval

    /// - Parameter advancingPerReadBy: seconds the counter gains after each
    ///   reading. Lets the metronome's millisecond ticks stand in for whole
    ///   seconds of running time, so tests about the *running* clock finish fast.
    init(secondsSinceOrigin: TimeInterval = 10_000, advancingPerReadBy: TimeInterval = 0) {
        self.seconds = secondsSinceOrigin
        self.advancePerRead = advancingPerReadBy
    }

    var secondsSinceOrigin: TimeInterval {
        lock.withLock {
            defer { seconds += advancePerRead }
            return seconds
        }
    }

    /// Advances the counter — the only thing in these tests that may consume a
    /// Commitment's remaining duration.
    func advance(by interval: TimeInterval) {
        lock.withLock { seconds += interval }
    }

    /// Simulates a power cycle: the counter's origin is the boot instant, so a
    /// reboot restarts it near zero. Time spent powered off is time this source
    /// never counted, and therefore time no Commitment ever pays for.
    func simulatePowerCycle(restartingAt seconds: TimeInterval = 3) {
        lock.withLock { self.seconds = seconds }
    }
}

/// A wall clock the test moves by hand — including backwards, and in jumps no
/// honest clock would make.
final class TestWallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date

    init(_ instant: Date) {
        self.instant = instant
    }

    var reader: @Sendable () -> Date {
        { self.lock.withLock { self.instant } }
    }

    /// What this clock currently claims the time is.
    var currentReading: Date {
        lock.withLock { instant }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { instant = instant.addingTimeInterval(seconds) }
    }

    /// What a local administrator does in System Settings, or what a hostile
    /// script does with `date`: the clock simply reads differently now.
    func jump(to instant: Date) {
        lock.withLock { self.instant = instant }
    }
}

/// A wall clock that lies. Every reading is a different arbitrary instant —
/// days ahead, weeks behind, never honest.
///
/// Injected wherever the timing engine is allowed to read the wall clock at all,
/// so any code path that derived remaining duration from it would produce
/// nonsense that the assertions catch.
final class LyingWallClock: @unchecked Sendable {
    private let lock = NSLock()
    private let anchor: Date
    private var index = 0
    private var enabled = false

    func startJumping() {
        lock.withLock { enabled = true }
    }

    /// Offsets in seconds, cycled through on successive readings: a week ahead, a
    /// month behind, three weeks ahead, a second behind…
    private let lies: [TimeInterval] = [
        0, 7 * 86_400, -30 * 86_400, 500 * 3600, -3 * 86_400, 0.5, 21 * 86_400, -1,
    ]

    init(anchoredAt anchor: Date) {
        self.anchor = anchor
    }

    var reader: @Sendable () -> Date {
        {
            self.lock.withLock {
                guard self.enabled else { return self.anchor }
                defer { self.index += 1 }
                return self.anchor.addingTimeInterval(self.lies[self.index % self.lies.count])
            }
        }
    }
}

/// A projection-invalidation source the test posts events into.
final class TestProjectionInvalidationSource: ProjectionInvalidationSource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncStream<ProjectionInvalidation>.Continuation] = []

    func invalidations() -> AsyncStream<ProjectionInvalidation> {
        AsyncStream { continuation in
            lock.withLock { continuations.append(continuation) }
        }
    }

    func send(_ event: ProjectionInvalidation) {
        for continuation in lock.withLock({ continuations }) {
            continuation.yield(event)
        }
    }
}

/// Collects statuses pushed to observers.
final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [DaemonStatus] = []

    var statuses: [DaemonStatus] {
        lock.withLock { recorded }
    }

    func append(_ status: DaemonStatus) {
        lock.withLock { recorded.append(status) }
    }
}

/// A checkpoint store that records every durable write, so tests can assert on
/// the *cadence* of durability rather than only its outcome.
final class RecordingCheckpointStore: CommitmentCheckpointStore, @unchecked Sendable {
    private let lock = NSLock()
    private var checkpoint: CommitmentCheckpoint?
    private var writes: [CommitmentCheckpoint] = []

    init(checkpoint: CommitmentCheckpoint? = nil) {
        self.checkpoint = checkpoint
    }

    var saved: [CommitmentCheckpoint] {
        lock.withLock { writes }
    }

    /// The remaining duration the daemon would come back to after an abrupt
    /// power loss right now.
    var durableRemainingDuration: TimeInterval? {
        lock.withLock { checkpoint?.state.activeCommitment?.remainingDuration }
    }

    func load() throws -> CommitmentCheckpoint? {
        lock.withLock { checkpoint }
    }

    func save(_ checkpoint: CommitmentCheckpoint) throws {
        lock.withLock {
            self.checkpoint = checkpoint
            writes.append(checkpoint)
        }
    }
}

// MARK: - Shared fixtures

/// A daemon's timing engine with every clock in the test's hands: the monotonic
/// counter that may consume duration, the wall clock that may not, the
/// checkpoint file, and the statuses that reached surfaces.
///
/// Assembled in one place so each test shows only what it varies — the cadence
/// it needs, and the way it moves the clocks.
struct TimingHarness {
    let monotonic: FakeMonotonicTimeSource
    let wall: TestWallClock
    let store: RecordingCheckpointStore
    let authority: CommitmentAuthority
    let clock: CommitmentClock
    let log: StatusLog

    init(
        cadence: CommitmentClock.Cadence = .daemon,
        monotonic: FakeMonotonicTimeSource = FakeMonotonicTimeSource(),
        store: RecordingCheckpointStore = RecordingCheckpointStore(),
        startingAt activation: Date = TimingFixture.activation,
        projectionInvalidations: any ProjectionInvalidationSource =
            TestProjectionInvalidationSource()
    ) async {
        let wall = TestWallClock(activation)
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: store, lastKnownGood: InMemoryCommitmentCheckpointStore()),
            clock: wall.reader, monotonicTimeSource: monotonic
        )
        self.monotonic = monotonic
        self.wall = wall
        self.store = store
        self.authority = authority
        self.clock = CommitmentClock(
            authority: authority,
            wallClock: wall.reader,
            cadence: cadence,
            projectionInvalidations: projectionInvalidations
        )
        let log = StatusLog()
        self.log = log
        _ = await authority.addStatusObserver { log.append($0) }
    }

    /// Moves both clocks together — an honest window, where the wall clock keeps
    /// pace with the counter because no one has set it.
    func passTime(_ seconds: TimeInterval) {
        monotonic.advance(by: seconds)
        wall.advance(by: seconds)
    }

    var remainingDurationIfActive: TimeInterval? {
        get async { await authority.remainingDurationIfActive }
    }
}

enum TimingFixture {
    /// A fixed, arbitrary activation instant. Deliberately not `Date()`.
    static let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func domain(_ name: String) -> Domain {
        guard let domain = Domain(name) else {
            fatalError("\(name) is not a domain")
        }
        return domain
    }

    static func request(hours: Double) -> ActivationRequest {
        guard let duration = CommitmentDuration.hours(hours) else {
            fatalError("\(hours)h is not a permitted Commitment duration")
        }
        return request(duration)
    }

    /// A very short Commitment, so expiry can be reached inside a test without
    /// pretending hours went by.
    static func request(seconds: TimeInterval) -> ActivationRequest {
        guard let duration = CommitmentDuration(seconds: seconds) else {
            fatalError("\(seconds)s is not a permitted Commitment duration")
        }
        return request(duration)
    }

    static func request(_ duration: CommitmentDuration) -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: [Website(domain: domain("reddit.com"))],
            duration: duration
        )
    }
}

extension CommitmentAuthority {
    /// Act as the daemon's preference reader and validator before testing
    /// unrelated behavior. The production gate runs unchanged.
    func activateForTesting(_ request: ActivationRequest) throws(DaemonError) -> DaemonStatus {
        recordFilterConfigurationIsEnabled(true)
        recordValidation(.passed, at: status().observedAt)
        return try activate(request)
    }

    /// The remaining duration the authority currently holds, or `nil` when no
    /// Commitment is active. The firm number, read through the public surface.
    var remainingDurationIfActive: TimeInterval? {
        guard case .active(let commitment) = status().commitment else { return nil }
        return commitment.remainingDuration
    }
}
