import Foundation
import RetreatCore
import Testing

@testable import RetreatFiltering

/// A temporary stand-in for `/Library/Application Support/Retreat`, removed
/// when the test ends.
struct DirectiveDirectory: ~Copyable {
    let url: URL

    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RetreatFilteringTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite("Scope delivery from the daemon to the provider")
struct EnforcementDirectiveTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func directive(generation: Int, _ names: String...) throws -> EnforcementDirective {
        EnforcementDirective(
            scope: Scope(
                generation: generation,
                domains: Set(try names.map { try #require(Domain($0)) })
            ),
            publishedAt: now
        )
    }

    @Test("An idle directive enforces nothing and has generation 0")
    func idleDirectiveEnforcesNothing() {
        let idle = EnforcementDirective.idle(publishedAt: now)
        #expect(!idle.isEnforcing(at: now))
        #expect(idle.generation == 0)
    }

    @Test("An empty Scope enforces nothing")
    func emptyScopeEnforcesNothing() {
        let empty = EnforcementDirective(
            scope: Scope(generation: 7, domains: []), publishedAt: now)
        #expect(!empty.isEnforcing(at: now))
        #expect(empty.generation == 7)
    }

    @Test("A published directive round-trips through the file")
    func fileRoundTrip() throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)

        #expect(try store.load() == nil)
        let published = try directive(generation: 3, "reddit.com", "old.news.example")
        try store.publish(published)
        #expect(try store.load() == published)
    }

    @Test("Republishing replaces the directive rather than accumulating")
    func republishingReplaces() throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)

        try store.publish(try directive(generation: 1, "reddit.com"))
        try store.publish(try directive(generation: 2, "reddit.com", "youtube.com"))

        #expect(try store.load()?.generation == 2)
        #expect(try store.load()?.scope?.domains.count == 2)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: directory.url.path)
                == [FileEnforcementDirectiveStore.fileName])
    }

    @Test("The directive file is readable only by its owner")
    func directiveFileIsOwnerOnly() throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)
        try store.publish(try directive(generation: 1, "reddit.com"))

        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.int16Value == 0o600)
    }

    /// ADR 0011 and story 81: the directive carries the user's own Scope and
    /// nothing else. Not one address, hostname observed on the wire, attempt,
    /// or count may ride along.
    @Test("The directive carries only the Scope and its publication instant")
    func directiveCarriesOnlyTheScope() throws {
        let encoded = try JSONEncoder().encode(try directive(generation: 3, "reddit.com"))
        let decoded = try #require(
            try JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        #expect(Set(decoded.keys) == ["scope", "publishedAt"])
        let scope = try #require(decoded["scope"] as? [String: Any])
        #expect(Set(scope.keys) == ["generation", "domains"])
    }

    @Test("The default directory is the daemon's root-owned state directory, not a home")
    func defaultDirectoryIsRootOwned() {
        let path = FileEnforcementDirectiveStore().url.path
        #expect(path == "/Library/Application Support/Retreat/enforcement-directive.json")
        #expect(!path.contains("/Users/"))
    }

    @Test("The watcher delivers what is already on disk before any change")
    func watcherDeliversTheCurrentDirectiveAtStart() async throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)
        try store.publish(try directive(generation: 5, "reddit.com"))

        let received = Received()
        let watcher = EnforcementDirectiveWatcher(store: store) { received.append($0) }
        watcher.start()
        defer { watcher.stop() }

        #expect(received.values.map(\.generation) == [5])
    }

    @Test("The watcher notices a directive replaced by an atomic write")
    func watcherNoticesAtomicReplacement() async throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)
        try store.publish(try directive(generation: 1, "reddit.com"))

        let received = Received()
        let watcher = EnforcementDirectiveWatcher(store: store) { received.append($0) }
        watcher.start()
        defer { watcher.stop() }

        try store.publish(try directive(generation: 2, "reddit.com", "youtube.com"))

        try await waitUntil { received.values.contains { $0.generation == 2 } }
        #expect(received.values.last?.scope?.domains.count == 2)
    }

    // MARK: - The provider's half of ADR 0018's ladder

    @Test("An unreadable directive keeps the last one in force rather than failing open")
    func unreadableDirectiveKeepsTheAdoptedScope() async throws {
        let reader = FaultInjectingDirectiveReader(
            directive: try directive(generation: 3, "reddit.com"))
        let received = Received()
        let health = ReceivedHealth()
        let watcher = EnforcementDirectiveWatcher(
            reader: reader,
            directory: URL(fileURLWithPath: NSTemporaryDirectory()),
            onHealth: { health.append($0) },
            onChange: { received.append($0) }
        )

        watcher.deliverCurrent()
        #expect(health.values == [.healthy])

        reader.fail = true
        watcher.deliverCurrent()

        // Nothing new was handed to the classifier, so generation 3 stays in
        // force — the provider does not stop blocking because a file went bad.
        #expect(received.values.map(\.generation) == [3])
        #expect(watcher.adoptedDirective?.generation == 3)
        #expect(health.values == [.healthy, .degraded(.recoveringFromCorruption)])
    }

    @Test("A removed directive is treated as lost state, not as an instruction to stop")
    func removedDirectiveKeepsTheAdoptedScope() async throws {
        let reader = FaultInjectingDirectiveReader(
            directive: try directive(generation: 3, "reddit.com"))
        let health = ReceivedHealth()
        let received = Received()
        let watcher = EnforcementDirectiveWatcher(
            reader: reader,
            directory: URL(fileURLWithPath: NSTemporaryDirectory()),
            onHealth: { health.append($0) },
            onChange: { received.append($0) }
        )
        watcher.deliverCurrent()

        reader.directive = nil
        watcher.deliverCurrent()

        #expect(received.values.map(\.generation) == [3])
        #expect(health.values.last == .degraded(.recoveringFromCorruption))
    }

    @Test("A provider that never adopted a directive reports the fail-open last resort")
    func unreadableDirectiveWithNothingAdoptedFailsOpen() {
        let reader = FaultInjectingDirectiveReader(directive: nil)
        reader.fail = true
        let health = ReceivedHealth()
        let watcher = EnforcementDirectiveWatcher(
            reader: reader,
            directory: URL(fileURLWithPath: NSTemporaryDirectory()),
            onHealth: { health.append($0) },
            onChange: { _ in }
        )

        watcher.deliverCurrent()

        #expect(watcher.adoptedDirective == nil)
        #expect(health.values == [.degraded(.failedOpen)])
    }

    @Test("A provider waiting for its first directive is not Degraded")
    func absentFirstDirectiveIsNotAFailure() {
        let health = ReceivedHealth()
        let watcher = EnforcementDirectiveWatcher(
            reader: FaultInjectingDirectiveReader(directive: nil),
            directory: URL(fileURLWithPath: NSTemporaryDirectory()),
            onHealth: { health.append($0) },
            onChange: { _ in }
        )

        watcher.deliverCurrent()

        #expect(health.values.isEmpty)
    }

    @Test("A directive that becomes readable again is adopted and reported healthy")
    func recoveredDirectiveIsAdopted() async throws {
        let reader = FaultInjectingDirectiveReader(
            directive: try directive(generation: 1, "reddit.com"))
        let health = ReceivedHealth()
        let received = Received()
        let watcher = EnforcementDirectiveWatcher(
            reader: reader,
            directory: URL(fileURLWithPath: NSTemporaryDirectory()),
            onHealth: { health.append($0) },
            onChange: { received.append($0) }
        )
        watcher.deliverCurrent()
        reader.fail = true
        watcher.deliverCurrent()

        reader.fail = false
        reader.directive = try directive(generation: 2, "reddit.com", "youtube.com")
        watcher.deliverCurrent()

        #expect(received.values.map(\.generation) == [1, 2])
        #expect(health.values.last == .healthy)
    }

    /// A directive source that can be told to fail or to lose what it holds.
    final class FaultInjectingDirectiveReader: EnforcementDirectiveReading, @unchecked Sendable {
        struct Failure: Error {}

        private let lock = NSLock()
        private var storage: EnforcementDirective?
        private var shouldFail = false

        init(directive: EnforcementDirective?) {
            self.storage = directive
        }

        var directive: EnforcementDirective? {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }

        var fail: Bool {
            get { lock.withLock { shouldFail } }
            set { lock.withLock { shouldFail = newValue } }
        }

        func load() throws -> EnforcementDirective? {
            try lock.withLock {
                if shouldFail { throw Failure() }
                return storage
            }
        }
    }

    /// Collects the provider's health verdicts.
    final class ReceivedHealth: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [EnforcementHealthStatus] = []

        func append(_ status: EnforcementHealthStatus) {
            lock.withLock { storage.append(status) }
        }

        var values: [EnforcementHealthStatus] { lock.withLock { storage } }
    }

    /// Collects directives from the watcher's queue.
    final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [EnforcementDirective] = []

        func append(_ directive: EnforcementDirective) {
            lock.withLock { storage.append(directive) }
        }

        var values: [EnforcementDirective] { lock.withLock { storage } }
    }

    func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @Sendable () -> Bool
    ) async throws {
        let giveUpAt = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < giveUpAt {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the watcher")
    }
}

extension EnforcementDirectiveTests {
    @Test("Missing and replaced directories recover without an explicit reload")
    func watchReopens() async throws {
        let directory = try DirectiveDirectory()
        let path = directory.url.appendingPathComponent("delivery")
        let store = FileEnforcementDirectiveStore(directory: path)
        let watcher = EnforcementDirectiveWatcher(store: store) { _ in }
        watcher.start()
        defer { watcher.stop() }
        try store.publish(try directive(generation: 1, "reddit.com"))
        try await waitUntil { watcher.adoptedDirective?.generation == 1 }
        try FileManager.default.moveItem(at: path, to: directory.url.appendingPathComponent("old"))
        try store.publish(try directive(generation: 2, "youtube.com"))
        try await waitUntil { watcher.adoptedDirective?.generation == 2 }
    }

    @Test("An older active publication cannot supersede a newer idle publication")
    func rejectsStaleRevision() throws {
        let directory = try DirectiveDirectory()
        let store = FileEnforcementDirectiveStore(directory: directory.url)
        let watcher = EnforcementDirectiveWatcher(store: store) { _ in }
        try store.publish(.init(scope: nil, publishedAt: now, publication: .init(revision: 7)))
        watcher.deliverCurrent()
        try store.publish(
            .init(
                scope: Scope(generation: 5, domains: [Domain("example.com")!]), publishedAt: now,
                publication: .init(revision: 6)))
        watcher.deliverCurrent()
        #expect(watcher.adoptedDirective?.publication?.revision == 7)
        #expect(watcher.adoptedDirective?.scope == nil)
    }

    @Test("A missing idle publication cannot keep the provider blocking past continuous expiry")
    func staleScopeExpires() {
        final class Clock: @unchecked Sendable {
            var seconds: TimeInterval = 90
        }
        let clock = Clock()
        let classifier = FlowClassifier(
            directive: EnforcementDirective(
                scope: Scope(domains: [Domain("example.com")!]), publishedAt: now,
                publication: DirectivePublication(
                    revision: 90, expiryContinuousSeconds: 100, remainingDuration: 10,
                    publishedContinuousSeconds: 90)),
            now: now, continuousSeconds: { clock.seconds })
        let flow = FlowEvidence(
            remoteHostname: "example.com", remoteAddress: FlowAddress("192.0.2.5"))
        #expect(classifier.classifyNewFlow(flow, now: now).disposition == .drop)
        clock.seconds = 100
        #expect(
            classifier.classifyNewFlow(flow, now: now.addingTimeInterval(-300)).disposition
                == .allowAndRelease)
        #expect(classifier.enforcedGeneration == 0)
        #expect(classifier.diagnosticCounters.associatedAddressCount == 0)
        #expect(
            DirectivePublication(
                revision: 1, bootID: "before", expiryContinuousSeconds: 100, remainingDuration: 10,
                publishedContinuousSeconds: 90
            ).scopeDeadline(bootID: "after", now: 2) == 10)
    }
}
