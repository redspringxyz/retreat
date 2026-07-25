import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// ui-spec §5 and §11: the window is honest in every state, and Degraded says
/// Retreat cannot *verify* — never that anything is off or failed.
@MainActor
struct EnforcementRibbonTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private var formatter: ProjectedEndTimeFormatter {
        ProjectedEndTimeFormatter(calendar: calendar)
    }

    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    /// The platform separates a time from its AM/PM marker with a narrow
    /// no-break space, which is right for display and noise in an assertion.
    private func normalizingSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    @Test func idleSaysReadyAndNamesNoCommitment() {
        let ribbon = EnforcementRibbon.describing(.idle)

        #expect(ribbon.tone == .ready)
        #expect(ribbon.label == "Ready")
        #expect(ribbon.detail == "Enforcement armed & verified. No active Commitment.")
    }

    @Test func setupIncompleteSaysWhatIsMissing() {
        let ribbon = EnforcementRibbon.describing(.setupIncomplete)

        #expect(ribbon.tone == .setup)
        #expect(ribbon.detail == "Finish setting up Retreat before starting a Commitment.")
    }

    @Test func activeShowsAProjectedEndTimeWithATildeAndQualifier() {
        let now = date("2026-07-25T14:00:00Z")
        let commitment = SampleCollection.commitment(
            health: .healthy,
            remaining: 90 * 60,
            activatedAt: now,
            observedAt: now
        )

        let ribbon = EnforcementRibbon.describing(
            .active(commitment),
            asOf: now,
            formatter: formatter
        )

        #expect(ribbon.tone == .active)
        #expect(ribbon.label == "Commitment active")
        #expect(
            normalizingSpaces(ribbon.detail) == "Enforcement verified. Ends ~3:30 PM (projected)."
        )
    }

    @Test func degradedUsesTheVerificationWordingAndNeverSaysFailedOrOff() {
        let ribbon = EnforcementRibbon.describing(
            .active(SampleCollection.commitment(health: .degraded, reason: .pathUnverified))
        )

        #expect(ribbon.tone == .degraded)
        #expect(ribbon.label == "Degraded")
        #expect(
            ribbon.detail
                == "Retreat can’t currently verify that all Websites in your Commitment are "
                + "blocked. It will keep trying until the End Time."
        )
        for forbidden in ["failed", "disabled", "broken", "inactive"] {
            #expect(!ribbon.detail.lowercased().contains(forbidden))
        }
        #expect(
            ribbon.detail.range(of: #"\boff\b"#, options: [.regularExpression, .caseInsensitive])
                == nil
        )
    }

    /// The ribbon says the same thing the status card does, because both derive
    /// it from ``DegradedPresentation`` — one Degraded treatment, one wording
    /// (ui-spec §2 principle 6, ticket 0011).
    @Test func theRibbonAndTheStatusCardShareOneDegradedWording() throws {
        for reason in DegradedReason.allCases {
            let status = EnforcementStatus.active(
                SampleCollection.commitment(health: .degraded, reason: reason)
            )
            let presentation = try #require(status.degradedPresentation)
            let ribbon = EnforcementRibbon.describing(status)

            #expect(ribbon.detail == presentation.detail)
            #expect(ribbon.label == presentation.label)
            #expect(ribbon.tone == .degraded)
        }
    }

    /// Fail-open with nothing running is Degraded too, and its ribbon says so
    /// rather than reporting a healthy idle Mac (ADR 0018, stories 69–70).
    @Test func aFailOpenMacIsNeverReportedAsReady() {
        for reason in DegradedReason.allCases {
            let ribbon = EnforcementRibbon.describing(.enforcementUnverified(reason))

            #expect(ribbon.tone == .degraded)
            #expect(ribbon.label == "Degraded")
            #expect(ribbon.detail.contains("won’t take on a Commitment"))
        }
    }

    /// Only a ribbon that actually prints an End Time offers the powered-off
    /// explanation next to it.
    @Test func onlyTheEndTimeRibbonAsksForTheProjectionExplanation() {
        #expect(EnforcementRibbon.describing(.idle).namesAnEndTime == false)
        #expect(EnforcementRibbon.describing(.setupIncomplete).namesAnEndTime == false)
        #expect(
            EnforcementRibbon.describing(.active(SampleCollection.commitment())).namesAnEndTime
        )
        #expect(
            EnforcementRibbon.describing(
                .active(SampleCollection.commitment(health: .degraded))
            ).namesAnEndTime == false
        )
    }

    @Test func theEditHintAppearsOnlyWhileACommitmentIsActive() {
        #expect(EnforcementRibbon.collectionEditHint(for: .idle) == nil)
        #expect(EnforcementRibbon.collectionEditHint(for: .setupIncomplete) == nil)
        #expect(
            EnforcementRibbon.collectionEditHint(for: .active(SampleCollection.commitment()))
                == "A Commitment is active. Edits here apply to future Commitments — they don’t "
                + "change the Scope running now."
        )
    }
}
