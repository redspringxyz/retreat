import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// ADR 0014 and story 26: when the pre-activation check does not pass,
/// activation is **refused** — not offered with a warning. The refusal names
/// the cause when Retreat knows it, reassures that nothing started, and offers
/// Retry and nothing else.
@MainActor
struct ActivationRefusalTests {
    @Test func everyRefusalSaysNothingStartedAndOffersOnlyRetry() {
        for cause in ActivationRefusalCause.allSampleCauses {
            let refusal = ActivationRefusal(cause: cause)

            #expect(refusal.title == "Can’t start right now.")
            #expect(refusal.body.contains("nothing has started"))
            #expect(refusal.body.contains("your Websites are still available"))
            #expect(refusal.retryTitle == "Retry")
        }
    }

    /// There is no "start anyway" of any kind — not a button, not a phrase in
    /// the copy that hints at one.
    @Test func noRefusalHintsAtProceedingAnyway() {
        for cause in ActivationRefusalCause.allSampleCauses {
            let refusal = ActivationRefusal(cause: cause)
            let copy = [refusal.title, refusal.body, refusal.causeHeading, refusal.causeDetail]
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
                == "The part of Retreat that blocks Websites didn’t respond. It may be "
                + "restarting after a macOS update."
        )
        #expect(
            ActivationRefusal(cause: .privilegedComponentsNotApproved).causeDetail
                == "Retreat isn’t approved in System Settings yet."
        )
        #expect(
            ActivationRefusal(cause: .scopeResolvedEmpty).causeDetail
                == "What you chose doesn’t contain any Websites right now."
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
