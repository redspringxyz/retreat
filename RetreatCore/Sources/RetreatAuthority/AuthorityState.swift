import Foundation
import RetreatCore

/// The daemon's Commitment state.
///
/// The whole state space is here, and it is deliberately tiny:
///
/// ```text
///                     activate
///          ┌───────────────────────────────┐
///          │                               ▼
///       ┌──────┐                  ┌──────────────────┐   recordHealth
///       │ idle │                  │ active(.healthy) │ ⇄ recordHealth
///       └──────┘                  │ active(.degraded)│
///          ▲                      └──────────────────┘
///          │ acknowledgeExpiry /            │ remaining duration reaches zero
///          │ next activation                ▼
///          │                        ┌───────────────┐
///          └────────────────────────│    expired    │
///                                   └───────────────┘
/// ```
///
/// Note what is absent: no `stopped`, `cancelled`, `paused`, or `suspended`
/// state exists, so no transition into one can exist either. A Commitment
/// leaves `active` only by consuming its remaining duration (ADR 0004).
public enum AuthorityState: Hashable, Sendable, Codable {
    /// No Commitment. A Commitment may be started.
    case idle

    /// The one active Commitment (ADR 0006). Its `health` distinguishes
    /// verified enforcement from Degraded.
    case active(Commitment)

    /// The most recent Commitment consumed its duration and enforcement is
    /// over. Held so a reopening surface can show the one quiet
    /// "Your Commitment has ended." line, with no statistics of any kind
    /// (ADR 0011); cleared by acknowledgement or the next activation.
    case expired(endedAt: Date)

    /// The active Commitment, if any.
    public var activeCommitment: Commitment? {
        if case .active(let commitment) = self { return commitment }
        return nil
    }
}
