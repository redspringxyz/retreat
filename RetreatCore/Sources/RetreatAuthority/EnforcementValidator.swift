import Foundation
import RetreatCore
import RetreatFiltering

/// The controlled hostnames the validation check uses (issue #15's testing
/// decisions: a project-controlled DNS zone, because "localhost and public
/// Websites cannot determine pass or fail").
///
/// **Why two siblings and not a domain plus some third-party control.** Both
/// names are served by the same project-owned origin on the same shared
/// Cloudflare anycast addresses. That makes the hostname the *only* variable
/// between the two connections: if the control answers and the probed name does
/// not, the difference cannot be the network, the route, the origin, or the
/// certificate — it is the filter attributing a flow to a name and dropping it.
/// It also keeps every assertion name-based, which the shared addresses
/// require: those addresses serve unrelated properties, so nothing here may
/// treat them as Retreat's.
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
/// Three outcomes rather than success/failure, because "something answered" is
/// not the same as "the controlled host answered". A captive portal or
/// interception proxy returning 200 for the control host would otherwise read
/// as a healthy network and turn an intercepted probe into a pass.
public enum DiagnosticConnectionOutcome: Hashable, Sendable {
    /// The controlled host answered, and identified itself as itself.
    case answered
    /// Something answered, but not the controlled host.
    case answeredByAnotherHost
    /// The connection did not complete.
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
    /// Whether the content-filter system extension is approved and running.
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
    /// - Returns: whether the provider was actually given the probe. `false`
    ///   means the check cannot run, not that it failed.
    func lendValidationProbe(_ probe: ValidationProbe) async -> Bool

    /// Removes the probe. Idempotent, and safe to call when nothing is lent.
    func withdrawValidationProbe() async
}

/// Where a verdict is filed so `status()` can report it and the activation gate
/// can read it.
///
/// ``CommitmentAuthority`` is the production implementation, which is what
/// gives "has Retreat proven this recently?" exactly one answer.
public protocol ValidationRecording: Sendable {
    func recordValidation(_ validation: EnforcementValidation, at instant: Date) async
}

extension CommitmentAuthority: ValidationRecording {}

/// What the daemon exposes to callers that want the check run.
public protocol EnforcementValidating: Sendable {
    func validate() async -> EnforcementValidation
}

/// Ticket 0007's one validation component: it proves the real filter path drops
/// a controlled domain, and it is the same check in all three places that need
/// one — onboarding's end-to-end test, the pre-activation readiness check, and
/// ticket 0006's revalidation after a network-path change.
///
/// **The shape of the proof.** Lend the provider an ephemeral validation probe for
/// `old.blocktest.retreat.computer`, connect to it through the ordinary network
/// stack, and then connect to its sibling `new.blocktest.retreat.computer`, which
/// was never lent. Both names are the same origin on the same shared addresses,
/// so the only difference between the two connections is the hostname the
/// filter attributed the flow to. The pair is what makes the verdict evidence
/// rather than inference: the probed name failing on its own is equally well
/// explained by a dead network, and Retreat would rather say "I could not tell"
/// than bank a pass on it.
///
/// **What it never does.** It does not touch the Commitment's Scope, it does
/// not arm or disarm anything, and it holds nothing about what it probed beyond
/// the verdict (ADR 0011). A failing verdict cannot weaken enforcement: the
/// most it can do is make Retreat say Degraded, which keeps enforcing and keeps
/// retrying (ADR 0017, 0018).
///
/// **Cost.** Two bounded connection attempts and no retained state, which is
/// what ticket 0006's cadence asks of it — once per material network-path
/// change, and once per recovery retry on a 5s→5min backoff, inside a
/// Commitment that may run for 24 hours.
public actor EnforcementValidator: EnforcementValidating, EnforcementVerifying {
    private let lender: any ValidationProbeLending
    private let path: any FilterPathReporting
    private let connector: any DiagnosticConnecting
    private let domains: ValidationDomains
    private let recorder: (any ValidationRecording)?
    private let timeout: TimeInterval
    private let clock: @Sendable () -> Date

    /// - Parameters:
    ///   - timeout: how long one connection attempt may take. Short, because
    ///     two of them plus the lending window have to fit inside
    ///     ``ValidationProbe/maximumDuration``.
    ///   - recorder: where verdicts are filed so `status()` and the activation
    ///     gate can read them. `nil` in tests that only want the verdict.
    public init(
        lender: any ValidationProbeLending,
        path: any FilterPathReporting,
        connector: any DiagnosticConnecting,
        domains: ValidationDomains = .blocktest,
        recorder: (any ValidationRecording)? = nil,
        timeout: TimeInterval = 5,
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

    /// Runs the check and records the verdict.
    public func validate() async -> EnforcementValidation {
        let validation = await run()
        await recorder?.recordValidation(validation, at: clock())
        return validation
    }

    // MARK: - EnforcementVerifying (ticket 0006)

    /// The health machine's question, answered by the same check.
    ///
    /// The Scope is deliberately unused: proving that *this* Mac's filter path
    /// drops a domain it was told to drop is what establishes that the path
    /// works, and enumerating the user's own Websites over the network to test
    /// them would be both a privacy problem (ADR 0011) and a much slower check
    /// on a 24-hour retry loop. Whether per-domain verification is ever needed
    /// belongs to the complete health state machine in **issue #9**.
    public func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification {
        switch await validate() {
        case .passed:
            return .verified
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
        // Pre-flight, and offline. A filter that is not installed at all is a
        // cause Retreat can state without asking the internet anything, and
        // connecting in that state would put traffic on the wire to learn
        // something already known (ADR 0017).
        guard await path.filterPathReadiness().extensionIsApproved else {
            return .failed(.extensionNotApproved)
        }

        let probe = ValidationProbe(domain: domains.probed, lentAt: clock())
        guard await lender.lendValidationProbe(probe) else {
            // The probe never reached the provider. Connecting now would ask
            // whether an unenforced hostname is unreachable, and any answer to
            // that is noise.
            return .failed(.inconclusive)
        }

        // Arming is checked *after* lending, because lending is what asks for
        // it (ADR 0014's "arms and validates"). Checking before would report
        // the idle state of a filter nobody had asked for yet, and refuse every
        // Commitment forever. Reaching here with a disarmed filter means
        // Retreat asked and the filter did not come up — a real failure, and
        // the honest name for it.
        //
        // Passing this guard is not a pass. It only means the configuration
        // macOS holds is enabled, which is where issue #88's session was
        // rejected with nothing to read; the two connections below are what
        // establish that a provider is really in the path.
        guard await path.filterPathReadiness().filterConfigurationIsEnabled else {
            await lender.withdrawValidationProbe()
            return .failed(.filterNotArmed)
        }

        let probed = await connector.connect(to: domains.probed, timeout: timeout)
        let control = await connector.connect(to: domains.control, timeout: timeout)

        // Withdrawn before the verdict is computed, so no early return can
        // leave it lent. The probe also expires on its own, which covers the
        // case this line cannot: a daemon killed between the two.
        await lender.withdrawValidationProbe()

        return Self.verdict(probed: probed, control: control)
    }

    /// The verdict table, as a pure function of the two connection outcomes.
    ///
    /// | probed | control | verdict |
    /// |---|---|---|
    /// | did not complete | answered | **passed** |
    /// | did not complete | did not complete | failed — network unavailable |
    /// | answered | anything | failed — connection not dropped |
    /// | intercepted | anything | failed — inconclusive |
    /// | did not complete | intercepted | failed — inconclusive |
    static func verdict(
        probed: DiagnosticConnectionOutcome,
        control: DiagnosticConnectionOutcome
    ) -> EnforcementValidation {
        switch probed {
        case .answered:
            // The controlled host answered from behind the filter. Whatever the
            // control says, the mechanism did not do its job — and this is the
            // one branch where the control cannot rescue the verdict.
            return .failed(.connectionNotDropped)
        case .answeredByAnotherHost:
            // Something is standing in front of the controlled host, so
            // "reachable" and "dropped" both stop meaning anything.
            return .failed(.inconclusive)
        case .connectionFailed:
            switch control {
            case .answered:
                return .passed
            case .connectionFailed:
                return .failed(.networkUnavailable)
            case .answeredByAnotherHost:
                return .failed(.inconclusive)
            }
        }
    }
}
