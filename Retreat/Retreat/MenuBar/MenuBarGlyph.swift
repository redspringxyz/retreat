import Foundation
import RetreatCore

/// The menu bar's one mark, and the four fills it is drawn with (App Map
/// decision #6: "one enclosure glyph; state by fill — outline (Idle) · solid
/// (Active) · hatched (Degraded)").
///
/// One shape rather than four, because a person reads a *change* in the menu bar
/// far faster than they read a new icon. The enclosure is the same rounded
/// square in every state; only what fills it moves.
///
/// **The setup fill is a substitution, and it is noted as one.** The App Map's
/// matrix row asks for a setup state ("Icon: setup") but the design files pick
/// no drawing for it — the hi-fi pass that was to explore candidate glyphs has
/// not happened. A dashed outline is the simplest candidate that fits the rule
/// the other three follow: same enclosure, different fill, legible without
/// colour. It reads as an enclosure not yet closed, which is what setup-incomplete
/// is. If the hi-fi pass lands on something else, this is the one line to change.
enum MenuBarGlyph: String, CaseIterable, Hashable, Sendable {
    /// Onboarding has not passed. A dashed outline — see the note above.
    case setup

    /// Armed and verified, nothing running. A plain outline.
    case idle

    /// A Commitment is running and verified. Solid, with the remaining time
    /// beside it.
    case active

    /// Enforcement is unverified. The same diagonal hatch the window's Degraded
    /// surfaces carry, so the state reads identically in both places
    /// (ticket 0011, ``DiagonalHatch``).
    case degraded

    /// Which fill the product state calls for.
    ///
    /// Expiry takes the Idle outline: nothing is running, and the App Map's
    /// matrix returns the menu bar to Idle after a brief reflection — which the
    /// *menu* carries, in words, rather than a fifth glyph nobody has designed.
    static func describing(_ status: EnforcementStatus) -> MenuBarGlyph {
        switch status {
        case .setupIncomplete: .setup
        case .idle, .expired: .idle
        case .enforcementUnverified: .degraded
        case .active(let commitment): commitment.health == .degraded ? .degraded : .active
        }
    }
}
