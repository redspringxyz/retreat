import Foundation
import Security

/// A code-signing requirement applied to an XPC connection, so neither end
/// talks to an unverified peer.
///
/// **This is a seam, not the finished check.** The exact authenticated
/// transport for the privileged daemon — the designated requirement text,
/// how the team identifier is pinned, what happens on a signing-identity
/// change, and how an unsigned development build is treated — is owned by the
/// privileged-topology decision in **issue #8**. What exists here is the
/// mechanism (both ends call `setCodeSigningRequirement`) and a provisional
/// requirement string, so hardening is a change of *text* rather than a change
/// of architecture.
public struct CodeSigningRequirement: Hashable, Sendable {
    /// Requirement-language text, as accepted by
    /// `NSXPCConnection.setCodeSigningRequirement(_:)`.
    public let text: String

    public init(text: String) {
        self.text = text
    }

    /// Whether the Security framework can parse this as a requirement.
    ///
    /// Checked before a connection is guarded with it, so a malformed
    /// requirement is a loud refusal (``DaemonError/notAuthorized``) instead of
    /// a quietly ineffective check. It says nothing about whether any given
    /// peer *satisfies* the requirement — that judgement is the system's.
    public var isWellFormed: Bool {
        var parsed: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &parsed) == errSecSuccess
    }

    /// The Developer ID team that signs official builds.
    ///
    /// Hardcoded provisionally so both ends have *something* to pin. Sourcing
    /// it from the running binary's own signature — and deciding what an
    /// unsigned or differently-signed peer means — belongs to issue #8, with
    /// the signing pipeline in ticket 0016. Forks sign with their own identity
    /// (story 95), so this constant is not a control over modified builds.
    public static let officialTeamIdentifier = "TJ3XUYKKCF"

    /// The provisional requirement Retreat's own components demand of each
    /// other in production.
    public static let official = retreatComponent(teamIdentifier: officialTeamIdentifier)

    /// Provisional requirement for Retreat's own signed components: notarized
    /// Apple-anchored code, signed by Retreat's team, with an identifier under
    /// the app's bundle identifier.
    ///
    /// - Parameters:
    ///   - teamIdentifier: the Developer ID team that signs official builds.
    ///   - identifierPrefix: the bundle-identifier prefix components must share.
    public static func retreatComponent(
        teamIdentifier: String,
        identifierPrefix: String = RetreatDaemonService.appBundleIdentifier
    ) -> CodeSigningRequirement {
        CodeSigningRequirement(
            text: """
                anchor apple generic \
                and certificate leaf[subject.OU] = "\(teamIdentifier)" \
                and identifier "\(identifierPrefix)*"
                """
        )
    }
}

extension NSXPCConnection {
    /// Applies a requirement to this connection, if one is configured, and
    /// reports whether the connection is now guarded as asked.
    ///
    /// Passing `nil` deliberately skips the check for the local development
    /// loop (`Scripts/dev-daemon.sh`) and for in-process tests over an
    /// anonymous listener, where no Developer ID signature exists — which is
    /// why neither end defaults to `nil`: every caller has to say which world
    /// it is in. Deciding what a missing signature means at runtime is issue
    /// #8's call.
    ///
    /// - Returns: `false` only when a requirement was configured and could not
    ///   be established, in which case the caller must not use the connection.
    public func applyRetreatCodeSigningRequirement(
        _ requirement: CodeSigningRequirement?
    ) -> Bool {
        guard let requirement else { return true }
        guard requirement.isWellFormed else { return false }
        setCodeSigningRequirement(requirement.text)
        return true
    }
}
