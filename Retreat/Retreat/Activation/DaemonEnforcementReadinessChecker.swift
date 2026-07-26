import Foundation
import RetreatCore
import RetreatIPC

/// The activation flow's readiness check, answered by the daemon's real
/// end-to-end enforcement validation (ticket 0007).
///
/// This is the seam ticket 0009 left stubbed. It holds no state and caches
/// nothing: every call asks the daemon to run the check, because a cached
/// "ready" is exactly the stale evidence the flow's freshness rule exists to
/// prevent. The flow calls it once on entering the preview and again whenever
/// the last answer has aged past two minutes while a beat that depends on it is
/// on screen — so at most one check every two minutes, and only while someone
/// is actually looking.
///
/// **It cannot say yes on its own.** The verdict comes from the daemon; the app
/// only translates it. A compromised or confused app can at most refuse a
/// Commitment it could have started, never start one Retreat has not proven it
/// can enforce — the daemon refuses that itself, on the same rule
/// (``EnforcementReadinessReport/activationRefusal(asOf:)``).
///
/// `nonisolated` is stated rather than inherited, because the isolation the
/// type lands on decides how `init`'s `@Sendable` closure parameter is
/// mangled: under the target's MainActor default the `@Sendable` drops out of
/// the symbol, under CI's older toolchain (which ignores that setting) it does
/// not, and the two spellings cannot link against each other. Nothing here
/// needs an actor, so pin the spelling every toolchain produces.
nonisolated struct DaemonEnforcementReadinessChecker: EnforcementReadinessChecking {
    private let authority: any CommitmentAuthorityClient
    private let now: @Sendable () -> Date

    init(
        authority: any CommitmentAuthorityClient,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.authority = authority
        self.now = now
    }

    func checkReadiness() async -> EnforcementReadiness {
        do {
            let status = try await authority.validateEnforcement()
            return Self.readiness(for: status.readiness, asOf: now())
        } catch {
            // Unreachable, or reached and not trusted. Both are refusals, and
            // the copy must not conflate them (ui-spec §2).
            return .notReady(Self.cause(for: DaemonError.mapping(error)))
        }
    }

    /// Translates the daemon's readiness into the flow's answer.
    static func readiness(
        for report: EnforcementReadinessReport,
        asOf now: Date
    ) -> EnforcementReadiness {
        guard let refusal = report.activationRefusal(asOf: now) else { return .ready }
        return .notReady(ActivationRefusalCause(validationRefusal: refusal))
    }

    /// Translates a failure to *reach* the check into a cause.
    static func cause(for error: DaemonError) -> ActivationRefusalCause {
        ActivationRefusal(daemonError: error)?.cause ?? .unspecified
    }
}
