import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// Beat 2 (ui-spec §8, ADR 0004): duration only — presets plus a custom entry,
/// hard-capped at 24 hours. No calendar End Times and no scheduling exist here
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

    @Test func aCustomEntryAddsItsHoursAndMinutes() {
        let choice = DurationChoice(mode: .custom, customHours: 3, customMinutes: 45)

        #expect(choice.duration == CommitmentDuration.minutes(3 * 60 + 45))
        #expect(choice.problem == nil)
    }

    /// Zero is not a Commitment. The flow must not be able to proceed on it.
    @Test func aZeroCustomEntryHasNoDurationAndSaysWhy() {
        let choice = DurationChoice(mode: .custom, customHours: 0, customMinutes: 0)

        #expect(choice.duration == nil)
        #expect(choice.problem == "Choose at least one minute.")
    }

    @Test func exactlyTwentyFourHoursIsAllowed() {
        let choice = DurationChoice(mode: .custom, customHours: 24, customMinutes: 0)

        #expect(choice.duration == CommitmentDuration.hours(24))
        #expect(choice.problem == nil)
    }

    /// ADR 0004's cap. A minute past it has no duration at all, so no later
    /// beat can be reached with it.
    @Test func pastTwentyFourHoursHasNoDurationAndNamesTheCap() {
        let choice = DurationChoice(mode: .custom, customHours: 24, customMinutes: 1)

        #expect(choice.duration == nil)
        #expect(choice.problem == "A Commitment can run for at most 24 hours.")
    }

    @Test func theCustomEntryIsClampedToSensibleFields() {
        var choice = DurationChoice(mode: .custom)
        choice.customHours = 99
        choice.customMinutes = 61

        #expect(choice.customHours == 24)
        #expect(choice.customMinutes == 59)

        choice.customHours = -3
        choice.customMinutes = -1
        #expect(choice.customHours == 0)
        #expect(choice.customMinutes == 0)
    }

    /// The preview and confirm beats print the duration; both go through here
    /// so neither can invent its own phrasing.
    @Test func durationsAreSpelledOutForCopy() {
        #expect(DurationChoice.text(for: CommitmentDuration.hours(2)!) == "2 hours")
        #expect(DurationChoice.text(for: CommitmentDuration.hours(1)!) == "1 hour")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(30)!) == "30 minutes")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(1)!) == "1 minute")
        #expect(DurationChoice.text(for: CommitmentDuration.minutes(90)!) == "1 hour 30 minutes")
        #expect(DurationChoice.text(for: CommitmentDuration.hours(24)!) == "24 hours")
    }
}
