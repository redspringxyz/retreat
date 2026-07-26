import SwiftUI

/// `"1 Website"`, `"14 Websites"` — one place so no surface invents its own
/// pluralization of a canonical term.
func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(count) \(count == 1 ? singular : plural)"
}

/// `"2 hours"`, `"1 hour 30 minutes"`, `"45 minutes"` — the one place a span of
/// time becomes prose.
///
/// Every surface that says a duration out loud goes through here, so the
/// activation flow's preview, its confirm beat and the running Commitment's
/// spoken remaining time cannot phrase the same number three different ways.
/// Seconds are deliberately absent: a duration in words is a size, and the
/// place that needs the second hand — the countdown — prints digits instead.
func durationProse(minutes totalMinutes: Int) -> String {
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    let parts = [
        hours > 0 ? counted(hours, "hour", "hours") : nil,
        minutes > 0 ? counted(minutes, "minute", "minutes") : nil,
    ].compactMap { $0 }
    return parts.isEmpty ? counted(0, "minute", "minutes") : parts.joined(separator: " ")
}

extension Binding {
    /// A `Bool` binding that is true while an optional value is staged and
    /// clears it when set to false — the shape sheets and alerts want.
    ///
    /// **The content it presents must never force-unwrap the same optional.**
    /// `Binding($staged)` is the trap: presentation outlives the clearing by a
    /// frame, and the body that runs in that gap reads nil and traps
    /// (issue #72). Take the value through ``StagedPresentation`` instead, or
    /// present with `item:` and let the content hold a snapshot.
    func isPresent<Staged>() -> Binding<Bool> where Value == Staged? {
        Binding<Bool>(
            get: { wrappedValue != nil },
            set: { isPresented in
                if !isPresented { wrappedValue = nil }
            }
        )
    }
}
