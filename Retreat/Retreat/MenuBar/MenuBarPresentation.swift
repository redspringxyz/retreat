import Foundation
import RetreatCore
import RetreatIPC

/// Everything the menu bar shows, derived from the one product state the main
/// window renders (ux-overhaul wireframes, Menu bar).
///
/// **It is a projection, not a second opinion.** The Degraded treatment comes
/// from ``DegradedPresentation`` — the very value the window uses — so the two
/// surfaces cannot word the same state differently (ADR 0006/0013). The only
/// things this type adds are which entries to offer and which glyph to draw.
///
/// **What it cannot do is the point.** ``items`` is built from
/// ``MenuBarIntent``, a closed list with no case that stops, pauses, shortens
/// or shrinks anything, and the start entry is gated on
/// ``EnforcementStatus/canStartCommitment`` — which is false while a Commitment
/// runs. There is no branch here that could produce a second Commitment
/// (ADR 0004, 0006).
struct MenuBarPresentation: Hashable, Sendable {
    /// Which fill the cairn glyph is drawn with.
    let glyph: MenuBarGlyph

    /// The compact clock printed beside the glyph in the menu bar itself, or
    /// `nil` when the glyph stands alone.
    let statusBarText: String?

    /// What VoiceOver reads for the menu bar item.
    let accessibilityLabel: String

    /// The menu's header, or `nil` when the state says its one thing as an
    /// entry instead — setup says "finish setting up" once, not as headline,
    /// detail, and menu item simultaneously (ux-overhaul wireframes).
    let headline: String?
    let detail: String?

    /// The shared Degraded treatment when enforcement is unverified, so the
    /// menu's header carries the same hatch and tag the window does.
    /// `nil` when Retreat can verify what it is doing.
    let degraded: DegradedPresentation?

    let items: [MenuBarItem]

    static func describing(
        _ status: EnforcementStatus,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> MenuBarPresentation {
        let commitment = status.activeCommitment
        let remaining = commitment?.remainingDuration(asOf: now)
        let header = header(for: status, asOf: now, formatter: formatter)

        return MenuBarPresentation(
            glyph: MenuBarGlyph.describing(status),
            statusBarText: remaining.map(RemainingDurationText.compact),
            accessibilityLabel: accessibilityLabel(for: status, remaining: remaining),
            headline: header?.headline,
            detail: header?.detail,
            degraded: status.degradedPresentation,
            items: items(for: status)
        )
    }

    /// One header per state (wireframes): a word and a fact, not a paragraph.
    private static func header(
        for status: EnforcementStatus,
        asOf now: Date,
        formatter: ProjectedEndTimeFormatter
    ) -> (headline: String, detail: String)? {
        switch status {
        case .setupIncomplete:
            // Said once, as the entry.
            return nil
        case .connecting, .needsAttention:
            let ribbon = EnforcementRibbon.describing(status)
            return (ribbon.label, ribbon.detail)
        case .idle:
            return (EnforcementRibbon.describing(.idle).label, MenuBarCopy.idleDetail)
        case .expired:
            return (ActiveCommitmentCopy.expiredTitle, ActiveCommitmentCopy.expiredBody)
        case .enforcementUnverified(let reason):
            let degraded = DegradedPresentation.describing(reason, subject: .noCommitment)
            return (degraded.headline, degraded.detail)
        case .active(let commitment):
            let remaining = RemainingDurationText.compact(
                for: commitment.remainingDuration(asOf: now)
            )
            if commitment.health == .degraded {
                let degraded = DegradedPresentation.describing(
                    commitment.degradedReason,
                    subject: .commitment
                )
                return (degraded.headline, MenuBarCopy.degradedActiveDetail(remaining: remaining))
            }
            return (
                MenuBarCopy.activeHeadline(remaining: remaining),
                MenuBarCopy.activeDetail(
                    websites: commitment.scope.domains.count,
                    ends: formatter.text(for: commitment.projectedEndTime(asOf: now), asOf: now)
                )
            )
        }
    }

    private static func accessibilityLabel(
        for status: EnforcementStatus,
        remaining: TimeInterval?
    ) -> String {
        let state: String =
            switch status {
            case .setupIncomplete: SetupGateCopy.title
            case .connecting, .needsAttention, .idle: EnforcementRibbon.describing(status).label
            case .expired: ActiveCommitmentCopy.expiredTitle
            case .enforcementUnverified: DegradedCopy.label
            case .active(let commitment):
                commitment.health == .degraded ? DegradedCopy.label : "Active"
            }
        guard let remaining else { return "Retreat — \(state)" }
        return "Retreat — \(state), \(RemainingDurationText.spoken(for: remaining))"
    }

    /// The menu's entries, in order.
    ///
    /// Three rules, and each one is a test:
    ///
    /// - **Start appears only where a Commitment can be started**, which is Idle
    ///   and nowhere else (ADR 0006). It routes into the full deliberate flow;
    ///   there is no quick-activate that skips the review.
    /// - **While one is running, the strengthen verbs are one click away** —
    ///   Add Websites… and Extend…, the same two the window offers (story 30).
    /// - **Before setup passes there is one way forward**, and it is not a
    ///   disabled start (ADR 0014).
    ///
    /// And every state has a way out: Quit is always last (wireframes — today
    /// the menu bar extra has no Quit, no way out).
    private static func items(for status: EnforcementStatus) -> [MenuBarItem] {
        var intents: [MenuBarIntent] = []
        if case .setupIncomplete = status {
            intents.append(.finishSetup)
        } else if status.activeCommitment != nil {
            intents.append(.addWebsites)
            intents.append(.extend)
        } else if status.canStartCommitment {
            intents.append(.startCommitment)
        }
        intents.append(contentsOf: [.openRetreat, .openSettings, .quit])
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
/// either (``DaemonOperation``). Quit ends the app, never the Commitment
/// (ADR 0013).
enum MenuBarIntent: String, CaseIterable, Hashable, Sendable {
    /// Opens the window at ticket 0012's setup gate.
    case finishSetup

    /// Opens the window and enters the deliberate activation flow. Never a
    /// shortcut past it.
    case startCommitment

    /// The two strengthen verbs, one click away while a Commitment runs.
    case addWebsites
    case extend

    case openRetreat
    case openSettings

    /// Quits the app through the ordinary quit policy — during a Commitment
    /// that shows the (single, escapable) quit dialog. Enforcement never
    /// depended on the app being open (ADR 0013).
    case quit

    /// Where the entry sits, so the menu can group with separators.
    var section: MenuBarSection {
        switch self {
        case .finishSetup, .startCommitment, .addWebsites, .extend: .actions
        case .openRetreat, .openSettings: .app
        case .quit: .quit
        }
    }
}

/// The menu's three groups, top to bottom.
enum MenuBarSection: Int, Hashable, Sendable, CaseIterable {
    case actions
    case app
    case quit
}

/// One row of the menu.
struct MenuBarItem: Hashable, Sendable, Identifiable {
    let intent: MenuBarIntent

    var id: MenuBarIntent { intent }

    var title: String {
        switch intent {
        case .finishSetup: MenuBarCopy.finishSetup
        case .startCommitment: MenuBarCopy.startCommitment
        case .addWebsites: ActiveCommitmentCopy.addWebsitesButton
        case .extend: ActiveCommitmentCopy.extendButton
        case .openRetreat: MenuBarCopy.openRetreat
        case .openSettings: MenuBarCopy.settings
        case .quit: MenuBarCopy.quit
        }
    }

    /// The keyboard shortcut shown beside the row, or `nil`.
    var keyEquivalent: String? {
        switch intent {
        case .openSettings: "⌘,"
        case .quit: "⌘Q"
        default: nil
        }
    }
}

/// The menu bar's own words. Short, because almost everything it says is
/// borrowed from the surfaces that already say it.
enum MenuBarCopy {
    static let idleDetail = "No websites blocked."

    /// `"Active · 2:14 remaining"`.
    static func activeHeadline(remaining: String) -> String {
        "Active · \(remaining) remaining"
    }

    /// `"8 websites blocked · ends around 4:30 PM"`.
    static func activeDetail(websites: Int, ends: String) -> String {
        "\(counted(websites, "website", "websites")) blocked · ends \(ends)"
    }

    /// `"Your Commitment is still running · 2:14 remaining"`.
    static func degradedActiveDetail(remaining: String) -> String {
        "Commitment active · \(remaining) remaining"
    }

    static let openRetreat = "Open Retreat"

    /// The ellipsis is the promise: this opens the deliberate flow rather than
    /// starting anything.
    static let startCommitment = "Start Commitment…"

    /// The setup state's one saying of the one thing to do.
    static let finishSetup = "Finish Setup…"

    static let settings = "Settings…"

    static let quit = "Quit Retreat"
}
