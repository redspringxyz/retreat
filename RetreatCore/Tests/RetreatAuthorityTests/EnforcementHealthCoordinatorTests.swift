import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// A stand-in for ticket 0007's probe: it answers from a script and records
/// what it was asked about, so a test can prove that the status only moved
/// *after* a verification actually ran.
final class ScriptedEnforcementVerifier: EnforcementVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [EnforcementVerification]
    private var fallback: EnforcementVerification
    private var asked: [Scope?] = []

    init(
        answers: [EnforcementVerification] = [],
        thereafter fallback: EnforcementVerification = .unverified(.pathUnverified)
    ) {
        self.answers = answers
        self.fallback = fallback
    }

    var verificationCount: Int { lock.withLock { asked.count } }
    var scopesVerified: [Scope?] { lock.withLock { asked } }

    func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification {
        lock.withLock {
            asked.append(scope)
            return answers.isEmpty ? fallback : answers.removeFirst()
        }
    }
}

/// Every health-boundary crossing the coordinator announced — the exact input
/// ticket 0011 turns into notifications.
final class HealthEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [EnforcementHealthEvent] = []

    var events: [EnforcementHealthEvent] { lock.withLock { recorded } }

    var degradedTransitions: Int {
        events.filter { if case .enteredDegraded = $0 { return true } else { return false } }.count
    }

    func append(_ event: EnforcementHealthEvent) {
        lock.withLock { recorded.append(event) }
    }
}

/// A path source the test drives by hand.
final class ManualNetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<NetworkPathSnapshot>.Continuation?

    func pathUpdates() -> AsyncStream<NetworkPathSnapshot> {
        AsyncStream { continuation in
            lock.withLock { self.continuation = continuation }
        }
    }

    func send(_ path: NetworkPathSnapshot) {
        lock.withLock { continuation }?.yield(path)
    }
}

/// Records what the retry loop waited for, and returns at once so a test does
/// not spend real minutes on a backoff.
///
/// After `limit` waits it parks instead, so a loop whose recovery never
/// succeeds cannot spin for the rest of the test process.
final class NapLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    private let limit: Int

    init(limit: Int = 3) {
        self.limit = limit
    }

    var delays: [TimeInterval] { lock.withLock { recorded } }

    func nap(_ seconds: TimeInterval) async throws {
        let count = lock.withLock {
            recorded.append(seconds)
            return recorded.count
        }
        if count > limit { try await Task.sleep(for: .seconds(60)) }
        await Task.yield()
    }
}

/// Breaks enforcement from *inside* the probe, then reports that all is well —
/// the exact interleaving the coordinator's verdict epoch exists for.
final class BreakingEnforcementVerifier: EnforcementVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var target: EnforcementHealthCoordinator?
    private var hasBroken = false

    func attach(to coordinator: EnforcementHealthCoordinator) {
        lock.withLock { target = coordinator }
    }

    func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification {
        let shouldBreak = lock.withLock {
            defer { hasBroken = true }
            return !hasBroken
        }
        if shouldBreak, let target = lock.withLock({ target }) {
            await target.reportEnforcementFault(.failedOpen)
        }
        return .verified
    }
}

@Suite("Recovery, Degraded, and fail-open (ADR 0018, stories 67–73)")
struct EnforcementHealthCoordinatorTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    func request(_ names: String..., duration: Double = 4) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: try names.map { Website(domain: try domain($0)) },
            duration: try #require(CommitmentDuration.hours(duration))
        )
    }

    /// A daemon that ran a Commitment, was strengthened, and then went away —
    /// with both records mirroring the most recent acknowledged generation.
    func daemonWithHistory() async throws -> (
        DurableCommitmentStore, FaultInjectingCheckpointStore, FaultInjectingCheckpointStore
    ) {
        let current = FaultInjectingCheckpointStore()
        let lastKnownGood = FaultInjectingCheckpointStore()
        let store = DurableCommitmentStore(current: current, lastKnownGood: lastKnownGood)

        let first = CommitmentAuthority(durableState: store, clock: { self.activation })
        _ = try await first.activateForTesting(try request("reddit.com"))
        _ = try await first.strengthen(.websites([try domain("youtube.com")]))
        return (store, current, lastKnownGood)
    }

    /// A coordinator for the tests that drive recovery by hand.
    ///
    /// **The retry loop is parked.** Every test built on this one is about what
    /// a single decision does — one fault, one attempt, one path change — and a
    /// loop whose backoff has been collapsed to nothing would race that
    /// decision: consuming a scripted verification before the test asks for it,
    /// or rewriting the stated Degraded reason before the test can read it.
    /// Parking it makes the attempt the test makes the only attempt there is.
    /// The cadence itself is not lost: ``recoveryRetriesWithBackoff`` builds its
    /// coordinator directly, with a nap that returns, and is the test that owns
    /// the schedule.
    func coordinator(
        authority: CommitmentAuthority,
        verifier: ScriptedEnforcementVerifier = ScriptedEnforcementVerifier(),
        paths: ManualNetworkPathObserver = ManualNetworkPathObserver(),
        events: HealthEventLog
    ) -> EnforcementHealthCoordinator {
        EnforcementHealthCoordinator(
            authority: authority,
            verifier: verifier,
            paths: paths,
            nap: { _ in try await Task.sleep(for: .seconds(60)) },
            onHealthEvent: { events.append($0) }
        )
    }

    // MARK: - Corrupt current

    @Test("A corrupt current record enforces last-known-good, marks Degraded, and repairs")
    func corruptCurrentEnforcesLastKnownGood() async throws {
        let (store, current, _) = try await daemonWithHistory()
        current.inject(.unreadable)

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let events = HealthEventLog()
        let verifier = ScriptedEnforcementVerifier()
        let health = coordinator(authority: restarted, verifier: verifier, events: events)
        await health.restoreEnforcement()

        // Enforcement continued: the Commitment is live, on the last-known-good
        // Scope rather than on nothing (story 67).
        let status = await restarted.status()
        guard case .active(let commitment) = status.commitment else {
            Issue.record("Expected the Commitment to survive on the last-known-good copy")
            return
        }
        #expect(commitment.scope == [try domain("reddit.com"), try domain("youtube.com")])
        #expect(commitment.scopeGeneration == 2)

        // And it says so: Degraded, with the reason, and exactly one transition.
        #expect(status.enforcement == .degraded(.recoveringFromCorruption))
        #expect(commitment.health == .degraded)
        #expect(events.events == [.enteredDegraded(.recoveringFromCorruption)])

        // Repair rewrites the current record from what is in force.
        current.heal()
        #expect(await health.attemptRecovery() == false)  // repaired, not yet verified
        #expect(
            current.storedCheckpoint?.state.activeCommitment?.scope.domains
                == [try domain("reddit.com"), try domain("youtube.com")])
    }

    // MARK: - Corrupt both

    @Test("Corrupting both records fails open, Degraded, without claiming protection")
    func corruptingBothRecordsFailsOpen() async throws {
        let (store, current, lastKnownGood) = try await daemonWithHistory()
        current.inject(.unreadable)
        lastKnownGood.inject(.unreadable)

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let events = HealthEventLog()
        let health = coordinator(authority: restarted, events: events)
        await health.restoreEnforcement()

        let status = await restarted.status()
        // Nothing is enforced — Retreat would rather stop blocking than guess a
        // Scope and risk blocking everything (story 69).
        #expect(status.commitment == .idle)
        // And it does not report that as a healthy idle daemon (story 70).
        #expect(status.enforcement == .degraded(.failedOpen))
        #expect(events.events == [.enteredDegraded(.failedOpen)])
    }

    // MARK: - Returning to healthy

    @Test("A repaired record returns to healthy only when verification succeeds")
    func repairedStateWaitsForVerification() async throws {
        let (store, current, _) = try await daemonWithHistory()
        current.inject(.unreadable)

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let events = HealthEventLog()
        let verifier = ScriptedEnforcementVerifier(answers: [
            .unverified(.pathUnverified), .verified,
        ])
        let health = coordinator(authority: restarted, verifier: verifier, events: events)
        await health.restoreEnforcement()
        current.heal()

        // The record is repairable from the first attempt on, but the status
        // does not move: a readable file is not evidence that the Scope is
        // enforced (story 73).
        #expect(await health.attemptRecovery() == false)
        #expect(await restarted.status().enforcement.isHealthy == false)
        #expect(verifier.verificationCount == 1)

        #expect(await health.attemptRecovery() == true)
        #expect(await restarted.status().enforcement == .healthy)
        #expect(await restarted.status().commitment.activeHealth == .healthy)
        #expect(
            events.events == [
                .enteredDegraded(.recoveringFromCorruption), .returnedToHealthy,
            ])
    }

    @Test("Verification is asked about the Scope actually in force")
    func verificationIsAskedAboutTheLiveScope() async throws {
        let (store, current, _) = try await daemonWithHistory()
        current.inject(.unreadable)
        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let verifier = ScriptedEnforcementVerifier()
        let health = coordinator(
            authority: restarted, verifier: verifier, events: HealthEventLog())
        await health.restoreEnforcement()
        current.heal()

        _ = await health.attemptRecovery()

        #expect(
            verifier.scopesVerified.first??.domains == [
                try domain("reddit.com"), try domain("youtube.com"),
            ])
    }

    // MARK: - Exactly one transition

    @Test("Retry failures never produce a second Degraded transition (story 71)")
    func retriesDoNotRepeatTheTransition() async throws {
        let (store, current, _) = try await daemonWithHistory()
        current.inject(.unreadable)
        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let events = HealthEventLog()
        let health = coordinator(
            authority: restarted,
            verifier: ScriptedEnforcementVerifier(thereafter: .unverified(.pathUnverified)),
            events: events
        )
        await health.restoreEnforcement()
        current.heal()

        for _ in 0..<20 {
            #expect(await health.attemptRecovery() == false)
        }

        #expect(events.degradedTransitions == 1)
    }

    @Test("A fault reported while already Degraded announces nothing")
    func faultsWhileDegradedAreSilent() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let events = HealthEventLog()
        let health = coordinator(authority: authority, events: events)
        await health.restoreEnforcement()

        await health.reportEnforcementFault(.failedOpen)
        await health.reportEnforcementFault(.recoveringFromCorruption)
        await health.reportEnforcementFault(.failedOpen)

        #expect(events.degradedTransitions == 1)
        // The stated reason still follows the latest cause, so the status stays
        // true even though the notification is not repeated.
        #expect(await health.health == .degraded(.failedOpen))
    }

    @Test("A second crossing, after a genuine recovery, announces again")
    func aSecondCrossingAnnouncesAgain() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let events = HealthEventLog()
        let health = coordinator(
            authority: authority,
            verifier: ScriptedEnforcementVerifier(answers: [.verified]),
            events: events
        )
        await health.restoreEnforcement()

        await health.reportEnforcementFault(.failedOpen)
        #expect(await health.attemptRecovery() == true)
        await health.reportEnforcementFault(.pathUnverified)

        #expect(
            events.events == [
                .enteredDegraded(.failedOpen), .returnedToHealthy,
                .enteredDegraded(.pathUnverified),
            ])
    }

    // MARK: - Retrying to the End Time

    @Test("Recovery keeps retrying on the backoff schedule until it succeeds (story 72)")
    func recoveryRetriesWithBackoff() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let naps = NapLog()
        let events = HealthEventLog()
        let health = EnforcementHealthCoordinator(
            authority: authority,
            verifier: ScriptedEnforcementVerifier(
                answers: [.unverified(.pathUnverified), .unverified(.pathUnverified), .verified]),
            paths: ManualNetworkPathObserver(),
            nap: { try await naps.nap($0) },
            onHealthEvent: { events.append($0) }
        )
        await health.restoreEnforcement()

        await health.reportEnforcementFault(.pathUnverified)

        await waitUntil { await health.health.isHealthy }
        #expect(naps.delays == [5, 10, 20])
        #expect(events.degradedTransitions == 1)
    }

    // MARK: - Path revalidation

    @Test("A material path change revalidates and enters Degraded when it fails (story 76)")
    func failedRevalidationDegrades() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let events = HealthEventLog()
        let verifier = ScriptedEnforcementVerifier(answers: [.unverified(.pathUnverified)])
        let health = coordinator(authority: authority, verifier: verifier, events: events)
        await health.restoreEnforcement()

        await health.observe(
            NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        await health.observe(
            NetworkPathSnapshot(isSatisfied: true, usesVPN: true, interfaces: ["en0", "utun4"]))

        #expect(verifier.verificationCount == 1)
        #expect(await authority.status().enforcement == .degraded(.pathUnverified))
        #expect(events.events == [.enteredDegraded(.pathUnverified)])
    }

    /// "No proactive VPN warnings while verification passes" (ui-spec §11): a
    /// VPN that Retreat can still enforce through is a non-event.
    @Test("A path change that revalidates cleanly tells nobody anything (story 77)")
    func successfulRevalidationIsSilent() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let events = HealthEventLog()
        let verifier = ScriptedEnforcementVerifier(answers: [.verified])
        let health = coordinator(authority: authority, verifier: verifier, events: events)
        await health.restoreEnforcement()

        await health.observe(
            NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        await health.observe(
            NetworkPathSnapshot(isSatisfied: true, usesVPN: true, interfaces: ["en0", "utun4"]))

        #expect(verifier.verificationCount == 1)
        #expect(await authority.status().enforcement == .healthy)
        #expect(events.events.isEmpty)
    }

    @Test("An immaterial path repeat does not probe the network")
    func immaterialPathChangeDoesNotProbe() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let verifier = ScriptedEnforcementVerifier(answers: [.verified])
        let health = coordinator(
            authority: authority, verifier: verifier, events: HealthEventLog())
        await health.restoreEnforcement()

        let path = NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"])
        for _ in 0..<5 { await health.observe(path) }

        #expect(verifier.verificationCount == 0)
    }

    @Test("Path changes with no Commitment running are not probed")
    func idlePathChangesAreNotProbed() async {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let verifier = ScriptedEnforcementVerifier(answers: [.verified])
        let health = coordinator(
            authority: authority, verifier: verifier, events: HealthEventLog())
        await health.restoreEnforcement()

        await health.observe(
            NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        await health.observe(
            NetworkPathSnapshot(isSatisfied: false, usesVPN: false, interfaces: []))

        #expect(verifier.verificationCount == 0)
    }

    @Test("Path updates from the observer reach revalidation")
    func observedPathsAreDelivered() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let paths = ManualNetworkPathObserver()
        let health = EnforcementHealthCoordinator(
            authority: authority,
            verifier: ScriptedEnforcementVerifier(answers: [.unverified(.pathUnverified)]),
            paths: paths,
            nap: { _ in try await Task.sleep(for: .seconds(60)) },
            onHealthEvent: { _ in }
        )
        await health.restoreEnforcement()
        await health.start()

        paths.send(NetworkPathSnapshot(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        paths.send(NetworkPathSnapshot(isSatisfied: true, usesVPN: true, interfaces: ["utun4"]))

        await waitUntil { await health.health == .degraded(.pathUnverified) }
        await health.stop()
    }

    // MARK: - Restart ordering

    /// The acceptance criterion, as an ordering property: at every instant
    /// between the daemon opening its record and putting the Scope back in
    /// force, the status it would answer with is not healthy.
    @Test("A restart never reports healthy before enforcement is restored")
    func restartRestoresEnforcementBeforeClaimingHealth() async throws {
        let store = DurableCommitmentStore.inMemory()
        let first = CommitmentAuthority(durableState: store, clock: { self.activation })
        _ = try await first.activateForTesting(try request("reddit.com"))

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })

        // The Commitment is back, and the daemon is *not* claiming to enforce
        // it yet: nothing has been handed to the provider.
        #expect(await restarted.status().isActive)
        #expect(await restarted.status().enforcement.isHealthy == false)

        let directives = InMemoryEnforcementDirectiveStore()
        let filter = FilterArmingCoordinator(
            authority: restarted,
            configuration: RecordingFilterConfiguration(),
            directives: directives,
            clock: { self.activation }
        )
        await filter.publishCurrentScope()

        // Only now, with the Scope in front of the provider, may it say healthy.
        let health = coordinator(authority: restarted, events: HealthEventLog())
        await health.restoreEnforcement()

        #expect(try directives.load().map { $0.isEnforcing(at: $0.publishedAt) } == true)
        #expect(await restarted.status().enforcement == .degraded(.pathUnverified))
        #expect(await restarted.status().readiness.validation == nil)
    }

    @Test("A clean restart notifies nobody — a restart is not a failure")
    func cleanRestartIsSilent() async throws {
        let store = DurableCommitmentStore.inMemory()
        let first = CommitmentAuthority(durableState: store, clock: { self.activation })
        _ = try await first.activateForTesting(try request("reddit.com"))

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let events = HealthEventLog()
        let health = coordinator(authority: restarted, events: events)
        await health.restoreEnforcement()

        #expect(events.events.isEmpty)
        #expect(await health.health == .degraded(.pathUnverified))
    }

    // MARK: - Faults from the enforcement path

    @Test("A Scope that could not be delivered degrades rather than looking delivered")
    func undeliverableScopeDegrades() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let events = HealthEventLog()
        let health = coordinator(authority: authority, events: events)
        await health.restoreEnforcement()

        let filter = FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: UnwritableEnforcementDirectiveStore(),
            clock: { self.activation },
            faults: health
        )
        await filter.publishCurrentScope()

        #expect(await filter.hasUnpublishedDirective)
        #expect(await authority.status().enforcement == .degraded(.recoveringFromCorruption))
        #expect(events.degradedTransitions == 1)
    }

    @Test("A filter that will not arm is reported as failing open")
    func unarmableFilterFailsOpen() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let events = HealthEventLog()
        let health = coordinator(authority: authority, events: events)
        await health.restoreEnforcement()

        let filter = FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(failingFirst: 1),
            directives: InMemoryEnforcementDirectiveStore(),
            clock: { self.activation },
            faults: health
        )
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await filter.publishCurrentScope()
        await filter.setUserInterfaceIsRunning(true)

        #expect(await authority.status().enforcement == .degraded(.failedOpen))
        #expect(events.degradedTransitions == 1)
    }

    // MARK: - Recovering from fail-open

    /// Story 68: recovery has to *attempt to recover valid active Scope state*.
    /// Writing the idle state Retreat failed open into would overwrite the very
    /// records recovery is supposed to be reading, turning a transient double
    /// read failure into a permanent loss of the Commitment.
    @Test("Recovery after failing open re-reads the records rather than overwriting them")
    func failOpenRecoveryRereadsRatherThanOverwrites() async throws {
        let (store, current, lastKnownGood) = try await daemonWithHistory()
        current.inject(.unreadable)
        lastKnownGood.inject(.unreadable)

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let health = coordinator(
            authority: restarted,
            verifier: ScriptedEnforcementVerifier(answers: [.verified]),
            events: HealthEventLog()
        )
        await health.restoreEnforcement()
        #expect(await restarted.status().commitment == .idle)

        // The volume comes back.
        current.heal()
        lastKnownGood.heal()
        #expect(await health.attemptRecovery() == true)

        // The Commitment is back — with the current record's generation, not an
        // idle record written over the top of it.
        guard case .active(let commitment) = await restarted.status().commitment else {
            Issue.record("Expected the Commitment to be recovered once the records were readable")
            return
        }
        #expect(commitment.scopeGeneration == 2)
        #expect(commitment.scope == [try domain("reddit.com"), try domain("youtube.com")])
        #expect(await restarted.status().enforcement == .healthy)
    }

    @Test("A Commitment recovered after failing open is announced, so its Scope is republished")
    func recoveredCommitmentIsAnnounced() async throws {
        let (store, current, lastKnownGood) = try await daemonWithHistory()
        current.inject(.unreadable)
        lastKnownGood.inject(.unreadable)

        let restarted = CommitmentAuthority(durableState: store, clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let filter = FilterArmingCoordinator(
            authority: restarted,
            configuration: RecordingFilterConfiguration(),
            directives: directives,
            clock: { self.activation }
        )
        await filter.publishCurrentScope()
        #expect(try directives.load().map { $0.isEnforcing(at: $0.publishedAt) } == false)

        let health = coordinator(authority: restarted, events: HealthEventLog())
        await health.restoreEnforcement()
        current.heal()
        lastKnownGood.heal()
        _ = await health.attemptRecovery()

        await waitUntil { (try? directives.load())?.generation == 2 }
        #expect(try directives.load().map { $0.isEnforcing(at: $0.publishedAt) } == true)
        #expect(try directives.load()?.generation == 2)
    }

    // MARK: - Durable writes

    /// A Commitment whose state has stopped being written down is one a restart
    /// would lose. ADR 0018 forbids reporting that as healthy.
    @Test("A durable write that fails during a Commitment enters Degraded")
    func failedDurableWriteDegrades() async throws {
        let current = FaultInjectingCheckpointStore()
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: current, lastKnownGood: FaultInjectingCheckpointStore()),
            clock: { self.activation }
        )
        let events = HealthEventLog()
        let health = coordinator(authority: authority, events: events)
        await health.restoreEnforcement()
        await authority.setFaultReporter(health)
        _ = try await authority.activateForTesting(try request("reddit.com"))
        #expect(await authority.status().enforcement == .degraded(.pathUnverified))

        current.inject(.unwritable)
        await #expect(throws: DaemonError.self) {
            try await authority.strengthen(.websites([try domain("youtube.com")]))
        }

        // The request still succeeded — refusing it would be the one outcome
        // that weakens the Commitment — and the strengthened Scope is in force.
        #expect(await authority.status().commitment.activeGeneration == 1)
        await waitUntil {
            await authority.status().enforcement == .degraded(.recoveringFromCorruption)
                && events.degradedTransitions == 1
        }
        #expect(events.degradedTransitions == 1)
    }

    /// The repair half of ADR 0018 is a *write*. A volume that will not take one
    /// leaves the state in force unwritten, and the previous record still
    /// sitting readably in the slot is not evidence to the contrary — it is the
    /// stale thing a restart would come back to. Retreat may not verify its way
    /// back to healthy over it, however well the network probes.
    @Test("A volume that will not take a write is not repaired by reading it back")
    func unwritableVolumeIsNotRepairedByAReadableStaleRecord() async throws {
        let current = FaultInjectingCheckpointStore()
        let authority = CommitmentAuthority(
            durableState: DurableCommitmentStore(
                current: current, lastKnownGood: FaultInjectingCheckpointStore()),
            clock: { self.activation }
        )
        let events = HealthEventLog()
        // A verifier that confirms the Scope is enforced — because it is. The
        // network path is fine here; the volume is what broke.
        let health = coordinator(
            authority: authority,
            verifier: ScriptedEnforcementVerifier(thereafter: .verified),
            events: events
        )
        await health.restoreEnforcement()
        await authority.setFaultReporter(health)
        _ = try await authority.activateForTesting(try request("reddit.com"))

        current.inject(.unwritable)
        await #expect(throws: DaemonError.self) {
            try await authority.strengthen(.websites([try domain("youtube.com")]))
        }
        await waitUntil { await health.health == .degraded(.recoveringFromCorruption) }

        // The record in the slot still reads back perfectly — and it is the
        // generation *before* the strengthening, so nothing has been repaired.
        let stale = try #require(current.storedCheckpoint)
        #expect(stale.state.activeCommitment?.scope.generation == 1)
        #expect(await authority.repairDurableState() == false)
        #expect(await health.attemptRecovery() == false)

        #expect(await authority.status().enforcement == .degraded(.recoveringFromCorruption))
        #expect(events.events == [.enteredDegraded(.recoveringFromCorruption)])
    }

    // MARK: - Stale verdicts

    /// A probe that started before something broke describes a state Retreat
    /// has left. Letting it land would claim health on stale evidence.
    @Test("A verification that passes after a newer fault does not claim health")
    func staleVerificationDoesNotOverwriteANewerFault() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com"))
        let events = HealthEventLog()
        let verifier = BreakingEnforcementVerifier()
        // The retry loop is parked for the duration, so the only probe that
        // runs is the one this test drives.
        let health = EnforcementHealthCoordinator(
            authority: authority,
            verifier: verifier,
            paths: ManualNetworkPathObserver(),
            nap: { _ in try await Task.sleep(for: .seconds(60)) },
            onHealthEvent: { events.append($0) }
        )
        verifier.attach(to: health)
        await health.restoreEnforcement()
        await health.reportEnforcementFault(.recoveringFromCorruption)

        // The probe reports success — but enforcement broke while it was out,
        // so its answer describes a Retreat that no longer exists.
        #expect(await health.attemptRecovery() == false)

        #expect(await health.health == .degraded(.failedOpen))
        #expect(await authority.status().enforcement == .degraded(.failedOpen))
        #expect(events.degradedTransitions == 1)
        #expect(events.events.contains(.returnedToHealthy) == false)
    }

    // MARK: - Degraded is never a lever

    @Test("Degraded changes nothing about the Commitment itself")
    func degradedIsNotALever() async throws {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        _ = try await authority.activateForTesting(try request("reddit.com", duration: 4))
        let before = await authority.status()

        let health = coordinator(authority: authority, events: HealthEventLog())
        await health.restoreEnforcement()
        await health.reportEnforcementFault(.failedOpen)

        let after = await authority.status()
        guard case .active(let was) = before.commitment, case .active(let now) = after.commitment
        else {
            Issue.record("Expected the Commitment to still be running")
            return
        }
        #expect(now.remainingDuration == was.remainingDuration)
        #expect(now.scope == was.scope)
        #expect(now.projectedEndTime == was.projectedEndTime)
        #expect(now.latestPermittedEndTime == was.latestPermittedEndTime)
    }
}

extension CommitmentStatus {
    /// The active Commitment's health, or `nil` when none is running.
    var activeHealth: CommitmentHealth? {
        guard case .active(let commitment) = self else { return nil }
        return commitment.health
    }

    /// The active Commitment's Scope generation, or `nil` when none is running.
    var activeGeneration: Int? {
        guard case .active(let commitment) = self else { return nil }
        return commitment.scopeGeneration
    }
}

extension EnforcementHealthCoordinatorTests {
    @Test("Reconnecting after an idle failure waits for an explicit check")
    func reconnectWhileIdle() async {
        let authority = CommitmentAuthority()
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.failed(.networkUnavailable), at: .now)
        let verifier = ScriptedEnforcementVerifier(answers: [.verified])
        let health = coordinator(authority: authority, verifier: verifier, events: HealthEventLog())
        await health.restoreEnforcement()
        await health.observe(.init(isSatisfied: false, usesVPN: false, interfaces: []))
        await health.observe(.init(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        #expect(verifier.verificationCount == 0)
        #expect(await authority.activationRefusal() == .neverValidated)
        _ = await health.validate()
        #expect(verifier.verificationCount == 1)
        await health.stop()
    }

    @Test("Changing networks while idle invalidates proof without probing or permitting activation")
    func idlePathChangeInvalidatesProof() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: activation)
        let priorEpoch = await authority.validationEpoch
        let verifier = ScriptedEnforcementVerifier(answers: [.verified])
        let events = HealthEventLog()
        let health = coordinator(authority: authority, verifier: verifier, events: events)
        await health.restoreEnforcement()
        await health.observe(.init(isSatisfied: true, usesVPN: false, interfaces: ["en0"]))
        #expect(await authority.activationRefusal() == nil)
        await health.observe(.init(isSatisfied: true, usesVPN: true, interfaces: ["en0", "utun4"]))
        #expect(await !authority.recordValidation(.passed, at: activation, ifCurrent: priorEpoch))
        let status = await authority.status()
        #expect(status.readiness.validation == nil)
        #expect(status.readiness.validatedAt == nil)
        #expect(status.readiness.filterConfigurationIsEnabled)
        #expect(status.enforcement.isHealthy)
        #expect(verifier.verificationCount == 0)
        #expect(events.events.isEmpty)
        let proposal = try request("example.com")
        await #expect(throws: DaemonError.enforcementNotValidated(.neverValidated)) {
            try await authority.activate(proposal)
        }
    }
}

extension EnforcementHealthCoordinatorTests {
    @Test("A new active publication requires its own successful challenge before recovery")
    func activePublicationCheck() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let filter = FilterArmingCoordinator(
            authority: authority, configuration: RecordingFilterConfiguration(),
            directives: directives, clock: { self.activation })
        let validator = EnforcementValidator(
            lender: filter, path: filter,
            connector: ScriptedConnector([
                ValidationDomains.blocktest.probed: .connectionRejected,
                ValidationDomains.blocktest.control: .answered,
            ]), recorder: authority, clock: { self.activation })
        let health = EnforcementHealthCoordinator(authority: authority, verifier: validator)
        await filter.setFaultReporter(health)
        await health.restoreEnforcement()
        await filter.start()
        await filter.setUserInterfaceIsRunning(true)
        #expect(await health.validate() == .passed)
        let saved = try await authority.activate(try request("example.com"))
        #expect(!saved.enforcement.isHealthy)
        await waitUntil { await authority.status().enforcement.isHealthy }
        #expect(try directives.load()?.scope?.generation == 1)
        let strengthened = try await authority.strengthen(.websites([Domain("example.org")!]))
        #expect(!strengthened.enforcement.isHealthy)
        await waitUntil { await authority.status().enforcement.isHealthy }
        #expect(try directives.load()?.scope?.generation == 2)
        #expect(try directives.load()?.validation == nil)
        #expect(directives.publishedDirectives.compactMap(\.validation).count == 3)
        await filter.stop()
        await health.stop()
    }
}
