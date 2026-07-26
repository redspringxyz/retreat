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
/// **A pane identifier is not verified by any automated test and cannot be** —
/// nothing in a test process may open System Settings, and an identifier that
/// macOS no longer recognises opens the app at whatever pane it was last on
/// rather than failing, so a test would pass on a link that goes nowhere.
/// Walking it is on the manual checklist in
/// `docs/enforcement/network-extension.md`. What *is* tested here is that the
/// destination has a well-formed `x-apple.systempreferences:` URL and that the
/// right destination — or none — is offered for each obstacle.
///
/// That unverified identifier rotted exactly as the comment warned it could
/// (issue #55): Retreat sent people to Privacy & Security for the system
/// extension, which is where the Allow button lived on macOS 14 and where, on
/// macOS 15, there is nothing about Retreat to find. Both approvals moved into
/// one pane on Sequoia, which is the product's floor, so there is now one
/// destination.
enum SystemSettingsDestination: String, Hashable, Sendable, CaseIterable {
    /// General ▸ Login Items & Extensions.
    ///
    /// On macOS 15 this single pane holds both of Retreat's approvals: the
    /// daemon under "Allow in the Background", and the filter behind the ⓘ next
    /// to "Network Extensions" — where system extensions are allowed, having
    /// left Privacy & Security in Sequoia
    /// ([Apple, HT120363](https://support.apple.com/en-us/120363)).
    case loginItemsAndExtensions

    // Deliberately absent: a link into the Network Extensions sheet itself.
    // Apple documents no URL for it (DTS, developer forums thread 764604), and
    // `com.apple.ExtensionsPreferences?extensionPointIdentifier=…` is a
    // macOS 13-era identifier nobody has walked on Sequoia. Retreat names the
    // sheet in the numbered steps instead of pretending to open it — one more
    // unverified identifier is what produced issue #55.

    var url: URL {
        switch self {
        case .loginItemsAndExtensions:
            URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!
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
