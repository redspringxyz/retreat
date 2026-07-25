import AppKit
import Foundation
import RetreatIPC

/// What quitting Retreat means right now.
enum QuitRuling: Hashable, Sendable {
    /// Nothing is running that quitting could be mistaken for ending. Quit
    /// proceeds without ceremony (story 54).
    case quitWithoutCeremony

    /// A Commitment is active. ADR 0013 permits quitting only after a
    /// confirmation that states what continues (story 57).
    case confirmEnforcementContinues
}

/// The rule behind the quit-during-a-Commitment dialog (ADR 0013, story 57).
///
/// It is a rule about *honesty*, not about resistance: quitting cannot weaken a
/// Commitment — the daemon holds it, and there is no word in the daemon's
/// vocabulary for stopping one — so the confirmation exists to make sure nobody
/// quits believing they have just ended something. That is why an unknown state
/// quits silently: the dialog's content is a promise about a running
/// Commitment, and Retreat does not make promises about state it has not been
/// told (ui-spec §2).
enum QuitRetreat {
    static func ruling(for status: DaemonStatus?) -> QuitRuling {
        guard let status, status.isActive else { return .quitWithoutCeremony }
        return .confirmEnforcementContinues
    }
}

/// The Dialogs wireframe's first dialog, word for word.
enum QuitCopy {
    static let title = "Quit Retreat?"

    /// Says the two things ADR 0013 requires: enforcement runs to the End Time
    /// whatever happens to the app, and reopening brings the status back.
    static let body = """
        Your Commitment keeps running. Blocking continues until the End Time \
        even with Retreat closed, logged out, or after a restart. Reopen any \
        time to see status.
        """

    static let keepOpen = "Keep Open"
    static let quit = "Quit Retreat"
}

/// The app's termination policy.
///
/// Everything decidable lives in ``terminationReply()``, which takes no
/// `NSApplication` and can therefore be tested; ``applicationShouldTerminate(_:)``
/// is the adapter AppKit calls.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
final class RetreatAppDelegate: NSObject, NSApplicationDelegate {
    /// The daemon's last word, as the window heard it. Wired by the scene;
    /// `nil` until something has been heard, which quits without ceremony.
    var currentStatus: @MainActor () -> DaemonStatus? = { nil }

    /// Puts the confirmation on screen and answers whether to quit. Substituted
    /// in tests; there is no other way to keep a modal out of a test process.
    var confirmQuit: @MainActor () -> Bool = QuitRetreat.runConfirmationAlert

    func applicationShouldTerminate(
        _ application: NSApplication
    ) -> NSApplication.TerminateReply {
        terminationReply()
    }

    /// Whether to quit, and what has to happen first.
    ///
    /// There is nothing here that could touch a Commitment. Both branches end
    /// in the process going away or staying, and the daemon's arming rule
    /// treats those identically while a Commitment is active.
    func terminationReply() -> NSApplication.TerminateReply {
        switch QuitRetreat.ruling(for: currentStatus()) {
        case .quitWithoutCeremony:
            return .terminateNow
        case .confirmEnforcementContinues:
            return confirmQuit() ? .terminateNow : .terminateCancel
        }
    }
}

extension QuitRetreat {
    /// The real confirmation. Modal and synchronous, because
    /// `applicationShouldTerminate(_:)` has to answer in place, and an
    /// asynchronous quit dialog is a quit that can be raced.
    @MainActor
    static func runConfirmationAlert() -> Bool {
        let alert = NSAlert()
        alert.messageText = QuitCopy.title
        alert.informativeText = QuitCopy.body
        // "Keep Open" first, so it is the default button and Return keeps
        // Retreat where it is. Quitting during a Commitment is the deliberate
        // choice, not the reflex one.
        alert.addButton(withTitle: QuitCopy.keepOpen)
        alert.addButton(withTitle: QuitCopy.quit)
        return alert.runModal() == .alertSecondButtonReturn
    }
}
