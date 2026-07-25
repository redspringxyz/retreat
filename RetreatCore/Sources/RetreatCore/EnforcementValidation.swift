import Foundation

/// The verdict of Retreat's end-to-end enforcement validation: did the *real*
/// filter path drop a controlled domain, right now, through the network path
/// in front of this Mac (ADR 0014, stories 25–28, 74)?
///
/// Two values, because there is no third honest one. A check that could not run
/// is not a weak pass, and a check Retreat could not interpret is not a warning
/// the user may click through — ui-spec §8 refuses activation on anything but a
/// pass, and §2 says status language reflects evidence rather than optimism.
public enum EnforcementValidation: Hashable, Sendable, Codable {
    /// The controlled domain was dropped, and a control connection proved the
    /// network was carrying traffic at the time.
    case passed

    /// It was not, for a reason Retreat can name.
    case failed(EnforcementValidationFailure)

    public var didPass: Bool { self == .passed }

    /// Why the check did not pass, or `nil` when it did.
    public var failure: EnforcementValidationFailure? {
        guard case .failed(let failure) = self else { return nil }
        return failure
    }
}

/// Why an end-to-end enforcement validation did not pass.
///
/// Each case is mapped from evidence Retreat actually gathered, so the UI can
/// "name the likely cause when known" (ui-spec §6 step 3) without guessing.
/// ``inconclusive`` is the honest residue: it exists so the other five never
/// have to be stretched over a result that does not support them.
public enum EnforcementValidationFailure: String, Hashable, Sendable, Codable, CaseIterable {
    /// The filter system extension is not approved in System Settings, so
    /// there is nothing on the path to drop anything.
    case extensionNotApproved

    /// The extension is approved but the filter configuration is not enabled,
    /// so no flow reaches the provider (ADR 0014's arming).
    case filterNotArmed

    /// The controlled domain answered anyway. The filter is on the path and did
    /// not drop it — the one failure that says the *mechanism* is wrong rather
    /// than absent.
    case connectionNotDropped

    /// Neither the controlled domain nor the control host could be reached, so
    /// "nothing got through" is equally explained by a filter that works and a
    /// network that is down. **This is not a pass.**
    case networkUnavailable

    /// Something answered in the controlled host's place, the ephemeral validation probe
    /// could not be put in front of the provider, or the check could not be
    /// completed. Retreat cannot attribute the result and says so.
    case inconclusive
}
