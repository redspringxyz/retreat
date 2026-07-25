import AppKit
import Foundation
import Testing

@testable import Retreat

/// The acceptance criterion "all four icon states legible at 18 pt in light and
/// dark", as much of it as a machine can hold.
///
/// **Light and dark is structural, not visual.** A template image carries only
/// coverage; AppKit colours it for the current appearance and inverts it again
/// when the menu bar item is highlighted. So the check that the glyph works in
/// both appearances is the check that it is a template image and paints no
/// colour of its own — the human still looks at the screenshots, but there is
/// nothing left for them to catch that these assertions would have missed.
///
/// **Legibility is coverage.** Each state is read back as real pixels from the
/// shipping drawing, and the design rule — one enclosure, state by fill — is
/// asserted as an ordering: solid is the most ink, the hatch is between, the
/// outlines are the least, and the dashed setup outline is less than the whole
/// one. A mark that filled the box or nearly vanished would fail the band.
@MainActor
struct MenuBarGlyphTests {
    /// Menu bar heights vary; the mark has to hold up across the range.
    private let sizes: [CGFloat] = [16, 18, 22]

    @Test func everyStateIsATemplateImageAtTheRequestedSize() {
        for glyph in MenuBarGlyph.allCases {
            let image = glyph.image(pointSize: 18)

            #expect(image.isTemplate, "\(glyph) would not follow the menu bar's appearance")
            #expect(image.size == CGSize(width: 18, height: 18))
        }
    }

    /// App Map decision #6: one enclosure, state by fill.
    @Test func theFourStatesAreOrderedByHowMuchOfTheEnclosureIsFilled() {
        for size in sizes {
            let coverage = Dictionary(
                uniqueKeysWithValues: MenuBarGlyph.allCases.map {
                    ($0, $0.raster(pointSize: size).coverage)
                }
            )

            #expect(coverage[.active]! > coverage[.degraded]!, "at \(size) pt")
            #expect(coverage[.degraded]! > coverage[.idle]!, "at \(size) pt")
            #expect(coverage[.idle]! > coverage[.setup]!, "at \(size) pt")
        }
    }

    /// Neither a nearly empty box nor a solid blob reads as a mark.
    @Test func everyStateSitsInsideALegibleBandOfInk() {
        for size in sizes {
            for glyph in MenuBarGlyph.allCases {
                let coverage = glyph.raster(pointSize: size).coverage

                #expect(coverage > 0.06, "\(glyph) at \(size) pt is nearly empty")
                #expect(coverage < 0.85, "\(glyph) at \(size) pt is nearly solid")
            }
        }
    }

    /// The middle of the enclosure is where the state is read from: empty,
    /// filled, or textured.
    @Test func theCentreOfTheEnclosureTellsTheStatesApart() {
        for size in sizes {
            let centre = Dictionary(
                uniqueKeysWithValues: MenuBarGlyph.allCases.map {
                    ($0, $0.raster(pointSize: size).centreCoverage)
                }
            )

            #expect(centre[.active]! > 0.95, "Active is not solid at \(size) pt")
            #expect(centre[.idle]! < 0.02, "Idle is not hollow at \(size) pt")
            #expect(centre[.setup]! < 0.02, "setup is not hollow at \(size) pt")

            // The hatch: neither empty nor solid, which is what makes Degraded
            // legible with the colour taken away (ticket 0011).
            #expect(centre[.degraded]! > 0.15, "the Degraded hatch is too sparse at \(size) pt")
            #expect(centre[.degraded]! < 0.85, "the Degraded hatch reads as solid at \(size) pt")
        }
    }

    /// Ordering alone would not catch two states drawn the same way with a
    /// little more ink; the rasters have to actually differ.
    @Test func noTwoStatesDrawTheSameMark() {
        let rasters = MenuBarGlyph.allCases.map { $0.raster(pointSize: 18).alpha }

        for (index, raster) in rasters.enumerated() {
            for other in rasters[(index + 1)...] {
                #expect(raster != other)
            }
        }
    }

    /// The whole point of one enclosure: every state paints the same border, so
    /// what changes between them is only the fill.
    @Test func everyStateDrawsTheSameEnclosure() {
        for glyph in MenuBarGlyph.allCases {
            let raster = glyph.raster(pointSize: 18)

            #expect(raster.borderCoverage > 0.4, "\(glyph) does not draw the enclosure")
        }
    }
}
