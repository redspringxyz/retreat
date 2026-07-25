import SwiftUI

/// The moment a Commitment ends (App Map decision #7, ADR 0011).
///
/// One line, one button, and then the window is back where it started. There
/// are no statistics here and there is nowhere for any to come from: Retreat
/// keeps no streaks, no time-saved estimates, no blocked-attempt counts and no
/// history of the Commitment that just finished. The moment closes itself after
/// a short interval for a user who has already walked away.
struct ExpiredCommitmentView: View {
    let model: ActiveCommitmentModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(ActiveCommitmentCopy.expiredTitle)
                    .font(.system(size: 14, weight: .semibold))
                Text(ActiveCommitmentCopy.expiredBody)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(ActiveCommitmentCopy.expiredDone, action: model.acknowledgeExpiry)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
        .background(.quaternary.opacity(0.3))
        .overlay(alignment: .bottom) { Divider() }
        // The return to Idle is not started here. The model schedules it when
        // it adopts the expired status, because this window is not the only
        // surface showing the beat — the menu bar shows it too, and can be the
        // only thing on screen (ticket 0013).
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(ActiveCommitmentCopy.expiredTitle) \(ActiveCommitmentCopy.expiredBody)"
        )
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Commitment ended") {
    ExpiredCommitmentView(model: SampleCollection.expiredModel())
        .frame(width: 780)
}

#endif
