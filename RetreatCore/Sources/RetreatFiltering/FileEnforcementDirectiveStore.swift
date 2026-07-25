import Foundation

/// Scope delivery from daemon to provider through one root-owned file.
///
/// **Why a file rather than provider IPC.** The ticket offered a shared
/// app-group container file or an IPC channel to the provider. Both processes
/// run as root — the launch daemon by definition, a Network Extension system
/// extension by construction — so a file in the daemon's own state directory
/// gets the same reachability as an app-group container with no sandbox
/// entitlement on the daemon and no per-user container path. It is preferred
/// over IPC for one behavioural reason the ticket asks for directly: a
/// strengthened Scope must take effect *without dropping unrelated traffic*.
/// A file the provider re-reads leaves every established flow alone, whereas
/// re-saving `NEFilterProviderConfiguration.vendorConfiguration` — the obvious
/// IPC-shaped alternative — reloads the filter configuration and disturbs
/// traffic that has nothing to do with the change. A directive is also a
/// complete replacement, so a provider that restarts converges by reading,
/// with no session to re-establish.
///
/// **Issue #8 hardening caveat.** The transport is deliberately no stronger
/// than the checkpoint next to it: a single atomic-by-rename write into a
/// root-owned `0700` directory, `0600`, with no last-known-good generation, no
/// anti-rollback counter, and no signature. A local administrator who can
/// write that directory can replace a directive with an older one and shrink
/// the enforced Scope — exactly the anti-rollback problem that **issue #8**
/// owns and that ticket 0006 will build on. Nothing here should be read as
/// settling it. Two properties are honoured now because they cost nothing:
/// the file lives outside every user's home directory, so deleting the
/// replaceable app bundle cannot touch it (story 60), and it holds only the
/// Scope's domains — the user's own configuration — never an address, a flow,
/// or an attempt (ADR 0011).
public struct FileEnforcementDirectiveStore: EnforcementDirectivePublishing,
    EnforcementDirectiveReading
{
    /// `/Library/Application Support/Retreat` — the same root-owned state
    /// directory the Commitment checkpoint uses.
    public static let defaultDirectory = URL(
        fileURLWithPath: "/Library/Application Support/Retreat",
        isDirectory: true
    )

    public static let fileName = "enforcement-directive.json"

    public let url: URL

    public init(directory: URL = Self.defaultDirectory) {
        self.url = directory.appendingPathComponent(Self.fileName)
    }

    public func publish(_ directive: EnforcementDirective) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(directive)
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    public func load() throws -> EnforcementDirective? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(EnforcementDirective.self, from: Data(contentsOf: url))
    }
}

/// An in-memory directive channel, for tests and for the development loop.
public final class InMemoryEnforcementDirectiveStore: EnforcementDirectivePublishing,
    EnforcementDirectiveReading, @unchecked Sendable
{
    private let lock = NSLock()
    private var directive: EnforcementDirective?
    private var history: [EnforcementDirective] = []

    public init(directive: EnforcementDirective? = nil) {
        self.directive = directive
    }

    public func publish(_ directive: EnforcementDirective) throws {
        lock.withLock {
            self.directive = directive
            self.history.append(directive)
        }
    }

    public func load() throws -> EnforcementDirective? {
        lock.withLock { directive }
    }

    /// Every directive published, oldest first — so a test can assert on the
    /// *order* of publication, which is the property story 52 depends on.
    public var publishedDirectives: [EnforcementDirective] {
        lock.withLock { history }
    }
}
