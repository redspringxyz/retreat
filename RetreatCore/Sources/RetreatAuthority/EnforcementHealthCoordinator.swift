import Foundation
import RetreatCore
import RetreatIPC

/// Where a component that could not do its part of enforcement says so.
///
/// One direction only, and deliberately. Anything can report that enforcement
/// broke — a directive that would not write, a filter configuration that would
/// not arm — because a failure is self-evident. Nothing may report that it is
/// working again, because a component's own opinion of itself is not evidence
/// that the Scope is enforced; only ``EnforcementVerifying`` gets to say that
/// (story 73).
public protocol EnforcementFaultReporting: Sendable {
    func reportEnforcementFault(_ reason: DegradedReason) async
    func verifyCurrentPublication() async
}

extension EnforcementFaultReporting {
    public func verifyCurrentPublication() async {}
}

/// ADR 0018's recovery behaviour, wired to the daemon's parts: the health
/// machine, the durable-state ladder, the retry loop, and network-path
/// revalidation.
///
/// **What this is not.** Issue #9 owns the *complete* enforcement-health state
/// machine — onboarding validation, activation refusal, filter incompatibility,
/// disarming without an enforcement gap. What is implemented here is exactly
/// the behaviour ADR 0018 already specifies, behind seams that decision can
/// harden: the verifier (ticket 0007), the fault reporter, and the health
/// event 0011 turns into a notification.
public actor EnforcementHealthCoordinator: EnforcementFaultReporting, EnforcementValidating {
    private let authority: CommitmentAuthority
    private let verifier: any EnforcementVerifying
    private let paths: any NetworkPathObserving
    private let backoff: RecoveryBackoff
    private let onEvent: @Sendable (EnforcementHealthEvent) -> Void
    private let nap: @Sendable (TimeInterval) async throws -> Void

    private var machine = EnforcementHealthMachine(phase: .restoring)
    private var lastPath: NetworkPathSnapshot?
    private var pathTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var idleRetryTask: Task<Void, Never>?
    private var needsIdleCheck = false

    /// Bumped every time the health verdict changes.
    ///
    /// Verification suspends — it is a network probe — and anything can happen
    /// while it is out: a directive can fail to publish, a second path change
    /// can arrive. A `verified` answer computed before one of those must not be
    /// allowed to land on top of it, or a fault reported at T2 is erased by a
    /// probe that passed at T1 and Retreat claims healthy on evidence that is
    /// no longer current (ui-spec §11). A stale failure is discarded too.
    private var verdictEpoch = 0

    /// - Parameters:
    ///   - verifier: ticket 0007's end-to-end check. The default probes
    ///     nothing and reports unverified, which keeps a Degraded daemon
    ///     Degraded — the safe direction.
    ///   - onHealthEvent: called once per crossing of the health boundary.
    ///     Ticket 0011 turns ``EnforcementHealthEvent/enteredDegraded(_:)``
    ///     into the single system notification ADR 0018 permits.
    ///   - nap: how the retry loop waits. Injected so recovery can be tested
    ///     without spending real minutes.
    public init(
        authority: CommitmentAuthority,
        verifier: any EnforcementVerifying = UnprovenEnforcementVerifier(),
        paths: any NetworkPathObserving = SystemNetworkPathObserver(),
        backoff: RecoveryBackoff = .daemon,
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        onHealthEvent: @escaping @Sendable (EnforcementHealthEvent) -> Void = { _ in }
    ) {
        self.authority = authority
        self.verifier = verifier
        self.paths = paths
        self.backoff = backoff
        self.nap = nap
        self.onEvent = onHealthEvent
    }

    /// What the daemon currently claims about enforcement.
    public var health: EnforcementHealthStatus { machine.status }

    // MARK: - Start-up

    /// Settles start-up health from whichever rung of the ladder the authority
    /// landed on, and starts recovery if it is not the top one.
    ///
    /// **Call this before the daemon answers XPC.** Until it returns, the
    /// authority reports Degraded for any state it has not put back in force,
    /// which is what makes "a restart never answers healthy before enforcement
    /// is restored" a property of the code rather than of the ordering in
    /// `main.swift`. Either way it is cheap: no probe, no network, no waiting.
    public func restoreEnforcement() async {
        let recovery = await authority.recovery
        if let reason = recovery.degradedReason {
            // The ladder fell back or found nothing. Both are a crossing worth
            // the one notification: the person's Commitment is not being
            // enforced the way they left it.
            verdictEpoch += 1
            emit(machine.degrade(reason))
            await push()
            startRecovering()
        } else {
            // A sound checkpoint establishes the decision only. The
            // provider still needs a new challenge after it is armed.
            if await authority.hasActiveCommitment {
                machine = EnforcementHealthMachine(phase: .restoring)
            } else {
                emit(machine.confirmRestored())
            }
            await push()
        }
    }

    /// Route explicit checks through the same health decision as automatic
    /// checks. A failed Review from a second window while active must start
    /// recovery, and a successful retry can end it.
    public func validate() async -> EnforcementValidation {
        if await authority.hasActiveCommitment {
            await verifyCurrentPublication()
        } else {
            _ = await verifier.verifyEnforcement(of: nil)
        }
        return await authority.status().readiness.validation ?? .failed(.inconclusive)
    }

    public func verifyCurrentPublication() async {
        guard await authority.hasActiveCommitment else { return }
        verdictEpoch += 1
        await verify(epoch: verdictEpoch)
        if !machine.status.isHealthy { startRecovering() }
    }

    /// Subscribes to network-path changes for the life of the daemon.
    public func start() async {
        guard pathTask == nil else { return }
        let updates = paths.pathUpdates()
        pathTask = Task { [weak self] in
            for await path in updates {
                await self?.pathChanged(path, waitForCheck: false)
            }
        }
    }

    public func stop() {
        pathTask?.cancel()
        pathTask = nil
        idleRetryTask?.cancel()
        idleRetryTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    // MARK: - Faults

    public func reportEnforcementFault(_ reason: DegradedReason) async {
        verdictEpoch += 1
        emit(machine.degrade(reason))
        await push()
        startRecovering()
    }

    // MARK: - Network path

    /// Handles one observed network path.
    ///
    /// The first path observed is a baseline, not a change: the daemon has to
    /// learn what it is on before it can notice moving off it, and revalidating
    /// on start-up would probe the network every time launchd restarted the
    /// daemon.
    ///
    /// Public so path revalidation can be tested by handing over snapshots.
    public func observe(_ path: NetworkPathSnapshot) async {
        await pathChanged(path, waitForCheck: true)
    }

    private func pathChanged(_ path: NetworkPathSnapshot, waitForCheck: Bool) async {
        let previous = lastPath
        // Recorded before the first suspension, not after the probe: a second
        // path arriving while this one is being verified must be compared
        // against *this* path, or a flapping interface probes the network once
        // per update instead of once per change.
        lastPath = path
        guard let previous, path.isMaterialChange(from: previous) else { return }

        verdictEpoch += 1
        let epoch = verdictEpoch
        let status = await authority.status()
        guard epoch == verdictEpoch else { return }
        if !status.isActive, status.readiness.validation != nil { needsIdleCheck = true }
        await authority.invalidateValidation()
        guard epoch == verdictEpoch else { return }
        idleRetryTask?.cancel()
        idleRetryTask = nil

        if status.isActive {
            guard path.isSatisfied else {
                await reportEnforcementFault(.pathUnverified)
                return
            }
            // Let the monitor invalidate in-flight work immediately on the
            // next material change, even if a connection is still pending.
            let task = Task {
                guard self.verdictEpoch == epoch else { return }
                await self.verifyCurrentPublication()
            }
            if waitForCheck { await task.value }
        } else if path.isSatisfied && needsIdleCheck
            && status.readiness.filterConfigurationIsEnabled
        {
            let task = Task { await self.retryIdleCheck(epoch: epoch) }
            idleRetryTask = task
            if waitForCheck { await task.value }
        }
    }

    private func retryIdleCheck(epoch: Int) async {
        var attempt = 1
        while !Task.isCancelled, epoch == verdictEpoch {
            let current = await authority.status()
            guard !current.isActive, current.readiness.filterConfigurationIsEnabled,
                current.readiness.validation?.didPass != true
            else { break }
            let result = await verifier.verifyEnforcement(of: nil)
            guard epoch == verdictEpoch else { return }
            if result == .verified || result == .unverified(.failedOpen) { break }
            do { try await wait(forAttempt: attempt) } catch { return }
            attempt += 1
        }
        if epoch == verdictEpoch { needsIdleCheck = false }
    }

    // MARK: - Recovery

    /// One recovery attempt: repair durable state, then ask whether full
    /// enforcement can be verified.
    ///
    /// Both halves are required, and in that order. A repair that succeeds
    /// proves only that a file is readable again; the status may not move until
    /// the enforcement itself is verified, which is the whole of story 73 and
    /// the reason this cannot be simplified into "the write worked, so we're
    /// fine".
    ///
    /// Public so recovery can be driven in tests without waiting out a backoff.
    ///
    /// - Returns: whether the daemon is healthy after the attempt.
    @discardableResult
    public func attemptRecovery() async -> Bool {
        guard !machine.status.isHealthy else { return true }

        let epoch = verdictEpoch
        guard await authority.repairDurableState() else {
            // Still cannot write a record it can read back. Nothing is
            // announced — the person has already been told once — and the loop
            // keeps trying until the End Time.
            await push()
            return false
        }

        await verify(epoch: epoch)
        return machine.status.isHealthy
    }

    /// Runs recovery attempts on the backoff schedule until enforcement is
    /// verified again.
    ///
    /// The loop is bounded by health, not by a deadline: it ends when the
    /// daemon can verify enforcement again, and until then it keeps going for
    /// as long as the Commitment lasts and beyond (story 72). Retrying past the
    /// End Time costs one probe every five minutes and is the only thing that
    /// can restore a daemon whose durable state is still unreadable when the
    /// next Commitment starts.
    private func startRecovering() {
        guard recoveryTask == nil else { return }
        recoveryTask = Task { [weak self] in
            var attempt = 1
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.wait(forAttempt: attempt)
                } catch {
                    break  // cancelled
                }
                if await self.attemptRecovery() { break }
                attempt += 1
            }
            await self?.recoveryFinished(cancelled: Task.isCancelled)
        }
    }

    private func wait(forAttempt attempt: Int) async throws {
        try await nap(backoff.delay(forAttempt: attempt))
    }

    private func recoveryFinished(cancelled: Bool) {
        recoveryTask = nil
        guard !cancelled else { return }
        // A fault reported while the loop was winding down found a task that
        // was still there and declined to start another one. The machine is the
        // authority on whether recovery is still needed, so ask it rather than
        // trust that window — a Commitment left Degraded with nothing retrying
        // would quietly break story 72.
        if !machine.status.isHealthy { startRecovering() }
    }

    // MARK: - Plumbing

    /// Both the health machine and the authority can change while the probe
    /// is running. The authority's compare-and-record also guards the final
    /// actor hop against a new Commitment, changed Scope or revocation.
    private func verify(epoch: Int) async {
        let environment = await authority.validationEpoch
        let scope = await activeScope()
        guard epoch == verdictEpoch else { return }
        let verification = await verifier.verifyEnforcement(of: scope)
        guard epoch == verdictEpoch else { return }
        var next = machine
        let event = next.recordVerification(verification)
        guard await authority.recordEnforcementHealth(next.status, ifCurrent: environment),
            epoch == verdictEpoch
        else { return }
        verdictEpoch += 1
        machine = next
        emit(event)
    }

    private func activeScope() async -> Scope? {
        guard case .active(let commitment) = await authority.status().commitment else {
            return nil
        }
        return Scope(generation: commitment.scopeGeneration, domains: commitment.scope)
    }

    private func push() async {
        await authority.recordEnforcementHealth(machine.status)
    }

    private func emit(_ event: EnforcementHealthEvent?) {
        guard let event else { return }
        onEvent(event)
    }
}
