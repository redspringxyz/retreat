import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The duration choice (ADR 0004): presets plus a typed custom entry,
/// hard-capped at 24 hours. No calendar end times and no scheduling exist here
/// at all, so there is nothing to test for their absence beyond the fact that
/// the only thing this type produces is a ``CommitmentDuration``.
@MainActor
struct DurationChoiceTests {
    @Test func theWireframePresetsAreOfferedInOrder() {
        #expect(
            DurationPreset.allCases.map(\.title) == ["30m", "1h", "2h", "4h", "8h"]
        )
        #expect(DurationPreset.thirtyMinutes.duration.seconds == 30 * 60)
        #expect(DurationPreset.eightHours.duration.seconds == 8 * 60 * 60)
    }

    @Test func aPresetProducesItsDuration() {
        let choice = DurationChoice(mode: .preset(.twoHours))

        #expect(choice.duration == CommitmentDuration.hours(2))
        #expect(choice.problem == nil)
    }

    /// The custom entry is a typed field: `3:30` is hours and minutes.
    @Test func aTypedHoursColonMinutesEntryParses() {
        let choice = DurationChoice(mode: .custom, customText: "3:45")

        #expect(choice.duration == CommitmentDuration.minutes(3 * 60 + 45))
        #expect(choice.problem == nil)
    }

    /// Natural entry per the visual design: unit suffixes work, and a bare
    /// number is minutes (screens.html, custom duration).
    @Test func unitSuffixesAndBareMinutesParseToo() {
        #expect(DurationChoice.minutes(fromCustomText: "90m") == 90)
        #expect(DurationChoice.minutes(fromCustomText: "2h") == 120)
        #expect(DurationChoice.minutes(fromCustomText: "2h 30m") == 150)
        #expect(DurationChoice.minutes(fromCustomText: "45") == 45)
        #expect(DurationChoice.minutes(fromCustomText: " 1:05 ") == 65)
    }

    /// Trailing bare digits after the hours unit are minutes: "1h 45" and
    /// "1h45" mean "1h 45m" — the field never scolds over an omitted suffix.
    @Test func minutesAfterTheHoursUnitNeedNoSuffix() {
        #expect(DurationChoice.minutes(fromCustomText: "1h 45") == 105)
        #expect(DurationChoice.minutes(fromCustomText: "1h45") == 105)
        #expect(DurationChoice.minutes(fromCustomText: "2h 5") == 125)
        // But digits after the minutes unit mean nothing.
        #expect(DurationChoice.minutes(fromCustomText: "45m 30") == nil)
    }

    /// Choosing Custom carries the preset in as prefilled text, so the field
    /// never starts from zero; typed text is never overwritten.
    @Test func switchingToCustomPrefillsFromThePreset() {
        var choice = DurationChoice(mode: .custom)
        choice.switchToCustom(from: .preset(.twoHours))
        #expect(choice.customText == "2h")
        #expect(choice.duration == CommitmentDuration.hours(2))

        var typed = DurationChoice(mode: .custom, customText: "90m")
        typed.switchToCustom(from: .preset(.oneHour))
        #expect(typed.customText == "90m")
    }

    @Test func nonsenseDoesNotParseAndSaysWhatWould() {
        for text in ["soon", "3.5h", "1:99", "h30", "-2h"] {
            let choice = DurationChoice(mode: .custom, customText: text)

            #expect(choice.duration == nil, "“\(text)” parsed")
            #expect(
                choice.problem == "Enter a duration like 1h 45m, 90m, or 1:45.",
                "for “\(text)”"
            )
        }
    }

    /// An empty field is not wrong — it is not filled in yet. No scold.
    @Test func anEmptyCustomEntryHasNoDurationAndNoProblem() {
        let choice = DurationChoice(mode: .custom, customText: "  ")

        #expect(choice.duration == nil)
        #expect(choice.problem == nil)
    }

    /// Zero is not a Commitment. The flow must not be able to proceed on it.
    @Test func aZeroCustomEntryHasNoDurationAndSaysWhy() {
        let choice = DurationChoice(mode: .custom, customText: "0:00")

        #expect(choice.duration == nil)
        #expect(choice.problem == "Choose at least one minute.")
    }

    @Test func exactlyTwentyFourHoursIsAllowed() {
        let choice = DurationChoice(mode: .custom, customText: "24:00")

        #expect(choice.duration == CommitmentDuration.hours(24))
        #expect(choice.problem == nil)
    }

    /// ADR 0004's cap. A minute past it has no duration at all, so the review
    /// cannot be reached with it.
    @Test func pastTwentyFourHoursHasNoDurationAndNamesTheCap() {
        let choice = DurationChoice(mode: .custom, customText: "24:01")

        #expect(choice.duration == nil)
        #expect(choice.problem == "A Commitment can run for at most 24 hours.")
    }

    /// Both screens print the duration; both go through here so neither can
    /// invent its own phrasing.
    @Test func durationsAreSpelledOutForCopy() {
        #expect(DurationChoice.text(for: CommitmentDuration.hours(2)!) == "2 hours")
        #expect(DurationChoice.text(for: CommitmentDuration.hours(1)!) == "1 hour")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(30)!) == "30 minutes")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(1)!) == "1 minute")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(90)!) == "1 hour 30 minutes")
        #expect(DurationChoice.text(for: CommitmentDuration.hours(24)!) == "24 hours")
    }
}
