import Foundation
import RetreatCore

/// Every way a daemon request can fail, as a typed value that survives the XPC
/// boundary intact.
///
/// These are refusals, not weakenings: the daemon says no to requests that
/// would break the one-way rule (ADR 0004) or the one-active-Commitment rule
/// (ADR 0006), and it never offers a "force" variant.
public enum DaemonError: Error, Hashable, Sendable, Codable {
    /// A Commitment is already active, so a second one cannot start
    /// (ADR 0006). Carries the active Commitment so the caller can route the
    /// user straight into strengthening it instead (story 30) — this is a
    /// routing signal, not a wall.
    case commitmentAlreadyActive(active: ActiveCommitmentStatus)

    /// Strengthening or extension was requested while no Commitment is active.
    case noActiveCommitment

    /// The selection resolved to no Websites at all, so there is nothing to
    /// make unavailable. Refused rather than activating an empty Commitment
    /// that would claim protection it does not provide.
    case scopeResolvedEmpty

    /// Every Website offered is already in Scope; the request would mint a new
    /// Scope generation identical to the current one (ADR 0004's strict-
    /// superset rule). The caller tells the user instead.
    case strengtheningAddsNoWebsites

    /// The proposed End Time is not later than the current projection. A
    /// Commitment can only become stricter (story 32).
    case extensionDoesNotStrengthen(currentEndTime: ProjectedEndTime)

    /// The proposed End Time lands after original activation + 24h. Every
    /// extension is checked against that fixed boundary, never against the
    /// latest extension (ADR 0004, stories 39–40).
    case extensionExceedsActivationBoundary(latestPermittedEndTime: Date)

    /// Retreat has not proven, recently, that it can enforce a Commitment
    /// through the network path in front of this Mac, so it will not accept one
    /// (ADR 0014, stories 26 and 28).
    ///
    /// A refusal, not a warning: ui-spec §8 has no proceed-anyway path, and
    /// this case carries no field that could offer one. It carries the cause so
    /// the refusal can name it.
    case enforcementNotValidated(ActivationValidationRefusal)

    /// The request could not be decoded. Refused rather than guessed at.
    case malformedRequest(detail: String)

    /// The code-signing requirement could not be established for the
    /// connection, so neither end will talk over it. Hardening this check — the
    /// exact designated requirement and the authenticated-transport rules —
    /// belongs to the privileged-topology decision in issue #8.
    case notAuthorized

    /// The daemon could not be reached: not installed, not approved, or the
    /// connection was interrupted. Client-side only.
    case daemonUnavailable(detail: String)

    /// The request was accepted by the Mach service and no answer came back
    /// within the call's deadline (``DaemonCallDeadlines``). Client-side only,
    /// and distinct from ``daemonUnavailable(detail:)``: nothing refused this
    /// request and nothing failed it — it was never answered, which is the shape
    /// a registered-but-unspawnable daemon takes (issue #76).
    ///
    /// **No answer, not a verdict.** Retreat did not decide anything here, so
    /// this case carries no permission and no state; every caller treats it the
    /// way it treats a daemon it could not reach, which refuses.
    case daemonDidNotAnswer(afterSeconds: Double)

    /// An unexpected failure inside the daemon. Carries a short, non-personal
    /// detail string; diagnostics must never become a user-activity record
    /// (ADR 0011, story 85).
    case internalFailure(detail: String)

    /// Whether the app should route this refusal into the strengthen flow
    /// rather than showing an error (story 30, ui-spec §8).
    public var routesToStrengthening: Bool {
        if case .commitmentAlreadyActive = self { return true }
        return false
    }
}

extension DaemonError {
    /// The error domain used when this value crosses XPC as an `NSError`.
    public static let errorDomain = "com.redspring.Retreat.DaemonError"

    /// The `userInfo` key holding the JSON encoding of this value.
    public static let payloadUserInfoKey = "RetreatDaemonErrorPayload"

    /// Wraps this value in an `NSError` so it can travel through an XPC reply
    /// block, keeping the full typed payload in `userInfo`.
    public var asNSError: NSError {
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: diagnosticDescription
        ]
        if let payload = try? DaemonWireCoding.encode(self) {
            userInfo[Self.payloadUserInfoKey] = payload
        }
        // The typed value in `userInfo` is the payload that matters; the code is
        // deliberately uniform so there is no second, drifting representation of
        // the same case list.
        return NSError(domain: Self.errorDomain, code: 1, userInfo: userInfo)
    }

    /// Recovers the typed value from an `NSError` produced by ``asNSError``.
    /// Returns `nil` for unrelated errors (an XPC transport failure, say).
    public init?(nsError: NSError) {
        guard nsError.domain == Self.errorDomain,
            let payload = nsError.userInfo[Self.payloadUserInfoKey] as? Data,
            let decoded = try? DaemonWireCoding.decode(DaemonError.self, from: payload)
        else { return nil }
        self = decoded
    }

    /// Maps any error coming back from a daemon call into a ``DaemonError``,
    /// so callers never have to inspect raw XPC failures.
    public static func mapping(_ error: any Error) -> DaemonError {
        if let daemonError = error as? DaemonError { return daemonError }
        let nsError = error as NSError
        if let decoded = DaemonError(nsError: nsError) { return decoded }
        if nsError.domain == NSCocoaErrorDomain || nsError.domain == "NSXPCConnectionErrorDomain" {
            return .daemonUnavailable(detail: nsError.localizedDescription)
        }
        return .internalFailure(detail: nsError.localizedDescription)
    }

    /// Developer-facing text for logs and `NSLocalizedDescription`. User-facing
    /// copy is the UI's job (ui-spec §3); these strings still use canonical
    /// terms so no rejected synonym can leak into a diagnostic.
    public var diagnosticDescription: String {
        switch self {
        case .commitmentAlreadyActive:
            "A Commitment is already active; strengthen it instead of starting another."
        case .noActiveCommitment:
            "No Commitment is active."
        case .scopeResolvedEmpty:
            "The selection resolved to an empty Scope."
        case .strengtheningAddsNoWebsites:
            "Every Website offered is already in Scope."
        case .extensionDoesNotStrengthen:
            "The proposed End Time is not later than the current projected End Time."
        case .extensionExceedsActivationBoundary(let latest):
            "The proposed End Time is past the 24-hour boundary from activation (\(latest))."
        case .enforcementNotValidated(let refusal):
            refusal.diagnosticDescription
        case .malformedRequest(let detail):
            "The daemon could not decode the request: \(detail)"
        case .notAuthorized:
            "The connection's code-signing requirement could not be established."
        case .daemonUnavailable(let detail):
            "The Retreat daemon is unavailable: \(detail)"
        case .daemonDidNotAnswer(let seconds):
            "The Retreat daemon did not answer within \(seconds) seconds."
        case .internalFailure(let detail):
            "The Retreat daemon reported an internal failure: \(detail)"
        }
    }
}
