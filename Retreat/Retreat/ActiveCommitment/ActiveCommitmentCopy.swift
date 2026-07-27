import Foundation
import RetreatCore
import RetreatIPC

/// Every load-bearing sentence the active-Commitment surfaces say, in one place
/// so the canonical-language sweep can read all of it (ui-spec §3).
///
/// Two rules shape the tone. The user chose this, so nothing here congratulates,
/// warns or scolds (ui-spec §2 principle 5). And every strengthen dialog states
/// the same truth in the same words: what you add stays until the End Time.
enum ActiveCommitmentCopy {
    // MARK: - Status card

    static let healthyBadge = "Active"
    static let healthyDetail = "Blocking verified."

    // The Degraded slot's words live in `DegradedCopy`, because Degraded is not
    // only a state of a Commitment: the same treatment has to cover a Mac that
    // failed open with nothing running (ADR 0018, ticket 0011).

    static let remainingHeading = "Remaining"
    static let endTimeHeading = "Projected End Time"
    static let scopeHeading = "Scope — Websites that are blocked"
    static let startedHeading = "Started"
    static let boundaryHeading = "Can be extended until"
    static let boundaryReachedShort = "Already at the 24-hour limit"

    static let strengthenHeading = "Strengthen"
    static let strengthenSubtitle =
        "The only three things you can do to a running Commitment. Each one is one-way until "
        + "the End Time."

    /// The powered-off explanation, shown once when a projection has moved
    /// later (ADR 0015, story 46).
    static let projectionMovedLaterTitle = "The End Time moved later."
    static let projectionMovedLaterBody =
        "Your Mac was powered off for a while, and powered-off time doesn’t count toward a "
        + "Commitment. The remaining duration is unchanged — it just lands later on the clock."
    static let dismissTitle = "Got it"

    static let scopeShowAll = "Show the whole Scope"
    static let scopeShowLess = "Show less"

    // MARK: - Strengthen chooser

    static let strengthenWindowTitle = "Strengthen your Commitment"
    static let strengthenChooserTitle = "What would you like to add?"
    /// Why a start entry point landed here instead (ADR 0006, story 30).
    static let strengthenChooserSubtitle =
        "A Commitment is already running, and Retreat keeps one at a time. Anything you choose "
        + "here strengthens the Commitment you already have."

    /// The one sentence every strengthen confirmation states (ADR 0005).
    static let irreversibleUntilEndTime =
        "This is one-way: what you add stays in Scope until the End Time. You can’t take it "
        + "back out, and you can’t stop the Commitment early."

    // MARK: - Add Websites

    static let addWebsitesTitle = "Add Websites"
    static let addWebsitesSubtitle =
        "Choose Websites from your collection, or enter one that isn’t in it yet."
    static let addWebsitesCollectionHeading = "In your collection"
    static let addWebsitesStagedHeading = "Will be added to your Scope"
    static let addWebsitesConfirm = "Add to Scope"
    static let addWebsitesEmptyCollection =
        "Every Website in your collection is already in Scope. Enter another one to add it."
    static let typedWebsitePrompt = "A domain, URL, or www. address"
    static let typedWebsiteAdd = "Add"
    static let typedWebsiteAlsoSaved =
        "A Website you enter here is also saved to your collection, so you can reuse it in "
        + "future Commitments."
    static let nothingNewChosen = "Choose at least one Website that isn’t already in Scope."

    static func alreadyInScope(_ domain: Domain) -> String {
        "\(domain.name) is already in Scope."
    }

    // MARK: - Add Groups

    static let addGroupsTitle = "Add Groups"
    static let addGroupsSubtitle =
        "Groups resolve to concrete Websites at this moment, so later edits to your collection "
        + "still can’t change what’s running."
    static let addGroupsNewHeading = "Will be added to your Scope"
    static let addGroupsAlreadyHeading = "Already in Scope"
    static let addGroupsConfirm = "Add to Scope"
    static let addGroupsNothingNew =
        "Everywhere those Groups reach is already in Scope. Choose another Group."

    // MARK: - Extend End Time

    static let extendTitle = "Extend the End Time"
    static let extendSubtitle =
        "Later only, and only within 24 hours of when this Commitment started."
    static let extendNewEndTimeHeading = "New projected End Time"
    static let extendConfirm = "Extend End Time"
    static let extendAmountHeading = "How much to add"
    static let extendChooseAmount = "Choose how much to add."

    /// Why extension is unavailable, shown in place of the control rather than
    /// the control quietly vanishing (ui-spec §9, ADR 0004).
    static func boundaryReached(latestPermittedEndTime: String) -> String {
        "This Commitment is already set to run to the 24-hour limit from when it started "
        + "(\(latestPermittedEndTime)), so there’s no more End Time to add."
    }

    static func extensionOptionTitle(minutes: Int) -> String {
        minutes < 60
            ? "+\(counted(minutes, "minute", "minutes"))"
            : "+\(DurationChoice.text(for: CommitmentDuration.minutes(Double(minutes))!))"
    }

    // MARK: - Expiry

    static let expiredTitle = "Your Commitment has ended."
    static let expiredBody = "Those Websites are available again."
    static let expiredDone = "Done"

    // MARK: - Problems

    /// What to say when the authority refuses. Every one of these leaves the
    /// Commitment exactly as it was — a refused strengthening is not a
    /// weakening (ADR 0004).
    static func problem(for error: DaemonError) -> String {
        switch error {
        case .strengtheningAddsNoWebsites:
            "Every Website you chose is already in Scope, so nothing changed."
        case .extensionDoesNotStrengthen:
            "That End Time isn’t later than the one running now. A Commitment can only be "
                + "made stricter."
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
            // What is true and useful is unchanged: nothing was weakened.
            "Retreat couldn’t reach the part of it that holds your Commitment. Nothing changed "
                + "— your Commitment is still running. Try again in a moment."
        case .daemonDidNotAnswer:
            "The part of Retreat that holds your Commitment didn’t answer. Nothing changed — "
                + "your Commitment is still running. Try again in a moment."
        default:
            "Retreat couldn’t make that change. Nothing changed — your Commitment is still "
                + "running as it was."
        }
    }
}

/// `"1:12:04"` while an hour or more is left, `"12:04"` below that.
///
/// The remaining *duration* is the firm number a Commitment is actually made of
/// (ADR 0015), so it is rendered plainly, to the second, with no tilde and no
/// qualifier — everything the projected End Time carries and this does not.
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

    /// The same duration in words, for VoiceOver and for the menu bar (ticket
    /// 0013), where a colon-separated clock reads badly.
    ///
    /// Rounded *down* to the minute, unlike a chosen duration, which rounds to
    /// nearest: a Commitment with fifty seconds left has "0 minutes remaining",
    /// not a minute it does not have.
    static func spoken(for seconds: TimeInterval) -> String {
        durationProse(minutes: Int(max(0, seconds).rounded(.down)) / 60) + " remaining"
    }

    /// `"1:43"`, `"43m"` — the number printed beside the menu bar glyph
    /// (Hard States D2, "solid + time").
    ///
    /// No seconds, deliberately. A menu bar item that re-rendered every second
    /// would twitch in the corner of the screen for the whole length of a
    /// Commitment, and its width would jitter as the digits changed — which is
    /// the opposite of the calm this product is going for (ui-spec §2
    /// principle 5). The window prints the second hand; the menu bar prints the
    /// size of what is left.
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
