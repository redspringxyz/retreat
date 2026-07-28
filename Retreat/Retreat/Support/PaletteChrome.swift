import SwiftUI

/// The palette's takes on the two pieces of chrome SwiftUI draws in system
/// gray by default: the structural rule and the text field border. The system
/// separator and bezel colors are the only cool grays that survived the
/// restyle — these put the warm line tones (screens.html `--w-line`,
/// `--w-fline`) on them.
extension Divider {
    /// A structural rule in the palette's line tone: window-section edges,
    /// sheet footers, band borders.
    func paletteLine() -> some View {
        overlay(Palette.line)
    }

    /// The lighter rule between rows and under toolbars (screens.html
    /// `--w-hair`).
    func paletteHairline() -> some View {
        overlay(Palette.hairline)
    }
}

/// The one text field chrome (screens.html `.fld`): field fill, the warm
/// field-line border, and the accent ring while focused — or a stated tint's
/// ring when the caller has something to say (the duration field's ochre).
struct PaletteFieldStyle: ViewModifier {
    /// Overrides the border and halo — the duration field passes ochre while
    /// its entry is out of bounds. `nil` is the ordinary field.
    var ring: Color?

    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused($isFocused)
            .padding(EdgeInsets(top: 5, leading: 9, bottom: 5, trailing: 9))
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(borderColor, lineWidth: 1)
                    .background(halo)
            }
    }

    private var borderColor: Color {
        if let ring { return ring }
        return isFocused ? Palette.accent : Palette.fieldLine
    }

    /// The soft outer ring, only when there is something to ring about.
    @ViewBuilder
    private var halo: some View {
        if let haloColor {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(haloColor.opacity(0.22), lineWidth: 3)
                .padding(-3)
        }
    }

    private var haloColor: Color? {
        if let ring { return ring }
        return isFocused ? Palette.accent : nil
    }
}

extension View {
    /// Dresses a `TextField` in the palette's field chrome.
    func paletteField(ring: Color? = nil) -> some View {
        modifier(PaletteFieldStyle(ring: ring))
    }
}

/// The secondary button (screens.html `.b`): raised control fill, the warm
/// control border at a 7pt radius, and a whisper of shadow — in place of the
/// system's cool bordered look on the palette's washes.
struct PaletteButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // The same vertical rhythm as the palette field, so a button
            // beside a field reads as one row of controls.
            .padding(EdgeInsets(top: 5, leading: 13, bottom: 5, trailing: 13))
            .background(Palette.control, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 7).fill(Palette.selection)
                }
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Palette.controlLine, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.09), radius: 0.75, y: 0.5)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 7))
    }
}

extension ButtonStyle where Self == PaletteButtonStyle {
    static var palette: PaletteButtonStyle { PaletteButtonStyle() }
}
