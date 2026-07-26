import AppKit
import SwiftUI

/// Presents a sheet that cannot stand in the way of quitting Retreat — or of
/// logging out.
///
/// A SwiftUI `.sheet` runs window-modal, and AppKit gives a window in a modal
/// session a veto over `terminate:`: `NSWindow.preventsApplicationTerminationWhenModal`
/// defaults to `true`. So with any sheet open, ⌘Q and the quit Apple event were
/// refused with `-128` before ``RetreatAppDelegate/applicationShouldTerminate(_:)``
/// was ever consulted (issue #55, defect 8). Retreat's quit policy was fine and
/// simply never reached.
///
/// Which makes it worse than an inconvenience. Logout, restart and shutdown
/// deliver the same `terminate:`, so a Mac with a Retreat sheet open would have
/// silently cancelled its owner's logout — exactly what ADR 0013 and story 59
/// forbid, and the same rule that already keeps Retreat's *alerts* out of the
/// system's lifecycle.
///
/// Every sheet in the app is presented through this rather than through
/// `.sheet(…)` directly, so the rule is structural: `grep '\.sheet('` finding
/// nothing outside this file is the check. It changes only who *decides* — the
/// decision itself lands where it belongs, in
/// ``RetreatAppDelegate/terminationReply()`` and ``QuitRetreat/ruling(for:cause:)``,
/// which still raise story 57's confirmation when a Commitment is running.
extension View {
    /// A sheet bound to an optional item, presented so that quitting stays
    /// possible while it is open.
    func quittableSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item) { value in
            content(value).permitsApplicationTermination()
        }
    }

    /// A sheet bound to a flag, presented so that quitting stays possible while
    /// it is open.
    func quittableSheet<Content: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented) {
            content().permitsApplicationTermination()
        }
    }

    /// Clears this view's host window's veto over termination.
    ///
    /// In the background, and zero-sized, so it cannot move a pixel of the sheet
    /// it is fixing.
    func permitsApplicationTermination() -> some View {
        background {
            TerminationPermittingWindow()
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// The one line of AppKit behind ``SwiftUICore/View/permitsApplicationTermination()``.
///
/// A view rather than a window lookup at presentation time, because SwiftUI owns
/// the sheet's window and does not hand it over: being *inside* the sheet is how
/// this finds the right window, and `viewDidMoveToWindow` is when there is one to
/// find.
struct TerminationPermittingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> TerminationPermittingView {
        TerminationPermittingView()
    }

    func updateNSView(_ view: TerminationPermittingView, context: Context) {}
}

/// The view that does it. Named and non-private so a test can put it in a window
/// and check that the window stopped vetoing.
///
/// `@MainActor` is stated rather than inherited, here as everywhere in this
/// target, because the toolchain that honours the project's default isolation is
/// newer than the one CI builds with.
@MainActor
final class TerminationPermittingView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.preventsApplicationTerminationWhenModal = false
    }
}
