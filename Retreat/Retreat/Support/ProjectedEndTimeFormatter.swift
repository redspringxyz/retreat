import Foundation
import RetreatCore

/// Renders an End Time as the projection it is: a leading tilde, and the
/// weekday whenever the projection is not today (App Map decision #3, ADR 0015).
///
/// The tilde is not decoration. Powered-off time does not consume a
/// Commitment's remaining duration, so the clock time can move later; the
/// remaining *duration* is the firm number. Every surface that prints an End
/// Time goes through here so none of them can accidentally promise an instant.
struct ProjectedEndTimeFormatter: Sendable {
    private let calendar: Calendar

    /// `nonisolated` so this can be a default argument: a default-argument
    /// expression is evaluated in the caller's isolation, and there is nothing
    /// here that needs an actor.
    nonisolated init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    /// `"~4:30 PM"` today, `"~Fri 3:00 PM"` on another day.
    func text(for endTime: ProjectedEndTime, asOf now: Date = .now) -> String {
        "~" + text(forInstant: endTime.date, asOf: now)
    }

    /// The same clock time **without** the tilde, for instants that are facts
    /// rather than projections.
    ///
    /// Two of them appear beside a projected End Time and must not borrow its
    /// hedge: when a Commitment originally started, and the 24-hour boundary
    /// anchored to that instant. Neither can move — the boundary in particular
    /// is fixed at activation and every extension is measured against it
    /// (ADR 0004) — so printing them with a tilde would suggest a Commitment
    /// could outlast a limit it cannot.
    func text(forInstant instant: Date, asOf now: Date = .now) -> String {
        let time = formatter(template: "jmm").string(from: instant)
        guard calendar.isDate(instant, inSameDayAs: now) else {
            let weekday = formatter(template: "E").string(from: instant)
            return "\(weekday) \(time)"
        }
        return time
    }

    /// The quiet qualifier that accompanies an End Time.
    static let projectedQualifier = "projected"

    /// Why an End Time can move later, for the info affordance beside it.
    static let poweredOffCaveat =
        "Time while your Mac is shut down doesn’t count, so the End Time can move later."

    private func formatter(template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? .autoupdatingCurrent
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }
}
