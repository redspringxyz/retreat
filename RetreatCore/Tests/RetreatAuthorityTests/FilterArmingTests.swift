import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// Records what the daemon asked the filter configuration to do, and can be
/// told to fail.
final class RecordingFilterConfiguration: FilterConfiguring, @unchecked Sendable {
    struct Refusal: Error {}

    private let lock = NSLock()
    private var storage: [FilterArmingState] = []
    private var failuresRemaining = 0
    private var enabled = false

    /// What ``inspect()`` reports, or `nil` to report whatever `apply` was last
    /// asked for — the ordinary case, where the system does what it was told.
    var inspected: FilterPathReadiness?

    /// Makes ``inspect()`` throw, the way `NEFilterManager` does when the
    /// configuration cannot be read at all.
    var inspectionRefuses: Bool

    init(
        failingFirst failures: Int = 0,
        inspected: FilterPathReadiness? = nil,
        inspectionRefuses: Bool = false
    ) {
        self.failuresRemaining = failures
        self.inspected = inspected
        self.inspectionRefuses = inspectionRefuses
    }

    var calls: [FilterArmingState] { lock.withLock { storage } }

    func apply(_ state: FilterArmingState) async throws {
        try lock.withLock {
            storage.append(state)
            if failuresRemaining > 0 {
                failuresRemaining -= 1
                throw Refusal()
            }
            enabled = state == .armed
        }
    }

    func inspect() async throws -> FilterPathReadiness {
        if inspectionRefuses { throw Refusal() }
        if let inspected { return inspected }
        return lock.withLock {
            FilterPathReadiness(
                extensionIsApproved: true,
                filterConfigurationIsEnabled: enabled
            )
        }
    }
}

/// A directive channel that cannot be written to — a full or unwritable
/// `/Library/Application Support/Retreat`.
struct UnwritableEnforcementDirectiveStore: EnforcementDirectivePublishing {
    struct Refusal: Error {}

    func publish(_ directive: EnforcementDirective) throws {
        throw Refusal()
    }
}

@Suite("Arming the filter (ADR 0014, stories 53–55)")
struct FilterArmingPolicyTests {
    @Test("Nothing running and nothing active means disarmed (story 54)")
    func idleAndClosedIsDisarmed() {
        #expect(FilterArmingPolicy.state(for: .init()) == .disarmed)
    }

    @Test("An open user interface arms the filter (story 53)")
    func openUserInterfaceArms() {
        #expect(
            FilterArmingPolicy.state(for: .init(userInterfaceIsRunning: true)) == .armed)
    }

    @Test("An active Commitment arms the filter with no user interface at all (story 55)")
    func activeCommitmentArmsWithoutUI() {
        #expect(
            FilterArmingPolicy.state(
                for: .init(userInterfaceIsRunning: false, commitmentIsActive: true)) == .armed)
    }

    @Test("Quitting during a Commitment does not disarm (stories 55–56)")
    func quittingDuringACommitmentDoesNotDisarm() {
        var conditions = FilterArmingPolicy.Conditions(
            userInterfaceIsRunning: true, commitmentIsActive: true)
        #expect(FilterArmingPolicy.state(for: conditions) == .armed)
        conditions.userInterfaceIsRunning = false
        #expect(FilterArmingPolicy.state(for: conditions) == .armed)
    }
}

@Suite("The daemon drives Scope delivery and arming")
struct FilterArmingCoordinatorTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func request(duration: Double = 2, _ names: String...) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: try names.map { Website(domain: try #require(Domain($0))) },
            duration: try #require(CommitmentDuration.hours(duration))
        )
    }

    func coordinator(
        authority: CommitmentAuthority,
        configuration: RecordingFilterConfiguration,
        directives: InMemoryEnforcementDirectiveStore
    ) -> FilterArmingCoordinator {
        FilterArmingCoordinator(
            authority: authority,
            configuration: configuration,
            directives: directives,
            clock: { self.activation }
        )
    }

    @Test("An idle daemon publishes an idle directive and leaves the filter disarmed")
    func idleDaemonDisarms() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority, configuration: configuration, directives: directives)

        await coordinator.start()

        #expect(directives.publishedDirectives.map(\.generation) == [0])
        #expect(configuration.calls.isEmpty)
        #expect(await coordinator.armingState == .disarmed)
    }

    @Test("Activating publishes the Scope and arms the filter")
    func activationPublishesAndArms() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority, configuration: configuration, directives: directives)
        await coordinator.start()

        _ = try await authority.activateForTesting(try request("reddit.com", "youtube.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }

        let published = try #require(try directives.load())
        #expect(published.generation == 1)
        #expect(published.scope?.domains.count == 2)
        #expect(published.isEnforcing(at: published.publishedAt))

        await waitUntil { await coordinator.armingState == .armed }
        #expect(configuration.calls == [.armed])
    }

    @Test("The durable activation remains unverified until publication and a check")
    func activationIsUnverifiedWhilePublishing() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: directives
        )
        await coordinator.start()

        let status = try await authority.activateForTesting(try request("reddit.com"))

        #expect(status.enforcement == .degraded(.pathUnverified))
        await waitUntil { (try? directives.load())?.generation == 1 }
        let published = try #require(try directives.load())
        #expect(published.isEnforcing(at: published.publishedAt))
        #expect(status.isActive)
    }

    @Test("Strengthening publishes the new generation")
    func strengtheningPublishesTheNewGeneration() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: directives
        )
        await coordinator.start()

        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }
        _ = try await authority.strengthen(
            .selection(
                .allWebsites,
                collectionSnapshot: [
                    Website(domain: try #require(Domain("reddit.com"))),
                    Website(domain: try #require(Domain("youtube.com"))),
                ]
            )
        )

        await waitUntil { (try? directives.load())?.generation == 2 }
        #expect(directives.publishedDirectives.map(\.generation) == [0, 1, 2])
        #expect(try directives.load()?.scope?.domains.count == 2)
    }

    /// A directive rewritten on every status change would churn the file once a
    /// minute for the life of a Commitment — and, worse, a health verdict that
    /// rewrote the directive could fail, producing another health verdict.
    @Test("A status change that leaves the Scope alone does not rewrite the directive")
    func statusChangesThatDoNotChangeTheScopeAreNotRepublished() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: directives
        )
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }

        _ = await authority.status()
        _ = await authority.recordEnforcementHealth(.degraded(.pathUnverified))
        _ = await authority.recordEnforcementHealth(.healthy)
        _ = await authority.reprojectEndTime()

        #expect(directives.publishedDirectives.map(\.generation) == [0, 1])
    }

    @Test("Expiry publishes an idle directive and disarms")
    func expiryDisarms() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: authority, configuration: configuration, directives: directives)
        await coordinator.start()

        _ = try await authority.activateForTesting(try request(duration: 1, "reddit.com"))
        await waitUntil { await coordinator.armingState == .armed }

        _ = await authority.consumeRunningTime(3600)

        await waitUntil { await coordinator.armingState == .disarmed }
        #expect(try directives.load().map { $0.isEnforcing(at: $0.publishedAt) } == false)
        #expect(configuration.calls == [.armed, .disarmed])
    }

    @Test("An open user interface arms an idle daemon, and quitting disarms it")
    func userInterfacePresenceArmsAndDisarms() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()

        await coordinator.setUserInterfaceIsRunning(true)
        #expect(await coordinator.armingState == .armed)

        await coordinator.setUserInterfaceIsRunning(false)
        #expect(await coordinator.armingState == .disarmed)
        #expect(configuration.calls == [.armed, .disarmed])
    }

    @Test("Quitting the user interface during a Commitment keeps the filter armed")
    func quittingDuringACommitmentKeepsTheFilterArmed() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()
        await coordinator.setUserInterfaceIsRunning(true)

        _ = try await authority.activateForTesting(try request("reddit.com"))
        await coordinator.setUserInterfaceIsRunning(false)

        #expect(await coordinator.armingState == .armed)
        #expect(configuration.calls == [.armed])
    }

    /// The onboarding hand-off's shape: the user interface announced itself
    /// while the system extension was still unapproved, so the arming save
    /// threw — and nothing about the arming *conditions* changes when the
    /// approval later lands. `reapplyArming()` is the nudge the app sends at
    /// that moment (`DaemonOperation.armFilterConfiguration`), so the first
    /// successful save — and macOS's consent alert with it — happens under
    /// step 2's checklist rather than inside the enforcement test.
    @Test("Re-applying arming retries a save that failed against an unapproved extension")
    func reapplyingRetriesAFailedArm() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        // The disarmed no-op start, then the failed arm at announcement.
        let configuration = RecordingFilterConfiguration(failingFirst: 1)
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()
        await coordinator.setUserInterfaceIsRunning(true)
        #expect(await coordinator.armingState == nil)

        await coordinator.reapplyArming()

        #expect(await coordinator.armingState == .armed)
        #expect(configuration.calls == [.armed, .armed])
    }

    /// The same nudge against a filter that is already where the policy wants
    /// it changes nothing — asking twice is not two saves.
    @Test("Re-applying arming is a no-op when the applied state already matches")
    func reapplyingAnUnchangedStateAsksNothing() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()
        await coordinator.setUserInterfaceIsRunning(true)
        #expect(configuration.calls == [.armed])

        await coordinator.reapplyArming()

        #expect(configuration.calls == [.armed])
    }

    @Test("A daemon that restarts mid-Commitment publishes the live Scope, not an idle one")
    func restartRepublishesTheLiveScope() async throws {
        let checkpoints = DurableCommitmentStore.inMemory()
        let first = CommitmentAuthority(
            durableState: checkpoints, clock: { self.activation })
        _ = try await first.activateForTesting(try request("reddit.com"))

        let restarted = CommitmentAuthority(
            durableState: checkpoints, clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(
            authority: restarted, configuration: configuration, directives: directives)

        await coordinator.start()

        #expect(try directives.load().map { $0.isEnforcing(at: $0.publishedAt) } == true)
        #expect(await coordinator.armingState == .armed)
        #expect(configuration.calls == [.armed])
    }

    /// A Scope that could not be delivered must not look delivered. What that
    /// *means* for enforcement health — Degraded, refusing activation — is
    /// ticket 0006's; this ticket only refuses to hide it.
    @Test("A directive that could not be written is reported, not swallowed")
    func unwritableDirectiveIsReported() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let coordinator = FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: UnwritableEnforcementDirectiveStore(),
            clock: { self.activation }
        )

        await coordinator.start()
        #expect(await coordinator.hasUnpublishedDirective)

        // And the failure does not stop the Commitment from being recorded:
        // refusing the request would be the one outcome that weakens it.
        let status = try await authority.activateForTesting(try request("reddit.com"))
        #expect(status.isActive)
        await waitUntil { await coordinator.hasUnpublishedDirective }
    }

    /// Issue #88, and the half of it no rebuild can fix.
    ///
    /// The daemon used to report the arming half of readiness from `desired ==
    /// .armed` — the state it had just asked for, filed as though it were the
    /// state of the Mac. On 2026-07-26 that read `true` while
    /// `nesessionmanager` was refusing the filter session for want of a
    /// resolvable provider: `NEFilterManager.saveToPreferences()` had returned
    /// without an error, because the session starts after it returns.
    ///
    /// What replaces it cannot be a stronger signal — macOS exposes none — but
    /// it can at least be *the system's answer rather than the daemon's*. The
    /// value is read back through `inspect()`, so a configuration that did not
    /// end up enabled is not reported as though it had.
    @Test("What the daemon asked for is not what it reports; the system's answer is")
    func armingReportsTheSystemsAnswerRatherThanTheIntention() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        // The apply succeeds, and the system still holds a configuration that
        // is not enabled.
        let configuration = RecordingFilterConfiguration(
            inspected: FilterPathReadiness(
                extensionIsApproved: true, filterConfigurationIsEnabled: false)
        )
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()

        await coordinator.setUserInterfaceIsRunning(true)

        #expect(await coordinator.armingState == .disarmed)
        await coordinator.reapplyArming()
        #expect(configuration.calls == [.armed, .armed])
        #expect(await coordinator.armingState == .disarmed)
        // What it reports to everyone else is what macOS holds.
        #expect(await !authority.status().readiness.filterConfigurationIsEnabled)
    }

    /// The ordinary case, so the test above cannot pass by reporting `false`
    /// unconditionally.
    @Test("A configuration the system does hold as enabled is reported as enabled")
    func armingReportsEnabledWhenTheSystemAgrees() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()
        #expect(await !authority.status().readiness.filterConfigurationIsEnabled)

        await coordinator.setUserInterfaceIsRunning(true)

        #expect(await authority.status().readiness.filterConfigurationIsEnabled)
    }

    /// A configuration that cannot be read is not evidence of anything, and the
    /// conservative direction costs at most a refused Commitment (ui-spec §2).
    @Test("An inspection that fails after a successful apply reports not enabled")
    func anUnreadableConfigurationIsNotReportedAsEnabled() async {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration(inspectionRefuses: true)
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )
        await coordinator.start()

        await coordinator.setUserInterfaceIsRunning(true)

        #expect(configuration.calls.isEmpty)
        #expect(await !authority.status().readiness.filterConfigurationIsEnabled)
    }

    @Test("A configuration that refuses to arm is retried on the next change")
    func failedArmingIsRetried() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration(failingFirst: 1)
        let coordinator = coordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore()
        )

        await coordinator.start()
        await coordinator.setUserInterfaceIsRunning(true)
        #expect(await coordinator.armingState == nil)

        await coordinator.reapplyArming()
        #expect(await coordinator.armingState == .armed)
        #expect(configuration.calls == [.armed, .armed])
    }
}

extension FilterArmingCoordinatorTests {
    actor Preferences: FilterConfiguring {
        private nonisolated let channel = AsyncStream.makeStream(of: Void.self)
        private var approved = false
        private var enabled = false
        private(set) var calls = 0

        nonisolated func changes() -> AsyncStream<Void> { channel.stream }

        func inspect() -> FilterPathReadiness {
            FilterPathReadiness(
                extensionIsApproved: approved, filterConfigurationIsEnabled: enabled)
        }

        func apply(_ state: FilterArmingState) throws {
            calls += 1
            guard approved else { throw FilterConfigurationError.permissionDenied }
            enabled = state == .armed
            channel.continuation.yield()
        }

        func approve() { approved = true }
        func revoke() {
            enabled = false
            channel.continuation.yield()
        }
    }

    @Test("Fresh consent waits for an explicit request and revocation invalidates a pass")
    func consentRecovery() async {
        let authority = CommitmentAuthority()
        let configuration = Preferences()
        let coordinator = FilterArmingCoordinator(
            authority: authority, configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore())
        await coordinator.start()
        await coordinator.setUserInterfaceIsRunning(true)
        #expect(await configuration.calls == 0)
        await coordinator.reapplyArming()
        #expect(await configuration.calls == 1)
        #expect(await authority.status().readiness.configurationFailure == .permissionDenied)
        await configuration.approve()
        _ = await coordinator.beginValidation()
        await coordinator.endValidation()
        #expect(await configuration.calls == 1)
        await coordinator.reapplyArming()
        #expect(await coordinator.armingState == .armed)
        await authority.recordValidation(.passed, at: .now)
        await configuration.revoke()
        await waitUntil { !(await authority.status().readiness.filterConfigurationIsEnabled) }
        #expect(await authority.status().readiness.validation == nil)
        #expect(await authority.status().readiness.configurationFailure == .disabled)
        #expect(await configuration.calls == 2)
        await coordinator.reapplyArming()
        #expect(await coordinator.armingState == .armed)
        #expect(await authority.activationRefusal() == .neverValidated)
        await coordinator.stop()
    }

    @Test("Publication revisions span probe removal, restart, expiry and new Commitments")
    func revisionSequence() async throws {
        let authority = CommitmentAuthority()
        let store = InMemoryEnforcementDirectiveStore()
        let first = FilterArmingCoordinator(
            authority: authority, configuration: RecordingFilterConfiguration(), directives: store)
        await first.start()
        _ = try await authority.activateForTesting(try request("example.com"))
        await waitUntil { (try? store.load())?.scope != nil }
        let active = try #require(try store.load()?.publication)
        #expect(active.commitmentID != nil)
        #expect(active.expiryContinuousSeconds != nil)
        _ = await first.lendValidationProbe(
            .init(domain: ValidationDomains.blocktest.probed, lentAt: .now))
        await first.withdrawValidationProbe()
        await first.stop()

        let second = FilterArmingCoordinator(
            authority: authority, configuration: RecordingFilterConfiguration(), directives: store)
        await second.start()
        _ = await authority.consumeRunningTime(7200)
        await waitUntil { (try? store.load())?.scope == nil }
        _ = try await authority.activateForTesting(try request("example.com"))
        await waitUntil { (try? store.load())?.scope != nil }
        #expect(try store.load()?.publication?.commitmentID != active.commitmentID)
        let revisions = store.publishedDirectives.compactMap { $0.publication?.revision }
        #expect(revisions.count == 7)
        #expect(zip(revisions, revisions.dropFirst()).allSatisfy { $0 < $1 })
        await second.stop()
    }
}
