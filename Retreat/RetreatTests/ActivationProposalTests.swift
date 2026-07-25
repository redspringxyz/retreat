import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Beat 3's subject (ui-spec §8, ADR 0005): the concrete Scope the daemon will
/// enforce, resolved *now*, plus the projected End Time derived from the chosen
/// duration.
@MainActor
struct ActivationProposalTests {
    private let social = Group.ID()
    private let empty = Group.ID()

    private var websites: [Website] {
        [
            Website(domain: Domain("instagram.com")!, groups: [social]),
            Website(domain: Domain("reddit.com")!, groups: [social]),
            Website(domain: Domain("twitter.com")!, groups: []),
        ]
    }

    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    @Test func aProposalResolvesTheSelectionIntoAConcreteScope() throws {
        let proposal = try #require(
            ActivationProposal(
                selection: .groups(NonEmptySet(social)),
                duration: CommitmentDuration.hours(2)!,
                collectionSnapshot: websites
            )
        )

        #expect(proposal.scope.domains == [Domain("instagram.com")!, Domain("reddit.com")!])
        #expect(proposal.scope.generation == 1)
    }

    /// The Scope list beat 3 prints is sorted, so the same choice always shows
    /// the same order.
    @Test func theScopeIsListedInDomainOrder() throws {
        let proposal = try #require(
            ActivationProposal(
                selection: .allWebsites,
                duration: CommitmentDuration.hours(1)!,
                collectionSnapshot: websites
            )
        )

        #expect(proposal.orderedDomains.map(\.name) == ["instagram.com", "reddit.com", "twitter.com"])
        #expect(proposal.websiteCount == 3)
    }

    /// A selection that resolves to nothing cannot become a proposal at all,
    /// so no later beat can be reached with an empty Scope. Retreat refuses
    /// rather than starting a Commitment that protects nothing.
    @Test func aSelectionThatResolvesToNothingIsNotAProposal() {
        #expect(
            ActivationProposal(
                selection: .groups(NonEmptySet(empty)),
                duration: CommitmentDuration.hours(1)!,
                collectionSnapshot: websites
            ) == nil
        )
        #expect(
            ActivationProposal(
                selection: .allWebsites,
                duration: CommitmentDuration.hours(1)!,
                collectionSnapshot: []
            ) == nil
        )
    }

    @Test func theEndTimeIsProjectedFromTheChosenDuration() throws {
        let now = date("2026-07-25T14:00:00Z")
        let proposal = try #require(
            ActivationProposal(
                selection: .allWebsites,
                duration: CommitmentDuration.hours(2)!,
                collectionSnapshot: websites
            )
        )

        #expect(
            proposal.projectedEndTime(asOf: now)
                == ProjectedEndTime(date: date("2026-07-25T16:00:00Z"))
        )
    }

    /// What crosses to the daemon is the choice plus the collection snapshot —
    /// the daemon resolves the Scope itself and keeps only the result
    /// (ADR 0005, ticket 0003's ``ActivationRequest``).
    @Test func theRequestCarriesTheChoiceAndTheSnapshotTheUserSaw() throws {
        let proposal = try #require(
            ActivationProposal(
                selection: .groups(NonEmptySet(social)),
                duration: CommitmentDuration.minutes(30)!,
                collectionSnapshot: websites
            )
        )

        let request = proposal.request
        #expect(request.selection == .groups(NonEmptySet(social)))
        #expect(request.duration == CommitmentDuration.minutes(30))
        #expect(request.collectionSnapshot == websites)
    }
}
