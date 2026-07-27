import Foundation
import RetreatCore
import RetreatIPC

/// Every load-bearing sentence the active-Commitment surfaces say, in one place
/// so the canonical-language sweep can read all of it.
///
/// Two rules shape the tone (ux-overhaul wireframes). The user chose this, so
/// nothing here congratulates, warns or scolds. And each fact is said once, at
/// the moment it matters: the one-way reminder lives inside each sheet at the
/// point of action, "Started" and the 24-hour boundary live in the Extend
/// dialog, and "Scope" and "End Time" never reach the surface.
enum ActiveCommitmentCopy {
    // MARK: - Header

    static let healthyBadge = "Active"

    /// The line beside the countdown: `"remaining · ends around 4:30 PM"`.
    static func remainingDetail(ends endTime: String) -> String {
        "remaining · ends \(endTime)"
    }

    /// The powered-off explanation, shown once when a projection has moved
    /// later (ADR 0015, story 46).
    static let projectionMovedLaterTitle = "The end moved later."
    static let projectionMovedLaterBody =
        "Your Mac was powered off for a while, and powered-off time doesn’t count toward a "
        + "Commitment. The remaining duration is unchanged — it just lands later on the clock."
    static let dismissTitle = "Got it"

    /// `"+2 more"` beside the first run of chips.
    static func moreDomains(_ count: Int) -> String { "+\(count) more" }
    static let showLess = "Show less"

    // MARK: - The two verbs

    static let addWebsitesButton = "Add Websites…"
    static let extendButton = "Extend…"

    static let addWebsitesAccessibilityHint = "Block more websites until this Commitment ends."
    static let extendAccessibilityHint = "Move the end later — never earlier."

    // MARK: - Add Websites sheet

    static let addWebsitesTitle = "Add Websites"
    static let addWebsitesCollectionHeading = "From your collection"
    static let addWebsitesGroupsHeading = "Groups"
    static let addWebsitesStagedHeading = "Will be blocked"
    static let addWebsitesConfirm = "Add"
    static let addWebsitesEmptyCollection =
        "Every website in your collection is already blocked — enter a new one to add it."
    static let typedWebsitePrompt = "Add a website — reddit.com, or paste a link"
    static let typedWebsiteAdd = "Add"
    static let typedWebsiteAlsoSaved = "A website you enter here is also saved to your collection."
    static let nothingNewChosen = "Choose at least one website that isn’t already blocked."

    static func alreadyBlocked(_ domain: Domain) -> String {
        "\(domain.name) is already blocked."
    }

    /// The one-way reminder, said once inside each sheet at the point of
    /// action (ux-overhaul wireframes).
    static let oneWayReminder =
        "One-way: what you add stays blocked until the Commitment ends."

    // MARK: - Extend dialog

    static let extendTitle = "Extend this Commitment"

    /// The boundary shown as a fact line, not narrated: `"Started at 9:14 AM ·
    /// can run until Tue 9:14 AM at most."` Both are facts, so neither says
    /// "around" (ADR 0004).
    static func extendLead(started: String, boundary: String) -> String {
        "Started at \(started) · can run until \(boundary) at most."
    }

    /// `"New end: around 5:30 PM"` — assembled in the view beside the bold time.
    static let extendNewEndPrefix = "New end:"
    static let extendConfirm = "Extend"

    /// At the limit, the button row is replaced by this one sentence.
    static let boundaryReached = "This Commitment already runs to its 24-hour limit."

    /// `"+15m"`, `"+1h"`, `"+1h 30m"` — compact, like the wireframe's row.
    static func extensionOptionTitle(minutes: Int) -> String {
        guard minutes >= 60 else { return "+\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "+\(hours)h" : "+\(hours)h \(rest)m"
    }

    // MARK: - Expiry

    static let expiredTitle = "Your Commitment ended."
    static let expiredBody = "Those websites are available again."
    static let expiredDone = "Done"

    // MARK: - Problems

    /// What to say when the authority refuses. Every one of these leaves the
    /// Commitment exactly as it was — a refused strengthening is not a
    /// weakening (ADR 0004) — and each says so in the user's world, not the
    /// app's ("Your Commitment is unaffected", never a component name).
    static func problem(for error: DaemonError) -> String {
        switch error {
        case .strengtheningAddsNoWebsites:
            "Those websites are already blocked."
        case .extensionDoesNotStrengthen:
            "That end isn’t later than the one running now. A Commitment can only grow."
        case .extensionExceedsActivationBoundary:
            "That’s past 24 hours from when this Commitment started, which is as far as a "
                + "Commitment can run."
        case .noActiveCommitment:
            "No Commitment is running now."
        case .daemonUnavailable:
            // Deliberately *not* narrowed the way onboarding and the activation
            // refusal are (issue #79). The recovery that clears a background
            // item which never starts is the uninstall cycle, and the uninstall
            // is refused while a Commitment is running (ADR 0001, story 61) —
            // so naming it here would be pointing at a door Retreat holds shut.
            "Retreat couldn’t make that change. Your Commitment is unaffected — try again in "
                + "a moment."
        case .daemonDidNotAnswer:
            "Retreat asked and nothing answered. Your Commitment is unaffected — try again "
                + "in a moment."
        default:
            "Retreat couldn’t make that change. Your Commitment is still running as it was — "
                + "try again in a moment."
        }
    }
}

/// `"1:12:04"` while an hour or more is left, `"12:04"` below that.
///
/// The remaining *duration* is the firm number a Commitment is actually made of
/// (ADR 0015), so it is rendered plainly, to the second, with no hedge —
/// the hedge belongs to the projected end alone.
enum RemainingDurationText {
    static func text(for seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }

    /// The same duration in words, for VoiceOver and for the menu bar, where a
    /// colon-separated clock reads badly.
    ///
    /// Rounded *down* to the minute, unlike a chosen duration, which rounds to
    /// nearest: a Commitment with fifty seconds left has "0 minutes remaining",
    /// not a minute it does not have.
    static func spoken(for seconds: TimeInterval) -> String {
        durationProse(minutes: Int(max(0, seconds).rounded(.down)) / 60) + " remaining"
    }

    /// `"1:43"`, `"43m"` — the number printed beside the menu bar glyph.
    ///
    /// No seconds, deliberately. A menu bar item that re-rendered every second
    /// would twitch in the corner of the screen for the whole length of a
    /// Commitment, and its width would jitter as the digits changed. The window
    /// prints the second hand; the menu bar prints the size of what is left.
    ///
    /// Rounded *down*, like ``spoken(for:)``, so the menu bar never shows a
    /// minute the Commitment does not have.
    static func compact(for seconds: TimeInterval) -> String {
        let totalMinutes = Int(max(0, seconds).rounded(.down)) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? String(format: "%d:%02d", hours, minutes) : "\(minutes)m"
    }
}
