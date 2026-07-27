import AppKit
import SwiftUI

/// The moment a Commitment ends (ADR 0011, ux-overhaul wireframes).
///
/// No stats, no streaks, no celebration — the app mark and two sentences, and
/// there is nowhere for statistics to come from: Retreat keeps no history of
/// the Commitment that just finished. **It waits for you**: the moment stays
/// until dismissed, and nothing else is allowed to interrupt it.
struct ExpiredCommitmentView: View {
    let model: ActiveCommitmentModel

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

            Text(ActiveCommitmentCopy.expiredTitle)
                .font(.title3.bold())
            Text(ActiveCommitmentCopy.expiredBody)
                .foregroundStyle(.secondary)

            Button(ActiveCommitmentCopy.expiredDone, action: model.acknowledgeExpiry)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(EdgeInsets(top: 20, leading: 18, bottom: 18, trailing: 18))
        .background(.quaternary.opacity(0.3))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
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
