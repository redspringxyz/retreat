import Foundation

/// The answer to "can Retreat enforce a Commitment right now?" (story 25).
enum EnforcementReadiness: Hashable, Sendable {
    /// The real enforcement path was checked and is working.
    case ready
    /// It is not, for a reason Retreat can state.
    case notReady(ActivationRefusalCause)
}

/// A readiness answer together with when it was established.
///
/// The timestamp is load-bearing. Activation is irreversible, so it must rest
/// on evidence Retreat gathered *recently* — an answer from ten minutes ago is
/// a memory, not a check. Anything older than ``maximumAge`` stops permitting
/// confirmation and the flow re-checks.
struct ReadinessResult: Hashable, Sendable {
    /// How long a readiness answer counts as current.
    static let maximumAge: TimeInterval = 120

    let readiness: EnforcementReadiness
    let checkedAt: Date

    var isReady: Bool { readiness == .ready }

    /// A result from the future is not fresh either: the interval is measured
    /// in both directions so a clock change between the check and the confirm
    /// cannot make a stale answer look current.
    func isFresh(asOf now: Date) -> Bool {
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age <= Self.maximumAge
    }

    /// The gate beat 4 sits behind: ready *and* freshly established.
    func permitsConfirmation(asOf now: Date) -> Bool {
        isReady && isFresh(asOf: now)
    }

    /// The refusal this result implies, or `nil` when it is ready.
    var refusal: ActivationRefusal? {
        guard case .notReady(let cause) = readiness else { return nil }
        return ActivationRefusal(cause: cause)
    }
}

/// The seam onto ticket 0007's end-to-end enforcement validation.
///
/// The activation flow asks this before it will show a confirmable preview, and
/// refuses on anything but ``EnforcementReadiness/ready``. Ticket 0007 replaces
/// the stub below with the real probe; nothing else about the flow changes when
/// it does.
///
/// **Cadence the implementation should expect.** The flow calls this once on
/// entering the preview, and again whenever the last answer has aged past
/// ``ReadinessResult/maximumAge`` while the preview or confirm beat is on
/// screen — so at most once every two minutes, and only while the user is
/// actually looking at a beat that depends on it. Ticket 0007's real probe
/// takes a controlled domain through the production path and needs the network,
/// so it should stay cheap enough to bear that, or widen `maximumAge` here
/// rather than caching behind Retreat's back: a cached "ready" would be exactly
/// the stale evidence this type exists to prevent.
protocol EnforcementReadinessChecking: Sendable {
    func checkReadiness() async -> EnforcementReadiness
}

/// A stand-in checker until ticket 0007 lands: it reports what it was told to
/// report and probes nothing.
///
/// It defaults to ``EnforcementReadiness/notReady`` on purpose. Until a real
/// check exists, "Retreat has not proven it can enforce this" is the only
/// truthful answer, and a stub that defaulted to ready would let an
/// unverified path look verified (ui-spec §2, ADR 0014).
struct StubEnforcementReadinessChecker: EnforcementReadinessChecking {
    let readiness: EnforcementReadiness

    init(readiness: EnforcementReadiness = .notReady(.enforcementUnproven)) {
        self.readiness = readiness
    }

    func checkReadiness() async -> EnforcementReadiness { readiness }
}
