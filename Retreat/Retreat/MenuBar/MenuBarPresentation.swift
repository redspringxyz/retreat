import Foundation
import RetreatCore
import RetreatIPC

/// Everything the menu bar shows, derived from the one product state the main
/// window renders (ui-spec §12, App Map menu-bar matrix row).
///
/// **It is a projection, not a second opinion.** The headline and detail come
/// from ``EnforcementRibbon`` and the Degraded treatment from
/// ``DegradedPresentation`` — the very values the window uses — so the two
/// surfaces cannot word the same state differently (ui-spec §2 principle 6,
/// ADR 0006/0013). The only things this type adds are which entries to offer and
/// which glyph to draw.
///
/// **What it cannot do is the point.** ``items`` is built from
/// ``MenuBarIntent``, a closed list with no case that stops, pauses, shortens or
/// shrinks anything, and the start entry is gated on
/// ``EnforcementStatus/canStartCommitment`` — which is false while a Commitment
/// runs. There is no branch here that could produce a second Commitment
/// (ADR 0004, 0006).
struct MenuBarPresentation: Hashable, Sendable {
    /// Which fill the enclosure glyph is drawn with (App Map decision #6).
    let glyph: MenuBarGlyph

    /// The compact clock printed beside the glyph in the menu bar itself, or
    /// `nil` when the glyph stands alone (Hard States D2: "solid + time").
    let statusBarText: String?

    /// What VoiceOver reads for the menu bar item.
    let accessibilityLabel: String

    let headline: String
    let detail: String

    /// The remaining duration in words, for inside the menu. `nil` when no
    /// Commitment is running.
    let remainingSpoken: String?

    /// The shared Degraded treatment when enforcement is unverified, so the
    /// menu's header carries the same hatch and the same sentences the window
    /// does (ticket 0011). `nil` when Retreat can verify what it is doing.
    let degraded: DegradedPresentation?

    let items: [MenuBarItem]

    static func describing(
        _ status: EnforcementStatus,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> MenuBarPresentation {
        let ribbon = EnforcementRibbon.describing(status, asOf: now, formatter: formatter)
        let commitment = status.activeCommitment
        let remaining = commitment?.remainingDuration(asOf: now)

        return MenuBarPresentation(
            glyph: MenuBarGlyph.describing(status),
            statusBarText: remaining.map(RemainingDurationText.compact),
            accessibilityLabel: accessibilityLabel(ribbon.label, remaining),
            headline: headline(for: status, ribbon: ribbon),
            detail: ribbon.detail,
            remainingSpoken: remaining.map(RemainingDurationText.spoken),
            degraded: status.degradedPresentation,
            items: items(for: status)
        )
    }

    /// The setup state says the one thing there is to do, in the words the
    /// window's gate uses (App Map matrix: "Menu routes to 'Finish setting up
    /// Retreat'"). Every other state takes the ribbon's label, so the menu bar
    /// and the window name the state identically.
    private static func headline(
        for status: EnforcementStatus,
        ribbon: EnforcementRibbon
    ) -> String {
        if case .setupIncomplete = status { return SetupGateCopy.title }
        return ribbon.label
    }

    private static func accessibilityLabel(_ label: String, _ remaining: TimeInterval?) -> String {
        guard let remaining else { return "Retreat — \(label)" }
        return "Retreat — \(label), \(RemainingDurationText.spoken(for: remaining))"
    }

    /// The menu's entries, in order.
    ///
    /// Three rules, and each one is a test:
    ///
    /// - **Start appears only where a Commitment can be started**, which is Idle
    ///   and nowhere else (ADR 0006). It routes into the full four-beat flow;
    ///   there is no quick-activate that skips preview and confirmation
    ///   (ui-spec §12).
    /// - **While one is running, the entry is View status & strengthen**
    ///   instead — the same substitution the main window makes (story 30).
    /// - **Before setup passes there is one way forward**, and it is not a
    ///   disabled start (ADR 0014, ``SetupGate``).
    private static func items(for status: EnforcementStatus) -> [MenuBarItem] {
        var intents: [MenuBarIntent] = []
        if case .setupIncomplete = status {
            intents.append(.finishSetup)
        } else {
            intents.append(.openRetreat)
            if status.activeCommitment != nil {
                intents.append(.viewStatusAndStrengthen)
            } else if status.canStartCommitment {
                intents.append(.startCommitment)
            }
        }
        intents.append(.openSettings)
        return intents.map(MenuBarItem.init)
    }
}

/// Everything the menu bar can ask Retreat to do.
///
/// Closed on purpose, and the only list the menu builds itself from — the same
/// device ``StrengthenVerb`` uses for the active surfaces. A weakening entry
/// cannot appear in the menu without a case being added here, and a case named
/// after stopping or shortening a Commitment fails
/// ``MenuBarPresentationTests/noMenuEntryNamesAWeakeningAction()`` and would
/// have nothing to call: no such request exists on the daemon's wire surface
/// either (``DaemonOperation``).
enum MenuBarIntent: String, CaseIterable, Hashable, Sendable {
    /// Opens the window at ticket 0012's setup gate.
    case finishSetup

    case openRetreat

    /// Opens the window and enters the four-beat activation flow. Never a
    /// shortcut past it (ui-spec §12).
    case startCommitment

    /// Where a start entry point lands while a Commitment is running
    /// (ADR 0006, story 30).
    case viewStatusAndStrengthen

    case openSettings
}

/// One row of the menu.
struct MenuBarItem: Hashable, Sendable, Identifiable {
    let intent: MenuBarIntent

    var id: MenuBarIntent { intent }

    /// The Hard States D2 wording, and the App Map's exact setup string.
    var title: String {
        switch intent {
        case .finishSetup: SetupGateCopy.title
        case .openRetreat: MenuBarCopy.openRetreat
        case .startCommitment: MenuBarCopy.startCommitment
        case .viewStatusAndStrengthen: MenuBarCopy.viewStatusAndStrengthen
        case .openSettings: MenuBarCopy.settings
        }
    }

    var systemImage: String {
        switch intent {
        case .finishSetup: "checklist"
        case .openRetreat: "macwindow"
        case .startCommitment: "play.circle"
        case .viewStatusAndStrengthen: "chart.bar.doc.horizontal"
        case .openSettings: "gearshape"
        }
    }
}

/// The menu bar's own words. Short, because almost everything it says is
/// borrowed from the surfaces that already say it.
enum MenuBarCopy {
    static let openRetreat = "Open Retreat"

    /// The ellipsis is the promise: this opens the deliberate flow rather than
    /// starting anything (ui-spec §12).
    static let startCommitment = "Start a Commitment…"

    /// Hard States D2, word for word.
    static let viewStatusAndStrengthen = "View status & strengthen"

    static let settings = "Settings…"
}
