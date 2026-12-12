import Foundation
import RetreatCore
import RetreatFiltering

/// The controlled hostnames the validation check uses (issue #15's testing
/// decisions: a project-controlled DNS zone, because "localhost and public
/// Websites cannot determine pass or fail").
///
/// A sibling response helps identify a network outage but cannot exclude a
/// host-specific error. Both names must answer before lending a probe.
public struct ValidationDomains: Hashable, Sendable {
    /// The domain lent to the provider and expected to be dropped.
    public let probed: Domain

    /// Its sibling, never lent, expected to answer. It is what separates "the
    /// filter works" from "the network is down".
    public let control: Domain

    public init(probed: Domain, control: Domain) {
        self.probed = probed
        self.control = control
    }

    /// The live zone, provisioned on issue #23. All four names under
    /// `blocktest.retreat.computer` answer HTTP 200 over HTTPS with `ok <hostname>`;
    /// `deep.old.` and the apex belong to the fuller matrix in issues #10–#13.
    public static let blocktest = ValidationDomains(
        probed: Domain("old.blocktest.retreat.computer")!,
        control: Domain("new.blocktest.retreat.computer")!
    )
}

/// What one connection attempt to a controlled host established.
///
/// Returning an unexpected response is
/// distinct from reaching the controlled host. A captive portal or
/// interception proxy returning 200 for the control host would otherwise read
/// as a healthy network and turn an intercepted probe into a pass.
public enum DiagnosticConnectionOutcome: Hashable, Sendable {
    /// The controlled host answered, and identified itself as itself.
    case answered
    /// Something answered, but not the controlled host.
    case answeredByAnotherHost
    /// A connection refused or lost before a response. This is at most a candidate
    /// for a drop: it requires baseline, control, repeat and release checks.
    case connectionRejected
    case cancelled
    /// DNS, TLS, timeout and other failures cannot be interpreted as drops.
    case connectionFailed
}

/// The connection layer the check runs over.
///
/// A protocol so every verdict below is reachable in `swift test`. CI has no
/// network guarantees, and a check whose behaviour could only be established by
/// really reaching `blocktest.retreat.computer` would be a check nobody could
/// regression-test.
public protocol DiagnosticConnecting: Sendable {
    /// Attempts one real connection to `domain` through the ordinary network
    /// stack — the same path a browser takes, so the filter sees it the same
    /// way.
    func connect(to domain: Domain, timeout: TimeInterval) async -> DiagnosticConnectionOutcome
}

/// What the daemon can establish about the filter without touching the network.
public struct FilterPathReadiness: Hashable, Sendable {
    /// Whether the filter configuration names the expected extension.
    /// Its actual approval state is checked separately by the app.
    public let extensionIsApproved: Bool

    /// Whether macOS holds an enabled filter configuration naming Retreat's
    /// provider (ADR 0014).
    ///
    /// A *necessary* condition for flows to reach the provider, and only that.
    /// The filter session starts after the save returns, and a session macOS
    /// refuses leaves the configuration enabled with nothing behind it and no
    /// error anywhere a caller can read (issue #88 — see
    /// ``NEFilterManagerConfiguration/inspect()`` for what macOS does and does
    /// not expose). Nothing here may be reported as "enforcement is on";
    /// ``EnforcementValidator`` is what establishes that, by connecting.
    public let filterConfigurationIsEnabled: Bool

    public init(extensionIsApproved: Bool, filterConfigurationIsEnabled: Bool) {
        self.extensionIsApproved = extensionIsApproved
        self.filterConfigurationIsEnabled = filterConfigurationIsEnabled
    }

    /// Whether the offline preconditions for a check are met — never whether
    /// enforcement works. Both halves are things macOS was *told*; the check
    /// they gate is what finds out.
    public var isReady: Bool { extensionIsApproved && filterConfigurationIsEnabled }
}

/// Where the validator learns whether the filter could work at all.
public protocol FilterPathReporting: Sendable {
    func filterPathReadiness() async -> FilterPathReadiness
    func beginValidation() async -> FilterPathReadiness
    func endValidation() async
}

extension FilterPathReporting {
    public func beginValidation() async -> FilterPathReadiness { await filterPathReadiness() }
    public func endValidation() async {}
}

/// Where the validator borrows an ephemeral validation probe in front of the provider.
///
/// Deliberately *not* named for the Scope. A Scope is the set of Websites a
/// Commitment makes unavailable (`CONTEXT.md`), it is resolved at activation
/// and may only grow, and a diagnostic hostname is none of those things. The
/// probe is a separate field on the directive that never joins the Scope, never
/// mints a Scope generation, and never appears in the inspectable list a
/// surface renders.
public protocol ValidationProbeLending: Sendable {
    /// Puts `probe` in front of the provider alongside — never inside — the
    /// Commitment's Scope.
    ///
    /// - Returns: whether the probe was published. The challenge checks for
    ///   its effect independently.
    func lendValidationProbe(_ probe: ValidationProbe) async -> Bool

    /// Removes the probe. Idempotent, and safe to call when nothing is lent.
    func withdrawValidationProbe() async
    func validationScope() async -> Scope?
    func publicationMatches(scope: Scope?, probe: ValidationProbe?) async -> Bool
}

/// Where a verdict is filed so `status()` can report it and the activation gate
/// can read it.
///
/// ``CommitmentAuthority`` is the production implementation, which is what
/// gives "has Retreat proven this recently?" exactly one answer.
public protocol ValidationRecording: Sendable {
    var validationEpoch: UInt64 { get async }
    func recordValidation(
        _ validation: EnforcementValidation, at instant: Date, ifCurrent epoch: UInt64
    ) async -> Bool
}

extension CommitmentAuthority: ValidationRecording {}

/// What the daemon exposes to callers that want the check run.
public protocol EnforcementValidating: Sendable {
    func validate() async -> EnforcementValidation
}

/// One diagnostic run owns the probe until withdrawal. No user-selected host
/// is contacted. A pass describes the controlled challenge only, never an
/// authenticated provider receipt or a test of individual Websites.
public actor EnforcementValidator: EnforcementValidating, EnforcementVerifying {
    private let lender: any ValidationProbeLending
    private let path: any FilterPathReporting
    private let connector: any DiagnosticConnecting
    private let domains: ValidationDomains
    private let recorder: (any ValidationRecording)?
    private let timeout: TimeInterval
    private let clock: @Sendable () -> Date

    private struct Run {
        let id: UUID
        var epoch: UInt64?
        let task: Task<EnforcementValidation, Never>
    }
    private var running: Run?

    /// - Parameters:
    ///   - timeout: per connection. At most four attempts occur while the
    ///     probe is live and seven rounds over the entire check.
    ///   - recorder: where verdicts are filed so `status()` and the activation
    ///     gate can read them. `nil` in tests that only want the verdict.
    public init(
        lender: any ValidationProbeLending,
        path: any FilterPathReporting,
        connector: any DiagnosticConnecting,
        domains: ValidationDomains = .blocktest,
        recorder: (any ValidationRecording)? = nil,
        timeout: TimeInterval = 3,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.lender = lender
        self.path = path
        self.connector = connector
        self.domains = domains
        self.recorder = recorder
        self.timeout = timeout
        self.clock = clock
    }

    public func validate() async -> EnforcementValidation {
        while true {
            let epoch = await recorder?.validationEpoch ?? 0
            if let prior = running {
                // Arming may itself change the epoch. Until preflight ends,
                // all callers share the environment about to be sampled.
                if let previous = prior.epoch, epoch > previous {
                    prior.task.cancel()
                    _ = await prior.task.value  // let the owner withdraw
                    continue
                }
                return await prior.task.value
            }
            let id = UUID()
            let task = Task {
                let result = await self.run()
                if self.running?.id == id { self.running = nil }
                return result
            }
            running = Run(id: id, epoch: nil, task: task)
            return await task.value
        }
    }

    public func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification {
        guard await lender.validationScope() == scope else { return .unverified(.pathUnverified) }
        switch await validate() {
        case .passed:
            return await lender.validationScope() == scope
                ? .verified : .unverified(.pathUnverified)
        case .failed(let failure):
            return .unverified(Self.degradedReason(for: failure))
        }
    }

    /// Maps a validation failure onto ADR 0018's three reasons.
    ///
    /// The split is between "Retreat is definitely not blocking" and "Retreat
    /// cannot confirm that it is". The first two cases mean the filter is not
    /// on the path at all, which is fail-open; the rest mean the check could
    /// not establish enforcement through the current path, which is exactly
    /// what ``DegradedReason/pathUnverified`` says. Widening ADR 0018's reason
    /// vocabulary to match this ticket's failures one-for-one would be a
    /// decision **issue #9** owns, so this maps rather than invents.
    static func degradedReason(for failure: EnforcementValidationFailure) -> DegradedReason {
        switch failure {
        case .extensionNotApproved, .filterNotArmed: .failedOpen
        case .connectionNotDropped, .networkUnavailable, .inconclusive: .pathUnverified
        }
    }

    // MARK: - The check

    private func run() async -> EnforcementValidation {
        let readiness = await path.beginValidation()
        let epoch = await recorder?.validationEpoch ?? 0
        running?.epoch = epoch
        let scope = await lender.validationScope()
        let result: EnforcementValidation
        if !readiness.extensionIsApproved {
            result = .failed(.extensionNotApproved)
        } else if !readiness.filterConfigurationIsEnabled {
            result = .failed(.filterNotArmed)
        } else if scope?.domains.contains(where: {
            domains.probed.isWithin($0) || domains.control.isWithin($0)
        }) == true {
            result = .failed(.inconclusive)
        } else {
            result = await challenge(scope: scope)
        }
        let accepted: Bool
        if Task.isCancelled {
            accepted = false
        } else {
            accepted =
                await recorder?.recordValidation(result, at: clock(), ifCurrent: epoch) ?? true
        }
        await path.endValidation()
        return accepted ? result : .failed(.inconclusive)
    }

    private func challenge(scope: Scope?) async -> EnforcementValidation {
        async let baseline = connector.connect(to: domains.probed, timeout: timeout)
        async let sibling = connector.connect(to: domains.control, timeout: timeout)
        let initial = await (baseline, sibling)
        if initial == (.connectionFailed, .connectionFailed) { return .failed(.networkUnavailable) }
        guard initial == (.answered, .answered), !Task.isCancelled else {
            return .failed(.inconclusive)
        }

        let probe = ValidationProbe(domain: domains.probed, lentAt: clock())
        guard await lender.lendValidationProbe(probe) else { return .failed(.inconclusive) }
        let result = await testLentProbe(probe, scope: scope)
        await lender.withdrawValidationProbe()
        guard result.didPass else { return result }

        // Verify the inverse transition on a new connection too. A sibling
        // alone can't distinguish a host-specific outage from filtering.
        guard await lender.publicationMatches(scope: scope, probe: nil),
            await connection(afterChangeExpecting: .answered) == .answered,
            await path.filterPathReadiness().isReady,
            await lender.publicationMatches(scope: scope, probe: nil)
        else { return .failed(.inconclusive) }
        return .passed
    }

    private func testLentProbe(_ probe: ValidationProbe, scope: Scope?) async
        -> EnforcementValidation
    {
        guard await lender.publicationMatches(scope: scope, probe: probe),
            await path.filterPathReadiness().isReady
        else { return .failed(.inconclusive) }
        let probed = await connection(afterChangeExpecting: .connectionRejected)
        guard !Task.isCancelled else { return .failed(.inconclusive) }
        let control = await connector.connect(to: domains.control, timeout: timeout)
        let verdict = Self.verdict(probed: probed, control: control)
        guard verdict.didPass else { return verdict }
        guard await connector.connect(to: domains.probed, timeout: timeout) == .connectionRejected,
            !probe.hasExpired(at: clock()),
            await lender.publicationMatches(scope: scope, probe: probe)
        else { return .failed(.inconclusive) }
        return .passed
    }

    /// A publication and its adoption are asynchronous. Give a still-running
    /// provider a bounded chance to pick up the change. Never retry away DNS,
    /// TLS, timeout, cancellation, interception or unknown errors.
    private func connection(afterChangeExpecting expected: DiagnosticConnectionOutcome) async
        -> DiagnosticConnectionOutcome
    {
        let result = await connector.connect(to: domains.probed, timeout: timeout)
        guard result != expected, result == .answered || result == .connectionRejected else {
            return result
        }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return .cancelled }
        return await connector.connect(to: domains.probed, timeout: timeout)
    }

    static func verdict(
        probed: DiagnosticConnectionOutcome,
        control: DiagnosticConnectionOutcome
    ) -> EnforcementValidation {
        switch (probed, control) {
        case (.answered, _): .failed(.connectionNotDropped)
        case (.connectionRejected, .answered): .passed
        case (.connectionFailed, .connectionFailed): .failed(.networkUnavailable)
        default: .failed(.inconclusive)
        }
    }
}
