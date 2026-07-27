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

    /// What the app can see about its own background item, read only when a
    /// call has already failed (issue #79).
    ///
    /// **This is where the activation flow narrows, and the only place it
    /// does.** Every activation goes through a fresh readiness answer — beat 4
    /// will not confirm on one older than
    /// ``ReadinessResult/maximumAge`` — so a Mac whose background item never
    /// starts meets the refusal here, with the cause named. The `activate()`
    /// call in ``ActivationFlowModel`` is deliberately left un-narrowed: to
    /// reach it, the daemon must have answered this check within the last two
    /// minutes, and "it never started" is not something Retreat can say about a
    /// component that just spoke to it.
    private let backgroundItem: @Sendable () -> BackgroundItemStartupEvidence

    /// The one repair the app may try itself: re-bootstrap the registration
    /// when the evidence warrants it (issue #93,
    /// ``BackgroundItemStartupEvidence/warrantsRebootstrap(after:)``).
    ///
    /// Safe to reach from here because this path *is* the refusal: an attempt
    /// happens only after the daemon failed to answer the readiness check, so
    /// no activation happened and none can until a fresh answer arrives — the
    /// gate's reasoning, in full, sits on `warrantsRebootstrap(after:)`.
    /// Injected rather than called statically so the decision can be tested
    /// without a Mac that will register a root daemon.
    private let rebootstrap: @Sendable () async -> Void

    init(
        authority: any CommitmentAuthorityClient,
        now: @escaping @Sendable () -> Date = { .now },
        backgroundItem: @escaping @Sendable () -> BackgroundItemStartupEvidence = {
            .detected()
        },
        rebootstrap: @escaping @Sendable () async -> Void = {
            // Best-effort: a refusal from SMAppService falls through, after
            // the retry, to the honestly named state.
            do { try DaemonRegistration.rebootstrap() } catch {}
        }
    ) {
        self.authority = authority
        self.now = now
        self.backgroundItem = backgroundItem
        self.rebootstrap = rebootstrap
    }

    func checkReadiness() async -> EnforcementReadiness {
        do {
            let status = try await authority.validateEnforcement()
            return Self.readiness(for: status.readiness, asOf: now())
        } catch {
            // Unreachable, or reached and not trusted. Both are refusals, and
            // the copy must not conflate them (ui-spec §2).
            let firstFailure = DaemonError.mapping(error)
            let evidence = backgroundItem()
            guard evidence.warrantsRebootstrap(after: firstFailure) else {
                return .notReady(Self.cause(for: firstFailure, evidence: evidence))
            }

            // One attempt, then the same bounded check again (issue #93). A
            // fresh answer here proceeds as any other readiness answer would —
            // the person never sees the failure state; a second silence is
            // named from fresh evidence, because the attempt itself can have
            // moved the registration.
            await rebootstrap()
            do {
                let status = try await authority.validateEnforcement()
                return Self.readiness(for: status.readiness, asOf: now())
            } catch {
                return .notReady(
                    Self.cause(for: DaemonError.mapping(error), evidence: backgroundItem())
                )
            }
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

    /// Translates a failure to *reach* the check into a cause, narrowed by
    /// whatever the app can see about its own background item.
    ///
    /// The evidence defaults to narrowing nothing, so a caller that has looked
    /// at nothing says only what the answer itself said.
    static func cause(
        for error: DaemonError,
        evidence: BackgroundItemStartupEvidence = .narrowsNothing
    ) -> ActivationRefusalCause {
        (ActivationRefusal(daemonError: error)?.cause ?? .unspecified).narrowed(by: evidence)
    }
}
