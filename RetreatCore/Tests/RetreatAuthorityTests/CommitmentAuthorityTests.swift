import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

@Suite("The authority actor: serialization, observers, and the checkpoint stub")
struct CommitmentAuthorityTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    func request(duration: Double = 2) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: [Website(domain: try domain("reddit.com"))],
            duration: try #require(CommitmentDuration.hours(duration))
        )
    }

    /// A clock the test moves by hand, so nothing depends on real time.
    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var now: Date

        init(_ now: Date) {
            self.now = now
        }

        var reader: @Sendable () -> Date {
            { self.lock.withLock { self.now } }
        }

        func advance(by seconds: TimeInterval) {
            lock.withLock { now = now.addingTimeInterval(seconds) }
        }
    }

    @Test("A fresh authority is idle")
    func freshAuthorityIsIdle() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        #expect(await authority.status().commitment == .idle)
    }

    @Test("Only the first of several concurrent activations wins (ADR 0006)")
    func concurrentActivationsCannotBothWin() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let attempt = try request()

        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    do {
                        _ = try await authority.activate(attempt)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var results: [Bool] = []
            for await result in group { results.append(result) }
            return results
        }

        #expect(outcomes.filter { $0 }.count == 1)
        #expect(await authority.status().isActive)
    }

    @Test("Every state change reaches registered observers")
    func observersSeeEveryTransition() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let recorder = StatusRecorder()
        let token = await authority.addStatusObserver { status in recorder.append(status) }

        _ = try await authority.activate(try request(duration: 1))
        _ = try await authority.strengthen(.websites([try domain("x.com")]))
        _ = try await authority.recordHealth(.degraded)
        _ = await authority.consumeRunningTime(3600)

        let seen = recorder.statuses
        #expect(seen.count == 4)
        #expect(seen.last?.commitment == .expired(endedAt: activation))

        await authority.removeStatusObserver(token)
        _ = await authority.acknowledgeExpiry()
        #expect(recorder.statuses.count == 4)
    }

    @Test("A no-op state change notifies nobody")
    func unchangedStateDoesNotNotify() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let recorder = StatusRecorder()
        _ = await authority.addStatusObserver { status in recorder.append(status) }

        _ = await authority.consumeRunningTime(60)  // idle: nothing to consume
        _ = await authority.acknowledgeExpiry()  // idle: nothing to acknowledge
        #expect(recorder.statuses.isEmpty)

        // Re-recording the health a Commitment already has is not a transition
        // either — surfaces must not be told anything changed.
        _ = try await authority.activate(try request())
        _ = try await authority.recordHealth(.healthy)
        #expect(recorder.statuses.count == 1)
    }

    @Test("A restarted daemon comes back to the same Commitment")
    func stateSurvivesADaemonRestart() async throws {
        let store = InMemoryCommitmentCheckpointStore()
        let clock = TestClock(activation)

        let first = CommitmentAuthority(checkpointStore: store, clock: clock.reader)
        _ = try await first.activate(try request(duration: 4))
        _ = try await first.strengthen(.websites([try domain("x.com")]))

        // The daemon process goes away; the Commitment does not (ADR 0013).
        clock.advance(by: 600)
        let restarted = CommitmentAuthority(checkpointStore: store, clock: clock.reader)
        let status = await restarted.status()

        guard case .active(let commitment) = status.commitment else {
            Issue.record("Expected the Commitment to survive the restart")
            return
        }
        #expect(commitment.activatedAt == activation)
        #expect(commitment.scope == [try domain("reddit.com"), try domain("x.com")])
        #expect(commitment.scopeGeneration == 2)
        #expect(commitment.remainingDuration == 4 * 3600)
        // The projection is recomputed from the new instant, so the End Time
        // moves later after downtime rather than the duration being consumed
        // (ADR 0015 — the honest direction).
        #expect(commitment.projectedEndTime.date == activation.addingTimeInterval(600 + 4 * 3600))
    }

    @Test("An unreadable checkpoint is reported, not silently treated as idle")
    func unreadableCheckpointIsSurfacedForRecovery() async {
        let authority = CommitmentAuthority(checkpointStore: FailingCheckpointStore())

        // The daemon still comes up — refusing to start would be worse than
        // starting uncertain — but it says the state it is reporting is not
        // known to be true, so ticket 0006 can recover last-known-good and mark
        // the Commitment Degraded (ADR 0018) instead of this ticket quietly
        // encoding fail-open as correct.
        #expect(await authority.hasUnrecoveredCheckpoint)
        #expect(await authority.status().commitment == .idle)
    }

    @Test("A readable checkpoint reports nothing to recover")
    func readableCheckpointNeedsNoRecovery() async throws {
        let store = InMemoryCommitmentCheckpointStore()
        let authority = CommitmentAuthority(checkpointStore: store, clock: { self.activation })
        _ = try await authority.activate(try request())

        let restarted = CommitmentAuthority(checkpointStore: store, clock: { self.activation })
        #expect(await restarted.hasUnrecoveredCheckpoint == false)
        #expect(await restarted.status().isActive)
    }

    @Test("A failed checkpoint write never fails the request")
    func failedPersistenceDoesNotRefuseTheCommitment() async throws {
        let authority = CommitmentAuthority(
            checkpointStore: FailingCheckpointStore(),
            clock: { self.activation }
        )
        _ = try await authority.activate(try request())
        #expect(await authority.status().isActive)
    }

    @Test("The file checkpoint stub round-trips through disk")
    func fileCheckpointRoundTrips() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("retreat-checkpoint-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = FileCommitmentCheckpointStore(directory: directory)
        #expect(try store.load() == nil)

        let commitment = Commitment(
            activatedAt: activation,
            duration: try #require(CommitmentDuration.hours(2)),
            scope: Scope(domains: [try domain("reddit.com")]),
            health: .degraded
        )
        let checkpoint = CommitmentCheckpoint(state: .active(commitment), writtenAt: activation)
        try store.save(checkpoint)

        #expect(try store.load() == checkpoint)
    }
}

/// Collects statuses pushed by the authority.
private final class StatusRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [DaemonStatus] = []

    var statuses: [DaemonStatus] {
        lock.withLock { recorded }
    }

    func append(_ status: DaemonStatus) {
        lock.withLock { recorded.append(status) }
    }
}

/// A checkpoint store where both durability operations fail — the daemon must
/// still hold the Commitment in memory (recovery behaviour is ticket 0006's).
private struct FailingCheckpointStore: CommitmentCheckpointStore {
    struct Failure: Error {}

    func load() throws -> CommitmentCheckpoint? {
        throw Failure()
    }

    func save(_ checkpoint: CommitmentCheckpoint) throws {
        throw Failure()
    }
}
