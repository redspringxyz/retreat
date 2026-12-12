import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC

/// Owns both publishing and preference reconciliation. File writes are short,
/// synchronous operations on this actor. Authority observers only enqueue work.
/// Preference operations suspend, so they also need an explicit FIFO.
public actor FilterArmingCoordinator: FilterArmingReapplying, ValidationProbeLending,
    FilterPathReporting
{
    private let authority: CommitmentAuthority
    private let configuration: any FilterConfiguring
    private let directives: any EnforcementDirectivePublishing
    private let clock: @Sendable () -> Date
    private var faults: (any EnforcementFaultReporting)?

    private var observerToken: UUID?
    private var changesTask: Task<Void, Never>?
    private var repairTask: Task<Void, Never>?
    private var userInterfaceIsRunning = false
    private var validationIsRunning = false
    private var configurationFailure: FilterConfigurationFailure?
    private var needsUserAction: Bool {
        configurationFailure == .permissionDenied || configurationFailure == .disabled
    }
    private var needsRepair = false
    private var lastVerificationTarget: DirectiveTarget?

    private struct DirectiveTarget: Equatable {
        let id: UUID?
        let scope: Scope?
        let deadline: TimeInterval?

        init(_ publication: EnforcementDirective) {
            id = publication.publication?.commitmentID
            scope = publication.scope
            deadline = publication.publication?.expiryContinuousSeconds
        }
    }
    private var requestedRetry: Task<Void, Never>?
    private var preferenceTail: Task<FilterPathReadiness, Never>?
    private var lastStatusRevision: UInt64 = 0
    private var revision: UInt64 = 0
    private var probe: ValidationProbe?
    private var published: EnforcementDirective?
    public private(set) var hasUnpublishedDirective = false
    public private(set) var armingState: FilterArmingState?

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

    public func setFaultReporter(_ faults: any EnforcementFaultReporting) {
        self.faults = faults
    }

    public func start() async {
        guard changesTask == nil else { return }
        let changes = configuration.changes()
        changesTask = Task { [weak self] in
            for await _ in changes {
                // A change can be our own save or an explicit revocation.
                // Never turn the notification into a second consent prompt.
                _ = await self?.reconcile(.inspect)
            }
        }
        await publishCurrentScope()
        _ = await reconcile(.automatic)
        repairTask = Task { [weak self] in
            var attempt = 1
            while !Task.isCancelled {
                let delay = RecoveryBackoff.daemon.delay(forAttempt: attempt)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                attempt = await self.repairIfNeeded() ? attempt + 1 : 4
            }
        }
    }

    public func publishCurrentScope() async {
        guard observerToken == nil else { return }
        observerToken = await authority.addStatusObserver { [weak self] status in
            Task { await self?.statusChanged(status) }
        }
        _ = await publish(await authority.status())
        lastVerificationTarget = published.map(DirectiveTarget.init)
    }

    public func stop() async {
        changesTask?.cancel()
        changesTask = nil
        repairTask?.cancel()
        repairTask = nil
        if let observerToken {
            await authority.removeStatusObserver(observerToken)
            self.observerToken = nil
        }
    }

    public func setUserInterfaceIsRunning(_ isRunning: Bool) async {
        guard userInterfaceIsRunning != isRunning else { return }
        userInterfaceIsRunning = isRunning
        _ = await reconcile(.automatic)
    }

    public func reapplyArming() async {
        if let requestedRetry { return await requestedRetry.value }
        let retry = Task {
            _ = await self.reconcile(.explicit)
            _ = await self.publish(await authority.status(), checkDisk: true)
            self.requestedRetry = nil
        }
        requestedRetry = retry
        await retry.value
    }

    private func statusChanged(_ status: DaemonStatus) async {
        guard observerToken != nil else { return }
        _ = await publish(status)
        // A validation lend/withdraw may have already published this change
        // before its observer task ran. Verify each target even in that case.
        guard !hasUnpublishedDirective, let published else { return }
        let target = DirectiveTarget(published)
        guard target != lastVerificationTarget else { return }
        lastVerificationTarget = target
        _ = await reconcile(.automatic)
        if target.scope != nil { await faults?.verifyCurrentPublication() }
    }

    private func repairIfNeeded() async -> Bool {
        let active = await authority.hasActiveCommitment
        if hasUnpublishedDirective || active {
            if await publish(await authority.status(), checkDisk: true) == .changed, active {
                lastVerificationTarget = published.map(DirectiveTarget.init)
                await faults?.verifyCurrentPublication()
            }
        }
        if needsRepair || active || userInterfaceIsRunning {
            _ = await reconcile(needsRepair ? .automatic : .inspect)
        }
        return hasUnpublishedDirective || needsRepair
    }

    // MARK: - Directive delivery

    private enum Delivery { case unchanged, changed, failed, obsolete }

    private func publish(_ status: DaemonStatus, checkDisk: Bool = false) async -> Delivery {
        if let sequence = status.statusRevision {
            guard sequence >= lastStatusRevision else { return .obsolete }
            lastStatusRevision = sequence
        }
        let active: ActiveCommitmentStatus?
        if case .active(let current) = status.commitment { active = current } else { active = nil }
        let scope = active.map { Scope(generation: $0.scopeGeneration, domains: $0.scope) }
        let reader = directives as? any EnforcementDirectiveReading
        let prior = published?.publication
        let unchanged =
            published != nil && published?.scope == scope && published?.validation == probe
            && prior?.commitmentID == active?.commitmentID
            && prior?.expiryContinuousSeconds == active?.expiryContinuousSeconds
        if unchanged, !hasUnpublishedDirective, !checkDisk { return .unchanged }

        // Advance from the persisted high-water mark across daemon restarts.
        // A missing or damaged file must also be replaceable while the same
        // provider still holds an earlier revision from this boot.
        let disk = try? reader?.load()
        if unchanged, !hasUnpublishedDirective, reader == nil || disk == published {
            return .unchanged
        }
        let highWater = max(revision, disk?.publication?.revision ?? 0)
        guard highWater < UInt64.max, (disk?.publication?.schema ?? 1) == 1 else {
            return await publicationFailed()
        }
        revision = max(highWater + 1, UInt64(BootClock.continuousSeconds * 1e9))
        let publication = DirectivePublication(
            revision: revision,
            expectedProviderBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
                as? String,
            commitmentID: active?.commitmentID, bootID: active?.bootID ?? BootClock.bootID,
            expiryContinuousSeconds: active?.expiryContinuousSeconds,
            remainingDuration: active?.remainingDuration)
        let next = EnforcementDirective(
            scope: scope, validation: probe, publishedAt: clock(), publication: publication)
        do {
            try directives.publish(next)
            if let reader, try reader.load() != next { return await publicationFailed() }
            published = next
            hasUnpublishedDirective = false
            return .changed
        } catch {
            return await publicationFailed()
        }
    }

    private func publicationFailed() async -> Delivery {
        if !hasUnpublishedDirective {
            hasUnpublishedDirective = true
            await authority.invalidateValidation()
            await faults?.reportEnforcementFault(.recoveringFromCorruption)
        }
        return .failed
    }

    public func validationScope() async -> Scope? {
        guard case .active(let active) = await authority.status().commitment else { return nil }
        return Scope(generation: active.scopeGeneration, domains: active.scope)
    }

    public func beginValidation() async -> FilterPathReadiness {
        validationIsRunning = true
        return await reconcile(.automatic)
    }

    public func endValidation() async {
        validationIsRunning = false
        _ = await reconcile(.automatic)
    }

    public func lendValidationProbe(_ probe: ValidationProbe) async -> Bool {
        self.probe = probe
        let outcome = await publish(await authority.status())
        guard outcome == .changed || outcome == .unchanged else {
            self.probe = nil
            return false
        }
        if !validationIsRunning { _ = await reconcile(.automatic) }
        return true
    }

    public func withdrawValidationProbe() async {
        guard probe != nil else { return }
        probe = nil
        _ = await publish(await authority.status())
        if !validationIsRunning { _ = await reconcile(.automatic) }
    }

    public func publicationMatches(scope: Scope?, probe: ValidationProbe?) async -> Bool {
        guard let published, !hasUnpublishedDirective, published.scope == scope,
            published.validation == probe
        else { return false }
        guard let reader = directives as? any EnforcementDirectiveReading else { return true }
        return (try? reader.load()) == published
    }

    // MARK: - Preferences

    public func filterPathReadiness() async -> FilterPathReadiness {
        await reconcile(.inspect)
    }

    private enum Mode { case automatic, explicit, inspect }

    private func reconcile(_ mode: Mode) async -> FilterPathReadiness {
        let previous = preferenceTail
        let work = Task {
            _ = await previous?.value
            return await self.perform(mode)
        }
        preferenceTail = work
        return await work.value
    }

    private func perform(_ mode: Mode) async -> FilterPathReadiness {
        let active = await authority.hasActiveCommitment
        let desired = FilterArmingPolicy.state(
            for: .init(
                userInterfaceIsRunning: userInterfaceIsRunning,
                commitmentIsActive: active,
                enforcementValidationIsRunning: validationIsRunning || probe != nil))
        if mode == .explicit { configurationFailure = nil }
        let wasArmed = armingState == .armed
        var observed = FilterPathReadiness(
            extensionIsApproved: false, filterConfigurationIsEnabled: false)
        do {
            observed = try await configuration.inspect()
            if wasArmed, !observed.isReady {
                await authority.recordFilterConfigurationIsEnabled(false, failure: .disabled)
                // A disabled configuration after successful arming can be
                // revocation. Only an explicit user retry should re-enable it.
                if mode != .explicit { configurationFailure = .disabled }
            }
            let needsConsent = desired == .armed && !observed.extensionIsApproved && !active
            let canSave =
                mode == .explicit || (mode == .automatic && !needsConsent && !needsUserAction)
            if canSave, observed.isReady != (desired == .armed) {
                try await configuration.apply(desired)
                observed = try await configuration.inspect()
                if desired == .armed && !observed.isReady {
                    // A successful save with a disabled readback may also
                    // reflect a refusal. Wait for a deliberate retry.
                    configurationFailure = .disabled
                }
            }
            if observed.isReady || (desired == .disarmed && !needsUserAction) {
                configurationFailure = nil
            }
            armingState = observed.isReady ? .armed : .disarmed
        } catch {
            if case FilterConfigurationError.permissionDenied = error {
                configurationFailure = .permissionDenied
            } else if !needsUserAction {
                configurationFailure = .unavailable
            }
            armingState = nil
            observed = FilterPathReadiness(
                extensionIsApproved: false, filterConfigurationIsEnabled: false)
        }
        needsRepair =
            armingState != desired && !needsUserAction
            && (active || observed.extensionIsApproved || armingState == nil)
        await authority.recordFilterConfigurationIsEnabled(
            observed.isReady, failure: configurationFailure)
        if active && !observed.isReady {
            await faults?.reportEnforcementFault(.failedOpen)
        }
        return observed
    }
}
