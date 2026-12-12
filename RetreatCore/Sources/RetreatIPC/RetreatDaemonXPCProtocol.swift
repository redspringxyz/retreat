import Foundation

/// Well-known names shared by the daemon and every process that talks to it.
public enum RetreatDaemonService {
    /// The Mach service the root launch daemon publishes. Clients connect with
    /// `NSXPCConnection(machServiceName:options: .privileged)`.
    public static let machServiceName = "com.redspring.Retreat.daemon"

    /// The launchd label, and the name of the property list embedded at
    /// `Contents/Library/LaunchDaemons/` in the app bundle. `SMAppService`
    /// identifies the daemon by this plist name.
    public static let launchDaemonLabel = "com.redspring.Retreat.daemon"

    /// The bundle identifier of the presentation app that ships the daemon.
    public static let appBundleIdentifier = "com.redspring.Retreat"

    /// The code-signing identifier the daemon executable is signed with
    /// (`Scripts/release.sh`).
    ///
    /// The same string as ``machServiceName`` and ``launchDaemonLabel``, named
    /// separately because they are three different namespaces that happen to
    /// agree: a Mach service name, a launchd label, and a signing identifier.
    /// A code-signing requirement must name the third one.
    public static let daemonSigningIdentifier = "com.redspring.Retreat.daemon"

    /// The code-signing identifier of the `NEFilterDataProvider` system
    /// extension.
    ///
    /// The extension *bundle* is named after this identifier plus the
    /// `.systemextension` suffix — `sysextd` requires that — but the code
    /// inside it is signed with this identifier (see `docs/distribution.md`).
    public static let filterSigningIdentifier = "com.redspring.Retreat.filter"

    /// Every code-signing identifier Retreat's own components carry: the app,
    /// the daemon, and the filter system extension.
    ///
    /// The one list a code-signing requirement is built from, so the set of
    /// identifiers Retreat's components demand of each other cannot drift from
    /// the identifiers those components are actually signed with.
    public static let componentSigningIdentifiers = [
        appBundleIdentifier,
        daemonSigningIdentifier,
        filterSigningIdentifier,
    ]
}

/// The reply every daemon operation makes: an encoded ``DaemonStatus``, or a
/// ``DaemonError`` bridged through `NSError`.
///
/// Every operation answers with the whole status rather than an operation-
/// specific result, so a caller can never end up rendering a Commitment that
/// the daemon does not believe in.
public typealias DaemonReply = @Sendable (Data?, (any Error)?) -> Void

/// The daemon's XPC wire surface: the *entire* vocabulary in which any process
/// can address the privileged Commitment authority.
///
/// Payloads travel as JSON `Data` (see ``DaemonWireCoding``) rather than as
/// `NSSecureCoding` classes, so the canonical domain types from `RetreatCore`
/// stay plain Swift values on both sides of the connection.
///
/// **Nothing here can weaken an active Commitment.** Each method inspects or
/// strengthens; see ``DaemonOperation`` for the enumerated surface and the
/// reasoning. `ProtocolSurfaceTests` enumerates this protocol at runtime and
/// fails if a weakening verb ever appears.
@objc(RetreatDaemonXPCProtocol)
public protocol RetreatDaemonXPCProtocol: NSObjectProtocol {
    /// Replies with an encoded ``DaemonStatus``.
    func status(reply: @escaping DaemonReply)
    func maintenance(request: Data, reply: @escaping DaemonReply)

    /// Starts the one permitted active Commitment from an encoded
    /// ``ActivationRequest``; replies with the resulting ``DaemonStatus``, or
    /// ``DaemonError/commitmentAlreadyActive`` when one is already active.
    func activate(request: Data, reply: @escaping DaemonReply)

    /// Adds Websites (or Groups resolved now) to the active Scope from an
    /// encoded ``ScopeAddition``.
    func strengthen(request: Data, reply: @escaping DaemonReply)

    /// Moves the End Time later from an encoded ``ExtensionRequest``.
    func extend(request: Data, reply: @escaping DaemonReply)

    /// Asks the daemon to push ``DaemonStatus`` updates to the connection's
    /// exported ``RetreatDaemonClientXPCProtocol`` object until it invalidates.
    func subscribeToStatusChanges(reply: @escaping DaemonReply)

    /// Runs the end-to-end enforcement validation and replies with the
    /// resulting ``DaemonStatus``, whose `readiness` carries the verdict.
    ///
    /// A *failed* check is a successful reply carrying a failure, not an
    /// error: onboarding renders running / success / failure and offers retry
    /// (ui-spec §6 step 3), and a thrown transport-shaped error would make "the
    /// check failed" indistinguishable from "the daemon is gone".
    func validateEnforcement(reply: @escaping DaemonReply)

    /// Acknowledges the end-of-Commitment moment, clearing the expired
    /// tombstone so the authority reads idle again (ADR 0011).
    ///
    /// A no-op in every state but expired — see
    /// ``DaemonOperation/acknowledgeExpiry`` for why this cannot weaken a
    /// running Commitment.
    func acknowledgeExpiry(reply: @escaping DaemonReply)

    /// Asks the daemon to bring the content filter configuration up now, and
    /// replies with the status at that moment.
    ///
    /// The reply deliberately does not wait for the configuration to save: the
    /// first save blocks on macOS's filter-content consent alert, which can sit
    /// unanswered for as long as a person leaves it. The caller watches
    /// ``DaemonStatus`` `readiness.filterConfigurationIsEnabled` for the
    /// outcome. See ``DaemonOperation/armFilterConfiguration``.
    func armFilterConfiguration(reply: @escaping DaemonReply)

    /// Declares that this connection belongs to a Retreat presentation process,
    /// and replies with the status at that moment.
    ///
    /// Presence lasts exactly as long as the connection does; see
    /// ``DaemonOperation/announceUserInterface`` for why there is no way to say
    /// the opposite.
    func announceUserInterface(reply: @escaping DaemonReply)
}

/// The callback surface a client exports so the daemon can push status changes
/// to it. Presentation surfaces (main window, menu bar) must show one
/// consistent truth (ADR 0006, 0013); pushing removes the polling skew that
/// would otherwise let two surfaces disagree.
@objc(RetreatDaemonClientXPCProtocol)
public protocol RetreatDaemonClientXPCProtocol: NSObjectProtocol {
    /// Delivers an encoded ``DaemonStatus``.
    func daemonStatusChanged(status: Data)
}

extension NSXPCInterface {
    /// The interface for ``RetreatDaemonXPCProtocol``, with the client
    /// callback interface attached so a connection can carry a subscription.
    public static func retreatDaemon() -> NSXPCInterface {
        NSXPCInterface(with: RetreatDaemonXPCProtocol.self)
    }

    /// The interface for ``RetreatDaemonClientXPCProtocol``.
    public static func retreatDaemonClient() -> NSXPCInterface {
        NSXPCInterface(with: RetreatDaemonClientXPCProtocol.self)
    }
}
