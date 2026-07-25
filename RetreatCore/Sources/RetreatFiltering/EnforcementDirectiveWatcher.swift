import Foundation
import RetreatCore

/// Watches the directive file and hands every version to a handler.
///
/// Watches the *directory*, not the file: the daemon publishes with an atomic
/// rename, which replaces the inode, and a watch on the old inode would go
/// deaf after the first update — the exact failure that would leave a
/// strengthened Scope unenforced while everything still looked healthy.
///
/// The handler is called once at `start()` with whatever is already on disk,
/// so a provider that restarts mid-Commitment adopts the current Scope without
/// waiting for the next change.
///
/// **ADR 0018's ladder, on the provider's side.** A directive that cannot be
/// read is never turned into "enforce nothing": the provider keeps enforcing
/// the last directive it adopted — its own last-known-good copy — and reports
/// Degraded. Only a provider that has never adopted one has nothing to fall
/// back to, and that is the fail-open last resort, reported as such.
public final class EnforcementDirectiveWatcher: @unchecked Sendable {
    private let reader: any EnforcementDirectiveReading
    private let directory: URL
    private let queue: DispatchQueue
    private let handler: @Sendable (EnforcementDirective) -> Void
    private let healthHandler: @Sendable (EnforcementHealthStatus) -> Void

    private let lock = NSLock()
    private var source: (any DispatchSourceFileSystemObject)?
    private var descriptor: Int32 = -1
    private var adopted: EnforcementDirective?

    /// - Parameter onHealth: called with the provider's view of enforcement
    ///   health after every read.
    ///
    ///   **A seam, not a channel.** The provider runs in its own system
    ///   extension, so this verdict does not reach the daemon's health machine
    ///   by itself; routing it there is part of the complete state machine
    ///   **issue #9** owns. What matters now is that the provider *has* the
    ///   verdict and acts on it — it keeps enforcing rather than silently
    ///   failing open — instead of the read failure vanishing.
    public convenience init(
        store: FileEnforcementDirectiveStore = FileEnforcementDirectiveStore(),
        queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.filter.directive"),
        onHealth healthHandler: @escaping @Sendable (EnforcementHealthStatus) -> Void = { _ in },
        onChange handler: @escaping @Sendable (EnforcementDirective) -> Void
    ) {
        self.init(
            reader: store,
            directory: store.url.deletingLastPathComponent(),
            queue: queue,
            onHealth: healthHandler,
            onChange: handler
        )
    }

    /// Injectable seam for tests: a reader that can be told to fail, and a
    /// directory that need not exist.
    init(
        reader: any EnforcementDirectiveReading,
        directory: URL,
        queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.filter.directive"),
        onHealth healthHandler: @escaping @Sendable (EnforcementHealthStatus) -> Void = { _ in },
        onChange handler: @escaping @Sendable (EnforcementDirective) -> Void
    ) {
        self.reader = reader
        self.directory = directory
        self.queue = queue
        self.handler = handler
        self.healthHandler = healthHandler
    }

    /// Begins watching, after delivering whatever directive is already there.
    public func start() {
        deliverCurrent()

        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self] in self?.deliverCurrent() }
        source.setCancelHandler { close(fd) }
        lock.withLock {
            self.descriptor = fd
            self.source = source
        }
        source.resume()
    }

    public func stop() {
        let source = lock.withLock {
            defer {
                self.source = nil
                self.descriptor = -1
            }
            return self.source
        }
        source?.cancel()
    }

    deinit { stop() }

    /// The directive currently in force, or `nil` when none has ever been
    /// adopted.
    public var adoptedDirective: EnforcementDirective? { lock.withLock { adopted } }

    /// Reads the directive and walks ADR 0018's ladder over the result.
    ///
    /// Public so the ladder can be exercised without a real file-system event.
    public func deliverCurrent() {
        let outcome = Result { try reader.load() }

        switch outcome {
        case .success(.some(let directive)):
            lock.withLock { adopted = directive }
            handler(directive)
            healthHandler(.healthy)

        case .success(.none):
            // The file is gone. Before the daemon has ever published, that is
            // simply a provider waiting for its first directive and nothing is
            // wrong. Afterwards it is state that was removed underneath an
            // active Commitment, and the directive already adopted stays in
            // force (story 67).
            guard adoptedDirective != nil else { return }
            healthHandler(.degraded(.recoveringFromCorruption))

        case .failure:
            // Unreadable: truncated, half-written, or altered. Inventing an
            // idle directive out of it would be a silent fail-open with a
            // perfectly good Scope still in memory.
            if adoptedDirective != nil {
                healthHandler(.degraded(.recoveringFromCorruption))
            } else {
                // Nothing has ever been adopted, so there is nothing to keep
                // enforcing. This is the last resort ADR 0018 accepts, and the
                // one thing it must not do is stay quiet about it.
                healthHandler(.degraded(.failedOpen))
            }
        }
    }
}
