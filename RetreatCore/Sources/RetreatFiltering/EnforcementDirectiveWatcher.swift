import Foundation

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
public final class EnforcementDirectiveWatcher: @unchecked Sendable {
    private let reader: any EnforcementDirectiveReading
    private let directory: URL
    private let queue: DispatchQueue
    private let handler: @Sendable (EnforcementDirective) -> Void

    private let lock = NSLock()
    private var source: (any DispatchSourceFileSystemObject)?
    private var descriptor: Int32 = -1

    public init(
        store: FileEnforcementDirectiveStore = FileEnforcementDirectiveStore(),
        queue: DispatchQueue = DispatchQueue(label: "com.redspring.Retreat.filter.directive"),
        onChange handler: @escaping @Sendable (EnforcementDirective) -> Void
    ) {
        self.reader = store
        self.directory = store.url.deletingLastPathComponent()
        self.queue = queue
        self.handler = handler
    }

    /// Begins watching, after delivering whatever directive is already there.
    ///
    /// A missing or unreadable file is *not* reported as "enforce nothing".
    /// Inventing an idle directive out of a read failure would be a silent
    /// fail-open, and deciding what to do instead — last-known-good, then
    /// Degraded, then fail open only as a last resort (ADR 0018) — is ticket
    /// 0006's. Until then the provider simply keeps whatever it last adopted.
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

    private func deliverCurrent() {
        guard let directive = try? reader.load() else { return }
        handler(directive)
    }
}
