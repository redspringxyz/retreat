//
//  RetreatApp.swift
//  Retreat
//
//  Created by Loren Riesenfeld on 7/24/26.
//

import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

struct RetreatApp: App {
    /// The requirement this process demands of the daemon it talks to.
    ///
    /// The mirror image of the daemon's own (`RetreatDaemon/main.swift`), and
    /// for the same reason: the development loop loads an *unsigned* daemon
    /// from `Scripts/dev-daemon.sh`, where there is no Developer ID signature
    /// to pin, so a debug build that demanded one could not talk to it at all.
    ///
    /// **`nil` is a development-only trust policy, and it is one.** A debug
    /// build will talk to whatever holds the Mach service. That is acceptable
    /// only because a debug build is not a shipping product; a release build
    /// refuses any daemon that is not Retreat's. What the requirement *says*,
    /// and what an unsigned or differently-signed peer should mean at runtime,
    /// is the hardening seam owned by issue #8 — see ``CodeSigningRequirement``.
    #if DEBUG
        private static let daemonRequirement: CodeSigningRequirement? = nil
    #else
        private static let daemonRequirement: CodeSigningRequirement? = .official
    #endif

    @State private var viewModel: CollectionViewModel

    /// A single owner survives window closure and pending macOS approvals.
    private let setup: OnboardingModel

    /// Installs the termination policy: quitting during a Commitment states
    /// what continues before it goes (ADR 0013).
    ///
    /// Declared for its effect rather than read here. AppKit constructs and
    /// owns the delegate, so what it needs — the daemon's last word — is handed
    /// over through ``RetreatAppDelegate/statusSource`` in `init()`, before any
    /// window exists.
    @NSApplicationDelegateAdaptor(RetreatAppDelegate.self) private var appDelegate

    /// The privileged Commitment authority, over XPC to the root launch daemon.
    ///
    /// Held for the app's lifetime rather than built inside `body`: the
    /// connection *is* this process's declaration that a Retreat user interface
    /// is running (ADR 0014), so a fresh client on every re-evaluation would be
    /// a fresh presence, and a Mac that flickered between armed and disarmed.
    ///
    /// It talks to nothing until asked, so a Mac with no daemon installed gets
    /// refusals rather than a crash — and refusals render as setup-incomplete,
    /// which is the only truthful state for a Retreat that has proven nothing.
    private let authority: any CommitmentAuthorityClient
    private let readinessChecker: any EnforcementReadinessChecking

    /// The window's single source of truth about enforcement (ticket 0010).
    ///
    /// The collection reads its ``EnforcementStatus`` from this same object, so
    /// the status card, the ribbon, the collection edit hint and the Start entry
    /// point cannot disagree about what is running (ui-spec §2 principle 6).
    /// Everything in it arrives from the daemon through ``DaemonSession``; the
    /// app persists no Commitment state of its own, which is why reopening
    /// reconstructs the whole display and cannot disagree with what is actually
    /// being enforced (ADR 0006, 0013).
    @State private var active: ActiveCommitmentModel

    /// Announces this process to the daemon, validates the enforcement path,
    /// and keeps the status subscription alive across a daemon that restarts.
    private let session: DaemonSession

    /// The three preferences, and the two seams they reach (ui-spec §13).
    @State private var settings: SettingsModel

    /// The updater, and the gate that keeps it from replacing anything while a
    /// Commitment is running (ADR 0016, ticket 0015).
    ///
    /// Owned by the process rather than by a window for the same reason
    /// ``session`` is: an update can be staged, and a Commitment can end, with
    /// every window closed and only the menu bar extra on screen.
    ///
    /// Release builds drive ``SparkleUpdater``; debug builds keep
    /// ``NoUpdater`` — see ``makeUpdater()``. Everything around the driver is
    /// the same either way: the gate, the dialogs and their tests run against
    /// the seam, not against Sparkle. See `docs/design/updates.md`.
    private let updates: UpdateController

    /// What the menu bar has asked for, waiting for the window to pick it up.
    ///
    /// Owned here rather than by either surface: the menu bar can be clicked
    /// with no window on screen, so the request has to outlive the click.
    private let router = MenuBarRouter()

    /// The window's identifier, so the menu bar can open one.
    private static let mainWindowID = "main"

    #if DEBUG
        /// The UI-test scenery (`-UITestScenery`): the real window over a
        /// stubbed, validated, idle daemon and a sample collection in a
        /// temporary directory, so `RetreatUITests` can stand the composed
        /// window up — chrome, strip, split view — on a Mac whose real daemon
        /// a debug build cannot validate against. Debug builds only; the
        /// shipping composition has no switch.
        static var wantsUITestScenery: Bool {
            ProcessInfo.processInfo.arguments.contains("-UITestScenery")
        }
    #else
        static var wantsUITestScenery: Bool { false }
    #endif

    /// The privileged authority — or, under `-UITestScenery`, the stub.
    private static func makeAuthority() -> any CommitmentAuthorityClient {
        #if DEBUG
            if wantsUITestScenery {
                let offline = ProcessInfo.processInfo.arguments.contains("-UITestOfflineSetup")
                let stub = StubCommitmentAuthorityClient(
                    currentStatus: DaemonStatus(
                        observedAt: .now,
                        commitment: .idle,
                        enforcement: .healthy,
                        readiness: offline
                            ? EnforcementReadinessReport(filterConfigurationIsEnabled: true)
                            : SampleCollection.validatedReadiness(),
                        compatibility: DaemonCompatibility()
                    )
                )
                if offline { stub.validationSequence = [.failed(.networkUnavailable), .passed] }
                return stub
            }
        #endif
        return XPCCommitmentAuthorityClient(codeSigningRequirement: daemonRequirement)
    }

    /// The updater — Sparkle in release builds, ``NoUpdater`` in debug.
    ///
    /// The split is about what each build can *verify*, not about convenience:
    /// Sparkle accepts an update only against the EdDSA key
    /// `Scripts/release.sh` writes into the shipped Info.plist and the
    /// Developer ID signature on the download, and a debug build has neither.
    /// An updater that checked a feed it could never verify an answer from
    /// would be all network use and no update path (ADR 0008, ADR 0017) — so
    /// debug builds keep the driver that honestly looks for nothing, and the
    /// UI-test scenery never talks to a real feed.
    private static func makeUpdater() -> any UpdateDriving {
        #if DEBUG
            return NoUpdater()
        #else
            return SparkleUpdater()
        #endif
    }

    /// The user's collection — or, under `-UITestScenery`, a sample one that
    /// cannot touch it.
    private static func makeStore() -> CollectionStore {
        #if DEBUG
            if wantsUITestScenery { return SampleCollection.populatedStore() }
        #endif
        let directory =
            (try? CollectionStore.applicationSupportDirectory())
            ?? URL.applicationSupportDirectory.appending(
                path: "Retreat", directoryHint: .isDirectory)
        return CollectionStore(directory: directory, backgroundWrites: true)
    }

    init() {
        let authority = Self.makeAuthority()
        self.authority = authority
        let scenery = Self.wantsUITestScenery

        let store = Self.makeStore()

        // The one place the real notification centre is wired in. Everything
        // else — previews, tests — gets the inert poster, so nothing but the
        // shipping app can put a banner on someone's screen (ui-spec §14).
        let active = ActiveCommitmentModel(
            authority: authority,
            collection: store,
            notifier: scenery ? InertNotificationPoster() : UserNotificationPoster()
        )
        _active = State(initialValue: active)
        _viewModel = State(
            initialValue: CollectionViewModel(store: store, enforcement: active)
        )
        let updates = UpdateController(
            driver: Self.makeUpdater(),
            authority: authority,
            notices: UpdateNotices(),
            checksAutomatically: store.preferences.checksForUpdatesAutomatically,
            handoff: scenery ? nil : UpdateHandoff(defaults: .standard, build: AboutInfo.current().build),
            // The end-of-Commitment dialog stays until dismissed, and the
            // install offer waits its turn rather than firing over it
            // (ux-overhaul wireframes, The end of a Commitment).
            awaitQuietMoment: { [weak active] in
                while let active, active.isShowingExpiryAcknowledgment, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        )
        self.updates = updates

        // The supported uninstall (ADR 0001, ticket 0016). It asks the same
        // daemon everything else asks, and its refusal during a Commitment is
        // repeated by the privileged half — `RetreatDaemon --uninstall` — which
        // nobody has to come through this app to reach.
        let uninstaller = UninstallCoordinator(
            authority: authority,
            systemExtension: SystemExtensionDeactivator(),
            daemon: SMAppServiceDaemonUnregistration(),
            collection: CollectionDirectoryRemoval(),
            presenter: UninstallDialogs()
        )

        let settings = SettingsModel(
            store: store,
            loginItem: scenery ? SceneryLoginItem() : SMAppServiceLoginItem(),
            updateChecks: updates,
            uninstaller: scenery ? nil : uninstaller
        )
        _settings = State(initialValue: settings)

        // Both fed from the one subscription, so the updater's idea of whether
        // a Commitment is running cannot drift from what the window is showing.
        // The push only ever *triggers* the updater; what it may do about it is
        // checked against the daemon again (ADR 0016).
        let adopt: @MainActor @Sendable (DaemonStatus) -> Void = { [active, updates] status in
            if active.apply(status) { updates.apply(status) }
        }
        let session = DaemonSession(authority: authority, adopt: adopt, disconnected: {
            active.markDisconnected()
            updates.markDisconnected()
        })
        let checker = DaemonEnforcementReadinessChecker(authority: authority, adopt: adopt)
        readinessChecker = checker
        let activator = SystemExtensionActivator(authority: authority)
        setup = OnboardingModel(
            systemExtension: scenery
                ? StubSystemExtensionApproval(approval: .approved)
                : SystemExtensionApprovalSource(activator: activator),
            backgroundItem: scenery
                ? StubBackgroundItemApproval(approval: .approved)
                : BackgroundItemApprovalSource(),
            filterConsent: DaemonFilterConsentSource(authority: authority, session: session, adopt: adopt),
            enforcementTest: checker,
            enforcement: active,
            settings: scenery ? RecordedSystemSettings() : WorkspaceSystemSettings(),
            launchAtLogin: settings,
            approvedBeat: .seconds(1.5),
            currentStatus: { active.isDisconnected ? nil : active.daemonStatus },
            completion: scenery ? nil : .standard
        )
        self.session = session

        // Both wired here, at process start, and deliberately not from a view.
        //
        // Presence is what arms the filter and ADR 0014 disarms on *quitting*
        // an idle Retreat — not on closing a window — so the session cannot
        // belong to one. And the termination policy has to be able to answer
        // during a Commitment even if no window ever appeared, so it cannot
        // wait for one either.
        session.start()

        // The countdown belongs to the process for the same reason: the menu
        // bar shows the remaining time whether or not a window is open, and a
        // ticker a window owned would stop with the last one (ticket 0013).
        active.startCountdown()

        RetreatAppDelegate.flushStorage = { store.flush() }
        RetreatAppDelegate.statusSource = { [active] in active.daemonStatus }
        RetreatAppDelegate.launchRuling = { [settings] in
            LoginLaunch.ruling(
                cause: .ofCurrentAppleEvent(),
                showsMenuBarExtra: settings.showsMenuBarExtra
            )
        }
        RetreatAppDelegate.menuBarIsShown = { [settings] in settings.showsMenuBarExtra }
    }

    var body: some Scene {
        // A `Window` rather than a `WindowGroup`: Retreat has one main window,
        // and a second copy of it would be a second rendering of the single
        // truth ADR 0006 exists to keep singular — two countdowns to disagree,
        // two Start entry points, two status cards. It also makes the menu bar's
        // "Open Retreat" bring *the* window forward rather than mint another.
        Window("Retreat", id: Self.mainWindowID) {
            MainWindow(
                viewModel: viewModel,
                active: active,
                authority: authority,
                readinessChecker: readinessChecker,
                router: router,
                setup: setup
            )
        }
        // Kept, deliberately, over a window that can be squashed to any size.
        //
        // The header changes with status, and the Degraded one is the worst
        // state the product has: a window shrunk until "Retreat is not blocking
        // anything" is clipped would be lying by omission (ADR 0018, ui-spec
        // §11). `.contentMinSize` is what guarantees the window is always at
        // least as tall as the truth it is showing.
        //
        // The obligation that comes with it: **everything this scene composes
        // must state a width floor**, because AppKit works the minimum out by
        // proposing a zero-width size to the content. A view left outside a
        // floor is measured at width 0, and text measured at width 0 is
        // effectively unbounded in height — which is exactly how the Degraded
        // header made the window 3327pt tall and unshrinkable (issue #81).
        // ``MainWindow`` carries that floor for this scene.
        .windowResizability(.contentMinSize)

        // The same `active` the window reads, so the two surfaces render one
        // truth rather than two subscriptions that could drift (ADR 0006,
        // ui-spec §2 principle 6). One process, so the daemon counts one
        // announced user interface and ticket 0014 needs no new rule.
        MenuBarExtra(isInserted: showsMenuBarExtra) {
            MenuBarContentView(
                active: active,
                router: router,
                mainWindowID: Self.mainWindowID
            )
        } label: {
            MenuBarStatusLabel(active: active)
        }
        // A plain system menu (screens.html, Menu bar): the brand lives in the
        // template glyph, the status in header items — the menu is macOS's.
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: settings, setup: setup)
        }
    }

    /// A binding built by hand: a scene body cannot declare the `@Bindable` a
    /// view would use.
    ///
    /// **This is a scene-level observation, and what it writes it also reads.**
    /// `MenuBarExtra` echoes the status item's current visibility back through
    /// this binding on every scene update, so the setter runs constantly with
    /// the value the preference already holds. That is only survivable because
    /// ``CollectionStore/preferences`` refuses to publish an assignment that
    /// changes nothing — without that, each echo invalidates the scene that
    /// read it and the graph spins forever (issue #52). Anything else read
    /// here owes the same guarantee; anything that cannot give it belongs in a
    /// view, the way ``MenuBarStatusLabel`` holds the status.
    private var showsMenuBarExtra: Binding<Bool> {
        Binding(
            get: { settings.showsMenuBarExtra },
            set: { settings.showsMenuBarExtra = $0 }
        )
    }
}


private final class SceneryLoginItem: LoginItemRegistering {
    var status: LoginItemStatus = .notRegistered
    func setEnabled(_ enabled: Bool) { status = enabled ? .enabled : .notRegistered }
}
