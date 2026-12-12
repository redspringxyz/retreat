import Foundation
import RetreatCore
import RetreatIPC

/// Turns a stream of daemon statuses into the two notifications that exist
/// (ui-spec §14, ADR 0018).
///
/// It notices **edges**, never states. That distinction is the whole reason the
/// type exists:
///
/// - A retry loop that keeps failing pushes Degraded status after Degraded
///   status. The person has been told once; ADR 0018 permits exactly one
///   telling, so every push after the crossing raises nothing.
/// - A status stream that drops and reconnects re-delivers where things already
///   stand. The first status this ever sees is therefore treated as a report,
///   not a crossing — reopening the window onto an already-Degraded Commitment
///   is silent, and the status card in front of the person says the rest.
/// - Healthy → Degraded → healthy → Degraded is two crossings, and honestly two
///   notifications: the second failure is news again.
///
/// Ticket 0006's ``EnforcementHealthMachine`` enforces the same rule on the
/// daemon side, and deliberately so — this is a second, independent guard on the
/// only path that can actually reach a notification centre, not a second source
/// of notifications.
struct NotificationEdges: Sendable {
    /// Only the distinctions that can produce a notification.
    private enum Phase: Hashable, Sendable {
        case noCommitment
        case active
        case expired
    }

    /// `nil` until the first status arrives — which is why the first one never
    /// crosses anything.
    private var wasDegraded: Bool?
    private var lastPhase: Phase?

    nonisolated init() {}

    /// What to raise for this status, in order. Usually empty.
    mutating func notifications(for status: DaemonStatus) -> [RetreatNotification] {
        var raised: [RetreatNotification] = []

        // A crossing only counts as news while a Commitment is running: that is
        // the case where Retreat would otherwise be believed to be enforcing
        // something (ADR 0018, ui-spec §14). A fail-open Mac with nothing
        // running still gets the full treatment in the window.
        let reason = status.enforcement.degradedReason
        if let reason, wasDegraded == false, status.isActive {
            raised.append(.becameDegraded(reason))
        }
        wasDegraded = reason != nil

        let phase = Self.phase(of: status)
        if phase == .expired, lastPhase == .active {
            raised.append(.commitmentEnded)
        }
        lastPhase = phase

        return raised
    }

    private static func phase(of status: DaemonStatus) -> Phase {
        switch status.commitment {
        case .idle: .noCommitment
        case .active: .active
        case .expired: .expired
        }
    }
}
