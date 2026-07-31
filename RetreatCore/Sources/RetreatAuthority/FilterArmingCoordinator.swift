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

    /// Where enforcement failures are reported.
    ///
    /// Settable after construction because the daemon's parts form a ring: the
    /// health coordinator's verifier is ticket 0007's validator, which borrows
    /// its ephemeral validation probe from *this* coordinator. Something has to be wired
    /// second, and a fault reporter is the safest thing to be missing for the
    /// length of one `main.swift` — nothing is enforced yet when it is nil.
    private var faults: (any EnforcementFaultReporting)?

    private let delivered = DeliveredScope()

    private var userInterfaceIsRunning = false
    private var appliedState: FilterArmingState?
    private var observerToken: UUID?
    private var isApplying = false
    private var applyIsPending = false

    /// Set when publishing a directive failed.
    ///
    /// What it *means* is now decided: a Scope that could not be delivered is a
    /// Scope the provider is not enforcing, so it is reported to `faults` as
    /// ``DegradedReason/recoveringFromCorruption`` — the provider keeps running
    /// on the last directive it adopted, which is exactly ADR 0018's
    /// last-known-good rung, and Retreat says so instead of claiming the new
    /// Scope is in force. The flag stays because arming decisions and tests
    /// still read it.
    public private(set) var hasUnpublishedDirective = false

    /// - Parameter faults: where enforcement failures are reported.
    ///   ``EnforcementHealthCoordinator`` in the daemon; `nil` in tests that
    ///   are only about arming, where a health machine would be noise.
    public init(
        authority: CommitmentAuthority,
        configuration: any FilterConfiguring,
        directives: any EnforcementDirectivePublishing = FileEnforcementDirectiveStore(),
        clock: @escaping @Sendable () -> Date = { Date() },
        faults: (any EnforcementFaultReporting)? = nil
    ) {
        self.authority = authority
        self.configuration = configuration
        self.directives = directives
        self.clock = clock
        self.faults = faults
    }

    /// Wires the fault reporter after construction; see ``faults``.
    public func setFaultReporter(_ faults: any EnforcementFaultReporting) {
        self.faults = faults
    }

    /// Publishes the current Scope, subscribes to further changes, and brings
    /// the filter to the state ADR 0014 asks for.
    ///
    /// Safe to call on a daemon that restarted mid-Commitment: the authority
    /// has already recovered its state from the checkpoint, so the first
    /// directive published is the live Scope, not an idle one.
    public func start() async {
        await publishCurrentScope()
        await applyArming()
    }

    /// Subscribes to the authority and puts the current Scope in front of the
    /// provider, without touching the filter configuration.
    ///
    /// Separate from ``start()`` because the two halves have very different
    /// costs. This half is local and immediate — a file write and a
    /// subscription — so the daemon waits for it before it will answer XPC, and
    /// a restart therefore never reports a Commitment whose Scope has not been
    /// handed over. Arming is a `NEFilterManager` round trip that completes on
    /// the main queue, so nothing may block on it.
    ///
    /// Idempotent: calling it twice does not subscribe twice.
    public func publishCurrentScope() async {
        guard observerToken == nil else { return }

        // Subscribe *before* publishing the current state. The other order
        // leaves a window in which a Commitment activated during start-up
        // changes nothing the coordinator is listening to, and the filter is
        // left enforcing an idle Scope while the daemon reports active. A
        // duplicate publish is harmless; a missed one is a bypass.
        let directives = directives
        let clock = clock
        let delivered = self.delivered
        observerToken = await authority.addStatusObserver { [weak self] status in
            // Synchronous, inside the authority's own state change: the Scope
            // reaches the filter's side of the seam before the client that
            // asked for it is told anything.
            let outcome = Self.publish(status, to: directives, at: clock(), tracking: delivered)
            guard outcome != .unchanged else { return }
            Task { await self?.directivePublished(outcome == .published) }
        }

        let outcome = Self.publish(
            await authority.status(), to: directives, at: clock(), tracking: delivered)
        hasUnpublishedDirective = outcome == .failed
        if outcome == .failed {
            await faults?.reportEnforcementFault(.recoveringFromCorruption)
        }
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
    /// *How* the daemon learns it was ticket 0014's decision, and the answer is
    /// ``UserInterfacePresence``: a process announces itself once over XPC and
    /// stays present for the lifetime of that connection, so quit, force-quit
    /// and crash are one event and the app has no way to assert an absence.
    ///
    /// Nothing that arrives here can weaken a Commitment. `false` only removes
    /// one of ``FilterArmingPolicy``'s three independent reasons to be armed,
    /// and an active Commitment is another.
    public func setUserInterfaceIsRunning(_ isRunning: Bool) async {
        guard userInterfaceIsRunning != isRunning else { return }
        userInterfaceIsRunning = isRunning
        await applyArming()
    }

    /// The arming state the coordinator has successfully applied, or `nil`
    /// before the first apply.
    public var armingState: FilterArmingState? { appliedState }

    /// Re-evaluates arming now, against the same three conditions as always.
    ///
    /// The retry an arming failure otherwise has to wait for. An apply that
    /// throws forgets ``appliedState`` so the *next condition change* retries —
    /// but during onboarding there is no next change: the user interface is
    /// already announced, and the thing that made the apply fail (an unapproved
    /// system extension) clears without any condition moving. The app observes
    /// that approval land and asks for this over XPC
    /// (`DaemonOperation.armFilterConfiguration`), so the first successful
    /// `saveToPreferences` — and macOS's filter-content consent alert with it —
    /// happens while step 2's checklist is on screen rather than inside the
    /// enforcement test.
    ///
    /// Nothing here can weaken a Commitment: an active Commitment makes the
    /// desired state armed regardless of the caller, and with no Commitment the
    /// policy answers exactly as it would have at the next change anyway.
    public func reapplyArming() async {
        await applyArming()
    }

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
    /// What one publication attempt did.
    enum PublishOutcome: Hashable, Sendable {
        /// The Scope was already in front of the provider; nothing was written.
        case unchanged
        case published
        case failed
    }

    /// What was last handed to the provider, and what the provider is being
    /// asked to enforce beyond the Scope.
    ///
    /// A class, and locked, because the publish happens inside the authority's
    /// own synchronous observer callback where this actor's state is out of
    /// reach. The lent validation probe lives here for the same reason: a
    /// Commitment strengthened mid-check publishes from that callback, and it
    /// must carry the probe forward rather than silently erase it.
    final class DeliveredScope: @unchecked Sendable {
        private let lock = NSLock()
        /// `nil` is a real value here — the idle directive — so "nothing has
        /// been delivered yet" needs its own flag rather than a second layer of
        /// optionality.
        private var scope: Scope?
        private var probe: ValidationProbe?
        private var hasDelivered = false

        /// Ticket 0007's ephemeral validation probe, while a check is running.
        private var lentProbe: ValidationProbe?

        var validationProbe: ValidationProbe? { lock.withLock { lentProbe } }

        func lend(_ probe: ValidationProbe?) {
            lock.withLock { lentProbe = probe }
        }

        func matches(scope: Scope?, probe: ValidationProbe?) -> Bool {
            lock.withLock { hasDelivered && self.scope == scope && self.probe == probe }
        }

        func record(scope: Scope?, probe: ValidationProbe?) {
            lock.withLock {
                self.scope = scope
                self.probe = probe
                hasDelivered = true
            }
        }
    }

    /// - Returns: what the attempt did.
    private static func publish(
        _ status: DaemonStatus,
        to directives: any EnforcementDirectivePublishing,
        at now: Date,
        tracking delivered: DeliveredScope
    ) -> PublishOutcome {
        let probe = delivered.validationProbe
        let directive = directive(for: status, probe: probe, at: now)

        // Most status changes are not Scope changes: a second of remaining
        // duration, a health verdict. Rewriting the file for those would be
        // pointless churn — and worse than pointless, because a health verdict
        // that rewrites the directive can fail, which produces another health
        // verdict, which rewrites the directive again.
        guard !delivered.matches(scope: directive.scope, probe: probe) else { return .unchanged }

        do {
            try directives.publish(directive)
            delivered.record(scope: directive.scope, probe: probe)
            return .published
        } catch {
            return .failed
        }
    }

    /// Records the outcome of a publish made from the observer callback, which
    /// runs outside this actor because it has to be synchronous, and then
    /// re-evaluates arming.
    private func directivePublished(_ succeeded: Bool) async {
        hasUnpublishedDirective = !succeeded
        if !succeeded {
            await faults?.reportEnforcementFault(.recoveringFromCorruption)
        }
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
                commitmentIsActive: await authority.hasActiveCommitment,
                enforcementValidationIsRunning: delivered.validationProbe != nil
            )
            let desired = FilterArmingPolicy.state(for: conditions)
            guard desired != appliedState else { continue }
            do {
                try await configuration.apply(desired)
                appliedState = desired
                // Told to the authority so `status()` reports the configuration
                // half of readiness (ticket 0007) — and read back from the
                // system rather than taken from `desired`. What the daemon
                // asked for is an intention; `status()` is read as a statement
                // about the Mac, and reporting the one as the other is the
                // optimism ui-spec §2 rules out. It is the same reasoning
                // `filterPathReadiness()` below is already written to, and
                // issue #88 is what a report of an intention looks like when
                // the intention does not take.
                //
                // An `inspect()` that itself fails reports not enabled: the
                // conservative direction, which costs at most a refused
                // Commitment.
                let observed = (try? await configuration.inspect())?
                    .filterConfigurationIsEnabled ?? false
                await authority.recordFilterConfigurationIsEnabled(observed)
            } catch {
                // An apply that threw leaves the real state unknown. Reported
                // as not armed rather than left at whatever it last said,
                // because a stale `true` here is a claim of protection Retreat
                // has not established (ui-spec §2) — and the conservative
                // direction costs at most a refused Commitment.
                await authority.recordFilterConfigurationIsEnabled(false)
                // Forget the applied state so the next change retries rather
                // than deciding it has nothing to do.
                appliedState = nil
                // A filter that would not arm while a Commitment is running is
                // not blocking anything: that is fail-open, and Retreat says so
                // rather than reporting a healthy Commitment behind a filter
                // that is switched off. Failing to *disarm* is not a health
                // problem — it enforces more than asked, never less.
                if desired == .armed {
                    await faults?.reportEnforcementFault(.failedOpen)
                }
            }
        }
    }

    static func directive(
        for status: DaemonStatus,
        probe: ValidationProbe? = nil,
        at now: Date
    ) -> EnforcementDirective {
        guard case .active(let commitment) = status.commitment else {
            guard let probe else { return .idle(publishedAt: now) }
            return EnforcementDirective(scope: nil, validation: probe, publishedAt: now)
        }
        return EnforcementDirective(
            scope: Scope(generation: commitment.scopeGeneration, domains: commitment.scope),
            validation: probe,
            publishedAt: now
        )
    }
}

// MARK: - Ticket 0007's seams

extension FilterArmingCoordinator: FilterArmingReapplying {}

extension FilterArmingCoordinator: ValidationProbeLending, FilterPathReporting {
    /// Puts an ephemeral validation probe in front of the provider, alongside
    /// whatever Scope is in force, and arms the filter so the provider can act
    /// on it.
    ///
    /// It goes through this actor because this actor is the only writer of the
    /// enforcement directive *and* the only caller of ``FilterConfiguring``. A
    /// validator with a publisher of its own would be a second writer racing
    /// the first, with the Commitment's Scope as the thing at stake.
    ///
    /// **Arming is part of lending, not a side effect of it.** ADR 0014 says
    /// opening Retreat arms *and validates* the filter; the two are one
    /// sentence because a check against a disarmed filter can only report that
    /// the filter is disarmed. Arming here is what stops the product
    /// deadlocking on "a Commitment needs a passing check, a passing check
    /// needs an armed filter, and only a Commitment arms it".
    ///
    /// - Returns: whether the provider actually got the probe. `false` means
    ///   the check cannot run — which the validator reports as inconclusive,
    ///   never as a pass. It is deliberately *not* an enforcement fault: the
    ///   failed write left the previous directive intact, so the Scope in front
    ///   of the provider is exactly what it was.
    public func lendValidationProbe(_ probe: ValidationProbe) async -> Bool {
        delivered.lend(probe)
        let outcome = Self.publish(
            await authority.status(), to: directives, at: clock(), tracking: delivered)
        guard outcome != .failed else {
            delivered.lend(nil)
            return false
        }
        // Awaited, not fired off: the connection attempt that follows is only
        // evidence if the filter is already watching when it happens.
        await applyArming()
        return true
    }

    /// Removes the probe, and lets the ordinary arming rule decide again.
    ///
    /// Idempotent, and a no-op when nothing is lent, so it can be called on
    /// every path out of a check without churning the directive file. If the
    /// removal itself cannot be written the probe stays in the file — and stops
    /// being enforced anyway, because ``ValidationProbe`` carries its own
    /// expiry and the provider honours that without being told.
    public func withdrawValidationProbe() async {
        guard delivered.validationProbe != nil else { return }
        delivered.lend(nil)
        _ = Self.publish(
            await authority.status(), to: directives, at: clock(), tracking: delivered)
        await applyArming()
    }

    /// What the system says about the filter, not what the daemon last asked
    /// for.
    ///
    /// Read from the configuration every time rather than from ``armingState``:
    /// the cached value is the daemon's intention, and a pre-activation check
    /// that reported an intention as a fact is the kind of optimism ui-spec §2
    /// rules out. A configuration that cannot even be read reports nothing
    /// approved and nothing armed — the conservative direction, which refuses a
    /// Commitment rather than permitting an unenforceable one.
    public func filterPathReadiness() async -> FilterPathReadiness {
        guard let inspected = try? await configuration.inspect() else {
            return FilterPathReadiness(
                extensionIsApproved: false, filterConfigurationIsEnabled: false)
        }
        return inspected
    }
}
