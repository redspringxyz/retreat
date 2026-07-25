import RetreatCore
import SwiftUI

/// Beat 4 — the deliberate confirmation (App Map decision #1, ADR 0004).
///
/// A screen of its own, reached only from a preview whose readiness check
/// passed. It restates the whole Commitment in one sentence and offers exactly
/// one forward action: a press-and-hold. There is no default-focused button
/// here, so Return does not start a Commitment.
struct ActivationConfirmView: View {
    @Bindable var model: ActivationFlowModel
    var formatter = ProjectedEndTimeFormatter()

    var body: some View {
        VStack(spacing: 0) {
            // The Commitment has not started yet, so the projected End Time in
            // the summary keeps sliding forward while the user decides.
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                if let summary = model.summary(formatter: formatter) {
                    VStack(spacing: 0) {
                        Text(summary.headline)
                            .font(.system(size: 22, weight: .bold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 10)

                        Text(summary.consequence)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 8)
                    }
                }
            }

            Text(ActivationCopy.lastStep)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 28)

            if model.isActivating {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(ActivationCopy.startingCommitment)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(height: 62)
            } else {
                HoldToBeginControl(
                    title: ActivationCopy.holdTitle,
                    instruction: ActivationCopy.holdInstruction,
                    isEnabled: model.canConfirm
                ) {
                    Task { await model.beginCommitment() }
                }
            }

            // The readiness answer can age out while the user is deciding.
            // Rather than letting the control sit there dead and silent, the
            // beat says where readiness stands and re-establishes it.
            if !model.isActivating, model.readinessSummary != .ready {
                EnforcementReadinessLine(summary: model.readinessSummary)
                    .padding(.top, 12)
            }

            Button(ActivationCopy.backToPreview, action: model.goBack)
                .buttonStyle(.link)
                .padding(.top, 22)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .keepingEnforcementReadinessCurrent(model)
    }
}
