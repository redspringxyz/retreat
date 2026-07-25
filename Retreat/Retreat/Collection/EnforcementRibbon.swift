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
        case .expired(_):
            // A quiet, stateless beat; the window shows the acknowledgment card
            // instead of this line (ADR 0011, App Map decision #7).
            EnforcementRibbon(
                tone: .ready,
                label: "Commitment ended",
                detail: "Those Websites are available again."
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

    /// The light persistent hint the collection carries while a Commitment runs
    /// (ui-spec §7, story 18). `nil` when no Commitment is active.
    static func collectionEditHint(for status: EnforcementStatus) -> String? {
        guard status.activeCommitment != nil else { return nil }
        return "A Commitment is active. Edits here apply to future Commitments — they don’t "
            + "change the Scope running now."
    }
}
