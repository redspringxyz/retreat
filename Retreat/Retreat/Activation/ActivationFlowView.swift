import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The activation flow, presented as a sheet off the main window: two screens
/// for two decisions — Choose, then Review and begin (ux-overhaul wireframes).
///
/// The flow is a sheet rather than something inline because activation is
/// irreversible: the user should be somewhere on purpose, with only one path
/// forward and one way out (ADR 0004). The weight comes from the unhurried
/// flow and the full review — not from stacked warnings or an input trick.
struct ActivationFlowView: View {
    @Bindable var model: ActivationFlowModel

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().paletteLine()

            switch model.step {
            case .choose:
                ChooseCommitmentView(model: model)
            case .review:
                ReviewCommitmentView(model: model, refusal: nil)
            case .refused(let refusal):
                // The refusal is the review screen wearing its refused state —
                // same facts, Try Again in place of Begin. No separate screen.
                ReviewCommitmentView(model: model, refusal: refusal)
            }
        }
        // Content-sized: fixed width, the height is the screen's.
        .frame(width: 540)
        .background(Palette.content)
    }

    private var titleBar: some View {
        Text(ActivationCopy.windowTitle)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Palette.chrome)
    }
}

extension View {
    /// Keeps the enforcement readiness answer current while a screen that
    /// depends on it is on screen.
    ///
    /// Activation rests on evidence, and evidence goes stale. Polling for
    /// staleness — rather than checking once on appear — means a user who
    /// leaves the review open over lunch comes back to a re-established check
    /// or an honest refusal, never to a live control backed by a
    /// ten-minute-old answer.
    ///
    /// The tick is a second; the *check* still only runs when the last answer
    /// has aged past ``ReadinessResult/maximumAge``, so the underlying probe
    /// sees at most one call every two minutes.
    func keepingEnforcementReadinessCurrent(_ model: ActivationFlowModel) -> some View {
        task {
            while !Task.isCancelled {
                await model.refreshReadinessIfStale()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

@MainActor
private enum ActivationPreviewFixtures {
    static func model(
        readiness: EnforcementReadiness = .ready,
        activationFailure: DaemonError? = nil
    ) -> ActivationFlowModel {
        let store = SampleCollection.populatedStore()
        return ActivationFlowModel(
            websites: store.websites,
            groups: store.groups,
            authority: StubCommitmentAuthorityClient(activationFailure: activationFailure),
            readinessChecker: StubEnforcementReadinessChecker(readiness: readiness)
        )
    }

    static func chooseAllWebsites(_ model: ActivationFlowModel) {
        model.selectionDraft.chooseAllWebsites()
    }
}

#Preview("Screen 1 — Choose") {
    ActivationFlowView(model: ActivationPreviewFixtures.model())
}

#Preview("Screen 1 — All websites chosen") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task { ActivationPreviewFixtures.chooseAllWebsites(model) }
}

#Preview("Screen 2 — Review and begin") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            await model.continueToReview()
        }
}

#Preview("Screen 2 — Refused") {
    @Previewable @State var model = ActivationPreviewFixtures.model(
        readiness: .notReady(.filterNotResponding)
    )
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            await model.continueToReview()
        }
}

#endif
