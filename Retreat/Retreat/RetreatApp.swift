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

@main
struct RetreatApp: App {
    /// The requirement this process demands of the daemon it talks to.
    ///
    /// The mirror image of the daemon's own, and for the same reason: the
    /// development loop loads an unsigned daemon from `Scripts/dev-daemon.sh`,
    /// where there is no Developer ID signature to pin. A release build refuses
    /// to talk to a daemon that is not Retreat's. What the requirement *says*
    /// is provisional; see ``CodeSigningRequirement`` and issue #8.
    #if DEBUG
        private static let daemonRequirement: CodeSigningRequirement? = nil
    #else
        private static let daemonRequirement: CodeSigningRequirement? = .official
    #endif

    @State private var viewModel: CollectionViewModel

    /// ADR 0014 keeps the filter system extension installed and authorized at
    /// all times, so every launch asks for it. macOS only shows an approval
    /// prompt when something is actually missing.
    ///
    /// Bare on purpose: the checklist, the "Open System Settings" deep link and
    /// the denied/stuck recovery panel are ticket 0012's onboarding flow, and
    /// this ticket stops at the request so 0012 has a real activation state to
    /// render rather than a mock.
    private let systemExtension = SystemExtensionActivator()

    /// The termination policy: quitting during a Commitment states what
    /// continues before it goes (ADR 0013). Held by AppKit, wired to the
    /// window's status below.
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

    init() {
        let authority = XPCCommitmentAuthorityClient(
            codeSigningRequirement: Self.daemonRequirement
        )
        self.authority = authority
        readinessChecker = DaemonEnforcementReadinessChecker(authority: authority)

        let directory =
            (try? CollectionStore.applicationSupportDirectory())
            ?? URL.applicationSupportDirectory.appending(
                path: "Retreat", directoryHint: .isDirectory)
        let store = CollectionStore(directory: directory)

        // The one place the real notification centre is wired in. Everything
        // else — previews, tests — gets the inert poster, so nothing but the
        // shipping app can put a banner on someone's screen (ui-spec §14).
        let active = ActiveCommitmentModel(
            authority: authority,
            collection: store,
            notifier: UserNotificationPoster()
        )
        _active = State(initialValue: active)
        _viewModel = State(
            initialValue: CollectionViewModel(store: store, enforcement: active)
        )
        session = DaemonSession(authority: authority) { [active] status in
            active.apply(status)
        }
    }

    var body: some Scene {
        WindowGroup("Retreat") {
            MainWindow(
                viewModel: viewModel,
                active: active,
                authority: authority,
                readinessChecker: readinessChecker
            )
            .task { systemExtension.activateIfSupported() }
            // Opening Retreat arms and validates the filter, and keeps doing so
            // across a daemon that goes away and comes back (ADR 0014). Started
            // rather than awaited: the session belongs to the process, so
            // closing this window does not end it.
            .onAppear { session.start() }
            // The termination policy reads the same status the window renders,
            // so the dialog can never disagree with the status card about
            // whether a Commitment is running.
            .onAppear { appDelegate.currentStatus = { [active] in active.daemonStatus } }
        }
        .windowResizability(.contentMinSize)
    }
}
