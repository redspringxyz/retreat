import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// A stand-in Commitment authority for the surfaces that command one, until
/// ticket 0014 installs the daemon and connects ticket 0003's
/// ``XPCCommitmentAuthorityClient``.
///
/// It holds Commitment state in memory and talks to nothing. Swapping it for
/// the real client is a one-line change at the composition root, because every
/// surface only ever sees ``CommitmentAuthorityClient``.
@MainActor
@Observable
final class StubCommitmentAuthorityClient: CommitmentAuthorityClient {
    /// What ``status()`` reports and what ``activate(_:)`` returns on success.
    var currentStatus: DaemonStatus

    /// When set, ``activate(_:)`` throws this instead of activating — the hook
    /// the refused-activation previews and tests use.
    var activationFailure: DaemonError?

    /// When set, ``validateEnforcement()`` throws this — the hook for the
    /// daemon being unreachable or unverifiable.
    var validationFailure: DaemonError?

    /// Every activation this client was asked for, so a test can assert what
    /// crossed the seam.
    private(set) var activationRequests: [ActivationRequest] = []

    /// How many times a readiness check was asked for, so a test can assert the
    /// flow re-checks rather than remembering.
    private(set) var validationRequests = 0

    init(
        currentStatus: DaemonStatus = DaemonStatus(observedAt: .now, commitment: .idle),
        activationFailure: DaemonError? = nil
    ) {
        self.currentStatus = currentStatus
        self.activationFailure = activationFailure
    }

    func status() async throws -> DaemonStatus { currentStatus }

    func activate(_ request: ActivationRequest) async throws -> DaemonStatus {
        activationRequests.append(request)
        if let activationFailure { throw activationFailure }
        if case .active(let active) = currentStatus.commitment {
            throw DaemonError.commitmentAlreadyActive(active: active)
        }

        let activatedAt = Date.now
        let scope = Scope.resolving(request.selection, from: request.collectionSnapshot)
        guard !scope.domains.isEmpty else { throw DaemonError.scopeResolvedEmpty }

        let status = DaemonStatus(
            observedAt: activatedAt,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: activatedAt,
                    scopeGeneration: scope.generation,
                    scope: scope.domains,
                    remainingDuration: request.duration.seconds,
                    projectedEndTime: ProjectedEndTime(
                        projectingFrom: activatedAt,
                        remainingDuration: request.duration.seconds
                    ),
                    latestPermittedEndTime: ActivationBoundary(activatedAt: activatedAt)
                        .latestPermittedEndTime,
                    health: .healthy
                )
            )
        )
        currentStatus = status
        return status
    }

    /// Strengthening and extension are ticket 0010's surfaces; the stub refuses
    /// rather than pretending, so nothing can quietly depend on it.
    func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus {
        throw DaemonError.noActiveCommitment
    }

    func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus {
        throw DaemonError.noActiveCommitment
    }

    /// The stub runs no check, so it reports the readiness it was given —
    /// which, by default, is "never validated" (ADR 0014). A stub that answered
    /// "proven" would let an unverified path look verified, which is the one
    /// thing this seam exists to prevent.
    func validateEnforcement() async throws -> DaemonStatus {
        validationRequests += 1
        if let validationFailure { throw validationFailure }
        return currentStatus
    }

    /// Yields the current status once and finishes: this client is not
    /// connected to anything that could push again, and a stream that went
    /// quietly silent would let a surface keep showing state nobody is
    /// maintaining.
    nonisolated func statusChanges() -> AsyncStream<DaemonStatus> {
        AsyncStream { continuation in
            Task { @MainActor in
                continuation.yield(currentStatus)
                continuation.finish()
            }
        }
    }
}
