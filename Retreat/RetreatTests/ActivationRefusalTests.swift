import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// ADR 0014 and story 26: when the pre-activation check does not pass,
/// activation is **refused** — not offered with a warning. The refusal is one
/// plain sentence saying nothing started, with the named cause behind a
/// disclosure and Try Again as the only forward action.
@MainActor
struct ActivationRefusalTests {
    @Test func refusalsOnlyClaimNothingStartedWhenKnown() {
        for cause in ActivationRefusalCause.allSampleCauses {
            let refusal = ActivationRefusal(cause: cause)

            #expect(refusal.headline.contains("nothing started") == (cause != .activationUnconfirmed))
            #expect(!refusal.causeDetail.isEmpty)
            #expect(refusal.retryTitle == "Try Again")
        }
    }

    /// There is no "start anyway" of any kind — not a button, not a phrase in
    /// the copy that hints at one.
    @Test func noRefusalHintsAtProceedingAnyway() {
        for cause in ActivationRefusalCause.allSampleCauses {
            let refusal = ActivationRefusal(cause: cause)
            let copy = [refusal.headline, refusal.causeDetail]
                .joined(separator: " ")

            // Whole words: "enforcement" is not a hint at "force".
            let hints = [
                #"\banyway\b"#, #"\bcontinue without\b"#, #"\bskip\b"#, #"\bignore\b"#,
                #"\boverride\b"#, #"\bforce\b"#, #"\bstart anyway\b"#, #"\bproceed\b"#,
            ]
            for hint in hints {
                let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
                #expect(
                    copy.range(of: hint, options: options) == nil,
                    "refusal copy for \(cause) hints at \(hint)"
                )
            }
        }
    }

    @Test func aKnownCauseIsNamed() {
        #expect(
            ActivationRefusal(cause: .filterNotResponding).causeDetail
                == "The part of Retreat that blocks websites didn’t respond. It may be "
                + "restarting after a macOS update."
        )
        #expect(
            ActivationRefusal(cause: .privilegedComponentsNotApproved).causeDetail
                == "Retreat isn’t approved in System Settings yet."
        )
        #expect(
            ActivationRefusal(cause: .scopeResolvedEmpty).headline
                == "What you chose doesn’t contain any websites right now, so nothing started."
        )
    }

    /// When Retreat cannot name the cause it says so, rather than inventing
    /// one — honest status, always (ui-spec §2).
    @Test func anUnknownCauseAdmitsItRatherThanGuessing() {
        let refusal = ActivationRefusal(cause: .unspecified)

        #expect(refusal.causeDetail.contains("can’t name"))
    }

    // MARK: - Mapping the daemon's refusals

    @Test func theDaemonsEmptyScopeRefusalKeepsItsMeaning() throws {
        let refusal = try #require(ActivationRefusal(daemonError: .scopeResolvedEmpty))

        #expect(refusal.cause == .scopeResolvedEmpty)
    }

    @Test func anUnreachableDaemonIsNamedAsSuch() throws {
        let refusal = try #require(
            ActivationRefusal(daemonError: .daemonUnavailable(detail: "not installed"))
        )

        #expect(refusal.cause == .daemonUnavailable)
        #expect(refusal.causeDetail.contains("couldn’t reach"))
    }

    /// Nor is accepted-and-silent (issue #76): something took the request, so
    /// "couldn't reach it" would be a guess. Either way nothing starts.
    @Test func aDaemonThatNeverAnsweredIsNotReportedAsUnreachable() throws {
        let refusal = try #require(
            ActivationRefusal(daemonError: .daemonDidNotAnswer(afterSeconds: 5))
        )

        #expect(refusal.cause == .daemonDidNotAnswer)
        #expect(refusal.causeDetail.contains("didn’t answer"))
        #expect(!refusal.causeDetail.contains("couldn’t reach"))
        #expect(refusal.causeDetail.contains("nothing has started"))
    }

    /// The refusal's headline is one plain sentence, never a paragraph.
    @Test func theHeadlineIsOneSentence() {
        for cause in ActivationRefusalCause.allSampleCauses {
            let headline = ActivationRefusal(cause: cause).headline
            let sentences = headline.split(separator: ". ").count
            #expect(sentences == 1, "“\(headline)” is more than one sentence")
        }
    }

    /// Reached-and-refused is not the same as unreachable, and the copy must
    /// not conflate them.
    @Test func anUnauthorizedConnectionIsNotReportedAsAnUnreachableDaemon() throws {
        let refusal = try #require(ActivationRefusal(daemonError: .notAuthorized))

        #expect(refusal.cause == .connectionNotAuthorized)
        #expect(refusal.causeDetail.contains("didn’t hand over the Commitment"))
        #expect(!refusal.causeDetail.contains("couldn’t reach"))
    }

    /// An already-active Commitment is not a refusal — it is a routing signal
    /// into strengthening (story 30, ticket 0010), so it must not be dressed
    /// up as one.
    @Test func anAlreadyActiveCommitmentIsNotARefusal() {
        let active = ActiveCommitmentStatus(
            activatedAt: .now,
            scopeGeneration: 1,
            scope: [Domain("reddit.com")!],
            remainingDuration: 3600,
            projectedEndTime: ProjectedEndTime(date: .now.addingTimeInterval(3600)),
            latestPermittedEndTime: .now.addingTimeInterval(24 * 3600),
            health: .healthy
        )

        #expect(ActivationRefusal(daemonError: .commitmentAlreadyActive(active: active)) == nil)
    }
}
