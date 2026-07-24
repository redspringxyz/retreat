import Foundation

/// Whether Retreat can currently verify that a Commitment's full Scope is
/// being enforced.
public enum CommitmentHealth: String, Hashable, Sendable, Codable {
    /// Full enforcement of the Scope is verified.
    case healthy
    /// Retreat cannot verify that the full Scope is being enforced. Degraded
    /// is a truthful-status state, not an off state: enforcement of whatever
    /// can be enforced continues, and recovery keeps being attempted until
    /// the End Time.
    case degraded
}

/// A chosen or extended Commitment duration: strictly positive and at most
/// 24 hours (ADR 0004's v1 cap on a single choice; the overall cap across
/// extensions is enforced by ``ActivationBoundary``).
public struct CommitmentDuration: Hashable, Sendable, Comparable {
    /// 24 hours — the longest duration a v1 Commitment can be given at
    /// activation, and the width of the extension boundary.
    public static let maximumSeconds: TimeInterval = 24 * 60 * 60

    public let seconds: TimeInterval

    /// Returns `nil` unless `0 < seconds <= 24h`.
    public init?(seconds: TimeInterval) {
        guard seconds > 0, seconds <= Self.maximumSeconds else { return nil }
        self.seconds = seconds
    }

    public static func minutes(_ minutes: Double) -> CommitmentDuration? {
        CommitmentDuration(seconds: minutes * 60)
    }

    public static func hours(_ hours: Double) -> CommitmentDuration? {
        CommitmentDuration(seconds: hours * 60 * 60)
    }

    public static func < (lhs: CommitmentDuration, rhs: CommitmentDuration) -> Bool {
        lhs.seconds < rhs.seconds
    }
}

extension CommitmentDuration: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(TimeInterval.self)
        guard let duration = CommitmentDuration(seconds: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "CommitmentDuration must be in (0, 24h]; got \(raw)"
            )
        }
        self = duration
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(seconds)
    }
}

/// The End Time of a Commitment, kept as its own type to make explicit that
/// **End Time is a projection**, not a promise: it is derived from the
/// remaining duration at some instant, and it can move later after the Mac is
/// powered off because powered-off time does not consume remaining duration.
/// The remaining duration is the firm number; this date is its current
/// calendar rendering.
public struct ProjectedEndTime: Hashable, Sendable, Codable, Comparable {
    public let date: Date

    public init(date: Date) {
        self.date = date
    }

    /// Projects the End Time as seen from `instant` with `remainingDuration`
    /// seconds left to consume.
    public init(projectingFrom instant: Date, remainingDuration: TimeInterval) {
        self.date = instant.addingTimeInterval(remainingDuration)
    }

    public static func < (lhs: ProjectedEndTime, rhs: ProjectedEndTime) -> Bool {
        lhs.date < rhs.date
    }
}

/// The fixed 24-hour cap anchored to the original activation instant
/// (ADR 0004, stories 39–40).
///
/// Every extension is checked against this one boundary — never against the
/// latest extension — so repeated extensions cannot turn a v1 Commitment into
/// a multi-day one.
public struct ActivationBoundary: Hashable, Sendable, Codable {
    /// The original activation instant. Extensions never move it.
    public let activatedAt: Date

    public init(activatedAt: Date) {
        self.activatedAt = activatedAt
    }

    /// The latest End Time any extension may project: original activation
    /// plus 24 hours.
    public var latestPermittedEndTime: Date {
        activatedAt.addingTimeInterval(CommitmentDuration.maximumSeconds)
    }

    /// Whether a projected End Time is within the boundary.
    public func permits(_ endTime: ProjectedEndTime) -> Bool {
        endTime.date <= latestPermittedEndTime
    }

    /// Judges a proposed extension of the projected End Time. Extensions are
    /// strengthening-only: the proposal must be strictly later than the
    /// current projection, and must stay within the original 24-hour
    /// boundary.
    public func rulingForExtension(
        from current: ProjectedEndTime,
        to proposed: ProjectedEndTime
    ) -> ExtensionRuling {
        guard proposed > current else {
            return .doesNotStrengthen
        }
        guard permits(proposed) else {
            return .exceedsOriginalBoundary(latestPermittedEndTime: latestPermittedEndTime)
        }
        return .permitted
    }

    /// How many additional seconds of End Time remain available beyond the
    /// current projection, clamped at zero when the projection already sits
    /// at (or past) the boundary.
    public func maximumExtension(beyond current: ProjectedEndTime) -> TimeInterval {
        max(0, latestPermittedEndTime.timeIntervalSince(current.date))
    }
}

/// The outcome of checking a proposed End Time extension against the
/// ``ActivationBoundary``.
public enum ExtensionRuling: Hashable, Sendable {
    case permitted
    /// The proposal lands after original activation + 24h; the associated
    /// value is the latest End Time that would be permitted.
    case exceedsOriginalBoundary(latestPermittedEndTime: Date)
    /// The proposal is not later than the current projection — a Commitment
    /// can only become stricter, never shorter.
    case doesNotStrengthen
}

/// A deliberately activated period during which Retreat keeps the Scope's
/// Websites unavailable. Once active, a Commitment can only be made stricter,
/// and Retreat permits only one active Commitment at a time (ADR 0004, 0006).
///
/// This type is the shared data shape and invariant home. Duration
/// *accounting* — what consumes `remainingDuration`, sleep/power-off rules,
/// clock-change resistance — is the timing engine's job (ticket 0004), and
/// activation authority lives in the daemon (ticket 0003).
public struct Commitment: Hashable, Sendable, Codable {
    /// The original activation instant. The 24-hour extension boundary is
    /// anchored here forever.
    public let activatedAt: Date

    /// The current Scope generation. Grows only through
    /// ``strengthen(byAdding:)`` / ``strengthen(byResolving:from:)``.
    public private(set) var scope: Scope

    /// Seconds of running time left before expiry. Owned and decremented by
    /// the timing engine while macOS is running (including sleep); powered-off
    /// time does not consume it. Never negative; zero means expired.
    public var remainingDuration: TimeInterval

    public var health: CommitmentHealth

    public init(
        activatedAt: Date,
        duration: CommitmentDuration,
        scope: Scope,
        health: CommitmentHealth = .healthy
    ) {
        self.activatedAt = activatedAt
        self.scope = scope
        self.remainingDuration = duration.seconds
        self.health = health
    }

    /// The original 24-hour boundary for this Commitment.
    public var boundary: ActivationBoundary {
        ActivationBoundary(activatedAt: activatedAt)
    }

    /// The End Time as projected from `now`. A projection only — see
    /// ``ProjectedEndTime``.
    public func projectedEndTime(asOf now: Date) -> ProjectedEndTime {
        ProjectedEndTime(projectingFrom: now, remainingDuration: remainingDuration)
    }

    /// Strengthens the Scope in place, minting the next generation.
    public mutating func strengthen(byAdding domains: Set<Domain>) throws {
        scope = try scope.strengthened(byAdding: domains)
    }

    /// Strengthens by resolving a selection at this moment (story 37).
    public mutating func strengthen(
        byResolving selection: CommitmentSelection,
        from websites: some Sequence<Website>
    ) throws {
        scope = try scope.strengthened(byResolving: selection, from: websites)
    }
}
