import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The Degraded treatment's words (ADR 0018, ux-overhaul wireframes;
/// issue #15 stories 70, 72, 73, 76).
///
/// Degraded is an honesty state, led by plain language: the headline says what
/// it means, "Degraded" survives only as the small tag, it never says anything
/// is off, and it never offers a way out of the Commitment.
@MainActor
struct DegradedPresentationTests {
    private var everyPresentation: [DegradedPresentation] {
        SampleCollection.everyDegradedPresentation
    }

    /// The acceptance criterion, stated as a test: none of these words, ever.
    @Test func noDegradedCopyUsesTheForbiddenWords() {
        for presentation in everyPresentation {
            let corpus = presentation.everyLine.joined(separator: " ").lowercased()
            for forbidden in ["failed", "disabled", "broken", "inactive"] {
                #expect(!corpus.contains(forbidden), "“\(corpus)” contains \(forbidden)")
            }
            // "off" only as a whole word — "offer" and "off on its own" are not
            // the claim the criterion is about.
            #expect(
                corpus.range(of: #"\boff\b"#, options: .regularExpression) == nil,
                "“\(corpus)” says off"
            )
        }
    }

    /// "Degraded" is the tag, never the headline: no headline leads with the
    /// state name (ux-overhaul wireframes).
    @Test func theStateNameIsTheTagAndNeverLeadsTheHeadline() {
        for presentation in everyPresentation {
            #expect(presentation.label == "Degraded")
            #expect(
                !presentation.headline.hasPrefix("Degraded"),
                "“\(presentation.headline)” leads with the state name"
            )
        }
    }

    /// Every headline says what it means in plain words, and every detail says
    /// Retreat keeps checking or trying — reassurance said once, not seven ways.
    @Test func everyVariantSaysWhatItMeansAndThatRetreatKeepsAtIt() {
        for presentation in everyPresentation {
            #expect(
                presentation.headline.lowercased().contains("verify")
                    || presentation.headline.lowercased().contains("not blocking")
            )
            let detail = presentation.detail.lowercased()
            #expect(detail.contains("keeps checking") || detail.contains("keeps trying"))
        }
    }

    /// The one sentence of reassurance while a Commitment runs, and no
    /// "nothing is needed from you" tail on every hint.
    @Test func aRunningCommitmentGetsOneSentenceOfReassurance() {
        for reason in [DegradedReason.pathUnverified, .recoveringFromCorruption] {
            let presentation = DegradedPresentation.describing(reason, subject: .commitment)
            #expect(presentation.detail.contains("Your Commitment is still running."))
        }

        for presentation in everyPresentation {
            for line in presentation.everyLine {
                #expect(
                    !line.contains("nothing is needed from you"),
                    "“\(line)” repeats the retired reassurance tail"
                )
            }
        }
    }

    /// ADR 0018: failing open means Retreat has stopped blocking. Its copy may
    /// not imply otherwise — and it keeps its stronger words, honestly, still
    /// not red.
    @Test func theFailOpenVariantNeverClaimsBlockingIsInEffect() {
        let failedOpen = DegradedPresentation.describing(.failedOpen, subject: .commitment)

        #expect(failedOpen.claimsEnforcementIsInEffect == false)
        #expect(failedOpen.headline == "Not blocking right now")
        #expect(failedOpen.detail.contains("couldn’t restore"))

        for other in [DegradedReason.pathUnverified, .recoveringFromCorruption] {
            #expect(
                DegradedPresentation.describing(other, subject: .commitment)
                    .claimsEnforcementIsInEffect
            )
        }
    }

    /// Two causes must never read identically where the headline stands alone
    /// (ticket 0011 scope item 5).
    @Test func eachReasonGetsItsOwnHeadline() {
        let headlines = DegradedReason.allCases.map {
            DegradedPresentation.describing($0, subject: .commitment).headline
        }

        #expect(Set(headlines).count == DegradedReason.allCases.count)
    }

    /// A hint exists only where there is a genuinely useful fact to add, and
    /// it is information, never an instruction.
    @Test func hintsCarryFactsNotTasks() throws {
        let path = try #require(
            DegradedPresentation.describing(.pathUnverified, subject: .commitment).hint
        )
        #expect(path.contains("VPN"))

        let recovering = try #require(
            DegradedPresentation.describing(.recoveringFromCorruption, subject: .commitment).hint
        )
        #expect(recovering.contains("last list of websites it verified"))

        // Fail-open needs no hint: the detail already says the whole truth.
        #expect(
            DegradedPresentation.describing(.failedOpen, subject: .commitment).hint == nil
        )
    }

    /// A helpful step may be *mentioned*, never made a control — and Degraded
    /// is never a lever to weaken the Commitment. Structurally, there is no
    /// action on this type to render as a button.
    @Test func nothingHereAsksTheUserToDoAnything() {
        for presentation in everyPresentation {
            let corpus = presentation.everyLine.joined(separator: " ").lowercased()
            for lever in ["pause", "stop", "cancel", "unblock", "exception", "shorten", "resume"] {
                #expect(!corpus.contains(lever), "“\(corpus)” mentions \(lever)")
            }
        }
    }

    /// A fail-open Mac with no Commitment on it is Degraded too, and it must not
    /// borrow copy that talks about a Commitment that isn't there (ADR 0018,
    /// stories 69–70).
    @Test func theNoCommitmentVariantDoesNotTalkAboutOne() {
        for reason in DegradedReason.allCases {
            let presentation = DegradedPresentation.describing(reason, subject: .noCommitment)
            #expect(!presentation.detail.contains("your Commitment"))
            #expect(presentation.detail.contains("can’t start a Commitment"))
        }
    }

    /// The daemon always states a reason with a Degraded verdict; a surface that
    /// was handed one without still has to say something honest.
    @Test func aMissingReasonStillProducesHonestCopy() {
        let presentation = DegradedPresentation.describing(nil, subject: .commitment)

        #expect(presentation.headline.contains("Can’t verify blocking"))
        #expect(presentation.claimsEnforcementIsInEffect)
    }
}
