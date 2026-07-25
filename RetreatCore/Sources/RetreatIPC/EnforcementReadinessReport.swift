import Foundation
import RetreatCore

/// The daemon's answer to "could a Commitment be started right now?" — the
/// arming state, plus the last end-to-end validation verdict and when it was
/// established (ADR 0014, stories 25–28).
///
/// Both halves are needed and neither is sufficient. An armed filter that has
/// never proven anything is a filter Retreat has not seen work; a passing check
/// from an hour ago describes a network path that may have been replaced twice
/// since. Activation is irreversible, so it rests on evidence gathered
/// *recently* through the path in front of the Mac *now*.
public struct EnforcementReadinessReport: Hashable, Sendable, Codable {
    /// How long a verdict counts as current.
    ///
    /// Matches ticket 0009's `ReadinessResult.maximumAge`, and it has to: the
    /// activation flow re-checks on that window, so a narrower daemon window
    /// would refuse a confirm the user was shown as permitted, for a reason
    /// they never saw.
    public static let maximumValidationAge: TimeInterval = 120

    /// Whether the filter configuration is enabled, so flows reach the provider
    /// at all (ADR 0014).
    public let filterIsArmed: Bool

    /// The last end-to-end validation verdict, or `nil` when none has ever run.
    public let validation: EnforcementValidation?

    /// When that verdict was established.
    public let validatedAt: Date?

    public init(
        filterIsArmed: Bool = false,
        validation: EnforcementValidation? = nil,
        validatedAt: Date? = nil
    ) {
        self.filterIsArmed = filterIsArmed
        self.validation = validation
        self.validatedAt = validatedAt
    }

    /// Whether the last verdict is recent enough to act on.
    ///
    /// Measured in both directions: a verdict stamped in the future is not
    /// fresh either, so a clock change between the check and the confirm cannot
    /// make a stale answer look current.
    public func isFresh(asOf now: Date) -> Bool {
        guard let validatedAt else { return false }
        let age = now.timeIntervalSince(validatedAt)
        return age >= 0 && age <= Self.maximumValidationAge
    }

    /// The gate story 26 puts in front of every activation.
    public func permitsActivation(asOf now: Date) -> Bool {
        activationRefusal(asOf: now) == nil
    }

    /// Why activation is refused, or `nil` when it is permitted.
    ///
    /// A *failed* check is reported as the failure even once it has aged out.
    /// Replacing a named cause with "your check is old" would swap a real
    /// explanation for a procedural one at exactly the moment ui-spec §6 asks
    /// Retreat to name the likely cause.
    public func activationRefusal(asOf now: Date) -> ActivationValidationRefusal? {
        switch validation {
        case .none:
            return .neverValidated
        case .failed(let failure):
            return .validationFailed(failure)
        case .passed:
            guard let validatedAt else { return .neverValidated }
            guard isFresh(asOf: now) else { return .validationStale(validatedAt: validatedAt) }
            return nil
        }
    }
}

/// Why the daemon would not start a Commitment on enforcement grounds.
///
/// Separate from the validation verdict because "we checked and it failed" and
/// "we have not checked recently enough" are different things to say to a
/// person, and ui-spec §8 refuses in both cases rather than warning in either.
public enum ActivationValidationRefusal: Hashable, Sendable, Codable {
    /// No end-to-end validation has ever run on this daemon.
    case neverValidated

    /// The last verdict passed, but too long ago to act on.
    case validationStale(validatedAt: Date)

    /// The last verdict did not pass, for this reason.
    case validationFailed(EnforcementValidationFailure)

    /// The failure to show, when there is one to name.
    public var failure: EnforcementValidationFailure? {
        guard case .validationFailed(let failure) = self else { return nil }
        return failure
    }

    /// Developer-facing text for logs. User-facing copy is the UI's job
    /// (ui-spec §3); this still uses canonical terms so no rejected synonym can
    /// leak into a diagnostic.
    public var diagnosticDescription: String {
        switch self {
        case .neverValidated:
            "Retreat has not run its end-to-end enforcement validation."
        case .validationStale(let validatedAt):
            "The last enforcement validation is too old to act on (\(validatedAt))."
        case .validationFailed(let failure):
            "The end-to-end enforcement validation did not pass: \(failure.rawValue)."
        }
    }
}
