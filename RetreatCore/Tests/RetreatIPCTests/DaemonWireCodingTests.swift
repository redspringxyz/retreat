import Foundation
import RetreatCore
import Testing

@testable import RetreatIPC

@Suite("Requests, statuses and refusals survive the XPC boundary intact")
struct DaemonWireCodingTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    @Test("An activation request round-trips with its selection and snapshot")
    func activationRequestRoundTrips() throws {
        let group = Group.ID()
        let request = ActivationRequest(
            selection: .groups(NonEmptySet(group)),
            collectionSnapshot: [
                Website(domain: try domain("reddit.com"), groups: [group]),
                Website(domain: try domain("news.ycombinator.com")),
            ],
            duration: try #require(CommitmentDuration.hours(3))
        )

        let decoded = try DaemonWireCoding.decode(
            ActivationRequest.self,
            from: try DaemonWireCoding.encode(request)
        )
        #expect(decoded == request)
    }

    @Test("Both strengthening shapes round-trip")
    func scopeAdditionRoundTrips() throws {
        let additions: [ScopeAddition] = [
            .websites([try domain("x.com"), try domain("old.reddit.com")]),
            .selection(.allWebsites, collectionSnapshot: [Website(domain: try domain("x.com"))]),
        ]
        for addition in additions {
            let decoded = try DaemonWireCoding.decode(
                ScopeAddition.self,
                from: try DaemonWireCoding.encode(addition)
            )
            #expect(decoded == addition)
        }
    }

    @Test("A status round-trips with the whole active Commitment")
    func statusRoundTrips() throws {
        let status = DaemonStatus(
            observedAt: now,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: now.addingTimeInterval(-3600),
                    scopeGeneration: 2,
                    scope: [try domain("reddit.com"), try domain("x.com")],
                    remainingDuration: 7200,
                    projectedEndTime: ProjectedEndTime(date: now.addingTimeInterval(7200)),
                    latestPermittedEndTime: now.addingTimeInterval(23 * 3600),
                    health: .degraded
                )
            )
        )

        let decoded = try DaemonWireCoding.decode(
            DaemonStatus.self,
            from: try DaemonWireCoding.encode(status)
        )
        #expect(decoded == status)
        #expect(decoded.isActive)
    }

    @Test("Idle and expired statuses round-trip")
    func idleAndExpiredRoundTrip() throws {
        for commitment in [CommitmentStatus.idle, .expired(endedAt: now)] {
            let status = DaemonStatus(observedAt: now, commitment: commitment)
            let decoded = try DaemonWireCoding.decode(
                DaemonStatus.self,
                from: try DaemonWireCoding.encode(status)
            )
            #expect(decoded == status)
            #expect(!decoded.isActive)
        }
    }

    @Test("A refusal keeps its type and payload through NSError")
    func refusalsSurviveNSErrorBridging() throws {
        let active = ActiveCommitmentStatus(
            activatedAt: now,
            scopeGeneration: 1,
            scope: [try domain("reddit.com")],
            remainingDuration: 600,
            projectedEndTime: ProjectedEndTime(date: now.addingTimeInterval(600)),
            latestPermittedEndTime: now.addingTimeInterval(24 * 3600),
            health: .healthy
        )
        let errors: [DaemonError] = [
            .commitmentAlreadyActive(active: active),
            .noActiveCommitment,
            .scopeResolvedEmpty,
            .strengtheningAddsNoWebsites,
            .extensionDoesNotStrengthen(currentEndTime: ProjectedEndTime(date: now)),
            .extensionExceedsActivationBoundary(latestPermittedEndTime: now),
            .notAuthorized,
            .daemonUnavailable(detail: "not installed"),
            .internalFailure(detail: "boom"),
        ]

        for error in errors {
            let recovered = DaemonError.mapping(error.asNSError)
            #expect(recovered == error)
        }
    }

    @Test("Only the already-active refusal routes into strengthening (story 30)")
    func onlyAlreadyActiveRoutesToStrengthening() throws {
        let active = ActiveCommitmentStatus(
            activatedAt: now,
            scopeGeneration: 1,
            scope: [try domain("reddit.com")],
            remainingDuration: 600,
            projectedEndTime: ProjectedEndTime(date: now.addingTimeInterval(600)),
            latestPermittedEndTime: now.addingTimeInterval(24 * 3600),
            health: .healthy
        )
        #expect(DaemonError.commitmentAlreadyActive(active: active).routesToStrengthening)
        #expect(!DaemonError.noActiveCommitment.routesToStrengthening)
        #expect(!DaemonError.notAuthorized.routesToStrengthening)
    }

    @Test("An unrelated XPC failure maps to daemonUnavailable, not a silent success")
    func transportFailuresMapToUnavailable() {
        let transportError = NSError(
            domain: "NSXPCConnectionErrorDomain",
            code: 4097,
            userInfo: [NSLocalizedDescriptionKey: "Connection interrupted"]
        )
        guard case .daemonUnavailable = DaemonError.mapping(transportError) else {
            Issue.record("Expected daemonUnavailable, got \(DaemonError.mapping(transportError))")
            return
        }
    }

    @Test("A status at the boundary reports that extension is exhausted")
    func boundaryIsLegibleToTheUI() throws {
        let activation = now
        let atBoundary = ActiveCommitmentStatus(
            activatedAt: activation,
            scopeGeneration: 1,
            scope: [try domain("reddit.com")],
            remainingDuration: 24 * 3600,
            projectedEndTime: ProjectedEndTime(date: activation.addingTimeInterval(24 * 3600)),
            latestPermittedEndTime: activation.addingTimeInterval(24 * 3600),
            health: .healthy
        )
        #expect(atBoundary.isAtActivationBoundary)

        let midway = ActiveCommitmentStatus(
            activatedAt: activation,
            scopeGeneration: 1,
            scope: [try domain("reddit.com")],
            remainingDuration: 3600,
            projectedEndTime: ProjectedEndTime(date: activation.addingTimeInterval(3600)),
            latestPermittedEndTime: activation.addingTimeInterval(24 * 3600),
            health: .healthy
        )
        #expect(!midway.isAtActivationBoundary)
    }
}
