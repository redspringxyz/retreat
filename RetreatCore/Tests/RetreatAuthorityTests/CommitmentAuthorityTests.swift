import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

@Suite("The authority actor: serialization, observers, and durable state")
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

    @Test("A fresh authority is idle")
    func freshAuthorityIsIdle() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        #expect(await authority.status().commitment == .idle)
    }

    @Test("Only the first of several concurrent activations wins (ADR 0006)")
    func concurrentActivationsCannotBothWin() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: activation)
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
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: activation)
        let recorder = StatusLog()
        let token = await authority.addStatusObserver { status in recorder.append(status) }

        _ = try await authority.activate(try request(duration: 1))
        _ = try await authority.strengthen(.websites([try domain("x.com")]))
        _ = await authority.recordEnforcementHealth(.degraded(.recoveringFromCorruption))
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
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: activation)
        let recorder = StatusLog()
        _ = await authority.addStatusObserver { status in recorder.append(status) }

        _ = await authority.consumeRunningTime(60)  // idle: nothing to consume
        _ = await authority.acknowledgeExpiry()  // idle: nothing to acknowledge
        #expect(recorder.statuses.isEmpty)

        // Re-recording the health a Commitment already has is not a transition
        // either — surfaces must not be told anything changed.
        _ = try await authority.activate(try request())
        _ = await authority.recordEnforcementHealth(.degraded(.pathUnverified))
        #expect(recorder.statuses.count == 1)
    }

    @Test("A restarted daemon comes back to the same Commitment")
    func stateSurvivesADaemonRestart() async throws {
        let store = DurableCommitmentStore.inMemory()
        let clock = TestWallClock(activation)

        let first = CommitmentAuthority(
            durableState: store, clock: clock.reader, monotonicTimeSource: FakeMonotonicTimeSource()
        )
        _ = try await first.activateForTesting(try request(duration: 4))
        _ = try await first.strengthen(.websites([try domain("x.com")]))

        // The daemon process goes away; the Commitment does not (ADR 0013).
        clock.advance(by: 600)
        let restarted = CommitmentAuthority(
            durableState: store, clock: clock.reader, monotonicTimeSource: FakeMonotonicTimeSource()
        )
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

    @Test("Unreadable state is reported, not silently treated as idle")
    func unreadableStateIsSurfacedForRecovery() async {
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: FailingCheckpointStore(), lastKnownGood: FailingCheckpointStore()))

        // The daemon still comes up — refusing to start would be worse than
        // starting uncertain — but it says the state it is reporting is not
        // known to be true, and it does not claim protection while saying so
        // (ADR 0018, stories 69–70).
        #expect(await authority.hasUnrecoveredCheckpoint)
        #expect(await authority.recovery.source == .failedOpen)
        #expect(await authority.status().commitment == .idle)
        #expect(await authority.status().enforcement == .degraded(.failedOpen))
    }

    @Test("Readable state reports nothing to recover")
    func readableStateNeedsNoRecovery() async throws {
        let store = DurableCommitmentStore.inMemory()
        let authority = CommitmentAuthority(durableState: store, clock: { self.activation })
        _ = try await authority.activateForTesting(try request())

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        #expect(await restarted.hasUnrecoveredCheckpoint == false)
        #expect(await restarted.status().isActive)
    }

    @Test("Unreadable records cannot be overwritten by a new activation")
    func unreadableStateRefusesActivation() async throws {
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: FailingCheckpointStore(), lastKnownGood: FailingCheckpointStore()),
            clock: { self.activation }
        )
        await #expect(throws: DaemonError.self) {
            try await authority.activateForTesting(try request())
        }
        #expect(await !authority.status().isActive)
    }
}

private struct FailingCheckpointStore: CommitmentCheckpointStore {
    struct Failure: Error {}

    func load() throws -> CommitmentCheckpoint? {
        throw Failure()
    }

    func save(_ checkpoint: CommitmentCheckpoint) throws {
        throw Failure()
    }
}

extension CommitmentAuthorityTests {
    @Test("A failed primary write never publishes the candidate")
    func failedActivationIsNotAcknowledged() async throws {
        let current = FaultInjectingCheckpointStore()
        let store = DurableCommitmentStore(
            current: current, lastKnownGood: InMemoryCommitmentCheckpointStore())
        current.inject(.unwritable)
        let authority = CommitmentAuthority(durableState: store)
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }
        await #expect(throws: DaemonError.self) {
            try await authority.activateForTesting(try request())
        }
        #expect(!log.statuses.contains { $0.isActive })
        #expect(await authority.status().commitment == .idle)
        #expect(await !authority.status().enforcement.isHealthy)
        #expect(store.recover().checkpoint == nil)
        current.heal()
        #expect(await authority.repairDurableState())
        #expect(try await authority.activateForTesting(try request()).isActive)
    }

    @Test("A failed strengthening keeps the previous active Scope in memory and on disk")
    func failedStrengthening() async throws {
        let current = FaultInjectingCheckpointStore()
        let store = DurableCommitmentStore(
            current: current, lastKnownGood: InMemoryCommitmentCheckpointStore())
        let authority = CommitmentAuthority(durableState: store)
        _ = try await authority.activateForTesting(try request())
        let previous = store.recover().checkpoint
        current.inject(.unwritable)
        await #expect(throws: DaemonError.self) {
            try await authority.strengthen(.websites([try domain("x.com")]))
        }
        #expect(store.recover().checkpoint == previous)
        guard case .active(let active) = await authority.status().commitment else {
            Issue.record("A refused change lost the previous Commitment")
            return
        }
        #expect(active.scope == [try domain("reddit.com")])
        #expect(active.health == .degraded)
    }

    @Test("A committed primary survives a failed mirror write with repair pending")
    func partialReplicationKeepsTheCommand() async throws {
        let mirror = FaultInjectingCheckpointStore()
        let store = DurableCommitmentStore(
            current: InMemoryCommitmentCheckpointStore(), lastKnownGood: mirror)
        let authority = CommitmentAuthority(durableState: store)
        _ = try await authority.activateForTesting(try request())
        mirror.inject(.unwritable)
        let status = try await authority.strengthen(.websites([try domain("x.com")]))
        #expect(status.isActive)
        #expect(status.enforcement == .degraded(.recoveringFromCorruption))
        let restarted = CommitmentAuthority(durableState: store)
        #expect(await restarted.hasUnrecoveredCheckpoint)
        #expect(store.recover().checkpoint?.state.activeCommitment?.scope.generation == 2)
        mirror.heal()
        #expect(await restarted.repairDurableState())
        #expect(mirror.storedCheckpoint?.state.activeCommitment?.scope.generation == 2)
    }

    @Test("A corrupt primary can neither shrink the Scope nor replay an expired Commitment")
    func corruptPrimaryAfterStrengtheningAndExpiry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DurableCommitmentStore.file(directory: directory)
        let primary = FileCommitmentCheckpointStore(directory: directory)
        let authority = CommitmentAuthority(durableState: store)
        _ = try await authority.activateForTesting(try request())
        _ = try await authority.strengthen(.websites([try domain("x.com")]))
        try Data("truncated".utf8).write(to: primary.url)
        let restored = CommitmentAuthority(durableState: store)
        guard case .active(let active) = await restored.status().commitment else {
            Issue.record("The latest Scope was lost")
            return
        }
        #expect(active.scopeGeneration == 2)
        #expect(active.scope == [try domain("x.com"), try domain("reddit.com")])
        let expired = await restored.consumeRunningTime(7200)
        try Data("truncated".utf8).write(to: primary.url)
        #expect(
            await CommitmentAuthority(durableState: store).status().commitment == expired.commitment
        )
        #expect(store.recover().checkpoint?.state.activeCommitment == nil)
    }

    @Test("Lost command replies reconcile by ID across daemon restarts")
    func duplicateCommand() async throws {
        let store = DurableCommitmentStore.inMemory()
        let authority = CommitmentAuthority(durableState: store, clock: { self.activation })
        let id = UUID()
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: activation)
        let accepted = try await authority.activate(try request(), commandID: id)
        #expect(accepted.lastCommandID == id)
        #expect(accepted.enforcement == .degraded(.pathUnverified))
        let restarted = CommitmentAuthority(durableState: store)
        let retry = try await restarted.activate(try request(), commandID: id)
        #expect(retry.daemonInstanceID != accepted.daemonInstanceID)
        #expect(retry.isActive)
        #expect(retry.lastCommandID == id)
        #expect(store.recover().checkpoint?.sequence == 1)
    }

    @Test("Readiness changes reach observers and stale validations cannot reopen the gate")
    func readinessIsOrderedAndInvalidated() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }
        await authority.recordFilterConfigurationIsEnabled(true)
        let epoch = await authority.validationEpoch
        await authority.recordValidation(.failed(.networkUnavailable), at: activation)
        await authority.recordValidation(.passed, at: activation)
        await authority.recordFilterConfigurationIsEnabled(false)
        #expect(await !authority.recordValidation(.passed, at: activation, ifCurrent: epoch))
        await #expect(throws: DaemonError.enforcementNotValidated(.neverValidated)) {
            try await authority.activate(try request())
        }
        let statuses = log.statuses
        #expect(statuses.count == 4)
        #expect(Set(statuses.compactMap(\.daemonInstanceID)).count == 1)
        let revisions = statuses.compactMap(\.statusRevision)
        #expect(revisions == [1, 2, 3, 4])
        #expect(statuses.last?.readiness.validation == nil)
    }

    @Test("Only the owner may finish maintenance and its exclusive window expires across restart")
    func exclusiveMaintenance() async throws {
        let store = DurableCommitmentStore.inMemory()
        let source = FakeMonotonicTimeSource()
        let authority = CommitmentAuthority(durableState: store, monotonicTimeSource: source)
        let owner = UUID()
        _ = try await authority.maintenance(.reserve(owner))
        await #expect(throws: DaemonError.self) {
            try await authority.maintenance(.reserve(UUID()))
        }
        await #expect(throws: DaemonError.self) {
            try await authority.maintenance(.finish(UUID()))
        }
        _ = try await authority.maintenance(.finish(owner))
        _ = try await authority.maintenance(.reserve(UUID()))
        let restarted = CommitmentAuthority(durableState: store, monotonicTimeSource: source)
        await #expect(throws: DaemonError.self) {
            try await restarted.activateForTesting(try request())
        }
        source.advance(by: 121)
        #expect(try await restarted.activateForTesting(try request()).isActive)
        await #expect(throws: DaemonError.self) {
            try await restarted.maintenance(.reserve(UUID()))
        }
    }
}

extension CommitmentAuthorityTests {
    @Test("A denied preference survives a diagnostic and its invalidation until fresh readback")
    func configurationFailurePersists() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let log = StatusLog()
        _ = await authority.addStatusObserver { log.append($0) }
        await authority.recordFilterConfigurationIsEnabled(false, failure: .permissionDenied)
        await authority.recordValidation(.failed(.filterNotArmed), at: activation)
        await authority.invalidateValidation()
        #expect(log.statuses.count == 3)
        #expect(log.statuses.allSatisfy { $0.readiness.configurationFailure == .permissionDenied })
        await authority.recordFilterConfigurationIsEnabled(true)
        #expect(await authority.status().readiness.configurationFailure == nil)
        #expect(await authority.activationRefusal() == .neverValidated)
    }
}
