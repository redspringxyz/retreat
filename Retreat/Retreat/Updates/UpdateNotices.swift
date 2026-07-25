import AppKit
import Foundation

/// How the two update dialogs reach a screen.
///
/// A seam for the same reason ``RetreatAppDelegate/confirmQuit`` is one: a
/// modal cannot be put in front of a test process, and a rule that can only be
/// checked by looking at it is a rule nothing is checking.
@MainActor
protocol UpdateNoticePresenting {
    /// The Dialogs wireframe's §5 notice: an update is staged and waiting.
    func show(_ notice: DeferredUpdateNotice)

    /// The post-expiry question. Synchronous, because the answer decides
    /// whether the very next line replaces the running app.
    func confirmInstallation(_ prompt: UpdateInstallPrompt) -> Bool
}

/// The real update dialogs (`Wireframes - Dialogs.dc.html` §5).
///
/// `NSAlert` rather than a SwiftUI sheet, because neither dialog has a window
/// to belong to: an update can be staged while Retreat is running with every
/// window closed and only the menu bar extra on screen, and a Commitment can
/// end in the same state. A sheet would wait for a window that may never open;
/// this appears where the person is.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct UpdateNotices: UpdateNoticePresenting {
    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated init() {}

    func show(_ notice: DeferredUpdateNotice) {
        let alert = NSAlert()
        alert.messageText = notice.title
        alert.informativeText = notice.body
        alert.addButton(withTitle: notice.acknowledgeTitle)
        if let releaseNotesTitle = notice.releaseNotesTitle {
            alert.addButton(withTitle: releaseNotesTitle)
        }

        if alert.runModal() == .alertSecondButtonReturn, let url = notice.releaseNotesURL {
            NSWorkspace.shared.open(url)
        }
    }

    func confirmInstallation(_ prompt: UpdateInstallPrompt) -> Bool {
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.body
        alert.addButton(withTitle: prompt.confirmTitle)
        alert.addButton(withTitle: prompt.deferTitle)

        // Installing means quitting and relaunching the app someone may be in
        // the middle of using, so Return does not do it: the default button is
        // "Later" and installing is the deliberate press.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"

        return alert.runModal() == .alertFirstButtonReturn
    }
}
