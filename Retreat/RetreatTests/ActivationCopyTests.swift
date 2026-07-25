import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The activation flow's copy: canonical terms, the one-way rules stated in
/// full, and an End Time that is always presented as a projection
/// (ui-spec §3, §8, App Map decision #3).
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

    @Test func theConfirmHeadlineNamesTheCountAndTheDuration() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 14, hours: 2),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(summary.headline == "Block 14 Websites for 2 hours.")
    }

    @Test func aSingleWebsiteIsNotPluralized() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 1, hours: 1),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(summary.headline == "Block 1 Website for 1 hour.")
    }

    /// The End Time is never printed as a plain instant: tilde, and the quiet
    /// "projected" qualifier, everywhere it appears.
    @Test func theConfirmBeatPresentsTheEndTimeAsAProjection() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 3, hours: 2),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(
            normalizingSpaces(summary.consequence)
                == "Ends ~4:00 PM (projected). You won’t be able to stop or shorten this."
        )
    }

    /// ui-spec §8: the preview states the one-way rules in both directions —
    /// what the user can still do, and what they can never do.
    @Test func theOneWayRulesAreStatedInBothDirections() {
        #expect(ActivationCopy.oneWayPermitted.contains("add Websites and Groups"))
        #expect(ActivationCopy.oneWayPermitted.contains("extend up to 24 hours"))
        #expect(ActivationCopy.oneWayForbidden.contains("cannot stop early"))
        #expect(ActivationCopy.oneWayForbidden.contains("shorten"))
        #expect(ActivationCopy.oneWayForbidden.contains("remove"))
    }

    /// ADR 0004: no pause, cancel, exception or emergency release exists —
    /// not even as a phrase suggesting one might.
    @Test func noBeatOffersAWayOutOfARunningCommitment() {
        let corpus = [
            ActivationCopy.whatTitle, ActivationCopy.whatSubtitle,
            ActivationCopy.durationTitle, ActivationCopy.durationSubtitle,
            ActivationCopy.previewTitle, ActivationCopy.oneWayHeading,
            ActivationCopy.oneWayPermitted, ActivationCopy.oneWayForbidden,
            ActivationCopy.holdTitle, ActivationCopy.holdInstruction,
            ActivationCopy.lastStep,
        ].joined(separator: " ")

        for phrase in ["pause", "emergency", "unblock", "exception", "release early"] {
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            #expect(corpus.range(of: #"\#(phrase)"#, options: options) == nil)
        }
    }

    /// The confirm beat's sentence is assembled from the shared copy, not
    /// written out a second time.
    @Test func theConfirmSentencesComeFromTheSharedCopy() {
        let summary = ActivationSummary.describing(
            proposal(websiteCount: 5, hours: 3),
            asOf: date("2026-07-25T14:00:00Z"),
            formatter: ProjectedEndTimeFormatter(calendar: calendar)
        )

        #expect(
            summary.headline
                == ActivationCopy.confirmHeadline(websites: "5 Websites", duration: "3 hours")
        )
        #expect(summary.consequence.hasSuffix(ActivationCopy.confirmConsequence))
    }

    /// Readiness has three things to say, and none of them is silence.
    @Test func readinessHasCopyForEveryStateIncludingAnAgedOutOne() {
        #expect(!ActivationCopy.readinessChecking.isEmpty)
        #expect(!ActivationCopy.readinessReady.isEmpty)
        #expect(!ActivationCopy.readinessExpired.isEmpty)
        #expect(ActivationCopy.readinessExpired != ActivationCopy.readinessReady)
    }

    /// The hold instruction has to say what the gesture is, or the control is
    /// just an unresponsive button.
    @Test func theHoldIsExplainedWhereItIsPerformed() {
        #expect(ActivationCopy.holdInstruction.contains("1.5 seconds"))
        #expect(ActivationCopy.holdInstruction.contains("releasing cancels"))
        #expect(ActivationCopy.holdAccessibilityHint.contains("hold"))
    }
}
