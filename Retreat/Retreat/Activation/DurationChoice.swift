import Foundation
import RetreatCore

/// The durations beat 2 offers as one-tap choices (Activation Flow wireframe,
/// beat 2). Presets exist so the common case needs no arithmetic; the custom
/// entry covers the rest.
enum DurationPreset: Hashable, Sendable, CaseIterable, Identifiable {
    case thirtyMinutes
    case oneHour
    case twoHours
    case fourHours
    case eightHours

    var id: Self { self }

    var minutes: Int {
        switch self {
        case .thirtyMinutes: 30
        case .oneHour: 60
        case .twoHours: 120
        case .fourHours: 240
        case .eightHours: 480
        }
    }

    /// Every preset is inside ADR 0004's 24-hour cap by construction, so this
    /// is not optional.
    var duration: CommitmentDuration {
        // Force-unwrapped deliberately: a preset outside (0, 24h] would be a
        // programming error, not a user-reachable state.
        CommitmentDuration.minutes(Double(minutes))!
    }

    var title: String {
        minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h"
    }
}

/// The duration choice: presets in a segmented row, plus a typed custom field
/// (ux-overhaul wireframes — "a typed field (e.g. 3:30), not stepper-clicking").
///
/// There is no calendar End Time, no start date, and no recurrence here —
/// v1 has one timing model, a duration, and the end is only ever a projection
/// derived from it (ADR 0004, 0015).
struct DurationChoice: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        case preset(DurationPreset)
        case custom
    }

    var mode: Mode = .preset(.twoHours)

    /// The custom field's raw text, parsed on read. `"3:30"` is hours and
    /// minutes; `"90m"` and `"2h"` also work; a bare number is minutes.
    var customText: String = ""

    init(mode: Mode = .preset(.twoHours), customText: String = "") {
        self.mode = mode
        self.customText = customText
    }

    /// The chosen duration, or `nil` when the custom entry is not a duration a
    /// Commitment can have. `nil` is the flow's gate — there is no separate
    /// "is it valid" flag that could drift from it.
    var duration: CommitmentDuration? {
        switch mode {
        case .preset(let preset):
            return preset.duration
        case .custom:
            guard let minutes = Self.minutes(fromCustomText: customText) else { return nil }
            return CommitmentDuration(seconds: TimeInterval(minutes * 60))
        }
    }

    var isCustom: Bool {
        if case .custom = mode { return true }
        return false
    }

    func isChosen(_ preset: DurationPreset) -> Bool {
        mode == .preset(preset)
    }

    /// Why the current entry is not a usable duration, in the user's words.
    /// `nil` whenever ``duration`` is non-nil — and `nil` for an empty field,
    /// which is simply not filled in yet rather than wrong.
    var problem: String? {
        guard duration == nil, isCustom else { return nil }
        let trimmed = customText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let minutes = Self.minutes(fromCustomText: customText) else {
            // The same examples the empty field's hint gives, so the field
            // never scolds in one vocabulary and helps in another.
            return "Enter a duration like 1h 45m, 90m, or 1:45."
        }
        return minutes == 0
            ? "Choose at least one minute."
            : "A Commitment can run for at most 24 hours."
    }

    /// Parses the custom field. Accepted shapes: `"3:30"` (hours:minutes),
    /// `"2h"`, `"90m"`, `"2h 30m"`, and a bare number as minutes — natural
    /// entry per the visual design (screens.html, custom duration). Returns
    /// the minutes as typed — bounds are the domain model's to judge.
    static func minutes(fromCustomText text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return nil }

        if let colon = trimmed.firstIndex(of: ":") {
            let hoursPart = trimmed[..<colon]
            let minutesPart = trimmed[trimmed.index(after: colon)...]
            guard let hours = Int(hoursPart), let minutes = Int(minutesPart),
                hours >= 0, (0...59).contains(minutes)
            else { return nil }
            return hours * 60 + minutes
        }

        if trimmed.contains("h") || trimmed.contains("m") {
            var hours = 0
            var minutes: Int?
            var digits = ""
            for character in trimmed {
                if character.isNumber {
                    digits.append(character)
                } else if character == "h", let value = Int(digits) {
                    hours = value
                    digits = ""
                } else if character == "m", minutes == nil, let value = Int(digits) {
                    minutes = value
                    digits = ""
                } else if character == " ", digits.isEmpty {
                    continue
                } else {
                    return nil
                }
            }
            // Digits left after the hours unit are minutes — "1h 45" and
            // "1h45" mean the same thing as "1h 45m".
            if !digits.isEmpty {
                guard minutes == nil, let value = Int(digits) else { return nil }
                minutes = value
            }
            return hours * 60 + (minutes ?? 0)
        }

        guard let minutes = Int(trimmed) else { return nil }
        return minutes
    }

    /// Steps into the custom mode carrying the preset the user was on, so the
    /// field never starts from zero: typing replaces the prefilled text, and
    /// leaving it alone keeps the same duration (screens.html, custom
    /// duration).
    mutating func switchToCustom(from previous: Mode) {
        guard customText.trimmingCharacters(in: .whitespaces).isEmpty,
            case .preset(let preset) = previous
        else { return }
        customText = preset.title
    }

    /// `"2 hours"`, `"1 hour 30 minutes"` — through ``durationProse(minutes:)``,
    /// so preview, confirm and the running Commitment's spoken remaining time
    /// cannot phrase the same number differently.
    static func text(for duration: CommitmentDuration) -> String {
        durationProse(minutes: Int((duration.seconds / 60).rounded()))
    }
}
