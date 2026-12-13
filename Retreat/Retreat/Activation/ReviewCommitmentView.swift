import RetreatCore
import SwiftUI

/// Screen 2 — review and begin (ux-overhaul wireframes).
///
/// The review is the confirmation: one screen carries the headline, the full
/// list, the one-way rule (its only appearance in the flow), readiness, and
/// the confirm. **A plain button is enough** — "Start Commitment" is a
/// standard default button, so it works with Return, VoiceOver, and switch
/// control for free; the deliberateness lives in the flow and the review
/// itself, not in an input trick.
///
/// When verification fails this same screen becomes the refusal: the
/// readiness line turns into one plain sentence and Try Again stands in place
/// of Begin. No separate screen.
struct ReviewCommitmentView: View {
    @Bindable var model: ActivationFlowModel

    /// Non-nil when the flow stands refused.
    let refusal: ActivationRefusal?

    var formatter = ProjectedEndTimeFormatter()

    @State private var isShowingProjectionCaveat = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                if let summary = model.summary(formatter: formatter) {
                    heading(summary)
                }

                if let proposal = model.proposal {
                    FlowingDomains(domains: proposal.orderedDomains)
                }

                oneWayNote
                status
            }
            .padding(EdgeInsets(top: 20, leading: 26, bottom: 20, trailing: 26))
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().paletteLine()
            footer
        }
        .keepingEnforcementReadinessCurrent(model)
    }

    private func heading(_ summary: ActivationSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.headline)
                .font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                // The projection slides forward with the clock while the user
                // reads; re-rendered on a schedule rather than frozen.
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text(liveConsequence)
                        .foregroundStyle(.secondary)
                }
                // The powered-off caveat, behind the flow's one ⓘ.
                Button {
                    isShowingProjectionCaveat = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Why the end time can change")
                .popover(isPresented: $isShowingProjectionCaveat) {
                    Text(ProjectedEndTimeFormatter.poweredOffCaveat)
                        .font(.callout)
                        .frame(width: 260)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                }
            }
        }
    }

    private var liveConsequence: String {
        model.summary(formatter: formatter)?.consequence ?? ""
    }

    /// The one-way rule, said once, here, at the moment of commitment.
    private var oneWayNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "arrow.forward")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(ActivationCopy.oneWayNote)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.noteWash, in: RoundedRectangle(cornerRadius: 9))
    }

    /// Readiness, activation-in-flight, or the inline refusal.
    @ViewBuilder
    private var status: some View {
        if let refusal {
            VStack(alignment: .leading, spacing: 6) {
                Text(refusal.headline)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup(ActivationCopy.refusalDetailsHandle) {
                    Text(refusal.causeDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.callout)
            }
        } else if model.isActivating {
            statusLine(ActivationCopy.startingCommitment, isBusy: true)
        } else {
            switch model.readinessSummary {
            case .checking:
                statusLine(ActivationCopy.readinessChecking, isBusy: true)
            case .expired:
                statusLine(ActivationCopy.readinessExpired, isBusy: true)
            case .ready:
                Label(ActivationCopy.readinessReady, systemImage: "checkmark")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Palette.active)
            }
        }
    }

    private func statusLine(_ text: String, isBusy: Bool) -> some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button(ActivationCopy.backTitle, action: model.goBack)
                .disabled(model.isActivating)
            Spacer(minLength: 8)
            Button(ActivationCopy.cancelTitle, action: model.cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(model.isActivating)
            if refusal != nil {
                Button(ActivationCopy.tryAgainTitle) {
                    Task { await model.retry() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isCheckingReadiness)
            } else {
                Button(ActivationCopy.beginTitle) {
                    Task { await model.beginCommitment() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canConfirm)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 26, bottom: 14, trailing: 26))
        .background(Palette.chrome)
    }
}
