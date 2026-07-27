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
/// shipping drawing, and the design rule — one cairn, state by fill — is
/// asserted as an ordering: solid is the most ink, the shared Setup/Degraded
/// hatch is between, and the Idle outline is the least. A mark that filled the
/// box or nearly vanished would fail the band.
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

    /// One cairn, four treatments across four states.
    @Test func theTreatmentsAreOrderedByHowMuchOfTheCairnIsFilled() {
        for size in sizes {
            let coverage = Dictionary(
                uniqueKeysWithValues: MenuBarGlyph.allCases.map {
                    ($0, $0.raster(pointSize: size).coverage)
                }
            )

            #expect(coverage[.active]! > coverage[.degraded]!, "at \(size) pt")
            #expect(coverage[.degraded]! > coverage[.idle]!, "at \(size) pt")
            // Setup is the outline plus its badge: more ink than bare Idle,
            // less than the hatch.
            #expect(coverage[.setup]! > coverage[.idle]!, "at \(size) pt")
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

    /// The middle stone is where the state is read from: empty,
    /// filled, or textured.
    @Test func theCentreOfTheCairnTellsTheStatesApart() {
        for size in sizes {
            let centre = Dictionary(
                uniqueKeysWithValues: MenuBarGlyph.allCases.map {
                    ($0, $0.raster(pointSize: size).centreCoverage)
                }
            )

            #expect(centre[.active]! > 0.95, "Active is not solid at \(size) pt")
            #expect(centre[.idle]! < 0.02, "Idle is not hollow at \(size) pt")

            // The hatch: neither empty nor solid, which is what makes
            // Degraded legible with the colour taken away.
            #expect(centre[.degraded]! > 0.15, "the Degraded hatch is too sparse at \(size) pt")
            #expect(centre[.degraded]! < 0.85, "the Degraded hatch reads as solid at \(size) pt")
            // Setup keeps the hollow centre — its mark is the badge, not the
            // hatch: one state asks for action, the other explicitly doesn't
            // (ux-overhaul wireframes).
            #expect(centre[.setup]! < 0.02, "Setup borrows the Degraded hatch at \(size) pt")
        }
    }

    /// Every state is visually distinct — setup no longer borrows the
    /// Degraded hatch (ux-overhaul wireframes).
    @Test func allFourStatesAreVisuallyDistinct() {
        let rasters = MenuBarGlyph.allCases.map { $0.raster(pointSize: 18).alpha }

        for (index, raster) in rasters.enumerated() {
            for other in rasters[(index + 1)...] {
                #expect(raster != other)
            }
        }
    }

    /// A missing stone turns the mark into an unrelated pebble or lozenge.
    @Test func everyStateDrawsAllThreeStones() {
        for glyph in MenuBarGlyph.allCases {
            let raster = glyph.raster(pointSize: 18)

            for (index, coverage) in raster.stoneCoverage.enumerated() {
                // An outlined stone naturally covers much less of its bounding
                // box than a filled one, especially for the small top stone.
                #expect(coverage > 0.02, "\(glyph) does not draw stone \(index + 1)")
            }
        }
    }
}
