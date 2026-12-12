import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// Lending the ephemeral validation probe through the one writer of the
/// enforcement directive.
///
/// It goes through ``FilterArmingCoordinator`` rather than around it for the
/// reason that type exists: "what is enforced" has exactly one source. A
/// validator with its own publisher would be a second writer, and the two would
/// race — with the Commitment's own Scope as the thing at stake.
@Suite("Lending the ephemeral validation probe (ticket 0007)")
struct ValidationProbeLendingTests {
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
        directives: InMemoryEnforcementDirectiveStore
    ) -> FilterArmingCoordinator {
        FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: directives,
            clock: { self.activation }
        )
    }

    func probe(_ name: String) throws -> ValidationProbe {
        ValidationProbe(domain: try #require(Domain(name)), lentAt: activation)
    }

    @Test("Lending puts the probe in front of the provider")
    func lendingPublishesTheEntry() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()

        #expect(await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer")))

        let published = try #require(try directives.load())
        #expect(published.validation?.domain.name == "old.blocktest.retreat.computer")
        #expect(published.isEnforcing(at: activation))
    }

    @Test("Withdrawing removes it, and the directive goes back to what it was")
    func withdrawingRemovesTheEntry() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }

        let before = try #require(try directives.load())
        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))
        await coordinator.withdrawValidationProbe()

        let after = try #require(try directives.load())
        #expect(after.validation == nil)
        #expect(after.scope == before.scope)
        #expect(after.generation == before.generation)
    }

    @Test("The Commitment's Scope is never touched by a lent probe")
    func theCommitmentScopeIsUntouched() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }

        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))

        // Both the published Scope and the Scope every surface renders stay
        // exactly what the user committed to (ADR 0005, ui-spec §9).
        let published = try #require(try directives.load())
        #expect(published.scope?.domains == [try #require(Domain("reddit.com"))])
        #expect(published.generation == 1)

        guard case .active(let active) = await authority.status().commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(active.scope == [try #require(Domain("reddit.com"))])
        #expect(active.scopeGeneration == 1)
    }

    @Test("Strengthening while a probe is lent keeps both")
    func strengtheningKeepsTheLentEntry() async throws {
        // The awkward interleaving: the health machine's revalidation is in
        // flight when the user adds a Website. The new Scope must reach the
        // provider — that is story 52 — and it must not erase the probe the
        // check is standing on, or the check "passes" against nothing.
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }
        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))

        _ = try await authority.strengthen(
            .websites([try #require(Domain("youtube.com"))]))

        await waitUntil { (try? directives.load())?.generation == 2 }
        let published = try #require(try directives.load())
        #expect(published.generation == 2)
        #expect(published.scope?.domains.count == 2)
        #expect(published.validation?.domain.name == "old.blocktest.retreat.computer")
    }

    @Test("Withdrawing when nothing is lent changes nothing")
    func withdrawingIsIdempotent() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        await waitUntil { (try? directives.load())?.generation == 1 }

        let published = directives.publishedDirectives.count
        await coordinator.withdrawValidationProbe()
        await coordinator.withdrawValidationProbe()

        #expect(directives.publishedDirectives.count == published)
    }

    @Test("A probe that could not be published is not reported as lent")
    func anUnpublishableEntryIsRefused() async {
        // The provider never got it, so the check must not run against it. The
        // validator turns this into `inconclusive` rather than a pass.
        let authority = CommitmentAuthority(clock: { self.activation })
        let coordinator = FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: UnwritableEnforcementDirectiveStore(),
            clock: { self.activation }
        )

        let lent = await coordinator.lendValidationProbe(
            ValidationProbe(domain: Domain("old.blocktest.retreat.computer")!, lentAt: activation)
        )
        #expect(!lent)
    }

    @Test("Lending arms the filter, so an idle Mac can prove enforcement at all")
    func lendingArmsTheFilter() async throws {
        // The ring this breaks: only an active Commitment arms the filter, a
        // Commitment needs a passing check, and a check against a disarmed
        // filter can only ever report that the filter is disarmed. ADR 0014
        // puts arming and validating in one sentence for exactly this reason.
        let authority = CommitmentAuthority(clock: { self.activation })
        let coordinator = coordinator(
            authority: authority, directives: InMemoryEnforcementDirectiveStore())
        await coordinator.start()
        #expect(await coordinator.armingState == .disarmed)

        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))

        #expect(await coordinator.armingState == .armed)
        #expect(await coordinator.filterPathReadiness().filterConfigurationIsEnabled)
    }

    @Test("Withdrawing lets the ordinary arming rule decide again")
    func withdrawingDisarmsAnIdleFilter() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let coordinator = coordinator(
            authority: authority, directives: InMemoryEnforcementDirectiveStore())
        await coordinator.start()

        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))
        await coordinator.withdrawValidationProbe()

        // Nothing else asked for the filter, so it goes back down (story 54).
        #expect(await coordinator.armingState == .disarmed)
    }

    @Test("A check during a Commitment never disarms it on the way out")
    func withdrawingKeepsACommitmentArmed() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let coordinator = coordinator(
            authority: authority, directives: InMemoryEnforcementDirectiveStore())
        await coordinator.start()
        _ = try await authority.activateForTesting(try request("reddit.com"))
        while await coordinator.armingState != .armed { await Task.yield() }

        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))
        await coordinator.withdrawValidationProbe()

        #expect(await coordinator.armingState == .armed)
    }

    @Test("Only one probe is lent at a time")
    func onlyOneProbeIsLent() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = coordinator(authority: authority, directives: directives)
        await coordinator.start()

        _ = await coordinator.lendValidationProbe(try probe("old.blocktest.retreat.computer"))
        _ = await coordinator.lendValidationProbe(try probe("deep.old.blocktest.retreat.computer"))
        let published = try #require(try directives.load())
        #expect(published.validation?.domain.name == "deep.old.blocktest.retreat.computer")

        // One withdrawal clears whatever is lent: there is no depth counter to
        // get wrong, because there is never more than one check in flight.
        await coordinator.withdrawValidationProbe()
        #expect(try directives.load()?.validation == nil)
    }
}
