import AppKit
import SwiftUI

/// Retreat's visual token set — the palette from the visual design
/// (docs/design/ux-overhaul/screens.html, Foundations), defined once for both
/// appearances and consumed everywhere by name.
///
/// The design's one structural rule: **the palette does the branding, not
/// custom controls.** Surfaces are warm ivory in light and green-biased dark
/// neutrals in dark — no pure gray anywhere — with forest as the single accent
/// and three status hues (ready blue, active green, Degraded ochre) that never
/// appear as decoration. Dark mode re-derives every surface from the same
/// green-biased neutrals rather than inverting.
enum Palette {
    // MARK: - Surfaces

    /// Titlebar, toolbar, status bar, sheet footers.
    static let chrome = dynamic(light: 0xF2EFE7, dark: 0x272B23)

    /// The content area behind lists and sheet bodies.
    static let content = dynamic(light: 0xFBFAF5, dark: 0x1E221B)

    /// The source-list column.
    static let sidebar = dynamic(light: 0xEFECE2, dark: 0x23271F)

    /// Raised cards and rows on top of `content`.
    static let card = dynamic(light: 0xFFFFFF, dark: 0x272C24)

    // MARK: - Lines

    /// Structural borders: window chrome edges, card outlines.
    static let line = dynamic(light: 0xE1DDCF, dark: 0x363B31)

    /// Hairlines between rows.
    static let hairline = dynamic(light: 0xECE9DD, dark: 0x2B3027)

    /// Field borders.
    static let fieldLine = dynamic(light: 0xD6D2C3, dark: 0x424840)

    /// Field fill.
    static let field = dynamic(light: 0xFFFFFF, dark: 0x2B3027)

    /// Raised control fill — the secondary button (screens.html `.b`).
    static let control = dynamic(light: 0xFFFFFF, dark: 0x333830)

    /// Raised control border.
    static let controlLine = dynamic(light: 0xD6D2C3, dark: 0x454B41)

    // MARK: - Text

    /// Primary text. Green-biased near-black / near-white, never pure.
    static let ink = dynamic(light: 0x23291F, dark: 0xEAE8DD)

    /// Secondary text.
    static let muted = dynamic(light: 0x6F7566, dark: 0xA4A997)

    /// Tertiary text, counts, placeholder glyphs.
    static let faint = dynamic(light: 0x9DA292, dark: 0x757A6C)

    // MARK: - Accent (forest)

    /// The single accent. Interactive tint, selection, chips, approval marks.
    static let accent = dynamic(light: 0x2E5240, dark: 0x4E7A60)

    /// Text and glyphs sitting on `accent`.
    static let onAccent = dynamic(light: 0xF5F2E8, dark: 0xF2F5EC)

    /// Hover wash derived from the accent.
    static let hover = dynamic(
        light: 0x2E5240, lightAlpha: 0.07, dark: 0x8FB39C, darkAlpha: 0.09)

    /// Selection wash derived from the accent.
    static let selection = dynamic(
        light: 0x2E5240, lightAlpha: 0.13, dark: 0x8FB39C, darkAlpha: 0.16)

    /// The selection wash with the color drained — a selected row in a list
    /// that doesn't have focus, matching how the system dims its own
    /// selection when attention is elsewhere.
    static let selectionDim = dynamic(
        light: 0x23291F, lightAlpha: 0.07, dark: 0xEAE8DD, darkAlpha: 0.08)

    // MARK: - Status

    /// Ready — armed, nothing running. Blue, always beside the word.
    static let ready = Color(nsColor: readyNS)

    /// Active — a Commitment running and verified. Green, always beside the word.
    static let active = Color(nsColor: activeNS)

    /// The quiet wash behind the active header band.
    static let activeWash = dynamic(light: 0xEFF4EC, dark: 0x242C23)

    /// Degraded — enforcement unverified. Ochre, never red, always with the
    /// hatch and the word (`DegradedStyle`, `DiagonalHatch`).
    static let ochre = Color(nsColor: ochreNS)

    /// The wash under Degraded surfaces, beneath the hatch.
    static let ochreWash = Color(nsColor: ochreWashNS)

    // The status tints' AppKit faces, for the surfaces that draw with
    // NSImage — the menu's status-dot images. Same appearance-resolved
    // values; the SwiftUI tokens above wrap these.
    static let readyNS = dynamicNS(light: 0x3D6FA3, dark: 0x82A9CB)
    static let activeNS = dynamicNS(light: 0x3E7C4F, dark: 0x85B492)
    static let ochreNS = dynamicNS(light: 0xA87B22, dark: 0xC9973F)
    static let ochreWashNS = dynamicNS(light: 0xF8F2E2, dark: 0x2E2A1D)

    /// Borders on Degraded surfaces and the Degraded tag.
    static let ochreLine = dynamic(light: 0xE4D3A8, dark: 0x4E4426)

    // MARK: - Derived

    /// Chip text — the accent pulled toward ink so an 11 pt label stays
    /// legible on the accent-tinted chip fill in both appearances.
    static let chipText = dynamic(light: 0x2C4939, dark: 0x99BEA1)

    /// The quiet inline-note card fill: a whisper of ink, not a gray
    /// (screens.html `.note`).
    static let noteWash = dynamic(
        light: 0x23291F, lightAlpha: 0.045, dark: 0xEAE8DD, darkAlpha: 0.045)

    // MARK: - Making dynamic colors

    /// One color per token, resolved per appearance by AppKit — so every view
    /// that names a token is correct in light and dark without branching.
    private static func dynamic(
        light: UInt32, lightAlpha: CGFloat = 1,
        dark: UInt32, darkAlpha: CGFloat = 1
    ) -> Color {
        Color(
            nsColor: dynamicNS(
                light: light, lightAlpha: lightAlpha,
                dark: dark, darkAlpha: darkAlpha))
    }

    private static func dynamicNS(
        light: UInt32, lightAlpha: CGFloat = 1,
        dark: UInt32, darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(
            name: nil,
            dynamicProvider: { appearance in
                let isDark =
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return isDark
                    ? NSColor(hex: dark, alpha: darkAlpha)
                    : NSColor(hex: light, alpha: lightAlpha)
            })
    }
}

extension NSColor {
    fileprivate convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
