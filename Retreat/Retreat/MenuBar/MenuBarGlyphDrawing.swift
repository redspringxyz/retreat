import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// How the cairn is drawn, at any size, in every state.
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
    nonisolated static let menuBarPointSize: CGFloat = 18

    /// The one place the cairn's proportions live, so the drawing and the
    /// measurements that check it cannot drift apart.
    struct Geometry {
        let pointSize: CGFloat

        private var scale: CGFloat { pointSize / 18 }

        var lineWidth: CGFloat { max(0.85, pointSize * 1.0 / 18) }
        var hatchSpacing: CGFloat { max(2.2, pointSize * 2.8 / 18) }
        var hatchLineWidth: CGFloat { max(0.6, pointSize * 0.7 / 18) }

        /// Bottom, middle, top: the same three-stone silhouette as the app icon,
        /// simplified only as much as an 18 pt template image requires.
        var stoneFrames: [CGRect] {
            [
                CGRect(x: 1.5, y: 1.8, width: 15.0, height: 4.6),
                CGRect(x: 3.7, y: 7.0, width: 11.3, height: 4.0),
                CGRect(x: 6.0, y: 12.0, width: 6.8, height: 3.5),
            ].map {
                CGRect(
                    x: $0.minX * scale,
                    y: $0.minY * scale,
                    width: $0.width * scale,
                    height: $0.height * scale
                )
            }
        }

        var stones: [CGPath] {
            let angles: [CGFloat] = [0, -3.5, -11]
            return zip(stoneFrames, angles).map {
                rotatedEllipse(in: $0.0, degrees: $0.1)
            }
        }

        var markBounds: CGRect {
            stoneFrames.dropFirst().reduce(stoneFrames[0]) { $0.union($1) }
        }

        /// A quiet patch inside the middle stone, away from its outline. State
        /// is read here as empty, solid, or textured.
        var centre: CGRect {
            let middle = stoneFrames[1]
            return middle.insetBy(dx: middle.width * 0.32, dy: middle.height * 0.28)
        }

        /// The setup state's dot badge, in the top-right corner beside the top
        /// stone — the one state that asks for something wears a mark that
        /// says so without borrowing Degraded's hatch.
        var setupBadge: CGRect {
            CGRect(x: 13.2, y: 12.6, width: 4.2, height: 4.2).applying(
                CGAffineTransform(scaleX: scale, y: scale)
            )
        }

        private func rotatedEllipse(in rect: CGRect, degrees: CGFloat) -> CGPath {
            var transform = CGAffineTransform(
                translationX: rect.midX,
                y: rect.midY
            )
            transform = transform
                .rotated(by: degrees * .pi / 180)
                .translatedBy(x: -rect.midX, y: -rect.midY)
            return CGPath(ellipseIn: rect, transform: &transform)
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

    /// Draws the cairn and this state's fill. Coverage only — the colour is
    /// always opaque black, which a template image reads as "ink here".
    func draw(in context: CGContext, geometry: Geometry) {
        context.saveGState()
        defer { context.restoreGState() }

        let ink = CGColor(gray: 0, alpha: 1)
        context.setFillColor(ink)
        context.setStrokeColor(ink)

        let stones = geometry.stones

        switch self {
        case .active:
            stones.forEach(context.addPath)
            context.fillPath()

        case .idle:
            stroke(stones, in: context, geometry: geometry)

        case .setup:
            // Outline plus a small dot badge: setup asks for action, and must
            // not share Degraded's hatch, which explicitly doesn't
            // (ux-overhaul wireframes).
            stroke(stones, in: context, geometry: geometry)
            context.fillEllipse(in: geometry.setupBadge)

        case .degraded:
            hatch(inside: geometry.markBounds, clippingTo: stones, in: context, geometry: geometry)
            stroke(stones, in: context, geometry: geometry)
        }
    }

    private func stroke(_ paths: [CGPath], in context: CGContext, geometry: Geometry) {
        context.setLineWidth(geometry.lineWidth)
        paths.forEach(context.addPath)
        context.strokePath()
    }

    /// The same 45° stripes ``DiagonalHatch`` draws in the window, sloping the
    /// same way, clipped to the three stones.
    private func hatch(
        inside rect: CGRect,
        clippingTo paths: [CGPath],
        in context: CGContext,
        geometry: Geometry
    ) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }

        paths.forEach(context.addPath)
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

    /// The share of the middle stone's quiet centre that carries ink.
    var centreCoverage: Double { mean(over: geometry.centre) }

    /// Coverage within each stone's band, bottom to top. Every state must leave
    /// all three visible or the mark stops reading as Retreat's cairn.
    var stoneCoverage: [Double] { geometry.stoneFrames.map(mean) }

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
