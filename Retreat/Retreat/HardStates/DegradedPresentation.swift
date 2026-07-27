import Foundation
import RetreatCore

/// What a Degraded verdict is *about*.
///
/// The two shapes come apart at the worst moment. Usually a Commitment is
/// running and Retreat cannot verify that it is being enforced. But when no
/// valid record can be recovered at all there is no Commitment to mark, and
/// Retreat still must not claim protection — so that case says its own thing
/// rather than borrowing sentences about a Commitment that isn't there
/// (ADR 0018, stories 69–70).
enum DegradedSubject: Hashable, Sendable, CaseIterable {
    /// A Commitment is running; Retreat cannot verify it is enforced.
    case commitment
    /// Nothing is running and enforcement is unverified — the fail-open case.
    case noCommitment
}

/// The Degraded treatment's words, for every reason ticket 0006 can report
/// (ux-overhaul wireframes, ADR 0018).
///
/// Three rules shape all of it, and each one is a test in
/// `DegradedPresentationTests`:
///
/// - **The headline says what it means** ("Can't verify blocking right now");
///   the state name rides along as a small hatched tag, never leading a
///   sentence or a notification. And it says "can't verify" — never that
///   anything is off, failed, disabled or broken.
/// - **It never becomes a lever.** There is no action on this type — no title,
///   no handler, nothing a view could render as a recovery button. Retries are
///   automatic through the end, and a genuinely helpful fact (a VPN that just
///   changed) is *mentioned* in ``hint`` and nowhere else.
/// - **Fail-open does not claim blocking.** When Retreat has nothing valid left
///   to enforce it has stopped blocking, and ``claimsEnforcementIsInEffect``
///   is false so no surface can imply otherwise.
struct DegradedPresentation: Hashable, Sendable {
    /// Why enforcement is unverified. `nil` only when a surface was handed a
    /// Degraded verdict without one — the daemon always states a reason.
    let reason: DegradedReason?

    let subject: DegradedSubject

    /// The small hatched tag, identical everywhere it appears.
    let label: String

    /// The plain-language bold line.
    let headline: String

    /// One sentence of reassurance (or, failing open, of honesty), once.
    let detail: String

    /// The one legitimately useful thing a person might know, stated as
    /// information. Never an instruction, never a control. `nil` when there is
    /// nothing worth adding — most states need no second sentence.
    let hint: String?

    /// False when Retreat has stopped blocking, so the copy may not suggest any
    /// blocking is in effect (ADR 0018).
    let claimsEnforcementIsInEffect: Bool

    /// Everything this presentation says, for the sweeps that read all of it.
    var everyLine: [String] {
        [label, headline, detail] + [hint].compactMap { $0 }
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
    ) -> (headline: String, detail: String, hint: String?) {
        switch (subject, reason) {
        case (.commitment, .pathUnverified):
            (
                DegradedCopy.pathHeadline,
                DegradedCopy.commitmentReassurance,
                DegradedCopy.pathHint
            )
        case (.commitment, .recoveringFromCorruption):
            (
                DegradedCopy.recoveringHeadline,
                DegradedCopy.commitmentReassurance,
                DegradedCopy.commitmentRecoveringHint
            )
        case (.commitment, .failedOpen):
            (
                DegradedCopy.failedOpenHeadline,
                DegradedCopy.commitmentFailedOpen,
                nil
            )
        case (.commitment, .none):
            (
                DegradedCopy.headline,
                DegradedCopy.commitmentReassurance,
                nil
            )
        case (.noCommitment, .pathUnverified):
            (
                DegradedCopy.pathHeadline,
                DegradedCopy.noCommitmentDetail,
                DegradedCopy.pathHint
            )
        case (.noCommitment, .recoveringFromCorruption):
            (
                DegradedCopy.recoveringHeadline,
                DegradedCopy.noCommitmentDetail,
                DegradedCopy.noCommitmentRecoveringHint
            )
        case (.noCommitment, .failedOpen):
            (
                DegradedCopy.failedOpenHeadline,
                DegradedCopy.noCommitmentFailedOpen,
                nil
            )
        case (.noCommitment, .none):
            (
                DegradedCopy.headline,
                DegradedCopy.noCommitmentDetail,
                nil
            )
        }
    }
}

/// Every sentence the Degraded surfaces say, in one place so the canonical
/// language sweep can read all of it.
///
/// The tone is deliberate: calm, factual, and never apologetic. Nothing has gone
/// wrong with the *Commitment* — the Commitment is exactly as binding as it was.
/// What Retreat has lost is the ability to prove it is being kept, and saying
/// only that — once — is the whole job (ux-overhaul wireframes).
enum DegradedCopy {
    /// The small hatched tag. It survives as a state label, never as a
    /// headline.
    static let label = "Degraded"

    // A headline per reason, so two causes never read identically where the
    // headline stands alone (ticket 0011 scope item 5).
    static let headline = "Can’t verify blocking right now"
    static let pathHeadline = "Can’t verify blocking on this network"
    static let recoveringHeadline = "Can’t verify blocking while restoring its record"
    static let failedOpenHeadline = "Not blocking right now"

    /// The one sentence of reassurance, once, while a Commitment runs.
    static let commitmentReassurance =
        "Your Commitment is still running. Retreat keeps checking automatically until it ends."

    /// Fail-open, with a Commitment running: Retreat has stopped blocking, and
    /// the sentence says so plainly rather than hiding behind "can't verify"
    /// (ADR 0018). Honest, still not red.
    static let commitmentFailedOpen =
        "Retreat couldn’t restore what this Commitment covers. It keeps trying until the end."

    /// With nothing running, the honest consequence is about the next
    /// Commitment, not the absent one.
    static let noCommitmentDetail =
        "Retreat won’t take on a Commitment until it can verify blocking again. It keeps "
        + "checking automatically."

    static let noCommitmentFailedOpen =
        "Retreat isn’t blocking anything and won’t take on a Commitment until it can verify "
        + "blocking again. It keeps checking automatically."

    // MARK: - Hints
    //
    // Only where there is a genuinely useful fact to add. Never an
    // instruction, never a control, and no trailing reassurance — that was
    // said once above.

    static let pathHint = "A VPN or other network change can cause this."

    static let commitmentRecoveringHint =
        "Retreat is blocking the last record it verified while it rebuilds."

    static let noCommitmentRecoveringHint =
        "Retreat is rebuilding its record of what to block."
}
