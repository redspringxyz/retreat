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
    /// Both this and the readiness checker are stubs until their tickets land —
    /// 0014 installs the daemon and swaps in `XPCCommitmentAuthorityClient`,
    /// 0007 replaces the checker with the real end-to-end enforcement
    /// validation. The stub checker reports "not proven" by default, because
    /// until that check exists that is the only truthful answer (ADR 0014).
    @State private var authority: any CommitmentAuthorityClient =
        StubCommitmentAuthorityClient()
    private let readinessChecker: any EnforcementReadinessChecking =
        StubEnforcementReadinessChecker()

    init() {
        let directory =
            (try? CollectionStore.applicationSupportDirectory())
            ?? URL.applicationSupportDirectory.appending(
                path: "Retreat", directoryHint: .isDirectory)
        _viewModel = State(
            initialValue: CollectionViewModel(
                store: CollectionStore(directory: directory),
                // Ticket 0003 landed the daemon and its `DaemonStatus`, but
                // nothing installs or connects to it yet (that is ticket 0014,
                // and the filter is 0005). Until then the only truthful state
                // is setup-incomplete: Retreat must never claim enforcement it
                // has not verified (ui-spec §2, ADR 0014). Wiring this up means
                // mapping `RetreatIPC.CommitmentStatus` onto
                // ``EnforcementStatus`` behind ``EnforcementStatusSource``.
                enforcement: StubEnforcementStatusSource(status: .setupIncomplete)
            )
        )
    }

    var body: some Scene {
        WindowGroup("Retreat") {
            MainWindow(
                viewModel: viewModel,
                authority: authority,
                readinessChecker: readinessChecker
            )
            .task { systemExtension.activateIfSupported() }
        }
        .windowResizability(.contentMinSize)
    }
}
