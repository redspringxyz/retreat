import SwiftUI

/// The four-dot progress rail every beat carries (Activation Flow wireframe).
///
/// It exists to make the flow's length visible up front: the user should know
/// on beat 1 that there are four beats and that the last one is a deliberate
/// confirmation, not a surprise.
struct ActivationProgressRail: View {
    let currentBeat: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(1...4, id: \.self) { beat in
                step(beat)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ActivationCopy.stepIndicator(currentBeat))
    }

    @ViewBuilder
    private func step(_ beat: Int) -> some View {
        let isDone = beat < currentBeat
        let isCurrent = beat == currentBeat
        ZStack {
            Circle()
                .fill(
                    isDone
                        ? Color.green.opacity(0.85)
                        : isCurrent ? Color.accentColor : Color.secondary.opacity(0.18)
                )
            if isDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            } else {
                Text("\(beat)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isCurrent ? Color.white : Color.secondary)
            }
        }
        .frame(width: 26, height: 26)
    }
}

/// The heading pair each beat opens with.
struct ActivationBeatHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A card the user picks: a Group, All Websites, a duration preset.
///
/// One shape for both choosing beats, so a chosen Group and a chosen duration
/// read as the same kind of decision rather than two designs that happen to
/// look similar.
struct ActivationChoiceCard<Content: View>: View {
    let isChosen: Bool
    var isDashed = false
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .padding(EdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16))
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isChosen ? Color.accentColor.opacity(0.11) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            isChosen ? Color.accentColor : Color.secondary.opacity(0.30),
                            style: StrokeStyle(
                                lineWidth: isChosen ? 1.5 : 1,
                                dash: isDashed && !isChosen ? [4, 3] : []
                            )
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }
}

/// The one line that says where enforcement readiness stands, wherever a beat
/// depends on it (ui-spec §8 beat 3).
///
/// It is never blank: an answer that aged out says so, rather than leaving a
/// dead forward action with no explanation beside it.
struct EnforcementReadinessLine: View {
    let summary: ActivationFlowModel.ReadinessSummary

    var body: some View {
        switch summary {
        case .checking:
            checking(ActivationCopy.readinessChecking)
        case .expired:
            checking(ActivationCopy.readinessExpired)
        case .ready:
            Label(ActivationCopy.readinessReady, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(.green)
        }
    }

    private func checking(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
    }
}

/// The Back / Continue row at the foot of a beat.
struct ActivationBeatFooter: View {
    var leading: AnyView?
    let continueTitle: String
    var isContinueEnabled = true
    let onContinue: () -> Void
    var onBack: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if let onBack {
                Button(ActivationCopy.backTitle, action: onBack)
                    .buttonStyle(.link)
            }
            if let leading {
                leading
            }
            Spacer(minLength: 8)
            Button(continueTitle, action: onContinue)
                .buttonStyle(.borderedProminent)
                .disabled(!isContinueEnabled)
                .keyboardShortcut(.defaultAction)
        }
    }
}
