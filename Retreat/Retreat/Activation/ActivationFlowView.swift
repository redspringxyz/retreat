import RetreatCore
import RetreatIPC
import RetreatStorage
import SwiftUI

/// The dedicated activation flow, presented as a sheet off the main window
/// (ui-spec §8): What → How long → Preview → Confirm, with the refused state
/// as its terminal branch.
///
/// The flow is a sheet rather than something inline because activation is
/// irreversible: the user should be somewhere on purpose, with only one path
/// forward and one way out (ADR 0004, ui-spec §2 principle 1).
struct ActivationFlowView: View {
    @Bindable var model: ActivationFlowModel

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()

            VStack(spacing: 0) {
                // One rail, driven by the step itself, so a beat cannot render
                // a position the flow is not actually in. The refusal is not a
                // beat and shows no rail.
                if let beat = model.step.beatNumber {
                    ActivationProgressRail(currentBeat: beat)
                        .frame(
                            maxWidth: .infinity,
                            alignment: model.step == .confirm ? .center : .leading
                        )
                        .padding(.bottom, model.step == .confirm ? 26 : 20)
                }

                switch model.step {
                case .chooseWhat:
                    ChooseWhatBeatView(model: model)
                case .chooseDuration:
                    ChooseDurationBeatView(model: model)
                case .preview:
                    ActivationPreviewView(model: model)
                case .confirm:
                    ActivationConfirmView(model: model)
                case .refused(let refusal):
                    RefusedActivationView(
                        refusal: refusal,
                        isRetrying: model.isCheckingReadiness,
                        onRetry: { Task { await model.retry() } },
                        onClose: model.cancel
                    )
                }
            }
            .padding(EdgeInsets(top: 24, leading: 26, bottom: 24, trailing: 26))
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 560, height: 640)
    }

    private var titleBar: some View {
        ZStack {
            Text(isConfirming ? ActivationCopy.confirmWindowTitle : ActivationCopy.windowTitle)
                .font(.system(size: 13, weight: .semibold))
            HStack {
                Spacer()
                Button(ActivationCopy.cancelTitle, action: model.cancel)
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14))
    }

    private var isConfirming: Bool {
        model.step == .confirm
    }
}

extension View {
    /// Keeps the enforcement readiness answer current while a beat that depends
    /// on it is on screen.
    ///
    /// Activation rests on evidence, and evidence goes stale. Polling for
    /// staleness — rather than checking once on appear — means a user who
    /// leaves the confirm screen open over lunch comes back to a re-established
    /// check or an honest refusal, never to a live control backed by a
    /// ten-minute-old answer.
    ///
    /// The tick is a second; the *check* still only runs when the last answer
    /// has aged past ``ReadinessResult/maximumAge``, so the underlying probe
    /// sees at most one call every two minutes. The short tick is what keeps
    /// the window in which the beat says "checking again" honest rather than
    /// leaving a dead control sitting there.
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

    static func chooseSocial(_ model: ActivationFlowModel) {
        guard let social = model.groups.first(where: { $0.name == "Social" }) else { return }
        model.selectionDraft.toggleGroup(social.id)
    }
}

#Preview("Beat 1 — What") {
    ActivationFlowView(model: ActivationPreviewFixtures.model())
}

#Preview("Beat 1 — All Websites chosen") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task { ActivationPreviewFixtures.chooseAllWebsites(model) }
}

#Preview("Beat 2 — How long") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseSocial(model)
            model.continueFromWhat()
        }
}

#Preview("Beat 2 — Custom duration") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseSocial(model)
            model.continueFromWhat()
            model.duration.mode = .custom
            model.duration.customHours = 3
            model.duration.customMinutes = 30
        }
}

#Preview("Beat 3 — Preview") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            model.continueFromWhat()
            await model.continueFromDuration()
        }
}

#Preview("Beat 4 — Deliberate confirm") {
    @Previewable @State var model = ActivationPreviewFixtures.model()
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            model.continueFromWhat()
            await model.continueFromDuration()
            model.continueToConfirm()
        }
}

#Preview("Refused — check didn’t pass") {
    @Previewable @State var model = ActivationPreviewFixtures.model(
        readiness: .notReady(.filterNotResponding)
    )
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            model.continueFromWhat()
            await model.continueFromDuration()
        }
}

#Preview("Refused — cause unknown") {
    @Previewable @State var model = ActivationPreviewFixtures.model(
        readiness: .notReady(.unspecified)
    )
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            model.continueFromWhat()
            await model.continueFromDuration()
        }
}

#Preview("Refused — daemon unreachable at activation") {
    @Previewable @State var model = ActivationPreviewFixtures.model(
        activationFailure: .daemonUnavailable(detail: "not installed")
    )
    ActivationFlowView(model: model)
        .task {
            ActivationPreviewFixtures.chooseAllWebsites(model)
            model.continueFromWhat()
            await model.continueFromDuration()
            model.continueToConfirm()
            await model.beginCommitment()
        }
}

#endif
