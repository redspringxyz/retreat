import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The main window and the flows that open off it.
///
/// ``CollectionWindow`` stays a presentation surface with a
/// ``CollectionWindow/onStartCommitment`` seam; this view is what that seam
/// leads to. Keeping the composition here means the same activation and
/// strengthen flows can later be opened from the menu bar (ticket 0013) without
/// the collection UI knowing anything about it.
///
/// The one rule this view exists to make structural: **while a Commitment is
/// running, the Start entry point opens strengthening** (ADR 0006, story 30).
/// There is no branch here that could produce a second Commitment, and none
/// that could stop or shorten the one running.
struct MainWindow: View {
    @Bindable var viewModel: CollectionViewModel

    /// The window's one source of truth about the running Commitment. Every
    /// status in it comes from ``DaemonSession``, which is the app's only
    /// subscriber to the daemon's stream.
    @Bindable var active: ActiveCommitmentModel

    /// The XPC-backed Commitment authority in the shipping app; a stub in
    /// previews and tests. Ticket 0007's real end-to-end validation sits behind
    /// the readiness checker.
    let authority: any CommitmentAuthorityClient
    let readinessChecker: any EnforcementReadinessChecking

    @State private var activation: ActivationFlowModel?

    var body: some View {
        VStack(spacing: 0) {
            statusHeader

            CollectionWindow(
                viewModel: viewModel,
                onStartCommitment: startOrStrengthen,
                showsEnforcementRibbon: !showsStatusHeader,
                onFinishSetup: finishSetup
            )
        }
        // One ticker for as long as the window is open. The subscription itself
        // belongs to ``DaemonSession``, which the app scene runs — it outlives
        // any one window and carries this process's presence with it.
        .task { await active.runCountdown() }
        .task { await active.refresh() }
        .sheet(item: $activation) { model in
            ActivationFlowView(model: model)
        }
        .sheet(item: $active.sheet) { sheet in
            StrengthenSheet(model: active, sheet: sheet)
        }
    }

    @ViewBuilder
    private var statusHeader: some View {
        if active.isShowingExpiryAcknowledgment {
            ExpiredCommitmentView(model: active)
        } else if active.isActive {
            ActiveCommitmentView(model: active)
        } else if let degraded = active.degradedPresentation {
            // Fail-open with nothing running: Retreat is not blocking, and that
            // is too important to leave to a one-line ribbon (ADR 0018).
            UnverifiedEnforcementView(presentation: degraded)
        }
    }

    private var showsStatusHeader: Bool {
        active.isActive || active.isShowingExpiryAcknowledgment || active.isDegraded
    }

    /// The setup gate's one action, until ticket 0012's onboarding flow replaces
    /// it.
    ///
    /// It runs the thing the gate is actually waiting on: ADR 0014's end-to-end
    /// enforcement test, through the same checker the activation flow uses. A
    /// pass lands in the daemon's readiness report, the next status push clears
    /// the gate, and nothing here decides that for itself.
    ///
    /// What 0012 adds is the rest of the flow around it — the welcome, the
    /// live-detected permission checklist, and the running / passed / did-not-pass
    /// states with their named causes (Hard States wireframe A–B). This is the
    /// seam, not the flow.
    private func finishSetup() {
        Task {
            _ = await readinessChecker.checkReadiness()
            await active.refresh()
        }
    }

    /// The single start entry point.
    ///
    /// While a Commitment is running this opens strengthening and nothing else
    /// — there is no path here that appears to create a second Commitment
    /// (ADR 0006, ui-spec §8).
    private func startOrStrengthen() {
        if active.isActive {
            active.presentStrengthenChooser()
            return
        }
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
        case .activated(let status):
            // The daemon is the authority on what just started; adopting its
            // reply is how the status card appears without the window forming a
            // second opinion about the Commitment.
            active.apply(status)
        case .alreadyActive:
            // A Commitment was already running, so this was a strengthen all
            // along (story 30). The refusal carries the Commitment, but asking
            // the authority for its whole answer brings enforcement health and
            // readiness with it — one round trip instead of a status this
            // window assembled itself.
            Task {
                await active.refresh()
                active.presentStrengthenChooser()
            }
        case .cancelled:
            break
        }
    }
}
