import Foundation

/// Whether the content filter configuration is enabled.
///
/// "Disarmed" is a real requirement, not an optimisation: issue #15 asks for
/// zero filter callbacks and statistical equivalence to a clean pre-install
/// machine while the filter is installed but disarmed.
public enum FilterArmingState: Hashable, Sendable {
    case armed
    case disarmed
}

/// ADR 0014, as a total function.
///
/// The filter stays *installed and authorized* at all times — that is what
/// costs a human trip to System Settings — and only its configuration is
/// enabled and disabled. Two things arm it, and either alone is enough:
///
/// - **A Commitment is active.** Non-negotiable, and independent of every user
///   interface process: quit, force-quit, logout and restart cannot weaken
///   enforcement (ADR 0013, stories 55 and 59).
/// - **A Retreat user interface is running.** So the filter is already armed
///   and validated by the time someone reaches for the activation control
///   (story 53), rather than being armed for the first time under time
///   pressure.
/// - **An end-to-end enforcement validation is running.** ADR 0014's sentence
///   is "opening Retreat arms *and validates* the filter" — the two go
///   together, and a check run against a disarmed filter could only ever
///   report that the filter is disarmed. Without this the product deadlocks:
///   the filter arms for a Commitment, a Commitment needs a passing check, and
///   a passing check needs an armed filter. This is the condition that breaks
///   the ring, and it does so in the safe direction — arming enforces more,
///   never less.
///
/// Quitting an idle Retreat disarms (story 54). Expiry does *not* disarm on its
/// own — it removes the Commitment as a reason, and the ordinary rule then
/// decides — which is how "the enforcement service **may** disarm the filter
/// after the Commitment expires" is honoured without a special case.
public enum FilterArmingPolicy: Sendable {
    /// Everything the decision depends on.
    public struct Conditions: Hashable, Sendable {
        /// Whether at least one Retreat presentation process is running.
        public var userInterfaceIsRunning: Bool

        /// Whether a Commitment is active.
        public var commitmentIsActive: Bool

        /// Whether ticket 0007's end-to-end check is in flight.
        ///
        /// Bounded by construction: it is true only while a validation probe is
        /// lent, which is at most ``ValidationProbe/maximumDuration``.
        public var enforcementValidationIsRunning: Bool

        public init(
            userInterfaceIsRunning: Bool = false,
            commitmentIsActive: Bool = false,
            enforcementValidationIsRunning: Bool = false
        ) {
            self.userInterfaceIsRunning = userInterfaceIsRunning
            self.commitmentIsActive = commitmentIsActive
            self.enforcementValidationIsRunning = enforcementValidationIsRunning
        }
    }

    public static func state(for conditions: Conditions) -> FilterArmingState {
        conditions.commitmentIsActive
            || conditions.userInterfaceIsRunning
            || conditions.enforcementValidationIsRunning
            ? .armed : .disarmed
    }
}

/// The one thing the XPC surface may ask of the arming coordinator: run the
/// arming decision again, now.
///
/// A protocol rather than the coordinator itself so ``DaemonXPCService`` can be
/// tested against a recorder, and so the wire surface holds exactly this
/// capability — not the directive publisher, not the probe lender.
public protocol FilterArmingReapplying: Sendable {
    /// Re-evaluates ``FilterArmingPolicy`` and applies the answer. Idempotent;
    /// asserts nothing about the outcome.
    func reapplyArming() async
}

/// The filter configuration the daemon arms and disarms.
///
/// A protocol because the concrete implementation talks to `NEFilterManager`,
/// which cannot run in a test — it needs a signed, approved system extension
/// and a human at System Settings.
public protocol FilterConfiguring: Sendable {
    /// Brings the filter configuration to `state`. Must be idempotent: the
    /// coordinator calls it whenever the desired state changes, and a retry
    /// after a failure must not be a different operation from the first
    /// attempt.
    func apply(_ state: FilterArmingState) async throws

    /// What the system says the filter configuration *is*, as opposed to what
    /// the daemon last asked for.
    ///
    /// Ticket 0007's pre-flight reads this before it puts anything on the wire,
    /// so "your privileged components aren't approved yet" and "the filter
    /// isn't armed" are answered offline (ADR 0017) and named honestly
    /// (ui-spec §6 step 3) rather than showing up as a mysterious connection
    /// failure.
    func inspect() async throws -> FilterPathReadiness

    /// Preference changes can originate in System Settings or our own saves.
    func changes() -> AsyncStream<Void>
}

extension FilterConfiguring {
    public func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

public enum FilterConfigurationError: Error, Sendable {
    case permissionDenied
}
