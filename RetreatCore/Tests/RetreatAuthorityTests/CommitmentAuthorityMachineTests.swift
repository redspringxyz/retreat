import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// The state-machine acceptance criteria for ticket 0003, in process and with no
/// XPC: a second activation is routed into strengthening, extension past the
/// original 24-hour boundary is refused, strengthening produces a strict
/// superset, and an expired Commitment returns to idle.
@Suite("The daemon is the sole authority for Commitment state")
struct CommitmentAuthorityMachineTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - Fixtures

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    func hours(_ hours: Double) throws -> CommitmentDuration {
        try #require(CommitmentDuration.hours(hours))
    }

    func activationRequest(
        selection: CommitmentSelection = .allWebsites,
        snapshot: [Website]? = nil,
        duration: Double = 2
    ) throws -> ActivationRequest {
        ActivationRequest(
            selection: selection,
            collectionSnapshot: try snapshot ?? [
                Website(domain: try domain("reddit.com")),
                Website(domain: try domain("x.com")),
            ],
            duration: try hours(duration)
        )
    }

    func activeMachine(
        duration: Double = 2,
        request: ActivationRequest? = nil
    ) throws -> CommitmentAuthorityMachine {
        var machine = CommitmentAuthorityMachine()
        try machine.activate(
            request ?? (try activationRequest(duration: duration)),
            now: activation
        )
        return machine
    }

    func active(_ machine: CommitmentAuthorityMachine, at now: Date) throws
        -> ActiveCommitmentStatus
    {
        guard case .active(let status) = machine.status(asOf: now).commitment else {
            throw ExpectationFailure("Expected an active Commitment, got \(machine.state)")
        }
        return status
    }

    struct ExpectationFailure: Error {
        let message: String

        init(_ message: String) {
            self.message = message
        }
    }

    // MARK: - Activation

    @Test("An idle authority activates one Commitment with the resolved Scope")
    func activationResolvesScopeAndStartsTheClock() throws {
        var machine = CommitmentAuthorityMachine()
        #expect(machine.status(asOf: activation).commitment == .idle)

        let status = try machine.activate(try activationRequest(duration: 3), now: activation)

        guard case .active(let commitment) = status.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(commitment.activatedAt == activation)
        #expect(commitment.scopeGeneration == 1)
        #expect(commitment.scope == [try domain("reddit.com"), try domain("x.com")])
        #expect(commitment.remainingDuration == 3 * 3600)
        #expect(commitment.projectedEndTime.date == activation.addingTimeInterval(3 * 3600))
        #expect(commitment.latestPermittedEndTime == activation.addingTimeInterval(24 * 3600))
        #expect(commitment.health == .healthy)
    }

    @Test("Only Websites in the selected Groups enter Scope (union semantics)")
    func groupSelectionResolvesToItsUnion() throws {
        let work = Group.ID()
        let evening = Group.ID()
        let snapshot = [
            Website(domain: try domain("reddit.com"), groups: [work]),
            Website(domain: try domain("x.com"), groups: [evening]),
            Website(domain: try domain("news.ycombinator.com"), groups: [work, evening]),
            Website(domain: try domain("example.com")),
        ]
        var machine = CommitmentAuthorityMachine()
        try machine.activate(
            try activationRequest(selection: .groups(NonEmptySet(work)), snapshot: snapshot),
            now: activation
        )

        #expect(
            try active(machine, at: activation).scope == [
                try domain("reddit.com"), try domain("news.ycombinator.com"),
            ]
        )
    }

    @Test("A selection that resolves to no Websites is refused")
    func emptyScopeIsRefused() throws {
        var machine = CommitmentAuthorityMachine()
        #expect(throws: DaemonError.scopeResolvedEmpty) {
            try machine.activate(
                try activationRequest(snapshot: []),
                now: activation
            )
        }
        #expect(machine.state == .idle)
    }

    @Test("A second activation is refused and routed into strengthening (story 30)")
    func secondActivationRoutesIntoStrengthening() throws {
        var machine = try activeMachine()
        let firstScope = try active(machine, at: activation).scope

        let attempt = try activationRequest(
            snapshot: [Website(domain: try domain("youtube.com"))],
            duration: 5
        )
        let error = #expect(throws: DaemonError.self) {
            try machine.activate(attempt, now: activation.addingTimeInterval(60))
        }

        guard case .commitmentAlreadyActive(let reported) = try #require(error) else {
            Issue.record("Expected commitmentAlreadyActive, got \(String(describing: error))")
            return
        }
        // The refusal hands back the live Commitment so the app can offer to
        // strengthen it instead of starting a second one.
        #expect(error?.routesToStrengthening == true)
        #expect(reported.scope == firstScope)
        #expect(reported.activatedAt == activation)
        // The attempt changed nothing: same Scope, same generation, same duration.
        let after = try active(machine, at: activation)
        #expect(after.scope == firstScope)
        #expect(after.scopeGeneration == 1)
        #expect(after.remainingDuration == 2 * 3600)
    }

    // MARK: - Strengthening

    @Test("Adding Websites mints a strict superset generation")
    func strengtheningWithWebsitesProducesAStrictSuperset() throws {
        var machine = try activeMachine()
        let before = try active(machine, at: activation)

        try machine.strengthen(
            .websites([try domain("youtube.com")]),
            now: activation.addingTimeInterval(600)
        )

        let after = try active(machine, at: activation.addingTimeInterval(600))
        #expect(after.scopeGeneration == before.scopeGeneration + 1)
        #expect(after.scope.isStrictSuperset(of: before.scope))
        #expect(after.scope.contains(try domain("youtube.com")))
    }

    @Test("Adding Groups resolves them at the moment of strengthening (story 37)")
    func strengtheningWithGroupsResolvesNow() throws {
        var machine = try activeMachine()
        let evening = Group.ID()
        // A collection that has changed since activation: the Group gained a
        // Website, and one original Website was deleted from the collection.
        let laterSnapshot = [
            Website(domain: try domain("youtube.com"), groups: [evening]),
            Website(domain: try domain("x.com"), groups: [evening]),
        ]

        try machine.strengthen(
            .selection(.groups(NonEmptySet(evening)), collectionSnapshot: laterSnapshot),
            now: activation.addingTimeInterval(900)
        )

        let after = try active(machine, at: activation.addingTimeInterval(900))
        #expect(
            after.scope == [
                try domain("reddit.com"), try domain("x.com"), try domain("youtube.com"),
            ]
        )
        #expect(after.scopeGeneration == 2)
    }

    @Test("A collection edit cannot take a Website out of an active Scope (ADR 0005)")
    func strengtheningNeverRemovesWhatTheCollectionForgot() throws {
        var machine = try activeMachine()
        // `reddit.com` has been deleted from the app's collection since
        // activation; strengthening with the new collection must not drop it.
        let withoutReddit = [Website(domain: try domain("x.com"))]

        let laterSnapshot = withoutReddit + [Website(domain: try domain("youtube.com"))]

        try machine.strengthen(
            .selection(.allWebsites, collectionSnapshot: laterSnapshot),
            now: activation.addingTimeInterval(60)
        )

        #expect(try active(machine, at: activation).scope.contains(try domain("reddit.com")))
    }

    @Test("Strengthening that adds nothing is refused rather than minting a generation")
    func strengtheningWithNothingNewIsRefused() throws {
        var machine = try activeMachine()
        #expect(throws: DaemonError.strengtheningAddsNoWebsites) {
            try machine.strengthen(.websites([try domain("reddit.com")]), now: activation)
        }
        #expect(try active(machine, at: activation).scopeGeneration == 1)
    }

    @Test("Strengthening with no active Commitment is refused")
    func strengtheningWhileIdleIsRefused() throws {
        var machine = CommitmentAuthorityMachine()
        #expect(throws: DaemonError.noActiveCommitment) {
            try machine.strengthen(.websites([try domain("reddit.com")]), now: activation)
        }
    }

    @Test("Strengthening works while Degraded — Degraded is never a lever")
    func degradedCommitmentsCanStillBeStrengthened() throws {
        var machine = try activeMachine()
        machine.recordEnforcementHealth(.degraded(.recoveringFromCorruption), now: activation)

        try machine.strengthen(.websites([try domain("youtube.com")]), now: activation)

        let after = try active(machine, at: activation)
        #expect(after.health == .degraded)
        #expect(after.scopeGeneration == 2)
    }

    // MARK: - Extension

    @Test("An extension within the original 24-hour boundary moves the End Time later")
    func extensionWithinBoundaryIsPermitted() throws {
        var machine = try activeMachine(duration: 2)
        let now = activation.addingTimeInterval(1800)
        let target = ProjectedEndTime(date: activation.addingTimeInterval(6 * 3600))

        try machine.extend(to: target, now: now)

        let after = try active(machine, at: now)
        #expect(after.projectedEndTime == target)
        #expect(after.remainingDuration == target.date.timeIntervalSince(now))
        // The boundary never moves with the extension.
        #expect(after.latestPermittedEndTime == activation.addingTimeInterval(24 * 3600))
    }

    @Test("An extension past 24 hours from original activation is refused (story 39)")
    func extensionPastBoundaryIsRefused() throws {
        var machine = try activeMachine(duration: 2)
        let now = activation.addingTimeInterval(60)
        let tooLate = ProjectedEndTime(date: activation.addingTimeInterval(24 * 3600 + 1))

        let error = #expect(throws: DaemonError.self) { try machine.extend(to: tooLate, now: now) }
        guard case .extensionExceedsActivationBoundary(let latest) = try #require(error) else {
            Issue.record("Expected extensionExceedsActivationBoundary, got \(error as Any)")
            return
        }
        #expect(latest == activation.addingTimeInterval(24 * 3600))
        // The refusal left the Commitment exactly as it was.
        #expect(try active(machine, at: now).remainingDuration == 2 * 3600)
    }

    @Test("Repeated extensions cannot walk past the original boundary (story 40)")
    func repeatedExtensionsRespectTheOriginalBoundary() throws {
        var machine = try activeMachine(duration: 1)
        var now = activation

        for hour in stride(from: 6.0, through: 24.0, by: 6.0) {
            now = now.addingTimeInterval(60)
            try machine.extend(
                to: ProjectedEndTime(date: activation.addingTimeInterval(hour * 3600)),
                now: now
            )
        }
        #expect(try active(machine, at: now).isAtActivationBoundary)

        // The boundary is measured from original activation, not from the last
        // extension, so there is nothing left to give.
        #expect(throws: DaemonError.self) {
            try machine.extend(
                to: ProjectedEndTime(date: activation.addingTimeInterval(24 * 3600 + 60)),
                now: now.addingTimeInterval(60)
            )
        }
    }

    @Test("An extension may land exactly on the boundary")
    func extensionToExactBoundaryIsPermitted() throws {
        var machine = try activeMachine(duration: 1)
        let now = activation.addingTimeInterval(30)
        let target = ProjectedEndTime(date: activation.addingTimeInterval(24 * 3600))
        try machine.extend(to: target, now: now)
        #expect(try active(machine, at: now).projectedEndTime == target)
    }

    @Test("An End Time that is not later is refused — extend cannot shorten (story 32)")
    func extensionThatDoesNotStrengthenIsRefused() throws {
        var machine = try activeMachine(duration: 4)
        let now = activation.addingTimeInterval(600)
        let current = try active(machine, at: now).projectedEndTime

        for proposal in [
            ProjectedEndTime(date: current.date.addingTimeInterval(-1)),
            current,
            ProjectedEndTime(date: now),
            ProjectedEndTime(date: activation),
        ] {
            let error = #expect(throws: DaemonError.self) {
                try machine.extend(to: proposal, now: now)
            }
            guard case .extensionDoesNotStrengthen(let reported) = try #require(error) else {
                Issue.record("Expected extensionDoesNotStrengthen for \(proposal)")
                return
            }
            #expect(reported == current)
        }
        #expect(try active(machine, at: now).projectedEndTime == current)
    }

    @Test("Extension with no active Commitment is refused")
    func extensionWhileIdleIsRefused() throws {
        var machine = CommitmentAuthorityMachine()
        #expect(throws: DaemonError.noActiveCommitment) {
            try machine.extend(to: ProjectedEndTime(date: activation), now: activation)
        }
    }

    // MARK: - Health

    @Test("Health moves both ways between healthy and Degraded (ADR 0018)")
    func healthTransitionsBothWays() throws {
        var machine = try activeMachine()
        #expect(try active(machine, at: activation).health == .healthy)

        machine.recordEnforcementHealth(.degraded(.recoveringFromCorruption), now: activation)
        #expect(try active(machine, at: activation).health == .degraded)

        machine.recordEnforcementHealth(.healthy, now: activation)
        #expect(try active(machine, at: activation).health == .healthy)
    }

    @Test("Degraded does not shorten or shrink the Commitment")
    func degradedChangesNothingButTruthfulness() throws {
        var machine = try activeMachine()
        let before = try active(machine, at: activation)
        machine.recordEnforcementHealth(.degraded(.recoveringFromCorruption), now: activation)
        let after = try active(machine, at: activation)

        #expect(after.scope == before.scope)
        #expect(after.remainingDuration == before.remainingDuration)
        #expect(after.projectedEndTime == before.projectedEndTime)
        #expect(after.latestPermittedEndTime == before.latestPermittedEndTime)
    }

    // MARK: - Expiry

    @Test("A Commitment expires when its remaining duration is consumed, then returns to idle")
    func expiryReturnsToIdle() throws {
        var machine = try activeMachine(duration: 1)
        let halfway = activation.addingTimeInterval(1800)

        machine.consumeRunningTime(1800, now: halfway)
        #expect(try active(machine, at: halfway).remainingDuration == 1800)

        let end = activation.addingTimeInterval(3600)
        let expired = machine.consumeRunningTime(1800, now: end)
        #expect(expired.commitment == .expired(endedAt: end))

        let idle = machine.acknowledgeExpiry(now: end.addingTimeInterval(5))
        #expect(idle.commitment == .idle)
    }

    @Test("Consuming more than remains expires rather than going negative")
    func overconsumptionExpiresCleanly() throws {
        var machine = try activeMachine(duration: 1)
        let end = activation.addingTimeInterval(7200)
        #expect(machine.consumeRunningTime(9999, now: end).commitment == .expired(endedAt: end))
    }

    @Test("Nothing can add remaining duration through the accounting seam")
    func nonPositiveConsumptionIsIgnored() throws {
        var machine = try activeMachine(duration: 1)
        machine.consumeRunningTime(-3600, now: activation)
        machine.consumeRunningTime(0, now: activation)
        #expect(try active(machine, at: activation).remainingDuration == 3600)
    }

    @Test("An expired Commitment refuses strengthening and extension")
    func expiredCommitmentsAcceptNothing() throws {
        var machine = try activeMachine(duration: 1)
        let end = activation.addingTimeInterval(3600)
        machine.consumeRunningTime(3600, now: end)

        #expect(throws: DaemonError.noActiveCommitment) {
            try machine.strengthen(.websites([try domain("youtube.com")]), now: end)
        }
        #expect(throws: DaemonError.noActiveCommitment) {
            try machine.extend(to: ProjectedEndTime(date: end.addingTimeInterval(3600)), now: end)
        }
    }

    @Test("A new Commitment may start after expiry, with a fresh 24-hour boundary")
    func activationAfterExpiryStartsFresh() throws {
        var machine = try activeMachine(duration: 1)
        let end = activation.addingTimeInterval(3600)
        machine.consumeRunningTime(3600, now: end)

        let restart = end.addingTimeInterval(60)
        try machine.activate(try activationRequest(duration: 2), now: restart)

        let status = try active(machine, at: restart)
        #expect(status.activatedAt == restart)
        #expect(status.scopeGeneration == 1)
        #expect(status.latestPermittedEndTime == restart.addingTimeInterval(24 * 3600))
    }
}
