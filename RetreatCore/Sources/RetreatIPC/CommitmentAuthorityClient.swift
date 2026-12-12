import Foundation
import RetreatCore

/// How a presentation surface talks to the privileged Commitment authority.
///
/// This protocol is the seam that makes "the UI is a presentation and command
/// surface only" structurally true (ADR 0013): the main window and menu bar can
/// *ask* and *strengthen*, and there is nothing else they can do. The UI holds
/// no Commitment state of its own — it renders ``DaemonStatus``.
///
/// UI tickets (0008–0013) can stand up against an in-memory conforming double
/// while the real daemon is not installed; ticket 0014 wires the XPC one.
public protocol CommitmentAuthorityClient: Sendable {
    /// The authority's current state.
    func status() async throws -> DaemonStatus

    /// Reserve an idle window or relinquish the caller's reservation.
    @discardableResult
    func maintenance(_ request: MaintenanceRequest) async throws -> DaemonStatus

    /// Starts the one permitted Commitment. Throws
    /// ``DaemonError/commitmentAlreadyActive`` when one is already running, and
    /// the caller routes the user into strengthening instead (story 30).
    func activate(_ request: ActivationRequest) async throws -> DaemonStatus

    /// Adds Websites, or Groups resolved now, to the active Scope.
    func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus

    /// Moves the End Time later, within the original 24-hour boundary.
    func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus

    /// Runs the end-to-end enforcement validation and returns the status whose
    /// `readiness` carries the verdict (ADR 0014, ticket 0007).
    ///
    /// What onboarding's test step, its retry, and the activation flow's
    /// pre-activation check all call. A failed check comes back as a failure
    /// *inside* the readiness, not as a thrown error — only an unreachable or
    /// unverifiable daemon throws.
    func validateEnforcement() async throws -> DaemonStatus

    /// Tells the daemon the end-of-Commitment acknowledgment has been shown
    /// and dismissed, so the expired tombstone becomes idle (ADR 0011).
    ///
    /// Without this the dismissal would be the app's private opinion: the
    /// daemon would keep reporting the expired Commitment across every future
    /// launch, and each one would greet the user with "Your Commitment ended"
    /// again. Ignored by the daemon in every state but expired, so it can
    /// never touch a running Commitment.
    func acknowledgeExpiry() async throws -> DaemonStatus

    /// Asks the daemon to bring the content filter configuration up now —
    /// onboarding's nudge for the moment the system-extension approval lands,
    /// so macOS's filter-content consent alert arrives while step 2's checklist
    /// is still explaining it (``DaemonOperation/armFilterConfiguration``).
    ///
    /// Returns the status at the moment of the request. Whether the
    /// configuration took is read from later statuses, never from this reply:
    /// the save blocks on the consent alert, and the daemon does not hold the
    /// call open on a person.
    func armFilterConfiguration() async throws -> DaemonStatus

    /// Declares that this process is a Retreat user interface, so the daemon
    /// arms the filter while it is running (ADR 0014, story 53).
    ///
    /// The declaration lasts as long as the underlying connection, which is the
    /// life of the process. Quitting, force-quitting and crashing are therefore
    /// the same event to the daemon, and none of them can weaken a Commitment:
    /// an active Commitment arms the filter on its own.
    ///
    /// Called again after a lost connection — the daemon that comes back has
    /// never heard of this process.
    func announceUserInterface() async throws -> DaemonStatus

    /// Status updates pushed by the daemon, so surfaces never disagree.
    ///
    /// The first element is the status at subscription time. The stream
    /// *finishes* if the connection to the daemon is lost, rather than going
    /// quietly silent — a surface must never keep showing state it is no longer
    /// being told about. Call again to re-subscribe.
    func statusChanges() -> AsyncStream<DaemonStatus>
}
