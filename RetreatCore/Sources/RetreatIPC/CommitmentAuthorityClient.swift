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

    /// Starts the one permitted Commitment. Throws
    /// ``DaemonError/commitmentAlreadyActive`` when one is already running, and
    /// the caller routes the user into strengthening instead (story 30).
    func activate(_ request: ActivationRequest) async throws -> DaemonStatus

    /// Adds Websites, or Groups resolved now, to the active Scope.
    func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus

    /// Moves the End Time later, within the original 24-hour boundary.
    func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus

    /// Status updates pushed by the daemon, so surfaces never disagree.
    ///
    /// The first element is the status at subscription time. The stream
    /// *finishes* if the connection to the daemon is lost, rather than going
    /// quietly silent — a surface must never keep showing state it is no longer
    /// being told about. Call again to re-subscribe.
    func statusChanges() -> AsyncStream<DaemonStatus>
}
