import Foundation
import Observation
import RetreatStorage

/// Settings, whole: two tabs (ux-overhaul wireframes).
///
/// The list is closed and the view is built from it, so the surface cannot grow
/// a third tab without this enum growing a case first — the same device
/// ``StrengthenVerb`` uses to keep the active surfaces to two verbs. "Keep it
/// small" is a design decision that has to survive contact with later tickets,
/// and a list is how it does.
enum SettingsSection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case general
    case about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: SettingsCopy.generalSection
        case .about: SettingsCopy.aboutSection
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .about: "info.circle"
        }
    }
}

/// Collection and system preferences shown in Settings.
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

    /// The updater, behind a seam (ticket 0015). It can be told to look and
    /// cannot be told to install — see ``AutomaticUpdateChecking``.
    private let updateChecks: any AutomaticUpdateChecking

    /// The supported uninstall (ticket 0016, ADR 0001), or `nil` in a preview
    /// or a test — the only two places Retreat exists without a daemon to ask.
    /// About hides the row rather than offering one that cannot ask permission.
    private let uninstaller: UninstallCoordinator?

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
        updateChecks: any AutomaticUpdateChecking = NoUpdater(),
        uninstaller: UninstallCoordinator? = nil
    ) {
        self.store = store
        self.loginItem = loginItem
        self.updateChecks = updateChecks
        self.uninstaller = uninstaller
    }

    // MARK: - Menu bar

    /// Whether the menu bar extra is inserted. A visibility choice: the daemon
    /// keeps enforcing whatever the menu bar is or is not showing.
    var showsMenuBarExtra: Bool {
        get { store.preferences.showsMenuBarExtra }
        set { store.preferences.showsMenuBarExtra = newValue }
    }

    /// Off until the user opts into contacting the websites in the collection.
    var loadsWebsiteIcons: Bool {
        get { store.preferences.loadsWebsiteIcons }
        set { store.preferences.loadsWebsiteIcons = newValue }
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
                store.preferences.launchesAtLogin = loginItem.status != .notRegistered
                loginItemProblem = SettingsCopy.loginItemRefused
            }
        }
    }

    /// Checks the stored preference against what macOS actually reports, and
    /// corrects it when the two have come apart.
    ///
    /// They can: the login item can be turned off in System Settings without
    /// Retreat being told, and a switch left on afterwards would be Retreat
    /// claiming something untrue about itself (ui-spec §2 principle 2). Only a
    /// definite ``LoginItemStatus/notRegistered`` corrects it — a registration
    /// still awaiting approval is a choice the user made and this may not
    /// silently undo.
    func reconcileLoginItem() {
        guard store.preferences.launchesAtLogin, loginItem.status == .notRegistered else {
            return
        }
        store.preferences.launchesAtLogin = false
        loginItemProblem = SettingsCopy.loginItemNoLongerRegistered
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

    /// The manual check (ux-overhaul wireframes — today there is no manual
    /// update check anywhere in the app). A check, never an install.
    func checkForUpdatesNow() {
        updateChecks.checkNow()
    }

    /// `"Last checked today, 9:02 AM"`, or `nil` when the updater has never
    /// completed a check — a staged update should leave a visible trace.
    func lastCheckedText(asOf now: Date = .now) -> String? {
        updateChecks.lastCheckDate.map { SettingsCopy.lastChecked($0) }
    }

    // MARK: - About

    var about: AboutInfo { .current() }

    /// Whether the uninstall row has something behind it.
    var canUninstall: Bool { uninstaller != nil }

    /// Starts the supported uninstall. It asks the daemon first and refuses
    /// while a Commitment is running — here, and again inside the privileged
    /// half nobody has to go through this button to reach (ADR 0001, story 61).
    func beginUninstall() {
        guard let uninstaller else { return }
        Task { await uninstaller.uninstall() }
    }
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
///
/// Each preference states its one caveat once (ux-overhaul wireframes): the
/// two visibility toggles share a single note, and the update deferral is one
/// line beside the toggle it qualifies.
enum SettingsCopy {
    // MARK: - General

    static let generalSection = "General"

    static let showMenuBarExtra = "Show Retreat in the menu bar"

    static let launchAtLogin = "Open Retreat at login"

    /// The one shared caveat for the two visibility preferences (story 66).
    static let visibilityNote =
        "These change what you see — never what’s blocked. A Commitment runs whether Retreat "
        + "is open or not."

    static let loginItemRefused =
        "macOS didn’t allow Retreat to open at login. You can allow it under Login Items in "
        + "System Settings."

    /// Said when the two have come apart behind Retreat's back, rather than
    /// leaving a switch on that nothing is behind.
    static let loginItemNoLongerRegistered =
        "Retreat is no longer set to open at login — it was removed under Login Items in "
        + "System Settings."

    static let checkForUpdates = "Check for updates automatically"

    /// ADR 0016 in one line, beside the toggle it qualifies.
    static let loadWebsiteIcons = "Load website icons"
    static let iconsNote = "Retreat contacts listed websites and their icon hosts to load icons."
    static let updatesNote = "Retreat offers updates for installation when no Commitment is running."

    static let checkNow = "Check Now"

    /// `"Last checked today, 9:02 AM"` — a staged update leaves a visible
    /// trace.
    static func lastChecked(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return "Last checked \(formatter.string(from: date))"
    }

    // MARK: - About

    static let aboutSection = "About"

    /// What the version is labelled with — the app's own name.
    static let versionLabel = "Retreat"

    static let licenceLabel = "License"

    static let sourceTitle = "Source code"

    static let openSource = "Retreat is free and open-source software."

    /// The resistance boundary's permanent home (ADR 0001) — stated in full
    /// here so the welcome can keep it to one clause.
    static let resistanceBoundary =
        "Blocking continues when you quit Retreat. An administrator can disable protection by "
        + "revoking permissions or removing components. Recovery Mode, erasing macOS and "
        + "device-management changes can also interrupt protection."

    /// Every line, including the row labels: a sentence the sweeps cannot read
    /// is a sentence nothing is checking, so nothing user-visible in
    /// ``SettingsView`` may be written as a literal.
    static var everyLine: [String] {
        [
            generalSection, showMenuBarExtra, launchAtLogin, visibilityNote,
            loginItemRefused, loginItemNoLongerRegistered, checkForUpdates, updatesNote, loadWebsiteIcons, iconsNote,
            checkNow, lastChecked(.now), aboutSection, versionLabel, licenceLabel, sourceTitle,
            openSource, resistanceBoundary, AboutInfo.licence,
        ] + SettingsSection.allCases.map(\.title)
    }
}
