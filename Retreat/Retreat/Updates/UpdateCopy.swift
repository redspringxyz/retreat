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
/// The register is the redesign's (ux-overhaul wireframes, Dialogs): the title
/// no longer promises an automatic install the body walks back, and the
/// deferral is two sentences, not a paragraph.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
enum UpdateCopy {
    // MARK: - Deferred during a Commitment

    static let deferredTitle = "Update ready"

    static let acknowledge = "OK"

    static let releaseNotes = "Release Notes"

    /// The dialog for an update that is on disk and waiting.
    ///
    /// - Parameter asOf: the instant the end is projected from, so the dialog
    ///   can say "around 4:30 PM" today and "around Fri 3:00 PM" when the wait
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
                Retreat \(update.version) will install after your Commitment ends \
                (\(endTime)). Retreat asks before restarting.
                """

        case .enforcementStateUnknown:
            // No end is named, because Retreat does not have one. Saying "it
            // installs after your Commitment" here would be a promise about a
            // Commitment nobody has confirmed exists.
            return """
                Retreat \(update.version) is downloaded and set aside. Retreat can’t confirm \
                whether a Commitment is running right now, so it installs once it can see \
                that none is — and it asks before restarting.
                """
        }
    }

    // MARK: - The install offer

    /// The question before anything is replaced.
    ///
    /// - Parameter cause: what the update was waiting on, or `nil` when it
    ///   never waited — an update staged with nothing running. "Your
    ///   Commitment ended" is only said to someone whose Commitment the update
    ///   actually waited out; an update that arrived on an idle Mac is just
    ///   ready.
    static func installPrompt(
        for update: StagedUpdate,
        after cause: UpdateDeferralCause? = nil
    ) -> UpdateInstallPrompt {
        let body =
            switch cause {
            case .commitmentActive:
                "Your Commitment ended, so the update can go ahead. Retreat will "
                    + "restart to finish."
            case .enforcementStateUnknown, nil:
                "The update is downloaded and ready. Retreat will restart to finish."
            }
        return UpdateInstallPrompt(
            title: "Install Retreat \(update.version)?",
            body: body,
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
        let prompts = [
            installPrompt(for: sample, after: .commitmentActive(endsAt: endTime)),
            installPrompt(for: sample),
        ]

        return notices.flatMap { [$0.title, $0.body] }
            + [acknowledge, releaseNotes]
            + prompts.flatMap { [$0.title, $0.body, $0.confirmTitle, $0.deferTitle] }
    }
}
