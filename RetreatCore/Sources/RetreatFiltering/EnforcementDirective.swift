import Foundation
import RetreatCore

/// What the daemon tells the content filter to enforce right now.
///
/// The daemon is the sole authority for Commitment and Scope state (ADR 0013);
/// the provider holds no opinion and keeps no state of its own across
/// restarts. A directive is a complete replacement, not a delta, so a provider
/// that missed an update converges as soon as it reads the file again.
public struct EnforcementDirective: Hashable, Sendable, Codable {
    /// The Scope to enforce, or `nil` when no Commitment is active.
    ///
    /// `nil` and an empty Scope are the same instruction — enforce nothing —
    /// but they are kept distinct because they mean different things to a
    /// reader deciding whether the daemon has an opinion at all.
    public let scope: Scope?

    /// The ephemeral validation probe Retreat is enforcing to prove the path, or `nil` —
    /// which it is essentially always (ticket 0007).
    ///
    /// Kept beside the Scope rather than inside it, and that separation is the
    /// whole point: the Commitment's Scope is what the user chose and what
    /// every surface renders (ui-spec §9), so a diagnostic domain must never
    /// join it, generate a Scope generation, or survive the check that put it
    /// here.
    public let validation: ValidationProbe?

    /// When the daemon wrote this directive. Diagnostics only: staleness is a
    /// health question (ticket 0006), and nothing here may weaken a Scope
    /// because it looks old.
    public let publishedAt: Date

    /// Omitted by pre-revision daemons. Never order by generation or wall time.
    public let publication: DirectivePublication?

    public init(
        scope: Scope?, validation: ValidationProbe? = nil, publishedAt: Date,
        publication: DirectivePublication? = nil
    ) {
        self.publication = publication
        self.scope = scope
        self.validation = validation
        self.publishedAt = publishedAt
    }

    /// The directive that enforces nothing.
    public static func idle(publishedAt: Date) -> EnforcementDirective {
        EnforcementDirective(scope: nil, publishedAt: publishedAt)
    }

    /// Every domain the provider must drop as of `now`: the Commitment's Scope,
    /// plus a validation probe that has not expired.
    public func enforcedDomains(at now: Date) -> Set<Domain> {
        var domains = scope?.domains ?? []
        if let validation, !validation.hasExpired(at: now) {
            domains.insert(validation.domain)
        }
        return domains
    }

    /// Whether anything is being enforced as of `now`. Drives the provider's
    /// decision to hold nameless flows for a peek window rather than release
    /// them.
    public func isEnforcing(at now: Date) -> Bool {
        !enforcedDomains(at: now).isEmpty
    }

    /// The Scope generation, or 0 when no Commitment is active. A validation
    /// probe deliberately does not mint one: generations belong to the
    /// Commitment and only ever increase within it (ADR 0004).
    public var generation: Int { scope?.generation ?? 0 }
}

/// An ephemeral validation probe the daemon lends the provider so it can prove the real
/// filter path drops a controlled domain (ADR 0014, ticket 0007).
///
/// **Self-expiring on purpose.** The daemon withdraws it as soon as the check
/// finishes, but a daemon that is killed mid-check cannot withdraw anything,
/// and a diagnostic domain the provider went on blocking forever would be an
/// enforcement Retreat never agreed to. The expiry travels *in* the probe, so
/// the provider stops honouring it on its own — no republication, no daemon,
/// no timer.
public struct ValidationProbe: Hashable, Sendable, Codable {
    /// The longest a probe may be lent for. Deliberately short: the check is
    /// two bounded connection attempts, and a window wider than that is a
    /// window in which something else could go wrong.
    public static let maximumDuration: TimeInterval = 20

    /// The controlled domain being proven. Never a Website the user added.
    public let domain: Domain

    /// When the provider must stop honouring this probe, whatever else happens.
    public let expiresAt: Date

    public init(domain: Domain, expiresAt: Date) {
        self.domain = domain
        self.expiresAt = expiresAt
    }

    /// Lends `domain` for `duration`, clamped to ``maximumDuration`` so no
    /// caller can widen the window by asking.
    public init(domain: Domain, lentAt: Date, duration: TimeInterval = maximumDuration) {
        self.init(
            domain: domain,
            expiresAt: lentAt.addingTimeInterval(min(max(0, duration), Self.maximumDuration))
        )
    }

    public func hasExpired(at now: Date) -> Bool { now >= expiresAt }
}

/// A revision spans every write, including idle, extensions and probe removal.
/// The build is the one expected by the daemon. It is not a provider receipt.
public struct DirectivePublication: Hashable, Sendable, Codable {
    public let schema: Int
    public let revision: UInt64
    public let expectedProviderBuild: String?
    public let commitmentID: UUID?
    public let bootID: String?
    public let expiryContinuousSeconds: TimeInterval?
    public let remainingDuration: TimeInterval?
    public let publishedContinuousSeconds: TimeInterval

    public init(
        revision: UInt64, expectedProviderBuild: String? = nil, commitmentID: UUID? = nil,
        bootID: String? = BootClock.bootID, expiryContinuousSeconds: TimeInterval? = nil,
        remainingDuration: TimeInterval? = nil,
        publishedContinuousSeconds: TimeInterval = BootClock.continuousSeconds
    ) {
        self.schema = 1
        self.revision = revision
        self.expectedProviderBuild = expectedProviderBuild
        self.commitmentID = commitmentID
        self.bootID = bootID
        self.expiryContinuousSeconds = expiryContinuousSeconds
        self.remainingDuration = remainingDuration
        self.publishedContinuousSeconds = publishedContinuousSeconds
    }

    /// When a reboot can be established, use the recorded remainder from the
    /// start of this boot until the daemon restores its checkpoint. If a
    /// sandbox cannot read the boot UUID, prefer the continuous deadline
    /// unless the counter itself reveals a reboot.
    func scopeDeadline(bootID currentBoot: String?, now: TimeInterval) -> TimeInterval {
        let remainder = min(max(0, remainingDuration ?? 0), 24 * 3600)
        if now < publishedContinuousSeconds
            || (currentBoot != nil && bootID != nil && currentBoot != bootID)
        {
            return remainder
        }
        return min(expiryContinuousSeconds ?? .infinity, publishedContinuousSeconds + remainder)
    }
}

/// Where the daemon's single serialized writer publishes the directive.
public protocol EnforcementDirectivePublishing: Sendable {
    func publish(_ directive: EnforcementDirective) throws
}

/// Where the provider reads the directive.
public protocol EnforcementDirectiveReading: Sendable {
    /// The current directive, or `nil` when the daemon has never published one.
    func load() throws -> EnforcementDirective?
}
