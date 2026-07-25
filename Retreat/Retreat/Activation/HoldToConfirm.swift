import Foundation

/// The press-and-hold that ends the activation flow (App Map decision #1).
///
/// The point is not ceremony; it is that an irreversible action cannot be
/// fired by reflex. A press that is not sustained does nothing at all, and
/// releasing discards the progress rather than banking it, so repeated
/// stabbing at the control never adds up to an activation.
///
/// The timing lives here, away from the view, so "a single click cannot start
/// a Commitment" is something a test can state rather than something a gesture
/// recognizer happens to do.
struct HoldToConfirm: Hashable, Sendable {
    /// ~1.5 seconds: long enough to be a decision, short enough not to be a
    /// gimmick.
    static let requiredDuration: TimeInterval = 1.5

    private var startedAt: Date?

    var isHolding: Bool { startedAt != nil }

    mutating func begin(at instant: Date) {
        startedAt = instant
    }

    /// Releasing cancels. There is no "resume".
    mutating func release() {
        startedAt = nil
    }

    /// 0…1, for the fill behind the control. Zero whenever no hold is running,
    /// and zero for an instant that precedes the press.
    func progress(asOf now: Date) -> Double {
        guard let startedAt else { return 0 }
        let held = now.timeIntervalSince(startedAt)
        guard held > 0 else { return 0 }
        return min(held / Self.requiredDuration, 1)
    }

    /// Whether the hold has lasted long enough to begin the Commitment.
    func isSatisfied(asOf now: Date) -> Bool {
        guard let startedAt else { return false }
        return now.timeIntervalSince(startedAt) >= Self.requiredDuration
    }
}
