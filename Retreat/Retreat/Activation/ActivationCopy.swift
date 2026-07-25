import Foundation
import RetreatCore

/// Every load-bearing sentence in the activation flow, in one place.
///
/// Copy lives here rather than inside the view bodies so the canonical-language
/// sweep can read it (ui-spec §3), and so the numbers the preview and the
/// confirm beat quote come from one place even where their phrasing differs —
/// the preview enumerates the one-way rules, the confirm beat states the one
/// that matters most in a single sentence.
enum ActivationCopy {
    // Beat 1 — What
    static let whatTitle = "What should be unavailable?"
    static let whatSubtitle =
        "Pick Groups, or choose All Websites. A Website is included if it’s in any Group you "
        + "select."
    static let allWebsites = "All Websites"
    static let orSelectGroups = "or select Groups"

    // Beat 2 — How long
    static let durationTitle = "How long?"
    static let durationSubtitle =
        "Duration only. Up to 24 hours. You can extend later — you can never shorten."
    static let customDuration = "Custom"

    // Beat 3 — Preview
    static let previewTitle = "Here’s exactly what will happen."
    static let durationHeading = "Duration"
    static let endTimeHeading = "Projected End Time"
    static let scopeHeading = "Scope — Websites that will be blocked"
    static let oneWayHeading = "Once you begin, this is one-way:"
    static let oneWayPermitted =
        "You can add Websites and Groups, and extend up to 24 hours from now."
    static let oneWayForbidden = "You cannot stop early, shorten, or remove anything."
    static let readinessChecking = "Checking enforcement…"
    static let readinessReady = "Enforcement verified & ready."
    /// The readiness answer aged out while the user was reading. Says what is
    /// happening rather than leaving the beat blank and the button dead.
    static let readinessExpired = "Checking enforcement again…"
    static let reviewAndConfirm = "Review & Confirm"

    // Beat 4 — Confirm
    static let confirmWindowTitle = "Confirm your Commitment"
    /// `"Block 14 Websites for 2 hours."`
    static func confirmHeadline(websites: String, duration: String) -> String {
        "Block \(websites) for \(duration)."
    }
    static let confirmConsequence = "You won’t be able to stop or shorten this."
    static let lastStep = "This is the last step."
    static let holdTitle = "Press & hold to begin"
    static let holdInstruction = "Hold for 1.5 seconds — releasing cancels."
    static let holdAccessibilityHint =
        "Press and hold for 1.5 seconds to begin the Commitment. Releasing early cancels."
    static let backToPreview = "Back to preview"
    static let startingCommitment = "Starting your Commitment…"

    // Shared
    static let windowTitle = "Start a Commitment"
    static let continueTitle = "Continue"
    static let backTitle = "Back"
    static let cancelTitle = "Cancel"

    static func stepIndicator(_ beat: Int) -> String { "Step \(beat) of 4" }
}

/// The one sentence pair the confirm beat leads with, built from the proposal
/// so it cannot drift from what the preview showed.
struct ActivationSummary: Hashable, Sendable {
    /// `"Block 14 Websites for 2 hours."`
    let headline: String

    /// `"Ends ~4:30 PM (projected). You won’t be able to stop or shorten this."`
    let consequence: String

    static func describing(
        _ proposal: ActivationProposal,
        asOf now: Date,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> ActivationSummary {
        let websites = counted(proposal.websiteCount, "Website", "Websites")
        let duration = DurationChoice.text(for: proposal.duration)
        let endTime = formatter.text(for: proposal.projectedEndTime(asOf: now), asOf: now)
        return ActivationSummary(
            headline: ActivationCopy.confirmHeadline(websites: websites, duration: duration),
            consequence: "Ends \(endTime) (\(ProjectedEndTimeFormatter.projectedQualifier)). "
                + ActivationCopy.confirmConsequence
        )
    }
}
