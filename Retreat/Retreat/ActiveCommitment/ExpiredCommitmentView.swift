import SwiftUI

/// The moment a Commitment ends — its own dialog, not a band in the window
/// (ux-overhaul wireframes, The end of a Commitment).
///
/// No stats, no streaks, no celebration — the cairn mark and two sentences,
/// and there is nowhere for statistics to come from: Retreat keeps no history
/// of the Commitment that just finished (ADR 0011). **It waits for you**: the
/// dialog stays until dismissed, and nothing else is allowed to interrupt the
/// moment.
struct ExpiredCommitmentView: View {
    let model: ActiveCommitmentModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                // The cairn is the whole celebration (screens.html, expiry).
                CairnBadge(size: 40)

                Text(ActiveCommitmentCopy.expiredTitle)
                    .font(.title3.bold())
                    .padding(.top, 6)
                Text(ActiveCommitmentCopy.expiredBody)
                    .foregroundStyle(.secondary)
            }
            .padding(EdgeInsets(top: 26, leading: 28, bottom: 22, trailing: 28))
            .frame(maxWidth: .infinity)

            Divider().paletteLine()

            Button(ActiveCommitmentCopy.expiredDone, action: model.acknowledgeExpiry)
                .keyboardShortcut(.defaultAction)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Palette.chrome)
        }
        .frame(width: 380)
        .background(Palette.content)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Commitment ended") {
    ExpiredCommitmentView(model: SampleCollection.expiredModel())
}

#endif
