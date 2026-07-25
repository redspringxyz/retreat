import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// How the enclosure is drawn, at any size, in every state.
///
/// **Template images, not colours.** The glyph paints coverage and nothing else,
/// and the `NSImage` is marked as a template — so AppKit tints it for the
/// current appearance and inverts it again while the menu bar item is
/// highlighted. That is what makes the four states work in light *and* dark
/// without a second set of artwork: there is no colour in them to be wrong
/// (ui-spec §12, ADR 0013).
///
/// The Degraded fill is the same diagonal hatch the window's Degraded surfaces
/// carry (``DiagonalHatch``, ticket 0011), sloping the same way, so the state
/// reads identically in both places (App Map decision #6). It is drawn as bare
/// hatching without the window's amber wash behind it: at menu bar size a wash
/// closes the gaps between the stripes and the texture stops being a texture.
extension MenuBarGlyph {
    /// The macOS menu bar's icon size.
    static let menuBarPointSize: CGFloat = 18

    /// The one place the enclosure's proportions live, so the drawing and the
    /// measurements that check it cannot drift apart.
    ///
    /// The numbers are the Hard States D2 wireframe's, expressed as fractions of
    /// the icon size: an 18 pt box holding a 15 pt rounded square with a 1.5 pt
    /// border and a 4 pt corner radius.
    struct Geometry {
        let pointSize: CGFloat

        var inset: CGFloat { pointSize * 1.5 / 18 }
        var lineWidth: CGFloat { max(1, pointSize * 1.5 / 18) }
        var cornerRadius: CGFloat { pointSize * 4 / 18 }
        var hatchSpacing: CGFloat { max(1.5, pointSize * 2.5 / 18) }
        var hatchLineWidth: CGFloat { max(0.75, pointSize * 0.9 / 18) }

        /// The enclosure itself — the outer edge of its border.
        var enclosure: CGRect {
            CGRect(x: inset, y: inset, width: pointSize - 2 * inset, height: pointSize - 2 * inset)
        }

        /// The path the border is stroked along, half a line width inside the
        /// enclosure so the stroke lands on it rather than straddling it.
        var strokedRect: CGRect { enclosure.insetBy(dx: lineWidth / 2, dy: lineWidth / 2) }

        /// What the border encloses: where the fill goes, and where the state is
        /// read from.
        var interior: CGRect { enclosure.insetBy(dx: lineWidth, dy: lineWidth) }

        /// The middle of the interior — empty in the outline states, solid in
        /// Active, textured in Degraded.
        var centre: CGRect {
            interior.insetBy(dx: interior.width / 3, dy: interior.height / 3)
        }
    }

    /// The image the menu bar shows. Marked as a template, which is what makes
    /// it correct in light and dark.
    ///
    /// Drawn once into a bitmap rather than handed to `NSImage`'s lazy drawing
    /// handler: a deferred handler is re-entered by AppKit whenever it wants
    /// another representation, and inside a `MenuBarExtra` label that turned
    /// into a launch that never finished. An eager bitmap is also the honest
    /// shape for this drawing — it is a fixed 18 pt mark, not something that
    /// benefits from being redrawn per call — so the results are kept.
    @MainActor
    func image(pointSize: CGFloat = MenuBarGlyph.menuBarPointSize) -> NSImage {
        let key = Cached(glyph: self, pointSize: pointSize)
        if let existing = Self.images[key] { return existing }

        let size = CGSize(width: pointSize, height: pointSize)
        let image =
            rendered(pointSize: pointSize, scale: 2)
            .map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
        image.isTemplate = true
        Self.images[key] = image
        return image
    }

    private struct Cached: Hashable {
        let glyph: MenuBarGlyph
        let pointSize: CGFloat
    }

    /// Four states at one or two sizes: the whole cache is a handful of small
    /// bitmaps, drawn on first use and kept for the life of the process.
    @MainActor
    private static var images: [Cached: NSImage] = [:]

    /// Renders this state into a bitmap at `scale` pixels per point.
    func rendered(pointSize: CGFloat, scale: CGFloat) -> CGImage? {
        let side = Int(pointSize * scale)
        guard
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        draw(in: context, geometry: Geometry(pointSize: pointSize))
        return context.makeImage()
    }

    /// Draws the enclosure and this state's fill. Coverage only — the colour is
    /// always opaque black, which a template image reads as "ink here".
    func draw(in context: CGContext, geometry: Geometry) {
        context.saveGState()
        defer { context.restoreGState() }

        let ink = CGColor(gray: 0, alpha: 1)
        context.setFillColor(ink)
        context.setStrokeColor(ink)

        let enclosure = CGPath(
            roundedRect: geometry.enclosure,
            cornerWidth: geometry.cornerRadius,
            cornerHeight: geometry.cornerRadius,
            transform: nil
        )
        let border = CGPath(
            roundedRect: geometry.strokedRect,
            cornerWidth: max(0, geometry.cornerRadius - geometry.lineWidth / 2),
            cornerHeight: max(0, geometry.cornerRadius - geometry.lineWidth / 2),
            transform: nil
        )

        switch self {
        case .active:
            // Solid: the whole enclosure is filled, border and all.
            context.addPath(enclosure)
            context.fillPath()

        case .idle:
            stroke(border, in: context, geometry: geometry)

        case .setup:
            // The same border, dashed — an enclosure not yet closed. See the
            // note on ``MenuBarGlyph/setup``: this is a substitution for a
            // drawing the design files never picked.
            context.setLineDash(
                phase: 0,
                lengths: [geometry.hatchSpacing, geometry.hatchSpacing * 0.8]
            )
            stroke(border, in: context, geometry: geometry)

        case .degraded:
            stroke(border, in: context, geometry: geometry)
            hatch(inside: geometry.interior, in: context, geometry: geometry)
        }
    }

    private func stroke(_ path: CGPath, in context: CGContext, geometry: Geometry) {
        context.setLineWidth(geometry.lineWidth)
        context.addPath(path)
        context.strokePath()
    }

    /// The same 45° stripes ``DiagonalHatch`` draws in the window, sloping the
    /// same way, clipped to what the enclosure holds.
    private func hatch(inside rect: CGRect, in context: CGContext, geometry: Geometry) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }

        let corner = max(0, geometry.cornerRadius - geometry.lineWidth)
        context.addPath(
            CGPath(
                roundedRect: rect,
                cornerWidth: corner,
                cornerHeight: corner,
                transform: nil
            )
        )
        context.clip()
        context.setLineWidth(geometry.hatchLineWidth)
        context.setLineDash(phase: 0, lengths: [])

        // The window's own stripe positions, asked for rather than reproduced,
        // so "the same hatch in both places" is structural instead of a comment
        // two files apart (App Map decision #6).
        let stripes = DiagonalHatch(spacing: geometry.hatchSpacing).stripeOffsets(in: rect)
        for offset in stripes {
            context.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY))
            context.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.minY))
        }
        context.strokePath()
    }
}

// MARK: - Measuring the drawing
// Debug-only; none of this ships. The shipping path is `image(pointSize:)`.
#if DEBUG

/// The glyph as pixels, so "legible at menu bar size" can be asserted rather
/// than eyeballed (``MenuBarGlyphTests``).
struct MenuBarGlyphRaster {
    let geometry: MenuBarGlyph.Geometry
    let scale: CGFloat

    /// Ink at each pixel, 0…1. A template image is exactly this and nothing
    /// else.
    let alpha: [Double]

    /// The share of the icon's whole box that carries ink.
    var coverage: Double { mean(over: CGRect(x: 0, y: 0, width: side, height: side)) }

    /// The share of the middle of the enclosure that carries ink.
    var centreCoverage: Double { mean(over: geometry.centre) }

    /// The share of the enclosure's border ring that carries ink — how much of
    /// the shared enclosure this state actually draws.
    var borderCoverage: Double {
        let outer = geometry.enclosure
        let inner = geometry.interior
        var covered = 0.0
        var counted = 0.0
        for (index, value) in alpha.enumerated() {
            let point = point(at: index)
            guard outer.contains(point), !inner.contains(point) else { continue }
            covered += value
            counted += 1
        }
        return counted == 0 ? 0 : covered / counted
    }

    private var side: CGFloat { geometry.pointSize }

    private var pixelsPerSide: Int { Int(geometry.pointSize * scale) }

    private func point(at index: Int) -> CGPoint {
        CGPoint(
            x: (CGFloat(index % pixelsPerSide) + 0.5) / scale,
            y: (CGFloat(index / pixelsPerSide) + 0.5) / scale
        )
    }

    private func mean(over rect: CGRect) -> Double {
        var covered = 0.0
        var counted = 0.0
        for (index, value) in alpha.enumerated() where rect.contains(point(at: index)) {
            covered += value
            counted += 1
        }
        return counted == 0 ? 0 : covered / counted
    }
}

extension MenuBarGlyph {
    /// Rasterizes this state through the very drawing the menu bar shows.
    func raster(
        pointSize: CGFloat = MenuBarGlyph.menuBarPointSize,
        scale: CGFloat = 2
    ) -> MenuBarGlyphRaster {
        let geometry = Geometry(pointSize: pointSize)
        let side = Int(pointSize * scale)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)

        pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return }
            context.scaleBy(x: scale, y: scale)
            draw(in: context, geometry: geometry)
        }

        return MenuBarGlyphRaster(
            geometry: geometry,
            scale: scale,
            alpha: stride(from: 3, to: pixels.count, by: 4).map { Double(pixels[$0]) / 255 }
        )
    }
}

#endif
