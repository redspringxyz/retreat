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

    private let lock = NSRecursiveLock()
    private var source: (any DispatchSourceFileSystemObject)?
    private var timer: (any DispatchSourceTimer)?
    private var watchID = UUID()
    private var retryMilliseconds = 200
    private var lastHealth: EnforcementHealthStatus?
    private var adopted: EnforcementDirective?

    /// - Parameter onHealth: called with the provider's view of enforcement
    ///   health when that local verdict changes.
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
        lock.withLock {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            timer.setEventHandler { [weak self] in self?.reconcile() }
            timer.resume()
            reconcile()
        }
    }

    /// Register before the first read and read again once registration is
    /// effective. A replacement invalidates the descriptor even if the new
    /// directory already exists when the event is delivered.
    private func reconcile() {
        lock.withLock {
            guard let timer else { return }
            if source == nil {
                let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
                if fd >= 0 {
                    let id = UUID()
                    watchID = id
                    let watch = DispatchSource.makeFileSystemObjectSource(
                        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke],
                        queue: queue)
                    source = watch
                    watch.setRegistrationHandler { [weak self] in self?.reconcile() }
                    watch.setEventHandler { [weak self] in self?.changed(id) }
                    watch.setCancelHandler { close(fd) }
                    watch.resume()
                }
            }
            deliverCurrent()
            let interval: DispatchTimeInterval
            if source == nil {
                interval = .milliseconds(retryMilliseconds)
                retryMilliseconds = min(retryMilliseconds * 2, 5_000)
            } else {
                retryMilliseconds = 200
                interval = .seconds(adopted?.scope == nil ? 30 : 5)
            }
            timer.schedule(deadline: .now() + interval, leeway: .milliseconds(30))
        }
    }

    private func changed(_ id: UUID) {
        lock.withLock {
            guard watchID == id, let source else { return }
            if !source.data.intersection([.delete, .rename, .revoke]).isEmpty {
                source.cancel()
                self.source = nil
            }
            reconcile()
        }
    }

    public func stop() {
        lock.withLock {
            source?.cancel()
            source = nil
            timer?.cancel()
            timer = nil
        }
    }

    deinit { stop() }

    public var adoptedDirective: EnforcementDirective? { lock.withLock { adopted } }

    public func deliverCurrent() {
        lock.withLock {
            do {
                guard let next = try reader.load() else {
                    if adopted != nil { report(.degraded(.recoveringFromCorruption)) }
                    return
                }
                guard next.publication?.schema ?? 1 == 1 else {
                    report(.degraded(adopted == nil ? .failedOpen : .recoveringFromCorruption))
                    return
                }
                if next != adopted {
                    if let previous = adopted?.publication,
                        (next.publication?.revision ?? 0) <= previous.revision
                    {
                        report(.degraded(.recoveringFromCorruption))
                        return
                    }
                    adopted = next
                    handler(next)
                }
                report(.healthy)
            } catch {
                report(.degraded(adopted == nil ? .failedOpen : .recoveringFromCorruption))
            }
        }
    }

    private func report(_ health: EnforcementHealthStatus) {
        guard lastHealth != health else { return }
        lastHealth = health
        healthHandler(health)
    }
}
