import AppKit
import Foundation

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
    /// Where release notes open. Substituted in previews and tests; the
    /// shipping app hands them to the browser.
    var openReleaseNotes: (URL) -> Void = { NSWorkspace.shared.open($0) }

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
            openReleaseNotes(url)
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
