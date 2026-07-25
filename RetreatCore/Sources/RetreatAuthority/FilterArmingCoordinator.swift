import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC

/// Turns the daemon's Commitment state into two things the content filter
/// needs: the Scope to enforce, and whether to be armed at all.
///
/// It is the only writer of the enforcement directive and the only caller of
/// ``FilterConfiguring``, so "what is enforced" has exactly one source, and
/// that source is the daemon (ADR 0013).
///
/// **Ordering matters here.** ``CommitmentAuthority`` announces a state change
/// to its observers *inside* the same actor call that made it, so the
/// directive is written to disk before `activate` or `strengthen` returns to
/// the client. That is the daemon's half of story 52 — the new Scope is in
/// force before the Commitment is reported active. The provider's half, and
/// the residual gap, are documented on ``publishSynchronously(for:)``.
public actor FilterArmingCoordinator {
    private let authority: CommitmentAuthority
    private let configuration: any FilterConfiguring
    private let directives: any EnforcementDirectivePublishing
    private let clock: @Sendable () -> Date

    private var userInterfaceIsRunning = false
    private var appliedState: FilterArmingState?
    private var observerToken: UUID?
    private var isApplying = false
    private var applyIsPending = false

    /// Set when publishing a directive failed. Surfaced rather than swallowed
    /// so ticket 0006 has something to attach the Degraded transition to; this
    /// ticket deliberately does not decide what a failed publish *means* for
    /// enforcement health.
    public private(set) var hasUnpublishedDirective = false

    public init(
        authority: CommitmentAuthority,
        configuration: any FilterConfiguring,
        directives: any EnforcementDirectivePublishing = FileEnforcementDirectiveStore(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.authority = authority
        self.configuration = configuration
        self.directives = directives
        self.clock = clock
    }

    /// Publishes the current Scope, subscribes to further changes, and brings
    /// the filter to the state ADR 0014 asks for.
    ///
    /// Safe to call on a daemon that restarted mid-Commitment: the authority
    /// has already recovered its state from the checkpoint, so the first
    /// directive published is the live Scope, not an idle one.
    public func start() async {
        // Subscribe *before* publishing the current state. The other order
        // leaves a window in which a Commitment activated during start-up
        // changes nothing the coordinator is listening to, and the filter is
        // left enforcing an idle Scope while the daemon reports active. A
        // duplicate publish is harmless; a missed one is a bypass.
        let directives = directives
        let clock = clock
        observerToken = await authority.addStatusObserver { [weak self] status in
            // Synchronous, inside the authority's own state change: the Scope
            // reaches the filter's side of the seam before the client that
            // asked for it is told anything.
            let published = Self.publish(status, to: directives, at: clock())
            Task { await self?.directivePublished(published) }
        }

        hasUnpublishedDirective = !Self.publish(
            await authority.status(), to: directives, at: clock())
        await applyArming()
    }

    public func stop() async {
        if let observerToken {
            await authority.removeStatusObserver(observerToken)
            self.observerToken = nil
        }
    }

    /// Reports whether a Retreat presentation process is running.
    ///
    /// The daemon-side half of ADR 0014's "armed while the UI is running".
    /// *How* the daemon learns this — an explicit report, or the lifetime of
    /// the XPC connections it already holds — is ticket 0014's decision, and
    /// deliberately not made here: an unreliable presence signal that arms too
    /// little is a bypass, and one that arms too much is a performance
    /// regression, so it deserves its own ticket rather than a guess in this
    /// one. Until then only an active Commitment arms the filter, which is the
    /// safe half.
    public func setUserInterfaceIsRunning(_ isRunning: Bool) async {
        guard userInterfaceIsRunning != isRunning else { return }
        userInterfaceIsRunning = isRunning
        await applyArming()
    }

    /// The arming state the coordinator has successfully applied, or `nil`
    /// before the first apply.
    public var armingState: FilterArmingState? { appliedState }

    // MARK: - Plumbing

    /// Writes the directive for `status`, synchronously and without touching
    /// actor state, so it can be called from the authority's own observer
    /// callback as well as from `start()`.
    ///
    /// **The residual story-52 gap.** This puts the Scope in place before the
    /// daemon acknowledges activation, and the provider drops every *new* flow
    /// the Scope covers. What it cannot reach is a connection that was already
    /// open: those were classified under an earlier Scope, released from
    /// inspection, and macOS gives a socket-flow content filter no way to
    /// reclaim or terminate a released flow. Established connections to a
    /// Website added at activation therefore survive until they are next
    /// re-established. That is a real gap in story 52 and it is flagged here
    /// rather than hidden — it belongs to the physical-Mac enforcement proofs
    /// in issues #10–#13, which are the only place it can actually be measured.
    ///
    /// - Returns: whether the write succeeded.
    private static func publish(
        _ status: DaemonStatus,
        to directives: any EnforcementDirectivePublishing,
        at now: Date
    ) -> Bool {
        do {
            try directives.publish(directive(for: status, at: now))
            return true
        } catch {
            return false
        }
    }

    /// Records the outcome of a publish made from the observer callback, which
    /// runs outside this actor because it has to be synchronous, and then
    /// re-evaluates arming.
    private func directivePublished(_ succeeded: Bool) async {
        hasUnpublishedDirective = !succeeded
        await applyArming()
    }

    /// Brings the filter to the state ADR 0014 asks for, coalescing overlapping
    /// requests.
    ///
    /// The Commitment half of the condition is read from the authority every
    /// time rather than cached from the last status announcement. Announcements
    /// arrive on a `Task`, so a cached copy can be a hop behind — and the hop
    /// that matters is the one where the user quits the app in the same instant
    /// they start a Commitment. Reading the authority makes the answer the
    /// authority's, which is where it belongs anyway (ADR 0013).
    private func applyArming() async {
        applyIsPending = true
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }

        while applyIsPending {
            applyIsPending = false
            let conditions = FilterArmingPolicy.Conditions(
                userInterfaceIsRunning: userInterfaceIsRunning,
                commitmentIsActive: await authority.hasActiveCommitment
            )
            let desired = FilterArmingPolicy.state(for: conditions)
            guard desired != appliedState else { continue }
            do {
                try await configuration.apply(desired)
                appliedState = desired
            } catch {
                // Forget the applied state so the next change retries rather
                // than deciding it has nothing to do. A filter that could not
                // be armed is an enforcement-health problem, and deciding what
                // it *means* — Degraded, refuse activation, keep retrying to
                // the End Time — is ticket 0006's.
                appliedState = nil
            }
        }
    }

    static func directive(for status: DaemonStatus, at now: Date) -> EnforcementDirective {
        guard case .active(let commitment) = status.commitment else {
            return .idle(publishedAt: now)
        }
        return EnforcementDirective(
            scope: Scope(generation: commitment.scopeGeneration, domains: commitment.scope),
            publishedAt: now
        )
    }
}
