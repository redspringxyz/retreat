import SwiftUI

/// Every status tone's tint, from the one palette. Status is always color +
/// word + form (screens.html, Foundations): the tint never appears without the
/// state's name beside it, and Degraded adds the hatch on top.
extension EnforcementRibbon.Tone {
    var tint: Color {
        switch self {
        case .setup: Palette.faint
        case .ready: Palette.ready
        case .active: Palette.active
        case .degraded: Palette.ochre
        }
    }
}

/// The dot beside a status word — ready blue, active green, setup faint, and
/// the hatched ochre disc for Degraded (``DegradedMark``), everywhere a status
/// is named.
struct StatusDot: View {
    let tone: EnforcementRibbon.Tone
    var diameter: CGFloat = 8

    var body: some View {
        switch tone {
        case .degraded:
            DegradedMark(diameter: diameter)
        default:
            Circle()
                .fill(tone.tint)
                .frame(width: diameter, height: diameter)
                .accessibilityHidden(true)
        }
    }
}
