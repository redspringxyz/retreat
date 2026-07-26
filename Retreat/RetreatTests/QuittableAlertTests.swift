import AppKit
import SwiftUI
import Testing

@testable import Retreat

/// An open naming prompt must not stand between someone and quitting Retreat —
/// or between them and logging out (issue #57).
///
/// A SwiftUI `.alert` is a sheet: it lands as an `_NSAlertPanel` with
/// `isSheet == true` and, unlike the panel of a hand-presented `NSAlert`, with
/// `preventsApplicationTerminationWhenModal` still `true`. So the **New Group**
/// and **Rename Group** prompts carried the veto issue #55's defect 8 was about,
/// one layer further out: `quit app id "com.redspring.Retreat"` came back
/// `User canceled. (-128)` and ``RetreatAppDelegate/applicationShouldTerminate(_:)``
/// never ran. Logout and shutdown deliver the same event, which makes it a story
/// 59 problem rather than an inconvenience.
///
/// **What is checked here, and what is not.** The one line of AppKit that clears
/// the veto is checked on real windows — a real sheet begun on a real parent,
/// both in the order where the sheet is there first and in the order where it
/// arrives a turn later, which is the order SwiftUI actually presents in. Two
/// boundaries are checked with it, because they are what keeps this from being a
/// blunt instrument: the presenting window keeps its own veto, and a window that
/// is nobody's sheet is left alone — which is why the app-modal `NSAlert`
/// dialogs that deliberately block termination stay out of reach.
///
/// What cannot be checked from a test process is the composed thing: that
/// SwiftUI's alert really is one of the sheets this sweeps, and that both prompts
/// carry the view. Two things stand in for that — both prompts go through
/// ``SwiftUICore/View/quittableAlert(_:isPresented:actions:)`` so that `.alert(`
/// appearing anywhere else is the tell, and case 13 of
/// `docs/enforcement/lifecycle.md`, which names them and records the quit that
/// was driven by hand.
///
/// What the *ruling* then is stays where it was, and `QuitDuringCommitmentTests`
/// is where that is pinned: this changes who decides, not what is decided.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct QuittableAlertTests {
    func window() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
    }

    /// The default this exists to change. If AppKit ever stops vetoing on its
    /// own, this is the test that says the fix is no longer load-bearing.
    @Test("AppKit's default is to let a modal window refuse a quit")
    func appKitVetoesByDefault() {
        #expect(window().preventsApplicationTerminationWhenModal)
    }

    @Test("A sheet on the window the view is in stops refusing the quit")
    func theSheetIsPermitted() throws {
        let parent = window()
        let sheet = window()
        parent.beginSheet(sheet, completionHandler: nil)

        try #require(parent.contentView).addSubview(TerminationPermittingSheetParentView())

        #expect(!sheet.preventsApplicationTerminationWhenModal)
        parent.endSheet(sheet)
    }

    /// The order that actually happens. SwiftUI updates the presenting view's
    /// background around the moment it puts the alert up, and the panel is not
    /// attached to the window yet when it does — so the answer has to be given
    /// again a turn later, and this is the test of that second pass.
    @Test("A sheet that lands a turn later is answered for too")
    func aSheetArrivingNextTurnIsPermitted() async throws {
        let parent = window()
        let view = TerminationPermittingSheetParentView()
        try #require(parent.contentView).addSubview(view)

        view.permitApplicationTerminationFromSheetsThroughNextTurn()
        let sheet = window()
        parent.beginSheet(sheet, completionHandler: nil)

        try await pollUntil { !sheet.preventsApplicationTerminationWhenModal }
        parent.endSheet(sheet)
    }

    /// The line between this and the dialogs that are *supposed* to block. An
    /// app-modal `NSAlert` — the quit confirmation, the uninstall dialogs, the
    /// update notices — is no window's sheet, so nothing here can reach it.
    @Test("A window that is nobody's sheet keeps its veto")
    func aWindowThatIsNobodysSheetIsUntouched() throws {
        let parent = window()
        let sheet = window()
        let unrelated = window()
        parent.beginSheet(sheet, completionHandler: nil)

        try #require(parent.contentView).addSubview(TerminationPermittingSheetParentView())

        #expect(!sheet.preventsApplicationTerminationWhenModal)
        #expect(unrelated.preventsApplicationTerminationWhenModal)
        parent.endSheet(sheet)
    }

    /// Which window's flag AppKit reads was settled by experiment: with a sheet
    /// up, clearing it on the parent changes nothing and clearing it on the sheet
    /// is what lets the quit through. So the parent keeping its own default is
    /// not an oversight, and a refactor that "tidies" this by clearing the parent
    /// instead would put the veto straight back.
    @Test("The presenting window keeps its own default — the sheet is the one that counts")
    func theParentIsLeftAsItWas() throws {
        let parent = window()
        let sheet = window()
        parent.beginSheet(sheet, completionHandler: nil)

        try #require(parent.contentView).addSubview(TerminationPermittingSheetParentView())

        #expect(!sheet.preventsApplicationTerminationWhenModal)
        #expect(parent.preventsApplicationTerminationWhenModal)
        parent.endSheet(sheet)
    }
}
