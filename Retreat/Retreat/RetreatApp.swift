//
//  RetreatApp.swift
//  Retreat
//
//  Created by Loren Riesenfeld on 7/24/26.
//

import RetreatCore
import RetreatStorage
import SwiftUI

@main
struct RetreatApp: App {
    @State private var viewModel: CollectionViewModel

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
            CollectionWindow(viewModel: viewModel)
        }
        .windowResizability(.contentMinSize)
    }
}
