import AppKit
import SwiftUI
import Testing

@testable import Retreat

/// An open sheet must not stand between someone and quitting Retreat — or between
/// them and logging out (issue #55, defect 8).
///
/// A SwiftUI sheet runs window-modal, and AppKit lets a window in a modal session
/// veto `terminate:` before the delegate is consulted, so ⌘Q was refused with
/// `-128` and ``RetreatAppDelegate/applicationShouldTerminate(_:)`` never ran.
/// Logout and shutdown deliver the same event, which makes it a story 59 problem
/// rather than an inconvenience: a Mac with a Retreat sheet open would have
/// silently cancelled its owner's logout.
///
/// **What is checked here, and what is not.** The one line of AppKit that clears
/// the veto is checked, on a real window, by putting the view in it — that is the
/// mechanism, and it is the part that could be broken by a rename or a refactor.
/// What cannot be checked from a test process is the composed thing: whether every
/// sheet in the running app carries it. Two things stand in for that — the sheets
/// all go through ``SwiftUICore/View/quittableSheet(item:content:)`` so that
/// `.sheet(` appearing anywhere else is the tell, and the manual case in
/// `docs/enforcement/lifecycle.md`.
///
/// What the *ruling* then is stays where it was, and `QuitDuringCommitmentTests`
/// is where that is pinned: this changes who decides, not what is decided.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct QuittableSheetTests {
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

    @Test("A sheet carrying the view stops its window refusing the quit")
    func theViewClearsTheVeto() throws {
        let window = window()
        let content = try #require(window.contentView)

        content.addSubview(TerminationPermittingView())

        #expect(!window.preventsApplicationTerminationWhenModal)
    }

    /// It has to happen on the way *into* a window, because SwiftUI owns the
    /// sheet's window and hands it over at no other moment.
    @Test("The window is answered about as soon as the view lands in one")
    func theVetoIsClearedOnMovingToAWindow() throws {
        let view = TerminationPermittingView()
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        container.addSubview(view)

        let window = self.window()
        #expect(window.preventsApplicationTerminationWhenModal)

        // The container joins the window with the view already inside it — the
        // order a sheet's content is actually built in.
        try #require(window.contentView).addSubview(container)

        #expect(!window.preventsApplicationTerminationWhenModal)
    }
}
