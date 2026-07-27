import AppKit
import SwiftUI

/// The small colored disc beside the menu's status header (screens.html,
/// Menu bar): ready blue, active green, faint for setup — and for Degraded the
/// same 45° hatch every other Degraded surface carries, over the ochre wash,
/// so the state stays legible with the color taken away.
///
/// An `NSImage` because the header is a standard menu item and its leading
/// mark is an image, not a SwiftUI view. Drawn with the palette's dynamic
/// `NSColor`s through a lazy drawing handler, so the dot resolves for the
/// menu's own appearance each time it is composited.
enum MenuBarStatusDot {
    static func image(
        for tone: EnforcementRibbon.Tone,
        diameter: CGFloat = 8
    ) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let circle = CGPath(ellipseIn: rect.insetBy(dx: 0.5, dy: 0.5), transform: nil)

            switch tone {
            case .degraded:
                context.saveGState()
                context.addPath(circle)
                context.clip()
                context.setFillColor(Palette.ochreWashNS.cgColor)
                context.fill(rect)
                // The shared stripe geometry (``DiagonalHatch``), dense enough
                // to read as texture at eight points.
                for offset in DiagonalHatch(spacing: 2.5).stripeOffsets(in: rect) {
                    context.move(to: CGPoint(x: rect.minX + offset, y: rect.minY))
                    context.addLine(
                        to: CGPoint(x: rect.minX + offset + rect.height, y: rect.maxY))
                }
                context.setStrokeColor(Palette.ochreNS.cgColor)
                context.setLineWidth(0.9)
                context.strokePath()
                context.restoreGState()

                context.addPath(circle)
                context.setStrokeColor(Palette.ochreNS.cgColor)
                context.setLineWidth(1)
                context.strokePath()
            default:
                context.addPath(circle)
                context.setFillColor(nsColor(for: tone).cgColor)
                context.fillPath()
            }
            return true
        }
    }

    private static func nsColor(for tone: EnforcementRibbon.Tone) -> NSColor {
        switch tone {
        case .ready: Palette.readyNS
        case .active: Palette.activeNS
        case .degraded: Palette.ochreNS
        case .setup: .tertiaryLabelColor
        }
    }
}
