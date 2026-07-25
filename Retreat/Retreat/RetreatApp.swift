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
                // Ticket 0003's daemon is not wired yet. Until it is, the app
                // reports Idle rather than claiming a Commitment it cannot see;
                // ticket 0014 replaces this with the XPC-backed source.
                enforcement: StubEnforcementStatusSource(status: .idle)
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
