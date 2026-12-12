import Foundation
import RetreatCore

/// Every load-bearing sentence in the activation flow, in one place.
///
/// Copy lives here rather than inside the view bodies so the canonical-language
/// sweep can read it. The register is the redesign's (ux-overhaul wireframes):
/// two screens for two decisions, the one-way rule said once on the review
/// screen, and the weight carried by the flow rather than by repetition.
enum ActivationCopy {
    static let windowTitle = "New Commitment"

    // Screen 1 — Choose
    static let blockHeading = "Block"
    static let allWebsites = "All websites"
    static let forHeading = "For"
    static let customDuration = "Custom"
    /// The prompt inside the custom duration field.
    static let customDurationPrompt = "3:30"
    /// What the field accepts, shown while it is empty.
    static let customDurationHint = "Hours and minutes — 1h 45m, 90m, or 1:45."
    static let reviewTitle = "Review"

    // Screen 2 — Review and begin
    /// `"Block 8 websites for 2 hours."`
    static func reviewHeadline(websites: String, duration: String) -> String {
        "Block \(websites) for \(duration)."
    }

    /// The one-way rule — its only appearance in the flow.
    static let oneWayNote =
        "Once it begins, a Commitment can grow — more websites, more time — but it can’t be "
        + "stopped early, shortened, or narrowed."

    static let readinessChecking = "Checking that blocking works…"
    static let readinessReady = "Test connection blocked"
    /// The readiness answer aged out while the user was reading. Says what is
    /// happening rather than leaving the line blank and the button dead.
    static let readinessExpired = "Checking again…"

    static let beginTitle = "Begin Commitment"
    static let startingCommitment = "Starting your Commitment…"

    // Refusal — inline on the review screen, never a separate screen.
    static let refusalDetailsHandle = "What Retreat found"
    nonisolated static let tryAgainTitle = "Try Again"

    // Shared
    static let continueTitle = "Continue"
    static let backTitle = "Back"
    static let cancelTitle = "Cancel"
}

/// The one sentence pair the review screen leads with, built from the proposal
/// so it cannot drift from what the daemon will enforce.
struct ActivationSummary: Hashable, Sendable {
    /// `"Block 8 websites for 2 hours."`
    let headline: String

    /// `"Until around 4:30 PM."`
    let consequence: String

    static func describing(
        _ proposal: ActivationProposal,
        asOf now: Date,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> ActivationSummary {
        let websites = counted(proposal.websiteCount, "website", "websites")
        let duration = DurationChoice.text(for: proposal.duration)
        let endTime = formatter.text(for: proposal.projectedEndTime(asOf: now), asOf: now)
        return ActivationSummary(
            headline: ActivationCopy.reviewHeadline(websites: websites, duration: duration),
            consequence: "Until \(endTime)."
        )
    }
}
