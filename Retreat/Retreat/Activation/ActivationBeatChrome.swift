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

/// The Back / Continue row at the foot of a beat.
struct ActivationBeatFooter: View {
    var leading: AnyView?
    let continueTitle: String
    var isContinueEnabled = true
    var isProminent = true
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
                .tint(isProminent ? Color.accentColor : Color.secondary)
                .disabled(!isContinueEnabled)
                .keyboardShortcut(.defaultAction)
        }
    }
}
