import Foundation
import ServiceManagement

/// Registering Retreat to open at login, behind a seam.
///
/// A seam because the real one talks to `launchd` through `SMAppService` and
/// can refuse — an unsigned development build, a login item the user turned off
/// in System Settings — and a preference that cannot be tested against a refusal
/// is a preference that will eventually lie about itself.
///
/// **This is the whole of what launch-at-login does.** It affects whether the
/// app opens, and therefore whether the menu bar extra is on screen. It reaches
/// nothing privileged: the daemon holds the Commitment and never asks whether a
/// user interface is set to launch (ADR 0013, story 66).
@MainActor
protocol LoginItemRegistering {
    /// What the system currently reports, which is not always what was asked
    /// for.
    var isEnabled: Bool { get }

    func setEnabled(_ enabled: Bool) throws
}

/// The real registration: the app itself as a login item.
///
/// `SMAppService.mainApp` registers *this app*, not a second process — ticket
/// 0013 puts the menu bar extra in the app rather than in a helper (see
/// `docs/design/menu-bar.md`), so opening at login and showing the menu bar
/// extra are the same act.
///
/// Registration needs the signed, un-sandboxed build (issue #21 / ticket 0016);
/// a development build gets a refusal, which is exactly the path
/// ``SettingsModel/loginItemProblem`` exists to report.
@MainActor
struct SMAppServiceLoginItem: LoginItemRegistering {
    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated init() {}

    private var service: SMAppService { .mainApp }

    var isEnabled: Bool { service.status == .enabled }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
    }
}
