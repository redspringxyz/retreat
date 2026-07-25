import Foundation
import RetreatCore

/// What the person is told about a staged update, and the one dialog that is
/// allowed to appear because a Commitment is running.
struct DeferredUpdateNotice: Hashable, Sendable {
    let title: String
    let body: String

    /// The single way out of the dialog. There is deliberately no second
    /// button that installs anything.
    let acknowledgeTitle: String

    /// Offered only when the update names its notes.
    let releaseNotesTitle: String?
    let releaseNotesURL: URL?
}

/// The question asked once the Commitment has ended and the staged update can
/// finally be installed.
struct UpdateInstallPrompt: Hashable, Sendable {
    let title: String
    let body: String
    let confirmTitle: String
    let deferTitle: String
}

/// Every sentence the updater says, in one place, so the canonical-language
/// sweep and the "nothing here is a way out" sweeps can read all of it — the
/// same arrangement ``SettingsCopy`` uses.
///
/// **Sourced from `Wireframes - Dialogs.dc.html` §5, with one clause changed.**
/// The wireframe says the update "will install automatically once the current
/// one ends"; this ticket's scope says the opposite in the same breath — "no
/// auto-install mid-session surprise — user confirms". Retreat asks, so the
/// copy says Retreat asks. Everything else is the wireframe's: the title, the
/// version, the reason, the End Time, the release-notes affordance and the
/// single dismissal.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
enum UpdateCopy {
    // MARK: - Deferred during a Commitment

    static let deferredTitle = "Update ready — installs after your Commitment"

    static let acknowledge = "Got it"

    static let releaseNotes = "Release notes"

    /// The dialog for an update that is on disk and waiting.
    ///
    /// - Parameter asOf: the instant the End Time is projected from, so the
    ///   dialog can say "~4:30 PM" today and "~Fri 3:00 PM" when the wait
    ///   crosses a day.
    static func deferralNotice(
        for update: StagedUpdate,
        cause: UpdateDeferralCause,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> DeferredUpdateNotice {
        DeferredUpdateNotice(
            title: deferredTitle,
            body: body(for: update, cause: cause, asOf: now, formatter: formatter),
            acknowledgeTitle: acknowledge,
            releaseNotesTitle: update.releaseNotesURL == nil ? nil : releaseNotes,
            releaseNotesURL: update.releaseNotesURL
        )
    }

    private static func body(
        for update: StagedUpdate,
        cause: UpdateDeferralCause,
        asOf now: Date,
        formatter: ProjectedEndTimeFormatter
    ) -> String {
        switch cause {
        case .commitmentActive(let endsAt):
            let endTime = formatter.text(for: endsAt, asOf: now)
            return """
                Retreat \(update.version) is downloaded and staged. To keep your Commitment \
                intact, it installs once the current one ends (\(endTime)) — Retreat asks \
                before it restarts.
                """

        case .enforcementStateUnknown:
            // No End Time is named, because Retreat does not have one. Saying
            // "it installs after your Commitment" here would be a promise about
            // a Commitment nobody has confirmed exists (ui-spec §2 principle 2).
            return """
                Retreat \(update.version) is downloaded and staged. Retreat can’t confirm \
                whether a Commitment is running right now, so it replaces nothing yet. It \
                installs once Retreat can see that none is — and it asks before it restarts.
                """
        }
    }

    // MARK: - Once the Commitment has ended

    static func installPrompt(for update: StagedUpdate) -> UpdateInstallPrompt {
        UpdateInstallPrompt(
            title: "Install Retreat \(update.version)?",
            body: """
                Your Commitment has ended, so the staged update can be installed now. Retreat \
                will restart to finish.
                """,
            confirmTitle: "Install and Restart",
            deferTitle: "Later"
        )
    }

    // MARK: - The whole corpus

    /// Every line, in every cause. A sentence a sweep cannot read is a sentence
    /// nothing is checking.
    static var everyLine: [String] {
        let sample = StagedUpdate(version: "1.2")
        let endTime = ProjectedEndTime(date: Date.now.addingTimeInterval(90 * 60))
        let notices = [
            deferralNotice(for: sample, cause: .commitmentActive(endsAt: endTime)),
            deferralNotice(for: sample, cause: .enforcementStateUnknown),
        ]
        let prompt = installPrompt(for: sample)

        return notices.flatMap { [$0.title, $0.body] }
            + [acknowledge, releaseNotes]
            + [prompt.title, prompt.body, prompt.confirmTitle, prompt.deferTitle]
    }
}
