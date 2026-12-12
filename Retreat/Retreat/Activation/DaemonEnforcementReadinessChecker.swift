import Foundation
import RetreatCore
import RetreatIPC

/// One per process. Simultaneous requests join the same check, including
/// reentrant requests from the UI reacting to a status push. A later Retry
/// always starts a new check. No transport failure can remove a service.
actor DaemonEnforcementReadinessChecker: EnforcementReadinessChecking, EnforcementTesting {
    private let authority: any CommitmentAuthorityClient
    private let now: @Sendable () -> Date
    private let backgroundItem: @Sendable () -> BackgroundItemStartupEvidence
    private let adopt: @MainActor @Sendable (DaemonStatus) -> Void
    private var pending: Task<Result<DaemonStatus, DaemonError>, Never>?

    init(
        authority: any CommitmentAuthorityClient,
        now: @escaping @Sendable () -> Date = { .now },
        backgroundItem: @escaping @Sendable () -> BackgroundItemStartupEvidence = { .detected() },
        adopt: @escaping @MainActor @Sendable (DaemonStatus) -> Void = { _ in }
    ) {
        self.authority = authority
        self.now = now
        self.backgroundItem = backgroundItem
        self.adopt = adopt
    }

    private func check() async -> Result<DaemonStatus, DaemonError> {
        if let pending { return await pending.value }
        let task = Task<Result<DaemonStatus, DaemonError>, Never> {
            do {
                let status = try await authority.validateEnforcement()
                await adopt(status)
                return .success(status)
            } catch {
                return .failure(DaemonError.mapping(error))
            }
        }
        pending = task
        defer { pending = nil }
        return await task.value
    }

    func checkReadiness() async -> EnforcementReadiness {
        switch await check() {
        case .success(let status):
            guard status.compatibility?.isCompatibleWithClient == true else {
                return .notReady(.incompatibleDaemon)
            }
            return Self.readiness(for: status.readiness, asOf: now())
        case .failure(let error):
            return .notReady(Self.cause(for: error, evidence: backgroundItem()))
        }
    }

    func runEnforcementTest() async -> EnforcementTestOutcome {
        switch await check() {
        case .success(let status):
            guard status.compatibility?.isCompatibleWithClient == true else {
                return .didNotPass(.incompatibleDaemon)
            }
            return Self.outcome(for: status.readiness, asOf: now())
        case .failure(let error):
            return .didNotPass(Self.obstacle(for: error, evidence: backgroundItem()))
        }
    }

    nonisolated static func readiness(
        for report: EnforcementReadinessReport,
        asOf now: Date
    ) -> EnforcementReadiness {
        guard let refusal = report.activationRefusal(asOf: now) else { return .ready }
        return .notReady(ActivationRefusalCause(validationRefusal: refusal))
    }

    /// Translates a failure to *reach* the check into a cause, narrowed by
    /// whatever the app can see about its own background item.
    ///
    /// The evidence defaults to narrowing nothing, so a caller that has looked
    /// at nothing says only what the answer itself said.
    nonisolated static func cause(
        for error: DaemonError,
        evidence: BackgroundItemStartupEvidence = .narrowsNothing
    ) -> ActivationRefusalCause {
        (ActivationRefusal(daemonError: error)?.cause ?? .unspecified).narrowed(by: evidence)
    }
}
