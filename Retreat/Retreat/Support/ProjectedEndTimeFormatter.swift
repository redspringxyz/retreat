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
        let time = formatter(template: "jmm").string(from: endTime.date)
        guard calendar.isDate(endTime.date, inSameDayAs: now) else {
            let weekday = formatter(template: "E").string(from: endTime.date)
            return "~\(weekday) \(time)"
        }
        return "~\(time)"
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
