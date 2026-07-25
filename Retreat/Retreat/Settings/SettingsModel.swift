import Foundation
import Observation
import RetreatStorage

/// Settings, whole (ui-spec §13).
///
/// The list is closed and the view is built from it, so the surface cannot grow
/// a fourth section without this enum growing a case first — the same device
/// ``StrengthenVerb`` uses to keep the active surfaces to three verbs. "Keep it
/// small" is a design decision that has to survive contact with later tickets,
/// and a list is how it does.
enum SettingsSection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case menuBar
    case updates
    case about

    var id: Self { self }

    var title: String {
        switch self {
        case .menuBar: SettingsCopy.menuBarSection
        case .updates: SettingsCopy.updatesSection
        case .about: SettingsCopy.aboutSection
        }
    }

    var systemImage: String {
        switch self {
        case .menuBar: "menubar.rectangle"
        case .updates: "arrow.triangle.2.circlepath"
        case .about: "info.circle"
        }
    }
}

/// The three preferences Retreat has, and the two seams they reach.
///
/// **Nothing here can weaken enforcement.** Every property is a visibility or
/// convenience choice; the daemon holds the Commitment and does not read any of
/// them (ADR 0013, stories 65–66). The one honesty rule that needs code is that
/// a preference must not *claim* to be set when the system refused it — see
/// ``loginItemProblem``.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Observable
final class SettingsModel {
    private let store: CollectionStore
    private let loginItem: any LoginItemRegistering

    /// Ticket 0015's updater, behind a seam. Today it records the choice and
    /// does nothing with it.
    private let updateChecks: any AutomaticUpdateChecking

    /// Why the launch-at-login switch did not take, or `nil` when it did.
    ///
    /// macOS can refuse: an unsigned development build, or a login item the
    /// user turned off in System Settings. Leaving the switch on in that case
    /// would be Retreat claiming something it has evidence is untrue
    /// (ui-spec §2 principle 2), so the switch goes back to what the system
    /// actually reports and the reason is said out loud.
    private(set) var loginItemProblem: String?

    init(
        store: CollectionStore,
        loginItem: any LoginItemRegistering = SMAppServiceLoginItem(),
        updateChecks: any AutomaticUpdateChecking = DeferredUpdateChecks()
    ) {
        self.store = store
        self.loginItem = loginItem
        self.updateChecks = updateChecks
    }

    // MARK: - Menu bar

    /// Whether the menu bar extra is inserted. A visibility choice: the daemon
    /// keeps enforcing whatever the menu bar is or is not showing.
    var showsMenuBarExtra: Bool {
        get { store.preferences.showsMenuBarExtra }
        set { store.preferences.showsMenuBarExtra = newValue }
    }

    /// Off by default and stored off (story 65). Setting it registers the app
    /// as a login item; the stored preference follows what the system accepted,
    /// never what was asked for.
    var launchesAtLogin: Bool {
        get { store.preferences.launchesAtLogin }
        set {
            loginItemProblem = nil
            do {
                try loginItem.setEnabled(newValue)
                store.preferences.launchesAtLogin = newValue
            } catch {
                store.preferences.launchesAtLogin = loginItem.isEnabled
                loginItemProblem = SettingsCopy.loginItemRefused
            }
        }
    }

    // MARK: - Updates

    /// Whether Retreat looks for updates on its own. Installing one is a
    /// separate question with a fixed answer: never during a Commitment
    /// (ADR 0016, ticket 0015).
    var checksForUpdatesAutomatically: Bool {
        get { store.preferences.checksForUpdatesAutomatically }
        set {
            store.preferences.checksForUpdatesAutomatically = newValue
            updateChecks.setChecksAutomatically(newValue)
        }
    }

    // MARK: - About

    var about: AboutInfo { .current() }
}

/// Version, licence and source (ui-spec §13, ADR 0019).
///
/// There is no licence *enforcement* here and nowhere for one to go: Retreat is
/// MIT-licensed, so there is nothing to unlock, activate or verify (story 93).
struct AboutInfo: Hashable, Sendable {
    let version: String
    let build: String

    var versionText: String { "Version \(version) (\(build))" }

    static let licence = "MIT License"

    static let source = URL(string: "https://github.com/redspringxyz/retreat")!

    static func current(bundle: Bundle = .main) -> AboutInfo {
        AboutInfo(
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? "—",
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        )
    }
}

/// Every sentence Settings says, in one place so the canonical-language sweep
/// and the "nothing here weakens anything" sweeps can read all of it.
enum SettingsCopy {
    // MARK: - Menu bar

    static let menuBarSection = "Menu bar"

    static let showMenuBarExtra = "Show Retreat in the menu bar"

    static let showMenuBarExtraNote =
        "The menu bar shows the same status as the main window. Hiding it changes what you see, "
        + "not what Retreat enforces."

    static let launchAtLogin = "Open Retreat at login"

    /// Story 66, said where the switch is.
    static let launchAtLoginNote =
        "This affects visibility only. A Commitment keeps running whether Retreat is open or "
        + "not — enforcement never depends on this preference."

    static let loginItemRefused =
        "macOS didn’t allow Retreat to open at login. Nothing about a Commitment has changed — "
        + "this preference only affects whether Retreat is visible. You can allow it under "
        + "Login Items in System Settings."

    // MARK: - Updates

    static let updatesSection = "Updates"

    static let checkForUpdates = "Check for updates automatically"

    /// ADR 0016, stated beside the toggle it qualifies.
    static let updatesNote =
        "An update found while a Commitment is active is downloaded and set aside. It installs "
        + "after the Commitment ends, so updating can never open a gap in enforcement."

    // MARK: - About

    static let aboutSection = "About"

    static let sourceTitle = "Source code"

    static let openSource = "Retreat is free and open-source software."

    static var everyLine: [String] {
        [
            menuBarSection, showMenuBarExtra, showMenuBarExtraNote, launchAtLogin,
            launchAtLoginNote, loginItemRefused, updatesSection, checkForUpdates, updatesNote,
            aboutSection, sourceTitle, openSource, AboutInfo.licence,
        ] + SettingsSection.allCases.map(\.title)
    }
}
