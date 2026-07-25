import Foundation
import RetreatCore

/// The one-line truth at the top of the main window (ui-spec §5, §11).
///
/// Two rules shape every string here. Status reflects evidence, not optimism —
/// so Degraded says Retreat *cannot verify*, never that anything is off or
/// failed. And the window must be honest in Idle and while a Commitment runs,
/// because the collection stays editable throughout (ADR 0005).
struct EnforcementRibbon: Hashable, Sendable {
    enum Tone: Hashable, Sendable {
        case setup
        case ready
        case active
        /// Amber, never red: enforcement may still be working; Retreat just
        /// can't verify it (App Map decision #2).
        case degraded
    }

    let tone: Tone
    let label: String
    let detail: String

    /// True when `detail` prints a projected End Time, so the surface can offer
    /// the powered-off explanation beside it (App Map decision #3).
    let namesAnEndTime: Bool

    init(tone: Tone, label: String, detail: String, namesAnEndTime: Bool = false) {
        self.tone = tone
        self.label = label
        self.detail = detail
        self.namesAnEndTime = namesAnEndTime
    }

    static func describing(
        _ status: EnforcementStatus,
        asOf now: Date = .now,
        formatter: ProjectedEndTimeFormatter = ProjectedEndTimeFormatter()
    ) -> EnforcementRibbon {
        switch status {
        case .setupIncomplete:
            EnforcementRibbon(
                tone: .setup,
                label: "Setup incomplete",
                detail: "Finish setting up Retreat before starting a Commitment."
            )
        case .idle:
            EnforcementRibbon(
                tone: .ready,
                label: "Ready",
                detail: "Enforcement armed & verified. No active Commitment."
            )
        case .enforcementUnverified(let reason):
            // No Commitment is running *and* Retreat cannot verify enforcement
            // (ADR 0018). Never reported as Ready — that would be Retreat
            // claiming protection it has verified is absent. Ticket 0011 owns
            // the full treatment and the single notification.
            EnforcementRibbon(
                tone: .degraded,
                label: "Degraded",
                detail: Self.unverifiedDetail(reason)
            )
        case .expired:
            // A quiet, stateless beat (ADR 0011, App Map decision #7). The main
            // window shows ``ExpiredCommitmentView`` in place of this ribbon;
            // this line is what a surface *without* that card — the collection
            // window on its own, and the menu bar in ticket 0013 — says instead.
            EnforcementRibbon(
                tone: .ready,
                label: "Commitment ended",
                detail: ActiveCommitmentCopy.expiredBody
            )
        case .active(let commitment):
            switch commitment.health {
            case .healthy:
                EnforcementRibbon(
                    tone: .active,
                    label: "Commitment active",
                    detail: "Enforcement verified. Ends "
                        + formatter.text(for: commitment.projectedEndTime(asOf: now), asOf: now)
                        + " (\(ProjectedEndTimeFormatter.projectedQualifier)).",
                    namesAnEndTime: true
                )
            case .degraded:
                EnforcementRibbon(
                    tone: .degraded,
                    label: "Degraded",
                    detail: "Retreat can’t currently verify that all Websites in your Commitment "
                        + "are blocked. It will keep trying until the End Time."
                )
            }
        }
    }

    /// What to say when Retreat cannot verify enforcement and no Commitment is
    /// running. Each cause reads differently to a person, so each says its own
    /// sentence rather than all three sharing a vague one (ADR 0018).
    ///
    /// Placeholder wording, deliberately: **ticket 0011 owns the Degraded
    /// language and its treatment.** These sentences exist only so this ribbon
    /// cannot report a fail-open Mac as "Ready" in the meantime, and 0011 should
    /// feel free to replace all three.
    private static func unverifiedDetail(_ reason: DegradedReason) -> String {
        switch reason {
        case .recoveringFromCorruption:
            "Retreat is restoring the state that records what it enforces."
        case .pathUnverified:
            "Retreat can’t confirm enforcement through the network path in front of this Mac."
        case .failedOpen:
            "Retreat has no verified Scope to enforce, so it isn’t blocking anything. "
                + "It will keep trying."
        }
    }

    /// Why the Start entry point is unavailable, or `nil` when it is available
    /// — or when it is a *strengthen* entry point instead, which is never
    /// unavailable (ADR 0006).
    ///
    /// Every unavailable state says why. A control that is simply dead is the
    /// one thing ui-spec §2 forbids, and "Retreat won't start a Commitment right
    /// now" has a different reason behind it in each state.
    static func startUnavailableReason(for status: EnforcementStatus) -> String? {
        switch status {
        case .idle, .active:
            nil
        case .setupIncomplete:
            "Finish setting up Retreat to start a Commitment."
        case .enforcementUnverified:
            "Retreat can’t verify that it is enforcing anything right now, so it won’t take on "
                + "a Commitment. It will keep trying."
        case .expired:
            "Your Commitment has just ended."
        }
    }

    /// The light persistent hint the collection carries while a Commitment runs
    /// (ui-spec §7, story 18). `nil` when no Commitment is active.
    static func collectionEditHint(for status: EnforcementStatus) -> String? {
        guard status.activeCommitment != nil else { return nil }
        return "A Commitment is active. Edits here apply to future Commitments — they don’t "
            + "change the Scope running now."
    }
}
