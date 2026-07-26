import Foundation

/// The main window before onboarding has passed (ui-spec §5 state 1, §6;
/// ADR 0014; stories 27–28).
///
/// ADR 0014 puts a real proof in front of the first Commitment: Retreat blocks a
/// controlled domain through the production filter path and watches the
/// connection drop. Until that has happened, Retreat has no evidence it can
/// enforce anything, and offering to take on a Commitment would be a promise it
/// cannot back.
///
/// So the gate does not disable the start entry point — it removes it. A greyed
/// button is still a claim that the feature is there and merely unavailable;
/// what is true is that there is nothing to press yet, and one thing to do
/// instead.
///
/// **Deliberately narrow.** The collection stays editable behind the gate, for
/// two reasons. Adding Websites and Groups before the first Commitment is the
/// natural thing to do and touches nothing privileged. And ``EnforcementStatus``
/// currently also lands on `setupIncomplete` when a fully set-up daemon's last
/// validation has aged out (noted on issue #26) — locking the window on that
/// would strand a user for a reason they never caused.
///
/// Ticket 0012's onboarding is what the action opens (``OnboardingView``), and
/// it handles the aged-out case the same way it handles every other: it
/// re-detects, lands on the end-to-end test step, and runs it. Nobody is sent
/// back through the approvals for a check that merely grew old.
struct SetupGate: Hashable, Sendable {
    let title: String
    let body: String

    /// The single path forward, into ticket 0012's onboarding.
    let actionTitle: String

    var everyLine: [String] { [title, body, actionTitle] }

    /// The gate, or `nil` when the window is past it.
    static func describing(_ status: EnforcementStatus) -> SetupGate? {
        guard case .setupIncomplete = status else { return nil }
        return SetupGate(
            title: SetupGateCopy.title,
            body: SetupGateCopy.body,
            actionTitle: SetupGateCopy.action
        )
    }
}

/// The gate's words (ui-spec §3, §6).
enum SetupGateCopy {
    static let title = "Finish setting up Retreat"

    /// Names the proof, not the paperwork. The user is not being asked to
    /// approve things for their own sake — they are being asked so Retreat can
    /// demonstrate that blocking actually works on this Mac (ADR 0014).
    static let body =
        "Retreat needs macOS permission to make Websites unavailable system-wide, and it runs "
        + "a quick test that blocks one of its own test domains to prove blocking really works. "
        + "Until that test passes, Retreat won’t offer to take on a Commitment it can’t keep."

    static let action = "Finish setup…"

    /// Shown where the start entry point would be. The collection is still the
    /// user's to build in the meantime.
    static let collectionStillEditable =
        "You can add Websites and Groups now — they’ll be ready when setup is done."
}
