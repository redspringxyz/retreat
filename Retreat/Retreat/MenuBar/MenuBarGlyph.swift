import Foundation
import RetreatCore

/// The menu bar's cairn mark, drawn with four treatments across four product
/// states: outline (Idle), solid (Active), hatched (Degraded), and outline
/// with a small dot badge (Setup).
///
/// One shape rather than four, because a person reads a *change* in the menu bar
/// far faster than they read a new icon. The three-stone Retreat silhouette is
/// the same in every state; only what fills it changes. Setup and Degraded get
/// distinct treatments (ux-overhaul wireframes): one asks for action and the
/// other explicitly doesn't, so they must not share a mark.
enum MenuBarGlyph: String, CaseIterable, Hashable, Sendable {
    /// Onboarding has not passed. Outline with a small dot badge — the one
    /// state that asks for something.
    case setup

    /// A plain outline for idle or awaiting status.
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
        case .setupIncomplete, .needsAttention: .setup
        case .connecting, .idle, .expired: .idle
        case .enforcementUnverified: .degraded
        case .active(let commitment): commitment.health == .degraded ? .degraded : .active
        }
    }
}
