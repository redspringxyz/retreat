import Foundation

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
    /// Applies a requirement to this connection, if one is configured.
    ///
    /// Passing `nil` deliberately skips the check for the local development
    /// loop (`Scripts/dev-daemon.sh`) and for in-process tests over an
    /// anonymous listener, where no Developer ID signature exists. Production
    /// callers must pass a requirement; enforcing that at the type level, and
    /// deciding what a missing signature means at runtime, is issue #8's call.
    public func applyRetreatCodeSigningRequirement(_ requirement: CodeSigningRequirement?) {
        guard let requirement else { return }
        setCodeSigningRequirement(requirement.text)
    }
}
