import Foundation
import RetreatCore
import RetreatIPC

/// Where onboarding's end-to-end test step stands (ui-spec §6 step 3).
///
/// Four states, and the missing fifth is the point: there is no "skipped".
enum EnforcementTestState: Hashable, Sendable {
    case notRun
    case running
    case passed
    case didNotPass(EnforcementTestObstacle)

    var didPass: Bool { self == .passed }

    var isRunning: Bool { self == .running }

    var obstacle: EnforcementTestObstacle? {
        guard case .didNotPass(let obstacle) = self else { return nil }
        return obstacle
    }
}

/// Why the end-to-end test did not pass, in terms onboarding can name.
///
/// **Why this is not ``ActivationRefusalCause``.** That vocabulary is the
/// activation flow's, and it deliberately folds `connectionNotDropped`,
/// `networkUnavailable` and `inconclusive` together into "Retreat couldn't
/// confirm the path is enforced" — the right answer at the moment someone is
/// trying to start a Commitment, where the outcome is the same refusal either
/// way. Onboarding is the one surface whose whole job is to get the thing
/// *fixed*, so it keeps the distinctions: "a VPN is routing around the filter"
/// and "this Mac is offline" have different fixes, and since ADR 0017 was
/// amended (2026-07-25) the offline one has to be nameable — an offline Mac is
/// refused activation, and onboarding has to be able to say so honestly rather
/// than implying Retreat is at fault.
enum EnforcementTestObstacle: Hashable, Sendable, CaseIterable {
    /// The filter system extension is not approved, so nothing is on the path.
    case extensionNotApproved

    /// The extension is approved but the filter did not come up when Retreat
    /// asked for it.
    case filterNotArmed

    /// The controlled domain answered anyway — the one obstacle that says the
    /// mechanism is being routed around rather than being absent.
    case connectionNotDropped

    /// Neither the controlled domain nor the control host could be reached, so
    /// "nothing got through" is equally explained by a working filter and a Mac
    /// that is offline. **Not a pass** (ADR 0014), and since ADR 0017's
    /// amendment, the honest reason an offline Mac cannot start a Commitment.
    case networkUnavailable

    /// Something answered in the controlled domain's place, or the check could
    /// not be completed. Retreat cannot attribute the result and says so.
    case inconclusive

    /// The privileged component that runs the check could not be reached, and
    /// nothing Retreat can see narrows why.
    case daemonUnavailable

    /// It could not be reached, *and* the two explanations the app can check for
    /// itself are both ruled out: macOS reports the background item approved, and
    /// the program this bundle's launchd job names is on disk here
    /// (``BackgroundItemStartupEvidence``).
    ///
    /// Its own case because the fix is different and the misdirection was real:
    /// ``daemonUnavailable`` used to say the item "may not be approved yet",
    /// which in this state sends someone to a switch that is already on (issue
    /// #79). What Retreat has here is "registered, program present, no answer" —
    /// it cannot read launchd's record to prove that record is stale, and the
    /// copy says so rather than claiming the diagnosis.
    case daemonApprovedButNotRunning

    /// It was reached, but Retreat could not establish that it was the genuine
    /// one — which is not the same as unreachable, and the copy must not
    /// conflate them.
    case daemonNotAuthorized

    /// It took the request and never answered it, so the check never ran
    /// (issue #76). A third thing again: unreachable is "nothing is there",
    /// unauthorized is "something is there and Retreat won't trust it", and this
    /// is "something is there, it accepted the request, and it said nothing".
    /// Onboarding keeps them apart because the fix differs — this one is a
    /// background item that macOS has registered but cannot start, which no
    /// amount of approving repairs.
    case daemonDidNotAnswer

    /// Whether clearing this obstacle starts back at the approval step, rather
    /// than with another run of the same check.
    ///
    /// Retry is offered either way (ADR 0014: retry, never skip); this decides
    /// whether a second, quieter route back to step 2 is offered beside it.
    var pointsAtAnApproval: Bool {
        switch self {
        case .extensionNotApproved, .filterNotArmed: true
        case .connectionNotDropped, .networkUnavailable, .inconclusive, .daemonUnavailable,
            .daemonNotAuthorized, .daemonDidNotAnswer, .daemonApprovedButNotRunning:
            // The last of these is the sharpest no of the lot: the approval is
            // the one thing already established, so a route back to the
            // checklist would be a route to nothing.
            false
        }
    }
}

/// The outcome of one run of ADR 0014's end-to-end enforcement validation.
enum EnforcementTestOutcome: Hashable, Sendable {
    case passed
    case didNotPass(EnforcementTestObstacle)

    var state: EnforcementTestState {
        switch self {
        case .passed: .passed
        case .didNotPass(let obstacle): .didNotPass(obstacle)
        }
    }
}

/// Onboarding's seam onto ticket 0007's validator.
///
/// Separate from ``EnforcementReadinessChecking`` only in its vocabulary — both
/// end at the same `validateEnforcement()` over XPC, and neither can say yes on
/// its own. The verdict comes from the daemon; the app translates it.
protocol EnforcementTesting: Sendable {
    func runEnforcementTest() async -> EnforcementTestOutcome
}

/// The real test: ask the daemon to run ADR 0014's validation and read the
/// verdict out of the readiness it comes back with.
struct DaemonEnforcementTest: EnforcementTesting {
    private let authority: any CommitmentAuthorityClient
    private let now: @Sendable () -> Date

    /// What the app can see about its own background item, read only when a
    /// call has already failed (issue #79). A closure rather than a value so
    /// the reading is taken at the moment it is needed, and so a test can hand
    /// over evidence without a Mac that has a daemon registered.
    private let backgroundItem: @Sendable () -> BackgroundItemStartupEvidence

    /// The one repair the app may try itself: re-bootstrap the registration
    /// when the evidence warrants it (issue #93,
    /// ``BackgroundItemStartupEvidence/warrantsRebootstrap(after:)``).
    ///
    /// The mechanism is injected rather than called statically so the rules
    /// about *when* Retreat bounces its own daemon — the part the gate exists
    /// for — can be tested without a Mac that will register a root daemon.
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

    func runEnforcementTest() async -> EnforcementTestOutcome {
        do {
            let status = try await authority.validateEnforcement()
            return Self.outcome(for: status.readiness, asOf: now())
        } catch {
            let firstFailure = DaemonError.mapping(error)
            let evidence = backgroundItem()
            guard evidence.warrantsRebootstrap(after: firstFailure) else {
                return .didNotPass(Self.obstacle(for: firstFailure, evidence: evidence))
            }

            // One attempt, then the same bounded check again (issue #93). The
            // retry runs whether or not the attempt landed: asking again is
            // cheap and bounded (issue #76), a passing answer here means the
            // person never sees the failure state at all, and the retry is
            // what makes the copy's "asked again" true on every path that
            // shows it.
            await rebootstrap()
            do {
                let status = try await authority.validateEnforcement()
                return Self.outcome(for: status.readiness, asOf: now())
            } catch {
                // Still nothing. Fall through to the named state, read from
                // fresh evidence — the attempt itself can have moved the
                // registration, and an approval that dropped back to waiting
                // reads differently, and honestly.
                return .didNotPass(
                    Self.obstacle(for: DaemonError.mapping(error), evidence: backgroundItem())
                )
            }
        }
    }

    /// Translates the daemon's readiness report into the step's outcome.
    ///
    /// A report that comes back `neverValidated` or already stale from a call
    /// that just *ran* the check is not a pass and not a named failure either —
    /// Retreat asked for a verdict and did not get one, which is exactly what
    /// ``EnforcementTestObstacle/inconclusive`` is for.
    static func outcome(
        for report: EnforcementReadinessReport,
        asOf now: Date
    ) -> EnforcementTestOutcome {
        guard let refusal = report.activationRefusal(asOf: now) else { return .passed }
        switch refusal {
        case .validationFailed(let failure):
            return .didNotPass(EnforcementTestObstacle(failure))
        case .neverValidated, .validationStale:
            return .didNotPass(.inconclusive)
        }
    }

    /// Translates a failure to *reach* the check.
    ///
    /// A deadline arrives here as its own obstacle rather than folded into
    /// ``EnforcementTestObstacle/inconclusive``: "the check ran and Retreat
    /// can't attribute the result" and "the check never ran because nothing
    /// answered" are different situations with different fixes, and the step
    /// that exists to get things working has to say which one it met. Either
    /// way it is a did-not-pass — silence is never a pass (ADR 0014).
    /// The evidence defaults to narrowing nothing, so a caller that has looked
    /// at nothing says only what the answer itself said.
    static func obstacle(
        for error: DaemonError,
        evidence: BackgroundItemStartupEvidence = .narrowsNothing
    ) -> EnforcementTestObstacle {
        let obstacle: EnforcementTestObstacle =
            switch error {
            case .daemonUnavailable: .daemonUnavailable
            case .daemonDidNotAnswer: .daemonDidNotAnswer
            case .notAuthorized: .daemonNotAuthorized
            default: .inconclusive
            }
        return obstacle.narrowed(by: evidence)
    }
}

extension EnforcementTestObstacle {
    /// One-to-one with ticket 0007's verdict vocabulary. Nothing is collapsed
    /// here: onboarding is where the distinctions get acted on.
    init(_ failure: EnforcementValidationFailure) {
        switch failure {
        case .extensionNotApproved: self = .extensionNotApproved
        case .filterNotArmed: self = .filterNotArmed
        case .connectionNotDropped: self = .connectionNotDropped
        case .networkUnavailable: self = .networkUnavailable
        case .inconclusive: self = .inconclusive
        }
    }
}

/// A stand-in test for previews and for the surfaces that have to be renderable
/// without a daemon.
///
/// It reports what it was told to report and probes nothing — and defaults to
/// ``EnforcementTestObstacle/inconclusive`` rather than to a pass, because a
/// stub that said "proven" would let an unverified path look verified, which is
/// the one thing this whole step exists to prevent (ADR 0014).
struct StubEnforcementTest: EnforcementTesting {
    let outcome: EnforcementTestOutcome

    /// How long the run appears to take, so a preview or a test can hold the
    /// running state still and look at it.
    let duration: Duration

    init(
        outcome: EnforcementTestOutcome = .didNotPass(.inconclusive),
        duration: Duration = .zero
    ) {
        self.outcome = outcome
        self.duration = duration
    }

    func runEnforcementTest() async -> EnforcementTestOutcome {
        if duration != .zero { try? await Task.sleep(for: duration) }
        return outcome
    }
}
