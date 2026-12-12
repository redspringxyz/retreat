// Characterization probes for the reliability review of 29c50d6.
// A passing probe reproduces the observed behavior, including known defects.
// See reliability-review.md for isolated execution and the intended fixes.
// This file is deliberately outside the product and its regression suites.

import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

struct ReviewTests {
    private func request() -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites, collectionSnapshot: [Website(domain: Domain("example.com")!)],
            duration: CommitmentDuration.hours(1)!)
    }

    struct BrokenStore: CommitmentCheckpointStore {
        struct Fault: Error {}
        func save(_ checkpoint: CommitmentCheckpoint) throws { throw Fault() }
        func load() throws -> CommitmentCheckpoint? { nil }
    }

    @Test func writeFailureAndRestart() async throws {
        let store = DurableCommitmentStore(current: BrokenStore(), lastKnownGood: BrokenStore())
        let authority = CommitmentAuthority(durableState: store)
        let status = try await authority.activate(request())
        #expect(status.isActive && status.enforcement.isHealthy)
        let restarted = CommitmentAuthority(durableState: store)
        #expect(await restarted.status().commitment == .idle)
    }

    @Test func freshPassDespiteDisabledFilter() async {
        let authority = CommitmentAuthority()
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: .now)
        await authority.recordFilterConfigurationIsEnabled(false)
        #expect(await authority.activationRefusal() == nil)
    }

    @Test func cachedArming() async {
        let authority = CommitmentAuthority()
        let config = RecordingFilterConfiguration(
            inspected: .init(extensionIsApproved: true, filterConfigurationIsEnabled: false))
        let arm = FilterArmingCoordinator(
            authority: authority, configuration: config,
            directives: InMemoryEnforcementDirectiveStore())
        await arm.setUserInterfaceIsRunning(true)
        await arm.reapplyArming()
        #expect(config.calls == [.armed])
        #expect(await arm.armingState == .armed)
        let reported = await authority.status()
        #expect(!reported.readiness.filterConfigurationIsEnabled)
    }

    @Test func sleepBeforeFirstTick() async throws {
        let monotonic = FakeMonotonicTimeSource()
        let wall = TestWallClock(.now)
        let authority = CommitmentAuthority(clock: wall.reader)
        let clock = CommitmentClock(
            authority: authority, monotonicTimeSource: monotonic, wallClock: wall.reader)
        await clock.tick()
        _ = try await authority.activate(request())
        wall.advance(by: 7200)
        monotonic.advance(by: 7200)
        await clock.tick()
        guard case .active(let status) = await authority.status().commitment else {
            Issue.record("The Commitment was no longer active after sleep.")
            return
        }
        #expect(status.remainingDuration == 3600)
    }

    @Test func watcherBeforeDirectoryExists() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FileEnforcementDirectiveStore(directory: dir)
        let watcher = EnforcementDirectiveWatcher(store: store) { _ in }
        watcher.start()
        defer {
            watcher.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        try store.publish(
            EnforcementDirective(scope: Scope(domains: [Domain("example.com")!]), publishedAt: .now)
        )
        try await Task.sleep(for: .milliseconds(300))
        #expect(watcher.adoptedDirective == nil)
        watcher.deliverCurrent()
        #expect(watcher.adoptedDirective != nil)
    }

    @Test func failedProbeWithWorkingControlPasses() {
        #expect(
            EnforcementValidator.verdict(probed: .connectionFailed, control: .answered) == .passed)
    }

    @Test func restoreWithoutVerification() async throws {
        let storage = DurableCommitmentStore.inMemory()
        _ = try await CommitmentAuthority(durableState: storage).activate(request())
        let authority = CommitmentAuthority(durableState: storage)
        let health = EnforcementHealthCoordinator(authority: authority)
        await health.restoreEnforcement()
        let status = await authority.status()
        #expect(status.isActive && status.enforcement.isHealthy)
        #expect(status.readiness.validation == nil)
        #expect(!status.readiness.filterConfigurationIsEnabled)
    }
}

extension ReviewTests {

    @Test func readinessChangesAreInvisibleToSubscribers() async {
        let authority = CommitmentAuthority()
        let seen = StatusLog()
        _ = await authority.addStatusObserver { seen.append($0) }
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.failed(.networkUnavailable), at: .now)
        await authority.recordValidation(.passed, at: .now)
        #expect(seen.statuses.isEmpty)
        let status = await authority.status()
        #expect(status.readiness.validation == .passed)
    }

    @Test func lostLatestStrengthening() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DurableCommitmentStore.file(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let authority = CommitmentAuthority(durableState: store)
        _ = try await authority.activate(request())
        let status = try await authority.strengthen(.websites([Domain("example.org")!]))
        try Data("broken".utf8).write(to: FileCommitmentCheckpointStore(directory: dir).url)
        let restored = CommitmentAuthority(durableState: store)
        guard case .active(let after) = await restored.status().commitment,
            case .active(let before) = status.commitment
        else {
            Issue.record("unexpected state")
            return
        }
        #expect(before.scopeGeneration == 2)
        #expect(after.scopeGeneration == 1)
        #expect(after.scope.isStrictSubset(of: before.scope))
    }

    @Test func scopeCanBlockTheControl() {
        let now = Date()
        let probe = ValidationProbe(domain: ValidationDomains.blocktest.probed, lentAt: now)
        let classifier = FlowClassifier(
            directive: EnforcementDirective(
                scope: Scope(domains: [Domain("retreat.computer")!]), validation: probe,
                publishedAt: now))
        let control = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: ValidationDomains.blocktest.control.name), now: now)
        #expect(control.disposition == .drop)
        #expect(
            EnforcementValidator.verdict(probed: .connectionFailed, control: .connectionFailed)
                == .failed(.networkUnavailable))
    }
}

extension ReviewTests {
    actor GateConnector: DiagnosticConnecting {
        let directives: InMemoryEnforcementDirectiveStore
        var suspended: [CheckedContinuation<Void, Never>] = []
        init(_ directives: InMemoryEnforcementDirectiveStore) { self.directives = directives }

        func connect(to domain: Domain, timeout: TimeInterval) async -> DiagnosticConnectionOutcome
        {
            if domain == ValidationDomains.blocktest.control { return .answered }
            await withCheckedContinuation { suspended.append($0) }
            return (try? directives.load())?.validation == nil ? .answered : .connectionFailed
        }

        func resumeFirst() { suspended.removeFirst().resume() }
    }

    @Test func overlappingValidation() async throws {
        let storage = InMemoryEnforcementDirectiveStore()
        let authority = CommitmentAuthority()
        let arm = FilterArmingCoordinator(
            authority: authority, configuration: RecordingFilterConfiguration(), directives: storage
        )
        await arm.setUserInterfaceIsRunning(true)
        let connector = GateConnector(storage)
        let validator = EnforcementValidator(lender: arm, path: arm, connector: connector)
        let first = Task { await validator.validate() }
        await waitUntil { await connector.suspended.count == 1 }
        try #require(await connector.suspended.count == 1)
        let second = Task { await validator.validate() }
        await waitUntil { await connector.suspended.count == 2 }
        guard await connector.suspended.count == 2 else {
            await connector.resumeFirst()
            return
        }
        await connector.resumeFirst()
        #expect(await first.value == .passed)
        let after = try storage.load()
        #expect(after?.validation == nil)
        await connector.resumeFirst()
        #expect(await second.value == .failed(.connectionNotDropped))
    }
}
