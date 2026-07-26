import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// `Wireframes - Dialogs.dc.html` §5, and the one sentence this ticket had to
/// change in it.
///
/// The wireframe says the update "will install automatically once the current
/// one ends". The ticket's scope says the opposite in the same breath — "no
/// auto-install mid-session surprise — user confirms" — and the two cannot both
/// be printed. Retreat asks, so the copy says Retreat asks. Everything else in
/// the dialog is the wireframe's: the title, the version, the reason, the End
/// Time, the release-notes affordance and the single dismissal.
@MainActor
struct UpdateCopyTests {
    private let update = StagedUpdate(version: "1.2")
    private let endTime = ProjectedEndTime(
        date: Date(timeIntervalSinceReferenceDate: 800_000_000))

    private func deferredNotice() -> DeferredUpdateNotice {
        UpdateCopy.deferralNotice(
            for: update,
            cause: .commitmentActive(endsAt: endTime),
            asOf: endTime.date.addingTimeInterval(-3600)
        )
    }

    @Test("The title is the wireframe's")
    func theTitleIsTheWireframes() {
        #expect(UpdateCopy.deferredTitle == "Update ready — installs after your Commitment")
        #expect(deferredNotice().title == UpdateCopy.deferredTitle)
    }

    /// The three things §5's body says: which version is on disk, that it is
    /// staged rather than installed, and when it stops waiting.
    @Test("The body names the version, the staging and the End Time")
    func theBodyNamesTheVersionTheStagingAndTheEndTime() {
        let body = deferredNotice().body
        let endTimeText = ProjectedEndTimeFormatter()
            .text(for: endTime, asOf: endTime.date.addingTimeInterval(-3600))

        #expect(body.contains("Retreat 1.2"))
        #expect(body.contains("downloaded and ready"))
        #expect(body.contains("Commitment"))
        #expect(body.contains(endTimeText))
    }

    /// The deviation, stated as a test so it cannot be quietly reverted to a
    /// promise Retreat does not keep.
    @Test("The body promises a prompt, not an automatic replacement")
    func theBodyPromisesAPromptRatherThanAnAutomaticInstall() {
        let body = deferredNotice().body

        #expect(body.range(of: "automatic", options: .caseInsensitive) == nil)
        #expect(body.range(of: "ask", options: .caseInsensitive) != nil)
    }

    /// One way out of the dialog, and it changes nothing — there is no
    /// "install now" here, because the whole point is that there cannot be.
    @Test("The dialog offers acknowledgement and release notes, and nothing else")
    func theDialogOffersOnlyAcknowledgementAndReleaseNotes() {
        #expect(UpdateCopy.acknowledge == "Got it")
        #expect(UpdateCopy.releaseNotes == "Release notes")

        for line in UpdateCopy.everyLine {
            for verb in ["install now", "install anyway", "restart now", "skip", "end early"] {
                #expect(
                    line.range(of: verb, options: .caseInsensitive) == nil,
                    "“\(line)” offers \(verb)"
                )
            }
        }
    }

    /// A release-notes affordance is offered only when there are notes to open.
    @Test("Release notes are offered only when the update names them")
    func releaseNotesAreOfferedOnlyWhenNamed() {
        let notes = URL(string: "https://github.com/redspringxyz/retreat/releases")!
        let withNotes = UpdateCopy.deferralNotice(
            for: StagedUpdate(version: "1.2", releaseNotesURL: notes),
            cause: .commitmentActive(endsAt: endTime),
            asOf: .now
        )
        #expect(withNotes.releaseNotesURL == notes)
        #expect(deferredNotice().releaseNotesURL == nil)
    }

    /// The post-expiry prompt: the Commitment has ended, and the person decides
    /// when Retreat restarts.
    @Test("The install prompt says the Commitment has ended and asks")
    func theInstallPromptSaysTheCommitmentHasEnded() {
        let prompt = UpdateCopy.installPrompt(for: update)

        #expect(prompt.title.contains("1.2"))
        #expect(prompt.body.contains("Commitment has ended"))
        #expect(prompt.confirmTitle == "Install and Restart")
        #expect(prompt.deferTitle == "Later")
    }

    /// Nothing the updater says may read as a way out of a Commitment. It is
    /// the one dialog that appears *because* a Commitment is running, and the
    /// only correct thing for it to do is wait.
    @Test("No line offers a way out of a Commitment")
    func noLineOffersAWayOutOfACommitment() {
        let forbidden = [
            "end your commitment", "cancel your commitment", "stop", "pause", "unblock",
            "override", "emergency", "bypass",
        ]

        for line in UpdateCopy.everyLine {
            for phrase in forbidden {
                #expect(
                    line.range(of: phrase, options: .caseInsensitive) == nil,
                    "“\(line)” offers \(phrase)"
                )
            }
        }
    }
}
