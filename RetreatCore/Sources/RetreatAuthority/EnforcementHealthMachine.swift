import Foundation
import RetreatCore

/// A crossing of the health boundary, and the only thing worth telling a person
/// about.
///
/// Ticket 0011 turns ``enteredDegraded(_:)`` into the single system
/// notification ADR 0018 permits. It is emitted on the *crossing*, never on the
/// failures that follow it, which is why the retry loop can hammer away without
/// producing a second alert.
public enum EnforcementHealthEvent: Hashable, Sendable {
    case enteredDegraded(DegradedReason)
    case returnedToHealthy
}

/// ADR 0018's health machine: `healthy ⇄ degraded`, with the one rule that
/// makes the state honest — Retreat leaves Degraded only on evidence.
///
/// ```text
///                       degrade(reason)
///          ┌──────────────────────────────────────┐
///          │                                      ▼
///     ┌─────────┐                          ┌──────────────────┐
///     │ healthy │                          │ degraded(reason) │
///     └─────────┘ ◀──────────────────────  └──────────────────┘
///          ▲       recordVerification(.verified)  │  ▲
///          │                                      │  │ degrade — reason
///          │ confirmRestored()                    │  └─ updated, silent
///     ┌────────────┐                              │
///     │ restoring  │ ─────────────────────────────┘
///     └────────────┘        degrade(reason)
/// ```
///
/// `restoring` is where a daemon that has just started sits until it has put
/// the Scope back in force. It reports Degraded, because Retreat may not claim
/// protection it has not established — but reaching healthy from it announces
/// nothing, because a restart is not a failure and nobody should be notified
/// about one.
public struct EnforcementHealthMachine: Sendable {
    public enum Phase: Hashable, Sendable {
        /// The daemon has state to restore and has not yet confirmed the Scope
        /// is in force.
        case restoring
        /// Full enforcement of the Scope is verified.
        case healthy
        /// Retreat cannot verify full enforcement, for this reason.
        case degraded(DegradedReason)
    }

    public private(set) var phase: Phase

    public init(phase: Phase = .healthy) {
        self.phase = phase
    }

    /// What surfaces are told.
    ///
    /// `restoring` reads as ``DegradedReason/recoveringFromCorruption``: from
    /// outside, "Retreat is recovering its Commitment state" is exactly what is
    /// happening, whether the cause was a damaged record or an ordinary
    /// restart. In practice no client sees it — the daemon does not answer XPC
    /// until restoration has settled — but a status composed during it can
    /// never say healthy, which is the property that matters.
    public var status: EnforcementHealthStatus {
        switch phase {
        case .restoring: .degraded(.recoveringFromCorruption)
        case .healthy: .healthy
        case .degraded(let reason): .degraded(reason)
        }
    }

    /// Records that some part of the enforcement path failed.
    ///
    /// - Returns: the one transition event when this call crossed into
    ///   Degraded, and `nil` when the machine was already there — including
    ///   when the *reason* changes. The stated reason is updated to the latest
    ///   cause, because a Commitment that started out repairing corruption and
    ///   is now failing revalidation should say the true thing; but the person
    ///   has already been told once, and ADR 0018 permits exactly one telling.
    @discardableResult
    public mutating func degrade(_ reason: DegradedReason) -> EnforcementHealthEvent? {
        if case .degraded = phase {
            phase = .degraded(reason)
            return nil
        }
        phase = .degraded(reason)
        return .enteredDegraded(reason)
    }

    /// Records the verdict of an end-to-end enforcement check (ticket 0007).
    ///
    /// This is the *only* way back to healthy from Degraded. A repair that
    /// merely rewrote a file, a path change that merely settled, a retry that
    /// merely did not throw — none of them is evidence that the Scope is
    /// enforced, and none of them may flip the status (story 73, ui-spec §11).
    @discardableResult
    public mutating func recordVerification(
        _ verification: EnforcementVerification
    ) -> EnforcementHealthEvent? {
        switch verification {
        case .verified:
            guard case .degraded = phase else {
                // Verification that passes while already healthy is the normal
                // case after a path change, and it is silent: no proactive VPN
                // warnings while things verify fine (ui-spec §11).
                phase = .healthy
                return nil
            }
            phase = .healthy
            return .returnedToHealthy
        case .unverified(let reason):
            return degrade(reason)
        }
    }

    /// Records that the daemon put the recovered Scope back in force.
    ///
    /// Only moves a `restoring` machine to healthy. It cannot heal a Degraded
    /// one: once Retreat has admitted it cannot verify enforcement, only
    /// verification takes that back.
    @discardableResult
    public mutating func confirmRestored() -> EnforcementHealthEvent? {
        guard case .restoring = phase else { return nil }
        phase = .healthy
        return nil
    }
}

/// The verdict of an end-to-end enforcement check.
public enum EnforcementVerification: Hashable, Sendable {
    /// The full Scope was confirmed enforced through the current network path.
    case verified
    /// It was not, for a reason Retreat can state.
    case unverified(DegradedReason)
}

/// The daemon's seam onto ticket 0007's end-to-end validation probe.
///
/// The health machine consults it in exactly two places: when deciding whether
/// a Degraded Commitment may return to healthy, and after a material network
/// path change. It is never consulted to *enter* Degraded — failures announce
/// themselves — so a slow or unavailable probe can only ever leave Retreat
/// telling the truth for longer, never claiming more than it has established.
///
/// **Cadence the implementation should expect.** Once per material path change,
/// and once per recovery retry while Degraded — which
/// ``RecoveryBackoff/daemon`` spaces from five seconds out to five minutes. It
/// runs inside a Commitment that may last 24 hours, so it must not accumulate
/// state or cost.
public protocol EnforcementVerifying: Sendable {
    /// Checks whether `scope` is actually enforced through the current network
    /// path. `nil` asks whether enforcement is working at all, with no active
    /// Commitment to check against.
    func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification
}

/// A stand-in verifier until ticket 0007 lands: it probes nothing and reports
/// what it was told to report.
///
/// It defaults to ``EnforcementVerification/unverified(_:)`` on purpose, for
/// the same reason ticket 0009's readiness stub defaults to "not proven": until
/// a real check exists, "Retreat has not confirmed this" is the only truthful
/// answer, and a stub that verified everything would let a Degraded Commitment
/// flip back to healthy on no evidence at all. The cost of the honest default
/// is that a daemon which has entered Degraded stays there until 0007 lands —
/// which is the safe direction, since Degraded never weakens enforcement.
public struct UnprovenEnforcementVerifier: EnforcementVerifying {
    let verification: EnforcementVerification

    public init(verification: EnforcementVerification = .unverified(.pathUnverified)) {
        self.verification = verification
    }

    public func verifyEnforcement(of scope: Scope?) async -> EnforcementVerification {
        verification
    }
}

/// How often a Degraded Commitment retries recovery.
///
/// Geometric with a ceiling, because the two failure shapes want different
/// things. A transient one — a file locked by a backup, an interface still
/// settling after a VPN came up — heals in seconds, so the first retries come
/// fast. A persistent one lasts as long as the Commitment does, and retrying it
/// every five seconds for 24 hours would burn power to learn nothing, so the
/// interval opens out to a steady five minutes. Retries never stop before the
/// End Time (story 72): the ceiling is there to make continuing cheap, not to
/// give up.
public struct RecoveryBackoff: Hashable, Sendable {
    public let initialDelay: TimeInterval
    public let multiplier: Double
    public let maximumDelay: TimeInterval

    public init(initialDelay: TimeInterval, multiplier: Double, maximumDelay: TimeInterval) {
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maximumDelay = maximumDelay
    }

    /// The daemon's schedule: 5s, 10s, 20s … capped at 5 minutes.
    public static let daemon = RecoveryBackoff(
        initialDelay: 5, multiplier: 2, maximumDelay: 300)

    /// The delay before attempt number `attempt`, counting from one.
    ///
    /// Multiplied step by step and clamped as soon as it reaches the ceiling,
    /// rather than raised to a power: a 24-hour Commitment produces enough
    /// attempts that `pow` would overflow to infinity, and a delay computed by
    /// repeated multiplication lands exactly on the ceiling instead of a
    /// rounding error away from it.
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        var delay = initialDelay
        for _ in 0..<max(0, attempt - 1) {
            if delay >= maximumDelay { return maximumDelay }
            delay *= multiplier
        }
        return min(delay, maximumDelay)
    }
}
