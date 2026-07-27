import AppKit

/// What closing the last window means for the process.
///
/// Closing a window is not quitting (ADR 0013). The menu bar extra is a whole
/// surface of its own — the countdown, the status, the way back in are all on
/// it (ticket 0013) — so the red close button leaves Retreat running there,
/// exactly the way a login launch settles into the menu bar (``LoginLaunch``).
///
/// The exception is the same one ``LoginLaunch`` states: with the menu bar
/// extra hidden there is no other surface, and a process nothing shows for is
/// not "still running" in any sense a person could use. Then closing the last
/// window quits, as it always did — through the ordinary quit policy, so a
/// running Commitment still gets its confirmation (``QuitRetreat``).
///
/// Neither branch touches enforcement. The daemon holds the Commitment and has
/// never been told whether a window is open (ADR 0013).
enum CloseWindow {
    static func endsTheProcess(showsMenuBarExtra: Bool) -> Bool {
        !showsMenuBarExtra
    }
}

/// Whether Retreat occupies the Dock.
///
/// The Dock advertises windows. While one is open Retreat is an ordinary app —
/// ⌘-Tab reaches it, the Dock icon is where its windows minimise to. With every
/// window closed the app *is* the menu bar extra, and a Dock icon for it would
/// be a second, emptier way of saying so: clicking it could only reopen the
/// window the person just closed. So the icon leaves with the last window and
/// returns with the first.
enum DockPresence {
    static func policy(hasVisibleWindows: Bool) -> NSApplication.ActivationPolicy {
        hasVisibleWindows ? .regular : .accessory
    }
}
