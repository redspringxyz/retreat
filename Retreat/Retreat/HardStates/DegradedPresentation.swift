import Foundation
import RetreatCore

/// What a Degraded verdict is *about*.
///
/// The two shapes come apart at the worst moment. Usually a Commitment is
/// running and Retreat cannot verify that its Scope is enforced. But when no
/// valid Scope can be recovered at all there is no Commitment to mark, and
/// Retreat still must not claim protection — so that case says its own thing
/// rather than borrowing sentences about a Commitment that isn't there
/// (ADR 0018, stories 69–70).
enum DegradedSubject: Hashable, Sendable, CaseIterable {
    /// A Commitment is running; Retreat cannot verify its Scope is enforced.
    case commitment
    /// Nothing is running and enforcement is unverified — the fail-open case.
    case noCommitment
}

/// The Degraded treatment's words, for every reason ticket 0006 can report
/// (ui-spec §11, ADR 0018, App Map decision #2).
///
/// Three rules shape all of it, and each one is a test in
/// `DegradedPresentationTests`:
///
/// - **It says "can't verify."** Never that anything is off, failed, disabled or
///   broken. Enforcement may well still be working; what Retreat has lost is the
///   evidence, and the copy claims exactly that much.
/// - **It never becomes a lever.** There is no action on this type — no title,
///   no handler, nothing a view could render as a recovery button. Retries are
///   automatic through the End Time, and a genuinely helpful step (a VPN that
///   just changed) is *mentioned* in ``hint`` and nowhere else (ui-spec §11).
/// - **Fail-open does not claim blocking.** When Retreat has nothing valid left
///   to enforce it has stopped blocking, and ``claimsEnforcementIsInEffect``
///   is false so no surface can imply otherwise.
struct DegradedPresentation: Hashable, Sendable {
    /// Why enforcement is unverified. `nil` only when a surface was handed a
    /// Degraded verdict without one — the daemon always states a reason.
    let reason: DegradedReason?

    let subject: DegradedSubject

    /// The short state name, identical everywhere it appears — status card,
    /// ribbon, and (ticket 0013) the menu bar.
    let label: String

    /// The status card's bold line.
    let headline: String

    /// The lead sentence: what Retreat cannot verify, and that it keeps trying.
    let detail: String

    /// The one legitimately useful thing a person might know, stated as
    /// information. Never an instruction, never a control.
    let hint: String

    let statusHeading: String

    /// What the retry loop is doing right now (Hard States wireframe D1).
    let statusValue: String

    /// False when Retreat has stopped blocking, so the copy may not suggest any
    /// blocking is in effect (ADR 0018).
    let claimsEnforcementIsInEffect: Bool

    /// Everything this presentation says, for the sweeps that read all of it.
    var everyLine: [String] {
        [label, headline, detail, hint, statusHeading, statusValue]
    }

    static func describing(
        _ reason: DegradedReason?,
        subject: DegradedSubject
    ) -> DegradedPresentation {
        DegradedPresentation(
            reason: reason,
            subject: subject,
            label: DegradedCopy.label,
            headline: subject == .commitment
                ? DegradedCopy.commitmentHeadline
                : DegradedCopy.noCommitmentHeadline,
            detail: detail(reason, subject),
            hint: hint(reason, subject),
            statusHeading: DegradedCopy.statusHeading,
            statusValue: DegradedCopy.retrying,
            claimsEnforcementIsInEffect: reason != .failedOpen
        )
    }

    private static func detail(_ reason: DegradedReason?, _ subject: DegradedSubject) -> String {
        switch (subject, reason) {
        case (.commitment, .failedOpen):
            DegradedCopy.commitmentFailedOpen
        case (.commitment, _):
            DegradedCopy.commitmentCannotVerify
        case (.noCommitment, .failedOpen):
            DegradedCopy.noCommitmentFailedOpen
        case (.noCommitment, .pathUnverified):
            DegradedCopy.noCommitmentPathUnverified
        case (.noCommitment, .recoveringFromCorruption):
            DegradedCopy.noCommitmentRecovering
        case (.noCommitment, .none):
            DegradedCopy.noCommitmentCannotVerify
        }
    }

    private static func hint(_ reason: DegradedReason?, _ subject: DegradedSubject) -> String {
        switch (subject, reason) {
        case (.commitment, .pathUnverified):
            DegradedCopy.commitmentPathHint
        case (.commitment, .recoveringFromCorruption):
            DegradedCopy.commitmentRecoveringHint
        case (.commitment, .failedOpen):
            DegradedCopy.commitmentFailedOpenHint
        case (.commitment, .none):
            DegradedCopy.automaticRecoveryHint
        case (.noCommitment, .pathUnverified):
            DegradedCopy.noCommitmentPathHint
        case (.noCommitment, .recoveringFromCorruption):
            DegradedCopy.noCommitmentRecoveringHint
        case (.noCommitment, .failedOpen):
            DegradedCopy.noCommitmentFailedOpenHint
        case (.noCommitment, .none):
            DegradedCopy.automaticRecoveryHint
        }
    }
}

/// Every sentence the Degraded surfaces say, in one place so the canonical
/// language sweep can read all of it (ui-spec §3).
///
/// The tone is deliberate: calm, factual, and never apologetic. Nothing has gone
/// wrong with the *Commitment* — the Commitment is exactly as binding as it was.
/// What Retreat has lost is the ability to prove it is being kept, and saying
/// only that is the whole job.
enum DegradedCopy {
    static let label = "Degraded"
    static let statusHeading = "Status"
    static let retrying = "Retrying…"

    static let commitmentHeadline = "Degraded — can’t verify protection"
    static let noCommitmentHeadline = "Degraded — can’t verify enforcement"

    /// The sentence ui-spec §11 and the Hard States wireframe both lead with.
    static let commitmentCannotVerify =
        "Retreat can’t currently verify that all Websites in your Commitment are blocked. "
        + "It will keep trying until the End Time."

    /// Fail-open, with a Commitment running: Retreat has stopped blocking, and
    /// the sentence says so plainly rather than hiding behind "can’t verify"
    /// (ADR 0018).
    static let commitmentFailedOpen =
        "Retreat couldn’t recover a Scope it can verify, so it isn’t blocking the Websites in "
        + "your Commitment right now. It will keep trying until the End Time."

    static let noCommitmentCannotVerify =
        "Retreat can’t currently verify that it is enforcing anything on this Mac, so it won’t "
        + "take on a Commitment right now. It will keep trying."

    static let noCommitmentPathUnverified =
        "Retreat can’t verify enforcement through the network path in front of this Mac, so it "
        + "won’t take on a Commitment right now. It will keep trying."

    static let noCommitmentRecovering =
        "Retreat is restoring the record of what it enforces, so it can’t verify enforcement "
        + "and won’t take on a Commitment right now. It will keep trying."

    static let noCommitmentFailedOpen =
        "Retreat has no Scope it can verify, so it isn’t blocking anything and won’t take on a "
        + "Commitment right now. It will keep trying."

    // MARK: - Hints
    //
    // Each one ends the same way on purpose. Whatever the cause, the answer to
    // "what should I do?" is the same, and Degraded must never read as a task.

    static let automaticRecoveryHint =
        "Recovery is automatic — nothing is needed from you."

    static let commitmentPathHint =
        "A VPN or other network change can cause this. If you changed a VPN configuration just "
        + "now, reconnecting it may help — but nothing is needed from you: Retreat retries on "
        + "its own until the End Time."

    static let commitmentRecoveringHint =
        "Retreat is rebuilding the record of what this Commitment covers, and is enforcing the "
        + "last copy it verified while it does — nothing is needed from you: Retreat retries on "
        + "its own until the End Time."

    static let commitmentFailedOpenHint =
        "There is no Scope left that Retreat can verify, so it isn’t making those Websites "
        + "unavailable right now — nothing is needed from you: Retreat retries on its own until "
        + "the End Time."

    static let noCommitmentPathHint =
        "A VPN or other network change can cause this — nothing is needed from you: Retreat "
        + "retries on its own."

    static let noCommitmentRecoveringHint =
        "Retreat is rebuilding the record of what it enforces — nothing is needed from you: "
        + "Retreat retries on its own."

    static let noCommitmentFailedOpenHint =
        "Retreat isn’t making any Website unavailable right now — nothing is needed from you: "
        + "Retreat retries on its own."

    /// The strengthen heading while Degraded. The point of saying it out loud:
    /// Degraded takes nothing away, and the Commitment can still be made
    /// stricter (ADR 0004, ui-spec §11).
    static let strengthenStillAvailable = "Strengthen — still available"
}
