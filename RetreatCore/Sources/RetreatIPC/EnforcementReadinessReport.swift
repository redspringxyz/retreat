import Foundation
import RetreatCore

/// Observed preference failure. An absent value keeps older responses
/// readable and means no specific cause was reported.
public enum FilterConfigurationFailure: String, Hashable, Sendable, Codable {
    case permissionDenied
    case unavailable
    case disabled
}

/// The daemon's answer to "could a Commitment be started right now?" — what
/// macOS holds for the filter configuration, plus the last end-to-end
/// validation verdict and when it was established (ADR 0014, stories 25–28).
///
/// Both halves are needed and neither is sufficient. An enabled configuration
/// that has never proven anything is a filter Retreat has not seen work; a
/// passing check from an hour ago describes a network path that may have been
/// replaced twice since. Activation is irreversible, so it rests on evidence
/// gathered *recently* and a configuration that is still enabled.
public struct EnforcementReadinessReport: Hashable, Sendable, Codable {
    /// How long a verdict counts as current.
    ///
    /// Matches ticket 0009's `ReadinessResult.maximumAge`, and it has to: the
    /// activation flow re-checks on that window, so a narrower daemon window
    /// would refuse a confirm the user was shown as permitted, for a reason
    /// they never saw.
    public static let maximumValidationAge: TimeInterval = 120

    /// Whether macOS holds an enabled filter configuration naming Retreat's
    /// provider (ADR 0014).
    ///
    /// **This was called `filterIsArmed`, and the name was a claim the value
    /// could not support (issue #88).** An enabled configuration is a
    /// *necessary* condition for flows to reach the provider and nothing more:
    /// `nesessionmanager` starts the filter session after the save returns, and
    /// when it refuses one — because it cannot resolve the provider bundle, for
    /// instance — the configuration stays enabled, the save reports no error,
    /// and nothing filters. Observed 2026-07-26: `filterIsArmed: true` with no
    /// provider process on the Mac at all.
    ///
    /// So: `true` proves a preference is set. It does not prove a provider is
    /// running, and it does not prove a single flow was ever inspected. The
    /// evidence for *that* is ``validation`` — ticket 0007's end-to-end check,
    /// which puts a real connection through the real path — and it is the half
    /// every activation decision rests on.
    public let filterConfigurationIsEnabled: Bool
    public let configurationFailure: FilterConfigurationFailure?

    /// The last end-to-end verdict, or `nil` before a check or after invalidation.
    /// A missing verdict does not say whether the user completed setup.
    public let validation: EnforcementValidation?

    /// When that verdict was established.
    public let validatedAt: Date?

    public init(
        filterConfigurationIsEnabled: Bool = false,
        validation: EnforcementValidation? = nil,
        validatedAt: Date? = nil,
        configurationFailure: FilterConfigurationFailure? = nil
    ) {
        self.filterConfigurationIsEnabled = filterConfigurationIsEnabled && configurationFailure == nil
        self.configurationFailure = configurationFailure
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
            guard filterConfigurationIsEnabled, configurationFailure == nil else { return .validationFailed(.filterNotArmed) }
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
    /// No verdict applies to the current path and filter configuration.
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
