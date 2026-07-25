import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The Degraded treatment's words (ui-spec §11, ADR 0018, App Map decision #2;
/// issue #15 stories 70, 72, 73, 76).
///
/// Degraded is an honesty state. It says Retreat cannot *verify*, it never says
/// anything is off, and it never offers a way out of the Commitment.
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

    /// Every one of them says the same two things: Retreat cannot verify, and
    /// it will keep trying.
    @Test func everyVariantSaysItCannotVerifyAndWillKeepTrying() {
        for presentation in everyPresentation {
            #expect(presentation.label == "Degraded")
            #expect(presentation.detail.lowercased().contains("verif"))
            #expect(presentation.detail.contains("keep trying"))
        }
    }

    /// The copy the ui-spec and the wireframe both lead with, word for word.
    @Test func aDegradedCommitmentLeadsWithTheSpecSentence() {
        let presentation = DegradedPresentation.describing(
            .pathUnverified,
            subject: .commitment
        )

        #expect(
            presentation.detail
                == "Retreat can’t currently verify that all Websites in your Commitment are "
                + "blocked. It will keep trying until the End Time."
        )
        #expect(presentation.statusValue == "Retrying…")

        // The wireframe's headline is what a verdict with no stated reason
        // falls back to; a stated reason names itself (see below).
        #expect(
            DegradedPresentation.describing(nil, subject: .commitment).headline
                == "Degraded — can’t verify protection"
        )
    }

    /// ADR 0018: failing open means Retreat has stopped blocking. Its copy may
    /// not imply otherwise.
    @Test func theFailOpenVariantNeverClaimsBlockingIsInEffect() {
        let failedOpen = DegradedPresentation.describing(.failedOpen, subject: .commitment)

        #expect(failedOpen.claimsEnforcementIsInEffect == false)
        #expect(failedOpen.detail.contains("isn’t blocking"))
        #expect(failedOpen.detail.contains("It will keep trying until the End Time."))

        for other in [DegradedReason.pathUnverified, .recoveringFromCorruption] {
            #expect(
                DegradedPresentation.describing(other, subject: .commitment)
                    .claimsEnforcementIsInEffect
            )
        }
    }

    /// The wireframe's reassurance, restored minus the clause that used a word
    /// Degraded copy may not use (Hard States D1).
    @Test func aRunningCommitmentIsSaidToBeStillRunning() throws {
        let running = try #require(
            DegradedPresentation.describing(.failedOpen, subject: .commitment).reassurance
        )
        #expect(running.hasSuffix("Your Commitment is still running."))

        // Nothing to reassure anybody about when no Commitment is running.
        #expect(DegradedPresentation.describing(.failedOpen, subject: .noCommitment)
            .reassurance == nil)
    }

    /// The headline is also the notification's title, so two causes that read
    /// identically there would be two notifications nobody can tell apart
    /// (ticket 0011 scope item 5).
    @Test func eachReasonGetsItsOwnHeadline() {
        let headlines = DegradedReason.allCases.map {
            DegradedPresentation.describing($0, subject: .commitment).headline
        }

        #expect(Set(headlines).count == DegradedReason.allCases.count)
        #expect(headlines.allSatisfy { $0.hasPrefix("Degraded — ") })
    }

    /// Story 76 and stories 67–68 read differently to a person, so each says its
    /// own sentence rather than all three sharing a vague one.
    @Test func eachReasonGetsItsOwnHint() {
        let hints = DegradedReason.allCases.map {
            DegradedPresentation.describing($0, subject: .commitment).hint
        }

        #expect(Set(hints).count == DegradedReason.allCases.count)
        #expect(
            DegradedPresentation.describing(.pathUnverified, subject: .commitment)
                .hint.contains("VPN")
        )
        #expect(
            DegradedPresentation.describing(.recoveringFromCorruption, subject: .commitment)
                .hint.contains("last copy it verified")
        )
    }

    /// ui-spec §11: a helpful step may be *mentioned*, never made a control —
    /// and Degraded is never a lever to weaken the Commitment. Structurally,
    /// there is no action on this type to render as a button.
    @Test func nothingHereAsksTheUserToDoAnything() {
        for presentation in everyPresentation {
            #expect(presentation.hint.contains("nothing is needed from you"))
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
            #expect(presentation.detail.contains("won’t take on a Commitment"))
        }
    }

    /// The daemon always states a reason with a Degraded verdict; a surface that
    /// was handed one without still has to say something honest.
    @Test func aMissingReasonStillProducesHonestCopy() {
        let presentation = DegradedPresentation.describing(nil, subject: .commitment)

        #expect(presentation.detail.contains("can’t currently verify"))
        #expect(presentation.claimsEnforcementIsInEffect)
    }
}
