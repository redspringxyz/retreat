import AppKit
import Foundation
import Testing

@testable import Retreat

/// Closing the last window is not quitting (``CloseWindow``, ADR 0013).
@MainActor
struct CloseWindowTests {
    /// The red close button leaves Retreat running in the menu bar — the same
    /// resting state a login launch settles into (``LoginLaunch``).
    @Test func closingTheLastWindowSettlesIntoTheMenuBar() {
        #expect(CloseWindow.endsTheProcess(showsMenuBarExtra: true) == false)
    }

    /// With the menu bar extra hidden there is no other surface, and a process
    /// nothing shows for is not "still running" in any usable sense. Then the
    /// close button quits, as it always did.
    @Test func withTheMenuBarHiddenTheLastWindowStillQuits() {
        #expect(CloseWindow.endsTheProcess(showsMenuBarExtra: false) == true)
    }

    // MARK: - What the delegate does with the ruling

    @Test func theDelegateKeepsTheProcessWhenTheMenuBarIsShown() {
        let delegate = RetreatAppDelegate()
        delegate.showsMenuBarExtra = { true }

        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp) == false)
    }

    @Test func theDelegateQuitsWhenTheMenuBarIsHidden() {
        let delegate = RetreatAppDelegate()
        delegate.showsMenuBarExtra = { false }

        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp) == true)
    }

    // MARK: - The Dock

    /// The Dock advertises windows: the icon leaves with the last one and
    /// returns with the first (``DockPresence``).
    @Test func theDockIconFollowsTheWindows() {
        #expect(DockPresence.policy(hasVisibleWindows: true) == .regular)
        #expect(DockPresence.policy(hasVisibleWindows: false) == .accessory)
    }
}
