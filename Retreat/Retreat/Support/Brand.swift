import SwiftUI

/// Retreat's brand marks — the cairn and its two fixed colors.
///
/// The badge is the only brand mark in the app (screens.html): forest ground,
/// stone cairn, the app icon in miniature. Its colors are fixed in both
/// appearances — a badge, not a surface — so they live here rather than in
/// ``Palette``, whose tokens all resolve per appearance.
enum RetreatBrand {
    /// The cairn's ground — the app icon's forest green (#2E523F).
    static let forest = Color(red: 46 / 255, green: 82 / 255, blue: 63 / 255)

    /// The stones (#F0EAD8).
    static let stone = Color(red: 240 / 255, green: 234 / 255, blue: 216 / 255)
}

/// The cairn badge: three stones on a rounded forest square, drawn at any
/// size. Used wherever the brand signs a moment — setup's welcome, the end of
/// a Commitment, About — and nowhere else.
struct CairnBadge: View {
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 13 / 56, style: .continuous)
                .fill(RetreatBrand.forest)
            Canvas { context, canvasSize in
                let unit = canvasSize.width / 56
                for stone in Self.stones {
                    let rect = CGRect(
                        x: (stone.x - stone.rx) * unit,
                        y: (stone.y - stone.ry) * unit,
                        width: stone.rx * 2 * unit,
                        height: stone.ry * 2 * unit
                    )
                    context.fill(Path(ellipseIn: rect), with: .color(RetreatBrand.stone))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The three stones, in the badge's 56-point design space — the same
    /// geometry as the design's `#cairn3` symbol.
    private static let stones: [(x: CGFloat, y: CGFloat, rx: CGFloat, ry: CGFloat)] = [
        (28, 40.5, 15, 6.5),
        (28, 29.5, 11, 5.5),
        (28, 20, 7, 4.5),
    ]
}

// MARK: - Previews
// Debug-only; none of this ships.
#if DEBUG

#Preview("Cairn badge") {
    HStack(spacing: 20) {
        CairnBadge(size: 40)
        CairnBadge(size: 52)
    }
    .padding(30)
}

#endif
