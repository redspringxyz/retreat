import RetreatCore
import SwiftUI

/// Beat 3 — the preview (ui-spec §8, ADR 0005, 0015).
///
/// Review only: nothing here starts anything. It shows the concrete Scope
/// resolved *now* — this is the snapshot the daemon will enforce, not an
/// estimate of one — the projected End Time with its tilde, qualifier and
/// powered-off explanation, the one-way rules in both directions, and the
/// current enforcement readiness.
struct ActivationPreviewView: View {
    @Bindable var model: ActivationFlowModel
    var formatter = ProjectedEndTimeFormatter()

    @State private var isShowingProjectionCaveat = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ActivationProgressRail(currentBeat: 3)
            ActivationBeatHeader(title: ActivationCopy.previewTitle)

            if let proposal = model.proposal {
                facts(proposal)
                scopeList(proposal)
            }

            oneWayRules
            readinessLine

            ActivationBeatFooter(
                continueTitle: "\(ActivationCopy.reviewAndConfirm) →",
                isContinueEnabled: model.canConfirm,
                onContinue: model.continueToConfirm,
                onBack: model.goBack
            )
        }
        .keepingEnforcementReadinessCurrent(model)
    }

    // MARK: - Duration & End Time

    private func facts(_ proposal: ActivationProposal) -> some View {
        HStack(alignment: .top, spacing: 12) {
            factCard(heading: ActivationCopy.durationHeading) {
                Text(DurationChoice.text(for: proposal.duration))
                    .font(.system(size: 19, weight: .bold))
            }

            factCard(heading: ActivationCopy.endTimeHeading, hasInfo: true) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(
                        formatter.text(
                            for: proposal.projectedEndTime(asOf: .now),
                            asOf: .now
                        )
                    )
                    .font(.system(size: 19, weight: .bold))
                    Text(ProjectedEndTimeFormatter.projectedQualifier)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func factCard(
        heading: String,
        hasInfo: Bool = false,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(heading.uppercased())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                if hasInfo {
                    // The powered-off caveat, one tap away wherever an End
                    // Time is printed (App Map decision #3).
                    Button {
                        isShowingProjectionCaveat = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Why the End Time can move later")
                    .popover(isPresented: $isShowingProjectionCaveat) {
                        Text(ProjectedEndTimeFormatter.poweredOffCaveat)
                            .font(.system(size: 12))
                            .frame(width: 260)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14)
                    }
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 12, leading: 15, bottom: 12, trailing: 15))
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.25)))
    }

    // MARK: - Scope

    private func scopeList(_ proposal: ActivationProposal) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(ActivationCopy.scopeHeading.uppercased())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("\(proposal.websiteCount)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14))
            .background(.quaternary.opacity(0.25))

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(proposal.orderedDomains, id: \.self) { domain in
                        Text(domain.name)
                            .font(.system(size: 13, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                        Divider()
                    }
                }
            }
            .frame(height: 132)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }

    // MARK: - One-way rules

    private var oneWayRules: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ActivationCopy.oneWayHeading)
                .font(.system(size: 12.5, weight: .semibold))
            Label(ActivationCopy.oneWayPermitted, systemImage: "checkmark")
                .font(.system(size: 12))
            Label(ActivationCopy.oneWayForbidden, systemImage: "xmark")
                .font(.system(size: 12))
        }
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 12, leading: 15, bottom: 12, trailing: 15))
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.09)))
    }

    // MARK: - Readiness

    @ViewBuilder
    private var readinessLine: some View {
        if model.isCheckingReadiness {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(ActivationCopy.readinessChecking)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        } else if model.canConfirm {
            Label(ActivationCopy.readinessReady, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(.green)
        }
    }
}
