import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage
import Testing

@testable import Retreat

/// Settings, and the two things it has to get right: it is **small** — the
/// two tabs the wireframes draw — and none of it can touch enforcement
/// (ADR 0013, story 66).
@MainActor
struct SettingsTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RetreatSettingsTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func model(
        directory: URL? = nil,
        loginItem: StubLoginItem? = nil,
        updates: StubUpdateChecks? = nil
    ) -> SettingsModel {
        let loginItem = loginItem ?? StubLoginItem()
        let updates = updates ?? StubUpdateChecks()
        return SettingsModel(
            store: CollectionStore(directory: directory ?? self.directory()),
            loginItem: loginItem,
            updateChecks: updates
        )
    }

    // MARK: - Deliberately small

    /// Two tabs, in this order, and nothing else (ux-overhaul wireframes).
    @Test func settingsHasExactlyTwoTabs() {
        #expect(SettingsSection.allCases == [.general, .about])
    }

    @Test func diagnosticsReportCurrentConfigurationWithoutTestingOrRequestingConsent() {
        let authority = StubCommitmentAuthorityClient(currentStatus: DaemonStatus(
            observedAt: .now, commitment: .idle,
            readiness: EnforcementReadinessReport(filterConfigurationIsEnabled: true)
        ))
        let consent = StubFilterConsent(state: .notYetAsked)
        let setup = OnboardingModel(
            systemExtension: StubSystemExtensionApproval(), backgroundItem: StubBackgroundItemApproval(),
            filterConsent: consent, enforcementTest: DaemonEnforcementTest(authority: authority),
            enforcement: StubEnforcementStatusSource(), settings: RecordedSystemSettings(),
            currentStatus: { authority.currentStatus }
        )
        let view = SettingsView(model: model(), setup: setup)
        let report = view.setup.diagnostics
        #expect(report.contains("filterEnabled=true configurationFailure=none"))
        #expect(report.contains("setupConsent=notYetAsked"))
        #expect(report.contains("validation=none"))

        authority.publish(DaemonStatus(
            observedAt: .now, commitment: .idle,
            readiness: EnforcementReadinessReport(configurationFailure: .permissionDenied)
        ))
        #expect(view.setup.diagnostics.contains("filterEnabled=false configurationFailure=permissionDenied"))
        #expect(authority.validationRequests == 0)
        #expect(consent.requests == 0)
    }

    /// No accounts, no sync, no payment surfaces of any kind (ADR 0012, 0019,
    /// story 93).
    @Test func nothingInSettingsOffersAnAccountOrAPayment() {
        let forbidden = [
            "account", "sign in", "log in", "subscription", "subscribe", "trial", "license key",
            "upgrade", "purchase", "payment", "billing", "sync", "premium", "pro plan",
        ]

        for line in SettingsCopy.everyLine {
            for word in forbidden {
                #expect(
                    line.range(of: word, options: .caseInsensitive) == nil,
                    "“\(line)” offers \(word)"
                )
            }
        }
    }

    /// Settings is not a back door to a weaker Commitment. Nothing here even
    /// names one of the verbs that do not exist (ADR 0004, ui-spec §9).
    @Test func nothingInSettingsNamesAWeakeningAction() {
        let forbidden = [
            "stop commitment", "pause", "shorten", "unblock", "emergency", "exception",
            "end early", "override",
        ]

        for line in SettingsCopy.everyLine {
            for word in forbidden {
                #expect(
                    line.range(of: word, options: .caseInsensitive) == nil,
                    "“\(line)” offers \(word)"
                )
            }
        }
    }

    // MARK: - Menu bar

    /// The acceptance criterion, on a store that has never been written to.
    @Test func launchAtLoginIsOffOnAFreshPreferencesStore() {
        let loginItem = StubLoginItem()
        let settings = model(loginItem: loginItem)

        #expect(settings.launchesAtLogin == false)
        #expect(settings.showsMenuBarExtra)
        // Opening Settings must not register anything by itself.
        #expect(loginItem.changes.isEmpty)
    }

    @Test func turningLaunchAtLoginOnRegistersItAndRemembersTheChoice() throws {
        let directory = directory()
        let loginItem = StubLoginItem()
        let settings = model(directory: directory, loginItem: loginItem)

        settings.launchesAtLogin = true

        #expect(loginItem.changes == [true])
        #expect(settings.loginItemProblem == nil)

        let reopened = CollectionStore(directory: directory)
        #expect(reopened.preferences.launchesAtLogin)
    }

    /// macOS can refuse the registration — an unsigned build, a user who
    /// disallowed the login item in System Settings. Retreat says so rather than
    /// leaving a switch on that isn't (ui-spec §2 principle 2), and the sentence
    /// it says makes clear nothing about enforcement changed (story 66).
    @Test func aRefusedRegistrationIsSaidOutLoudAndTheSwitchGoesBack() throws {
        let loginItem = StubLoginItem(refuses: true)
        let settings = model(loginItem: loginItem)

        settings.launchesAtLogin = true

        #expect(settings.launchesAtLogin == false)
        let problem = try #require(settings.loginItemProblem)
        #expect(problem.contains("Login Items"))
    }

    /// The login item can be turned off in System Settings without Retreat
    /// being told. A switch left on afterwards would be Retreat claiming
    /// something untrue about itself (ui-spec §2 principle 2).
    @Test func aLoginItemRemovedOutsideRetreatCorrectsTheSwitch() throws {
        let directory = directory()
        let loginItem = StubLoginItem()
        let settings = model(directory: directory, loginItem: loginItem)
        settings.launchesAtLogin = true
        #expect(settings.launchesAtLogin)

        // Turned off in System Settings, behind Retreat's back.
        loginItem.status = .notRegistered
        settings.reconcileLoginItem()

        #expect(settings.launchesAtLogin == false)
        #expect(try #require(settings.loginItemProblem).contains("no longer"))
        #expect(CollectionStore(directory: directory).preferences.launchesAtLogin == false)
    }

    /// A registration waiting on the user to approve it in System Settings is a
    /// choice they *did* make. Retreat may not quietly undo it.
    @Test func aRegistrationAwaitingApprovalIsLeftAlone() {
        let loginItem = StubLoginItem()
        let settings = model(loginItem: loginItem)
        settings.launchesAtLogin = true

        loginItem.status = .awaitingApproval
        settings.reconcileLoginItem()

        #expect(settings.launchesAtLogin)
        #expect(settings.loginItemProblem == nil)
    }

    /// Story 66, as copy: one shared caveat for the two visibility toggles,
    /// saying they are about seeing Retreat, never about what it enforces.
    @Test func theVisibilityCaveatIsSharedAndSaysWhatItMeans() {
        #expect(SettingsCopy.visibilityNote.contains("what you see"))
        #expect(SettingsCopy.visibilityNote.contains("Commitment"))
    }

    /// Hiding the menu bar extra is a visibility choice too — and it is the one
    /// preference that could be mistaken for turning enforcement off.
    @Test func hidingTheMenuBarExtraIsRememberedAndChangesNothingElse() {
        let directory = directory()
        let loginItem = StubLoginItem()
        let settings = model(directory: directory, loginItem: loginItem)

        settings.showsMenuBarExtra = false

        #expect(CollectionStore(directory: directory).preferences.showsMenuBarExtra == false)
        #expect(loginItem.changes.isEmpty)
    }

    /// Setting the preference to what it already is announces nothing.
    ///
    /// The scene depends on this. ``RetreatApp`` hands
    /// `MenuBarExtra(isInserted:)` a binding onto this property, and SwiftUI
    /// echoes the status item's current visibility back through it on every
    /// scene update — so this exact no-op write runs constantly. Announcing it
    /// would invalidate the scene that read the preference, which rebuilds the
    /// menu bar, which echoes again: the launch spin of issue #52. Pinned here
    /// as well as at the store because this is the path the scene writes
    /// through.
    @Test func settingTheMenuBarPreferenceToWhatItAlreadyIsAnnouncesNothing() {
        let settings = model()
        let announced = Announcement()

        withObservationTracking {
            _ = settings.showsMenuBarExtra
        } onChange: {
            announced.happened = true
        }

        settings.showsMenuBarExtra = settings.showsMenuBarExtra

        #expect(announced.happened == false)
    }

    // MARK: - Updates

    /// The toggle's whole job in this ticket: reach ticket 0015's seam and
    /// persist the choice. Nothing here downloads or installs anything.
    @Test func theAutomaticUpdateToggleReachesTheUpdaterSeam() {
        let updates = StubUpdateChecks()
        let directory = directory()
        let settings = model(directory: directory, updates: updates)

        #expect(settings.checksForUpdatesAutomatically)

        settings.checksForUpdatesAutomatically = false

        #expect(updates.changes == [false])
        #expect(CollectionStore(directory: directory).preferences
            .checksForUpdatesAutomatically == false)
    }

    /// ADR 0016 in one sentence, stated where the toggle is.
    @Test func theUpdatesSectionSaysInstallsWaitForTheEnd() {
        #expect(SettingsCopy.updatesNote.contains("Commitment"))
        #expect(SettingsCopy.updatesNote.range(of: "install", options: .caseInsensitive) != nil)
    }

    /// The manual check (wireframes: today there is no manual update check
    /// anywhere in the app). It reaches the seam and never installs anything.
    @Test func checkNowReachesTheUpdaterSeam() {
        let updates = StubUpdateChecks()
        let settings = model(updates: updates)

        #expect(settings.lastCheckedText() == nil)

        settings.checkForUpdatesNow()

        #expect(updates.manualChecks == 1)
    }

    /// A completed check leaves a visible trace.
    @Test func theLastCheckIsSaidOutLoud() throws {
        let updates = StubUpdateChecks()
        updates.lastCheckDate = Date(timeIntervalSince1970: 1_800_000_000)
        let settings = model(updates: updates)

        let text = try #require(settings.lastCheckedText())
        #expect(text.hasPrefix("Last checked "))
    }

    // MARK: - About

    /// ADR 0019: MIT, and the source is linked. No license *enforcement* of any
    /// kind — there is nothing to enter and nothing to check.
    @Test func aboutNamesTheVersionTheLicenceAndTheSource() {
        let about = AboutInfo(version: "1.0", build: "42")

        #expect(about.versionText == "Version 1.0 (42)")
        #expect(AboutInfo.licence == "MIT License")
        #expect(AboutInfo.source.absoluteString == "https://github.com/redspringxyz/retreat")
    }

    @Test func theShippingBundleReportsAVersion() {
        #expect(!AboutInfo.current().version.isEmpty)
        #expect(!AboutInfo.current().build.isEmpty)
    }

    @Test func remoteIconsRequireOptIn() {
        let location = directory()
        let settings = model(directory: location)
        #expect(!settings.loadsWebsiteIcons)
        settings.loadsWebsiteIcons = true
        #expect(model(directory: location).loadsWebsiteIcons)
    }

    @Test func aboutCarriesTheFullResistanceBoundary() {
        let boundary = SettingsCopy.resistanceBoundary

        #expect(boundary.contains("erasing macOS"))
        #expect(boundary.contains("Recovery Mode"))
        #expect(boundary.contains("device-management"))
        #expect(boundary.contains("administrator"))
    }
}

/// A login item that records what it was asked to do instead of asking macOS.
@MainActor
final class StubLoginItem: LoginItemRegistering {
    private(set) var changes: [Bool] = []

    /// What macOS is pretending to report.
    var status: LoginItemStatus

    /// Stands in for macOS refusing the registration.
    let refuses: Bool

    init(status: LoginItemStatus = .notRegistered, refuses: Bool = false) {
        self.status = status
        self.refuses = refuses
    }

    func setEnabled(_ enabled: Bool) throws {
        changes.append(enabled)
        if refuses { throw StubLoginItemRefusal() }
        status = enabled ? .enabled : .notRegistered
    }
}

struct StubLoginItemRefusal: Error {}

@MainActor
final class StubUpdateChecks: AutomaticUpdateChecking {
    private(set) var changes: [Bool] = []
    private(set) var manualChecks = 0
    var lastCheckDate: Date?

    func setChecksAutomatically(_ enabled: Bool) {
        changes.append(enabled)
    }

    func checkNow() {
        manualChecks += 1
    }
}

/// Whether an observation fired, reachable from the `@Sendable` callback
/// `withObservationTracking` hands the change to.
///
/// `nonisolated` is stated rather than inherited, so that callback compiles the
/// same way under either default isolation.
private nonisolated final class Announcement: @unchecked Sendable {
    var happened = false
}
