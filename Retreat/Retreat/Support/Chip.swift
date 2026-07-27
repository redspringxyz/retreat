import SwiftUI

/// The one chip: a Group or domain name in a forest-tinted capsule.
///
/// Chips derive from the accent and nowhere else (screens.html, closing notes)
/// — blue and green are status hues and never decoration, so membership and
/// scope always read in the brand's own color.
struct Chip: View {
    let label: String

    /// Increased when the chip sits on a selected, emphasized row — the
    /// forest selection — where the light-surface tints would vanish.
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        Text(label)
            .font(.footnote)
            .foregroundStyle(
                backgroundProminence == .increased ? Palette.onAccent : Palette.chipText
            )
            .padding(.horizontal, 9)
            .padding(.vertical, 2.5)
            .background(
                backgroundProminence == .increased
                    ? AnyShapeStyle(.white.opacity(0.16))
                    : AnyShapeStyle(Palette.accent.opacity(0.10)),
                in: Capsule()
            )
            .lineLimit(1)
    }
}
