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
        case .connecting:
            EnforcementRibbon(tone: .setup, label: "Connecting…", detail: "Checking Commitment status.")
        case .needsAttention(let issue):
            EnforcementRibbon(tone: .setup, label: "Needs attention", detail: issue.message)
        case .idle:
            EnforcementRibbon(
                tone: .ready,
                label: "Idle",
                detail: "No active Commitment. No websites blocked."
            )
        case .enforcementUnverified(let reason):
            // No Commitment running *and* enforcement unverified: ADR 0018's
            // fail-open case, never reported as Ready.
            degraded(.describing(reason, subject: .noCommitment))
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
                    detail: "Blocking verified. Ends "
                        + formatter.text(for: commitment.projectedEndTime(asOf: now), asOf: now)
                        + ".",
                    namesAnEndTime: true
                )
            case .degraded:
                degraded(.describing(commitment.degradedReason, subject: .commitment))
            }
        }
    }

    /// One Degraded line, however the status arrived at it, so this ribbon and
    /// the status card cannot word the same failure differently (ui-spec §2
    /// principle 6, ticket 0011).
    private static func degraded(_ presentation: DegradedPresentation) -> EnforcementRibbon {
        EnforcementRibbon(
            tone: .degraded,
            label: presentation.label,
            detail: presentation.detail
        )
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
        case .connecting:
            "Connecting…"
        case .needsAttention:
            "Start unavailable."
        case .enforcementUnverified(let reason):
            DegradedPresentation.describing(reason, subject: .noCommitment).detail
        case .expired:
            "Your Commitment has ended."
        }
    }

    /// The footer's quiet note while a Commitment runs (story 18) — five words
    /// in the footer, replacing the full-width tinted banner (ux-overhaul
    /// wireframes). `nil` when no Commitment is active.
    static func collectionEditHint(for status: EnforcementStatus) -> String? {
        guard status.activeCommitment != nil else { return nil }
        return "Edits apply to future Commitments"
    }
}
