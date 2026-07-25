import AppKit
import Foundation

/// Why Retreat is opening.
enum LaunchCause: Hashable, Sendable {
    /// Someone opened it — Dock, Spotlight, Finder, `open`.
    case userOpened

    /// macOS opened it because it is registered as a login item
    /// (``SMAppServiceLoginItem``).
    case loginItem
}

/// What should be on screen once Retreat has opened.
enum LaunchRuling: Hashable, Sendable {
    case showMainWindow

    /// Retreat is running and visible in the menu bar, and that is all. The
    /// window is one click away.
    case stayInTheMenuBar
}

/// Launch-at-login is a *visibility* preference (ADR 0013, story 66), and this
/// is the rule that keeps it one.
///
/// A Retreat that put its main window in front of everything at every login
/// would be a different preference than the one Settings describes — an
/// at-every-login interruption rather than "Retreat is there when you want it".
/// So a login launch settles into the menu bar.
///
/// The exception is the case where that would leave nothing at all: with the
/// menu bar extra hidden there is no other surface, and an invisible app is not
/// what anyone asked for. Then the window opens as usual.
///
/// Neither branch touches enforcement. The daemon holds the Commitment and has
/// never been told whether a window appeared (ADR 0013).
enum LoginLaunch {
    static func ruling(cause: LaunchCause, showsMenuBarExtra: Bool) -> LaunchRuling {
        cause == .loginItem && showsMenuBarExtra ? .stayInTheMenuBar : .showMainWindow
    }
}

extension LaunchCause {
    /// Reads the launch reason out of the Apple event AppKit is handling.
    ///
    /// A `kAEOpenApplication` event carries `keyAELaunchedAsLogInItem` in its
    /// `keyAEPropData` parameter when launchd opened the app as a login item.
    /// Only meaningful while the launch is being handled; anything this cannot
    /// positively identify as a login launch is treated as a person opening
    /// Retreat, which is the direction that *shows* the window.
    @MainActor
    static func ofCurrentAppleEvent() -> LaunchCause {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventID == AEEventID(kAEOpenApplication),
            let property = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)),
            property.enumCodeValue == AEKeyword(keyAELaunchedAsLogInItem)
        else { return .userOpened }
        return .loginItem
    }
}
