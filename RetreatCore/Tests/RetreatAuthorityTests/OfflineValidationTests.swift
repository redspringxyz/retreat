import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// ADR 0017's offline rule, with the real validator in place of a script:
/// validation needs the network, but *loss* of the diagnostic service during an
/// active Commitment must never weaken enforcement — it may only change what
/// Retreat says about its health.
///
/// This is the property the whole design is arranged around. The validator can
/// lend an ephemeral validation probe and report a verdict; it has no way to shorten a
/// Commitment, shrink a Scope, disarm a filter, or stop publishing — none of
/// those verbs exists on anything it holds.
@Suite("Losing the diagnostic service never weakens a Commitment (ADR 0017)")
struct OfflineValidationTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain { try #require(Domain(name)) }

    func request(_ names: String...) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: try names.map { Website(domain: try domain($0)) },
            duration: try #require(CommitmentDuration.hours(4))
        )
    }

    /// A daemon composed the way `main.swift` composes it, with the network
    /// replaced by a script.
    func daemon(
        network: [Domain: DiagnosticConnectionOutcome]
    ) -> (
        CommitmentAuthority, FilterArmingCoordinator, EnforcementValidator,
        InMemoryEnforcementDirectiveStore, RecordingFilterConfiguration
    ) {
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        // Reported as approved and armed, so these tests are about the network
        // going away rather than about when the filter finishes arming — which
        // `FilterArmingCoordinatorTests` covers, and which is asynchronous
        // enough to make an offline-rule test flaky for the wrong reason.
        let configuration = RecordingFilterConfiguration(
            inspected: FilterPathReadiness(
                extensionIsApproved: true, filterConfigurationIsEnabled: true))
        let directives = InMemoryEnforcementDirectiveStore()
        let filter = FilterArmingCoordinator(
            authority: authority,
            configuration: configuration,
            directives: directives,
            clock: { self.activation }
        )
        let validator = EnforcementValidator(
            lender: filter,
            path: filter,
            connector: ScriptedConnector(network),
            recorder: authority,
            clock: { self.activation }
        )
        return (authority, filter, validator, directives, configuration)
    }

    @Test("A Commitment survives a diagnostic host that stopped answering")
    func aCommitmentSurvivesTheDiagnosticGoingAway() async throws {
        // Everything unreachable: the controlled domain, its sibling, the lot.
        let (authority, filter, validator, directives, configuration) = daemon(network: [:])
        await authority.recordValidation(.passed, at: activation)
        await filter.start()
        _ = try await authority.activateForTesting(try request("reddit.com", "youtube.com"))

        let verdict = await validator.verifyEnforcement(of: await filter.validationScope())
        #expect(verdict == .unverified(.pathUnverified))

        // The Scope is untouched and still in front of the provider.
        guard case .active(let active) = await authority.status().commitment else {
            Issue.record("Expected the Commitment to survive")
            return
        }
        #expect(active.scope == [try domain("reddit.com"), try domain("youtube.com")])
        #expect(active.remainingDuration == 4 * 3600)

        let published = try #require(try directives.load())
        #expect(published.scope?.domains == active.scope)
        #expect(published.validation == nil)
        #expect(published.isEnforcing(at: activation))

        // And the filter was never disarmed on the way through.
        #expect(!configuration.calls.dropFirst().contains(.disarmed))
    }

    @Test("The health machine degrades on the failure and keeps enforcing")
    func healthDegradesAndEnforcementContinues() async throws {
        let (authority, filter, validator, directives, _) = daemon(network: [:])
        await authority.recordValidation(.passed, at: activation)
        await filter.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))

        var machine = EnforcementHealthMachine(phase: .healthy)
        let event = machine.recordVerification(
            await validator.verifyEnforcement(of: await filter.validationScope()))

        #expect(event == .enteredDegraded(.pathUnverified))
        #expect(machine.status == .degraded(.pathUnverified))
        // Degraded is an honesty state, never an off state: the directive still
        // names the Scope (ui-spec §11).
        #expect(try directives.load()?.scope?.domains == [try domain("reddit.com")])
    }

    @Test("A network that comes back is what returns the Commitment to healthy")
    func aRecoveredNetworkReturnsToHealthy() async throws {
        let controlled = ValidationDomains.blocktest
        let (authority, filter, validator, _, _) = daemon(network: [
            controlled.probed: .connectionRejected,
            controlled.control: .answered,
        ])
        await filter.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))

        var machine = EnforcementHealthMachine(phase: .degraded(.pathUnverified))
        let event = machine.recordVerification(
            await validator.verifyEnforcement(of: await filter.validationScope()))

        #expect(event == .returnedToHealthy)
        #expect(machine.status == .healthy)
    }

    @Test("An idle Mac with a disarmed filter can still prove enforcement")
    func anIdleMacCanProveEnforcement() async throws {
        // The regression that matters most in this ticket. Only an active
        // Commitment arms the filter today (the user-interface half is ticket
        // 0014's), so a check that read the arming state *before* asking for it
        // would report `filterNotArmed` forever, the daemon would refuse every
        // activation, and no Commitment could ever be started on any Mac.
        //
        // Nothing is stubbed here: the configuration reports whatever it was
        // last told to apply, exactly as the real one reports what macOS holds.
        let authority = CommitmentAuthority(
            clock: { self.activation }, monotonicTimeSource: FakeMonotonicTimeSource())
        let configuration = RecordingFilterConfiguration()
        let filter = FilterArmingCoordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore(),
            clock: { self.activation }
        )
        let validator = EnforcementValidator(
            lender: filter,
            path: filter,
            connector: ScriptedConnector([
                ValidationDomains.blocktest.probed: .connectionRejected,
                ValidationDomains.blocktest.control: .answered,
            ]),
            recorder: authority,
            clock: { self.activation }
        )
        await filter.start()
        #expect(await filter.armingState == .disarmed)

        #expect(await validator.validate() == .passed)
        #expect(await authority.activationRefusal() != nil)

        // And the filter went back down afterwards, because nothing else asked
        // for it (story 54).
        #expect(await filter.armingState == .disarmed)
    }

    @Test("A failing check cannot start a Commitment, and cannot stop one either")
    func aFailingCheckGatesStartingOnly() async throws {
        let (authority, filter, validator, _, _) = daemon(network: [:])
        await filter.start()

        await filter.setUserInterfaceIsRunning(true)
        // Before: refused, because nothing has been proven.
        #expect(await authority.activationRefusal() == .neverValidated)

        // A run that fails records the failure and still refuses.
        _ = await validator.validate()
        #expect(await authority.activationRefusal() == .validationFailed(.networkUnavailable))

        // Once a Commitment *is* running, the same failing check leaves it
        // exactly where it was. There is no verb here that could do otherwise.
        await authority.recordValidation(.passed, at: activation)
        _ = try await authority.activateForTesting(try request("reddit.com"))
        _ = await validator.validate()

        guard case .active(let active) = await authority.status().commitment else {
            Issue.record("Expected the Commitment to survive a failing check")
            return
        }
        #expect(active.scope == [try domain("reddit.com")])
        #expect(active.remainingDuration == 4 * 3600)
    }
}
