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

    /// The lead sentence plus the wireframe's reassurance, when there is a
    /// Commitment to reassure anybody about (Hard States D1). `nil` when there
    /// isn't, so no copy claims a Commitment that is not there.
    var reassurance: String? {
        guard subject == .commitment else { return nil }
        return detail + " " + DegradedCopy.commitmentStillRunning
    }

    /// Everything this presentation says, for the sweeps that read all of it.
    var everyLine: [String] {
        [label, headline, detail, hint, statusHeading, statusValue] + [reassurance].compactMap { $0 }
    }

    static func describing(
        _ reason: DegradedReason?,
        subject: DegradedSubject
    ) -> DegradedPresentation {
        let words = sentences(reason, subject)
        return DegradedPresentation(
            reason: reason,
            subject: subject,
            label: DegradedCopy.label,
            headline: words.headline,
            detail: words.detail,
            hint: words.hint,
            statusHeading: DegradedCopy.statusHeading,
            statusValue: DegradedCopy.retrying,
            claimsEnforcementIsInEffect: reason != .failedOpen
        )
    }

    /// The whole (subject × reason) grid in one switch.
    ///
    /// One switch rather than two, so a reason cannot be given a lead sentence
    /// and quietly keep somebody else's hint: the compiler makes each cell state
    /// both halves of what it says.
    private static func sentences(
        _ reason: DegradedReason?,
        _ subject: DegradedSubject
    ) -> (headline: String, detail: String, hint: String) {
        switch (subject, reason) {
        case (.commitment, .pathUnverified):
            (
                DegradedCopy.pathHeadline,
                DegradedCopy.commitmentCannotVerify,
                DegradedCopy.commitmentPathHint
            )
        case (.commitment, .recoveringFromCorruption):
            (
                DegradedCopy.recoveringHeadline,
                DegradedCopy.commitmentCannotVerify,
                DegradedCopy.commitmentRecoveringHint
            )
        case (.commitment, .failedOpen):
            (
                DegradedCopy.failedOpenHeadline,
                DegradedCopy.commitmentFailedOpen,
                DegradedCopy.commitmentFailedOpenHint
            )
        case (.commitment, .none):
            (
                DegradedCopy.commitmentHeadline,
                DegradedCopy.commitmentCannotVerify,
                DegradedCopy.automaticRecoveryHint
            )
        case (.noCommitment, .pathUnverified):
            (
                DegradedCopy.pathHeadline,
                DegradedCopy.noCommitmentPathUnverified,
                DegradedCopy.noCommitmentPathHint
            )
        case (.noCommitment, .recoveringFromCorruption):
            (
                DegradedCopy.recoveringHeadline,
                DegradedCopy.noCommitmentRecovering,
                DegradedCopy.noCommitmentRecoveringHint
            )
        case (.noCommitment, .failedOpen):
            (
                DegradedCopy.failedOpenHeadline,
                DegradedCopy.noCommitmentFailedOpen,
                DegradedCopy.noCommitmentFailedOpenHint
            )
        case (.noCommitment, .none):
            (
                DegradedCopy.noCommitmentHeadline,
                DegradedCopy.noCommitmentCannotVerify,
                DegradedCopy.automaticRecoveryHint
            )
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

    /// The wireframe's line (Hard States D1), used when no reason accompanied
    /// the verdict.
    static let commitmentHeadline = "Degraded — can’t verify protection"
    static let noCommitmentHeadline = "Degraded — can’t verify enforcement"

    // A headline per reason, because the headline is also the notification's
    // title: two causes that read identically there would be two notifications
    // a person cannot tell apart (ticket 0011 scope item 5).
    static let pathHeadline = "Degraded — can’t verify through this network path"
    static let recoveringHeadline = "Degraded — restoring what it enforces"
    static let failedOpenHeadline = "Degraded — not blocking right now"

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

    /// The wireframe's reassurance (Hard States D1), minus the clause that used
    /// a word the Degraded copy may not use. Nothing about the Commitment has
    /// weakened; only Retreat's evidence has.
    static let commitmentStillRunning = "Your Commitment is still running."

    /// What to call the Scope when Retreat is not making it unavailable. The
    /// healthy heading says "Websites that are blocked", which is a claim, and
    /// a failed-open Commitment may not make it (ADR 0018).
    static let scopeHeadingWhileNotBlocking = "Scope — Websites in your Commitment"

    /// The strengthen heading while Degraded. The point of saying it out loud:
    /// Degraded takes nothing away, and the Commitment can still be made
    /// stricter (ADR 0004, ui-spec §11).
    static let strengthenStillAvailable = "Strengthen — still available"
}
