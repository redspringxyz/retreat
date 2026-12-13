import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The activation flow's copy (ux-overhaul wireframes): a plain headline, the
/// one-way rule said once, and an end that is always presented as "around".
@MainActor
struct ActivationCopyTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    private func normalizingSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func proposal(websiteCount: Int, hours: Double) -> ActivationProposal {
        let websites = (0..<websiteCount).map {
            Website(domain: Domain("site\($0).com")!, groups: [])
        }
        return ActivationProposal(
            selection: .allWebsites,
            duration: CommitmentDuration.hours(hours)!,
            collectionSnapshot: websites
        )!
    }

    @Test func theReviewHeadlineNamesTheCountAndTheDuration() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 14, hours: 2),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(summary.headline == "Block 14 websites for 2 hours.")
    }

    @Test func aSingleWebsiteIsNotPluralized() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 1, hours: 1),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(summary.headline == "Block 1 website for 1 hour.")
    }

    /// The end is never printed as a plain instant: "around", everywhere it
    /// appears — the why lives behind the one ⓘ.
    @Test func theReviewPresentsTheEndAsAProjection() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 3, hours: 2),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(normalizingSpaces(summary.consequence) == "Ends around 4:00 PM.")
    }

    /// The one-way rule is said once, on the review screen, and says both what
    /// can grow and what can never happen.
    @Test func theOneWayRuleSaysBothDirections() {
        #expect(ActivationCopy.oneWayNote.contains("add websites"))
        #expect(ActivationCopy.oneWayNote.contains("extend the Commitment"))
        #expect(ActivationCopy.oneWayNote.contains("can’t end the Commitment early"))
        #expect(ActivationCopy.oneWayNote.contains("shorten it"))
        #expect(ActivationCopy.oneWayNote.contains("remove websites"))
    }

    /// ADR 0004: no pause, cancel, exception or emergency release exists —
    /// not even as a phrase suggesting one might.
    @Test func noScreenOffersAWayOutOfARunningCommitment() {
        let corpus = [
            ActivationCopy.windowTitle, ActivationCopy.blockHeading,
            ActivationCopy.allWebsites, ActivationCopy.forHeading,
            ActivationCopy.customDuration, ActivationCopy.reviewTitle,
            ActivationCopy.oneWayNote, ActivationCopy.readinessChecking,
            ActivationCopy.readinessReady, ActivationCopy.readinessExpired,
            ActivationCopy.beginTitle, ActivationCopy.startingCommitment,
            ActivationCopy.refusalDetailsHandle, ActivationCopy.tryAgainTitle,
        ].joined(separator: " ")

        for phrase in ["pause", "emergency", "unblock", "exception", "release early"] {
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            #expect(corpus.range(of: #"\#(phrase)"#, options: options) == nil)
        }
    }

    /// The review's sentences are assembled from the shared copy, not written
    /// out a second time.
    @Test func theReviewSentencesComeFromTheSharedCopy() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 5, hours: 3),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(
            summary.headline
                == ActivationCopy.reviewHeadline(websites: "5 websites", duration: "3 hours")
        )
    }

    /// Readiness has three things to say, and none of them is silence.
    @Test func readinessHasCopyForEveryStateIncludingAnAgedOutOne() {
        #expect(!ActivationCopy.readinessChecking.isEmpty)
        #expect(!ActivationCopy.readinessReady.isEmpty)
        #expect(!ActivationCopy.readinessExpired.isEmpty)
        #expect(ActivationCopy.readinessExpired != ActivationCopy.readinessReady)
    }

    /// The confirm is a plain default button — no hold control, no ceremony
    /// device in the words either.
    @Test func theConfirmIsAPlainButton() {
        #expect(ActivationCopy.beginTitle == "Start Commitment")
    }
}
