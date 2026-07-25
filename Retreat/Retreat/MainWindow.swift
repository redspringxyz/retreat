import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The main window and the flows that open off it.
///
/// ``CollectionWindow`` stays a presentation surface with a
/// ``CollectionWindow/onStartCommitment`` seam; this view is what that seam
/// leads to. Keeping the composition here means the same activation flow can
/// later be opened from the menu bar (ticket 0013) without the collection UI
/// knowing anything about it.
struct MainWindow: View {
    @Bindable var viewModel: CollectionViewModel

    /// Ticket 0014 swaps this for the XPC-backed client; ticket 0007 swaps the
    /// readiness checker for the real end-to-end validation. Nothing else about
    /// the flow changes when either lands.
    let authority: any CommitmentAuthorityClient
    let readinessChecker: any EnforcementReadinessChecking

    @State private var activation: ActivationFlowModel?

    var body: some View {
        CollectionWindow(viewModel: viewModel, onStartCommitment: startCommitment)
            .sheet(item: $activation) { model in
                ActivationFlowView(model: model)
            }
    }

    private func startCommitment() {
        // While a Commitment is active every start entry point is a strengthen
        // entry point (ADR 0006, ticket 0010). Until that flow exists there is
        // simply nothing here — never a second activation path.
        guard viewModel.status.canStartCommitment else { return }

        activation = ActivationFlowModel(
            websites: viewModel.collectionSnapshot,
            groups: viewModel.groups,
            authority: authority,
            readinessChecker: readinessChecker,
            onFinish: finish
        )
    }

    private func finish(_ outcome: ActivationFlowModel.Outcome) {
        activation = nil
        switch outcome {
        case .activated, .alreadyActive:
            // Ticket 0010 owns the active status surface and the strengthen
            // flow this hands off to. Until then the window's own status
            // source is the single truth, and it is the daemon that changed —
            // not anything this flow holds.
            break
        case .cancelled:
            break
        }
    }
}
