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

    /// The Commitment authority, held for the app's lifetime rather than built
    /// inside `body`: it carries state, and a fresh one on every re-evaluation
    /// would be a fresh idea of what is running.
    ///
    /// The client is still a stub until ticket 0014 installs the daemon and
    /// swaps in `XPCCommitmentAuthorityClient`. The readiness checker is not:
    /// ticket 0007 landed the real end-to-end validation, and this asks for it
    /// over whatever client is wired. Against the stub that answers "never
    /// validated" — the only truthful answer while nothing is installed
    /// (ADR 0014) — so the Start entry point stays refused until 0014 connects
    /// a real daemon, at which point the same line starts reporting real
    /// verdicts with no further change here.
    @State private var authority: any CommitmentAuthorityClient
    private let readinessChecker: any EnforcementReadinessChecking

    /// The window's single source of truth about enforcement, and its only
    /// subscriber to the daemon's status stream (ticket 0010).
    ///
    /// The collection reads its ``EnforcementStatus`` from this same object, so
    /// the status card, the ribbon, the collection edit hint and the Start entry
    /// point cannot disagree about what is running (ui-spec §2 principle 6).
    /// Against the stub client it reports what the stub knows — which, until
    /// ticket 0014 connects a daemon, is a Mac whose enforcement has never been
    /// validated, and therefore setup-incomplete. Retreat must never claim
    /// enforcement it has not verified (ADR 0014).
    @State private var active: ActiveCommitmentModel

    init() {
        let authority = StubCommitmentAuthorityClient()
        _authority = State(initialValue: authority)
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
        }
        .windowResizability(.contentMinSize)
    }
}
