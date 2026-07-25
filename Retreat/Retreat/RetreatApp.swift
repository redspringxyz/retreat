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
                // No privileged components exist yet (tickets 0003/0005) and
                // onboarding has not been built (0012), so the only truthful
                // state to report is setup-incomplete: Retreat must never claim
                // enforcement it has not verified (ui-spec §2, ADR 0014).
                // Ticket 0014 replaces this with the XPC-backed source.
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
