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

/// Beat 2's whole model: a duration, and nothing else (ui-spec §8).
///
/// There is no calendar End Time, no start date, and no recurrence here —
/// v1 has one timing model, a duration, and the End Time is only ever a
/// projection derived from it (ADR 0004, 0015).
struct DurationChoice: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        case preset(DurationPreset)
        case custom
    }

    var mode: Mode = .preset(.twoHours)

    /// Clamped on assignment so the stepper cannot express a duration the
    /// domain model would reject for shape rather than for length.
    var customHours: Int = 2 {
        didSet { customHours = min(max(customHours, 0), 24) }
    }

    var customMinutes: Int = 0 {
        didSet { customMinutes = min(max(customMinutes, 0), 59) }
    }

    init(mode: Mode = .preset(.twoHours), customHours: Int = 2, customMinutes: Int = 0) {
        self.mode = mode
        self.customHours = min(max(customHours, 0), 24)
        self.customMinutes = min(max(customMinutes, 0), 59)
    }

    /// The chosen duration, or `nil` when the custom entry is not a duration a
    /// Commitment can have. `nil` is the flow's gate on beat 2 — there is no
    /// separate "is it valid" flag that could drift from it.
    var duration: CommitmentDuration? {
        switch mode {
        case .preset(let preset):
            return preset.duration
        case .custom:
            return CommitmentDuration(seconds: TimeInterval(customHours * 3600 + customMinutes * 60))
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
    /// `nil` whenever ``duration`` is non-nil.
    var problem: String? {
        guard duration == nil else { return nil }
        let seconds = TimeInterval(customHours * 3600 + customMinutes * 60)
        return seconds > CommitmentDuration.maximumSeconds
            ? "A Commitment can run for at most 24 hours."
            : "Choose at least one minute."
    }

    /// `"2 hours"`, `"1 hour 30 minutes"` — the one place a duration becomes
    /// prose, so preview and confirm cannot phrase the same number differently.
    static func text(for duration: CommitmentDuration) -> String {
        let totalMinutes = Int((duration.seconds / 60).rounded())
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let parts = [
            hours > 0 ? counted(hours, "hour", "hours") : nil,
            minutes > 0 ? counted(minutes, "minute", "minutes") : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? counted(0, "minute", "minutes") : parts.joined(separator: " ")
    }
}
