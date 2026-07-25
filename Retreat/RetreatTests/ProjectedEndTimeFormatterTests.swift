import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// Design decision #3 / ADR 0015: an End Time is a projection, so it is printed
/// with a leading tilde and gains a weekday once it is not today.
@MainActor
struct ProjectedEndTimeFormatterTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private func date(_ iso: String) -> Date {
        let parser = ISO8601DateFormatter()
        parser.timeZone = TimeZone(identifier: "UTC")!
        return parser.date(from: iso)!
    }

    /// The platform separates a time from its AM/PM marker with a narrow
    /// no-break space, which is right for display and noise in an assertion.
    private func normalizingSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    @Test func todayShowsTheTimeAloneWithATilde() {
        let formatter = ProjectedEndTimeFormatter(calendar: calendar)
        let end = ProjectedEndTime(date: date("2026-07-25T16:30:00Z"))

        let text = formatter.text(for: end, asOf: date("2026-07-25T09:00:00Z"))

        #expect(normalizingSpaces(text) == "~4:30 PM")
    }

    @Test func anotherDayGainsItsWeekday() {
        let formatter = ProjectedEndTimeFormatter(calendar: calendar)
        let end = ProjectedEndTime(date: date("2026-07-31T15:00:00Z"))

        let text = formatter.text(for: end, asOf: date("2026-07-25T09:00:00Z"))

        #expect(normalizingSpaces(text) == "~Fri 3:00 PM")
    }

    @Test func theQualifierAndCaveatAreTheCommittedCopy() {
        #expect(ProjectedEndTimeFormatter.projectedQualifier == "projected")
        #expect(ProjectedEndTimeFormatter.poweredOffCaveat.contains("shut down"))
        #expect(ProjectedEndTimeFormatter.poweredOffCaveat.contains("can move later"))
    }
}
