import Foundation
import RetreatCore

/// The menu bar's cairn mark, drawn with three treatments across four product
/// states: outline (Idle), solid (Active), and hatched (Setup and Degraded).
///
/// One shape rather than four, because a person reads a *change* in the menu bar
/// far faster than they read a new icon. The three-stone Retreat silhouette is
/// the same in every state; only what fills it changes.
enum MenuBarGlyph: String, CaseIterable, Hashable, Sendable {
    /// Onboarding has not passed. It uses the same hatch as Degraded.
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
