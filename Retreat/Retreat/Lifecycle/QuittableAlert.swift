import AppKit
import SwiftUI

/// Presents a SwiftUI alert that cannot stand in the way of quitting Retreat —
/// or of logging out.
///
/// A SwiftUI `.alert` is a sheet. On macOS 15 it lands as an `_NSAlertPanel`
/// with `isSheet == true` and — unlike the panel of an `NSAlert` presented by
/// hand, which arrives with the flag already clear — with
/// `preventsApplicationTerminationWhenModal` set to `true`. So the two naming
/// prompts in ``GroupSidebar`` carried exactly the veto that sheets carried
/// before ``SwiftUICore/View/quittableSheet(item:content:)``: with **New Group**
/// open, `quit app id "com.redspring.Retreat"` came back `User canceled. (-128)`
/// and ``RetreatAppDelegate/applicationShouldTerminate(_:)`` was never called
/// (issue #57, reproduced; the same fingerprint as issue #55, defect 8). Logout,
/// restart and shutdown deliver that same event, so a Mac with a naming prompt
/// open would have silently cancelled its owner's logout — what ADR 0013 and
/// story 59 forbid.
///
/// **Why the sheet fix could not simply be reused.** `.alert`'s content builder
/// takes buttons, so there is nowhere *inside* an alert to put the zero-sized
/// view that ``SwiftUICore/View/permitsApplicationTermination()`` relies on. The
/// alert's panel has to be answered for from outside — from the window it
/// attaches itself to, which is the window the presenting view is already in.
///
/// Which window's flag AppKit actually reads was settled by experiment rather
/// than assumed: with a sheet up, clearing the flag on the *parent* changes
/// nothing and clearing it on the *sheet* is what lets the quit through. The
/// sheet is the window in the modal session, so the sheet is the window answered
/// here — and ``QuittableAlertTests`` pins that, so a later tidy-up that clears
/// the parent instead cannot quietly put the veto back.
///
/// Both naming prompts go through this rather than through `.alert(…)` directly,
/// so the rule is structural the way the sheet rule is: `grep '\.alert('`
/// finding nothing outside this file is the check. And as with sheets, it
/// changes only who *decides* — the decision lands where it belongs, in
/// ``RetreatAppDelegate/terminationReply()`` and ``QuitRetreat/ruling(for:cause:)``,
/// which still raise story 57's confirmation when a Commitment is running.
extension View {
    /// An alert with a message, presented so that quitting stays possible while
    /// it is open.
    func quittableAlert<Actions: View, Message: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> Actions,
        @ViewBuilder message: () -> Message
    ) -> some View {
        alert(title, isPresented: isPresented, actions: actions, message: message)
            .permitsApplicationTerminationFromItsSheets(whileOpen: isPresented.wrappedValue)
    }

    /// An alert whose title says all of it.
    func quittableAlert<Actions: View>(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        alert(title, isPresented: isPresented, actions: actions)
            .permitsApplicationTerminationFromItsSheets(whileOpen: isPresented.wrappedValue)
    }

    /// Clears the veto over termination on every sheet this view's host window
    /// takes.
    ///
    /// In the background, and zero-sized, so it cannot move a pixel of the view
    /// it is fixing.
    ///
    /// It does not replace ``SwiftUICore/View/quittableSheet(item:content:)``. A
    /// sheet presented from a window this view is not in — onboarding, the
    /// activation flow — is out of its reach, and a sheet's own content is the
    /// one thing that is always inside the window needing the answer.
    ///
    /// - Parameter whileOpen: whether the thing being answered for is on screen.
    ///   Passed rather than ignored because it is what makes SwiftUI update the
    ///   view at the moment the alert opens; see
    ///   ``TerminationPermittingSheetParent/isOpen``.
    func permitsApplicationTerminationFromItsSheets(whileOpen: Bool) -> some View {
        background {
            TerminationPermittingSheetParent(isOpen: whileOpen)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// The AppKit behind
/// ``SwiftUICore/View/permitsApplicationTerminationFromItsSheets(whileOpen:)``.
///
/// A view rather than a window lookup at presentation time, because SwiftUI owns
/// the alert and does not hand its panel over: being in the *presenting* window
/// is how this reaches the panel at all.
struct TerminationPermittingSheetParent: NSViewRepresentable {
    /// Whether the alert is open.
    ///
    /// **Never read for its value — it is read for its changing.** SwiftUI calls
    /// ``updateNSView(_:context:)`` when a representable's stored properties
    /// differ from last time, so carrying the presentation flag is what turns
    /// "the alert just opened" into a call. AppKit's own
    /// `NSWindow.willBeginSheetNotification` was the first candidate and is not
    /// used: it arrives before the sheet is attached, and it is not posted at all
    /// for a window that is not on screen, which would put the mechanism beyond
    /// the reach of a test that does not seize the display.
    let isOpen: Bool

    func makeNSView(context: Context) -> TerminationPermittingSheetParentView {
        TerminationPermittingSheetParentView()
    }

    func updateNSView(_ view: TerminationPermittingSheetParentView, context: Context) {
        view.permitApplicationTerminationFromSheetsThroughNextTurn()
    }
}

/// The view that does it. Named and non-private so a test can put it in a real
/// window and check that the window's sheets stopped vetoing.
///
/// `@MainActor` is stated rather than inherited, here as everywhere in this
/// target, because the toolchain that honours the project's default isolation is
/// newer than the one CI builds with.
@MainActor
final class TerminationPermittingSheetParentView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        permitApplicationTerminationFromSheetsThroughNextTurn()
    }

    /// The sweep, now and once more after a turn of the run loop.
    ///
    /// The second pass is the load-bearing one: SwiftUI updates this view around
    /// the same moment it puts the alert up, and the panel is not attached to the
    /// window yet when it does. A turn later it is — and that is still long
    /// before anyone can ask to quit, because the flag is read when `terminate:`
    /// arrives, not when the alert opens.
    func permitApplicationTerminationFromSheetsThroughNextTurn() {
        permitApplicationTerminationFromSheets()
        Task { @MainActor in
            self.permitApplicationTerminationFromSheets()
        }
    }

    /// The one line of AppKit, applied to this window's sheets and to nothing
    /// else.
    ///
    /// An app-modal `NSAlert` — the quit confirmation, the uninstall dialogs, the
    /// update notices — is no window's sheet, so `sheetParent` never names this
    /// window and those dialogs go on blocking termination while they are up,
    /// which is what they are for.
    ///
    /// The sheets are found by asking each window who its parent is, rather than
    /// by reading `window.sheets`: a sheet begun on a window that is not on
    /// screen yet is *queued*, absent from `sheets` until the parent appears,
    /// while `sheetParent` is set the moment it is begun. Both are the same set
    /// in the running app; only this one is also the same set in a test that does
    /// not seize the display.
    func permitApplicationTerminationFromSheets() {
        guard let window else { return }
        for sheet in NSApp.windows where sheet.sheetParent === window {
            sheet.preventsApplicationTerminationWhenModal = false
        }
    }
}
