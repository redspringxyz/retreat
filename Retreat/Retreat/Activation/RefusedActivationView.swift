import SwiftUI

/// The refused-activation terminal state (Hard States wireframe C1, ADR 0014,
/// story 26).
///
/// Refused, not warned. The only forward action is Retry; there is no control
/// on this screen — not even a quiet one — that starts a Commitment Retreat
/// could not verify it would enforce.
struct RefusedActivationView: View {
    let refusal: ActivationRefusal
    var isRetrying = false
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "exclamationmark")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.orange)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.orange.opacity(0.12)))
                .overlay(Circle().strokeBorder(Color.orange.opacity(0.55), lineWidth: 1.5))
                .padding(.bottom, 20)

            Text(refusal.title)
                .font(.system(size: 20, weight: .bold))
                .padding(.bottom, 8)

            Text(refusal.body)
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 5) {
                Text(refusal.causeHeading.uppercased())
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Text(refusal.causeDetail)
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(EdgeInsets(top: 12, leading: 15, bottom: 12, trailing: 15))
            .background(RoundedRectangle(cornerRadius: 9).fill(.quaternary.opacity(0.25)))
            .padding(.bottom, 22)

            HStack(spacing: 10) {
                Button(ActivationCopy.cancelTitle, action: onClose)
                Button(refusal.retryTitle, action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .disabled(isRetrying)
            }
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }
}
