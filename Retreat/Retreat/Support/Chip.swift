import SwiftUI

/// The one chip: a Group or domain name in a forest-tinted capsule.
///
/// Chips derive from the accent and nowhere else (screens.html, closing notes)
/// — blue and green are status hues and never decoration, so membership and
/// scope always read in the brand's own color.
struct Chip: View {
    let label: String

    /// On a dark accent fill — a selected row — the light-surface tints
    /// would vanish, so the chip inverts onto soft white. Passed by the
    /// surface that knows, never read from the environment: prominence
    /// reported different states to neighboring views in the same row.
    var isInverted: Bool = false

    var body: some View {
        Text(label)
            .font(.footnote)
            .foregroundStyle(isInverted ? Palette.onAccent : Palette.chipText)
            .padding(.horizontal, 9)
            .padding(.vertical, 2.5)
            .background(
                isInverted
                    ? AnyShapeStyle(.white.opacity(0.16))
                    : AnyShapeStyle(Palette.accent.opacity(0.10)),
                in: Capsule()
            )
            .lineLimit(1)
    }
}
