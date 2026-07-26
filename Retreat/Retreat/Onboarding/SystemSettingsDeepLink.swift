import AppKit
import Foundation

/// The panes onboarding sends people to (App Map decision #4: "a persistent
/// 'Open System Settings' deep link").
///
/// Deep links rather than a screenshot and a sentence, because the highest
/// friction in this product is the walk from Retreat to the right pane of
/// System Settings, and every step of that walk someone has to make themselves
/// is a step they can get lost on.
///
/// **The URLs are macOS 15 pane identifiers and are not verified by any
/// automated test** — nothing in a test process may open System Settings, and
/// an identifier that macOS no longer recognises opens the app at whatever pane
/// it was last on rather than failing. Walking each one is on the manual
/// checklist in `docs/enforcement/network-extension.md`. What *is* tested here
/// is that each destination has a well-formed `x-apple.systempreferences:` URL
/// and that the right destination is offered for each obstacle, which is the
/// part that would otherwise rot silently.
enum SystemSettingsDestination: String, Hashable, Sendable, CaseIterable {
    /// General ▸ Login Items & Extensions — where an approved background item
    /// is switched on and where installed extensions are listed on macOS 15.
    case loginItemsAndExtensions

    /// Privacy & Security ▸ Security — where a *pending* system extension's
    /// Allow button appears, and where a refused one is cleared from.
    case privacyAndSecurity

    /// The Network Extensions sheet inside Login Items & Extensions, which is
    /// where Retreat's filter itself is listed once installed.
    case networkExtensions

    var url: URL {
        switch self {
        case .loginItemsAndExtensions:
            URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
        case .privacyAndSecurity:
            URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
        case .networkExtensions:
            URL(
                string: "x-apple.systempreferences:com.apple.ExtensionsPreferences"
                    + "?extensionPointIdentifier="
                    + "com.apple.system_extension.network_extension.extension-point"
            )!
        }
    }
}

/// Opening a System Settings pane, behind a seam so that nothing in a test run
/// or a preview can put another application on screen.
@MainActor
protocol SystemSettingsOpening {
    func open(_ destination: SystemSettingsDestination)
}

/// The real opener.
@MainActor
struct WorkspaceSystemSettings: SystemSettingsOpening {
    nonisolated init() {}

    func open(_ destination: SystemSettingsDestination) {
        NSWorkspace.shared.open(destination.url)
    }
}

/// An opener that records instead of opening — what previews get, and what a
/// test asserts against.
@MainActor
final class RecordedSystemSettings: SystemSettingsOpening {
    private(set) var opened: [SystemSettingsDestination] = []

    init() {}

    func open(_ destination: SystemSettingsDestination) {
        opened.append(destination)
    }
}
