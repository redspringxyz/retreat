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

    /// When the daemon wrote this directive. Diagnostics only: staleness is a
    /// health question (ticket 0006), and nothing here may weaken a Scope
    /// because it looks old.
    public let publishedAt: Date

    public init(scope: Scope?, publishedAt: Date) {
        self.scope = scope
        self.publishedAt = publishedAt
    }

    /// The directive that enforces nothing.
    public static func idle(publishedAt: Date) -> EnforcementDirective {
        EnforcementDirective(scope: nil, publishedAt: publishedAt)
    }

    /// Whether any domain is in Scope. Drives the provider's decision to hold
    /// nameless flows for a peek window rather than release them.
    public var isEnforcing: Bool {
        guard let scope else { return false }
        return !scope.domains.isEmpty
    }

    /// The Scope generation, or 0 when nothing is being enforced. Generations
    /// only ever increase within a Commitment (ADR 0004).
    public var generation: Int { scope?.generation ?? 0 }
}

/// Where the daemon publishes the directive.
///
/// Synchronous on purpose. ``CommitmentAuthority`` announces a state change to
/// its observers *inside* the same actor call that made it, so a synchronous
/// publisher puts the new Scope in place before `activate` or `strengthen`
/// returns to the client — which is what story 52 needs from this side of the
/// seam.
public protocol EnforcementDirectivePublishing: Sendable {
    func publish(_ directive: EnforcementDirective) throws
}

/// Where the provider reads the directive.
public protocol EnforcementDirectiveReading: Sendable {
    /// The current directive, or `nil` when the daemon has never published one.
    func load() throws -> EnforcementDirective?
}
