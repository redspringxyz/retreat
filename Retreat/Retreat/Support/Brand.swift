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
///
/// The stones are ``MenuBarGlyph/Geometry``'s — the app icon's silhouette,
/// with its gaps and tilts — not the design file's simplified `#cairn3`
/// ellipses, which touch and fuse into one blob at badge sizes.
struct CairnBadge: View {
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 13 / 56, style: .continuous)
                .fill(RetreatBrand.forest)
            Canvas { context, canvasSize in
                let side = canvasSize.width * 0.62
                let inset = (canvasSize.width - side) / 2
                let geometry = MenuBarGlyph.Geometry(pointSize: side)
                // The glyph draws in CoreGraphics' bottom-origin space; flip
                // it into the canvas's top-origin space.
                let transform = CGAffineTransform(
                    translationX: inset, y: canvasSize.height - inset
                ).scaledBy(x: 1, y: -1)
                for stone in geometry.stones {
                    context.fill(
                        Path(stone).applying(transform),
                        with: .color(RetreatBrand.stone)
                    )
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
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
