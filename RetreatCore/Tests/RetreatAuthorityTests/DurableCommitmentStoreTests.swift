import Foundation
import RetreatCore
import Testing

@testable import RetreatAuthority

/// A single durable slot that can be told to fail, to hand back rubbish, or to
/// lose what it was given — the fault injection the acceptance criteria ask
/// for, applied to one slot at a time so current and last-known-good state can
/// be corrupted or removed independently (issue #15 testing decisions).
///
/// It is a *store*, not a file: no test here knows how a record is laid out on
/// disk, so issue #8 can replace the on-disk protocol without rewriting them.
final class FaultInjectingCheckpointStore: CommitmentCheckpointStore, @unchecked Sendable {
    enum Fault: Hashable, Sendable {
        /// Reads throw, as a checksum mismatch or a truncated file would.
        case unreadable
        /// Reads report nothing there, as a deleted file would.
        case removed
        /// Writes throw, as a full or read-only volume would.
        case unwritable
    }

    private let lock = NSLock()
    private var checkpoint: CommitmentCheckpoint?
    private var faults: Set<Fault> = []
    private var loads = 0

    struct Failure: Error {}

    init(checkpoint: CommitmentCheckpoint? = nil) {
        self.checkpoint = checkpoint
    }

    func inject(_ fault: Fault) {
        lock.withLock { _ = faults.insert(fault) }
    }

    func heal() {
        lock.withLock { faults.removeAll() }
    }

    var loadCount: Int { lock.withLock { loads } }

    /// What the slot actually holds, ignoring injected read faults — so a test
    /// can check that a repair *wrote* something without reading through the
    /// fault it just injected.
    var storedCheckpoint: CommitmentCheckpoint? { lock.withLock { checkpoint } }

    func load() throws -> CommitmentCheckpoint? {
        try lock.withLock {
            loads += 1
            if faults.contains(.unreadable) { throw Failure() }
            if faults.contains(.removed) { return nil }
            return checkpoint
        }
    }

    func save(_ checkpoint: CommitmentCheckpoint) throws {
        try lock.withLock {
            if faults.contains(.unwritable) { throw Failure() }
            self.checkpoint = checkpoint
        }
    }
}

@Suite("Durable Commitment state: last-known-good, then fail open (ADR 0018)")
struct DurableCommitmentStoreTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    func checkpoint(
        _ names: String..., duration: Double = 2, sequence: Int = 1
    ) throws -> CommitmentCheckpoint {
        let commitment = Commitment(
            activatedAt: activation,
            duration: try #require(CommitmentDuration.hours(duration)),
            scope: Scope(domains: Set(try names.map { try domain($0) }))
        )
        return CommitmentCheckpoint(
            state: .active(commitment), writtenAt: activation, sequence: sequence)
    }

    func store() -> (
        DurableCommitmentStore, FaultInjectingCheckpointStore,
        FaultInjectingCheckpointStore
    ) {
        let current = FaultInjectingCheckpointStore()
        let lastKnownGood = FaultInjectingCheckpointStore()
        return (
            DurableCommitmentStore(current: current, lastKnownGood: lastKnownGood),
            current, lastKnownGood
        )
    }

    // MARK: - The ordinary path

    @Test("A store nothing has ever been written to recovers cleanly as idle")
    func freshInstallIsCleanlyIdle() {
        let (durable, _, _) = store()
        let recovery = durable.recover()
        #expect(recovery.source == .current)
        #expect(recovery.checkpoint == nil)
    }

    @Test("What was recorded is what comes back")
    func recordedStateIsRecovered() throws {
        let (durable, _, _) = store()
        let written = try checkpoint("reddit.com")

        try durable.record(written)

        let recovery = durable.recover()
        #expect(recovery.source == .current)
        #expect(recovery.checkpoint == written)
    }

    @Test("Each accepted record updates both copies")
    func recordingMirrorsTheLatestDecision() throws {
        let (durable, current, lastKnownGood) = store()
        let first = try checkpoint("reddit.com", sequence: 1)
        let second = try checkpoint("reddit.com", "youtube.com", sequence: 2)

        try durable.record(first)
        try durable.record(second)

        #expect(current.storedCheckpoint == second)
        #expect(lastKnownGood.storedCheckpoint == second)
    }

    // MARK: - Corruption of one copy

    @Test("An unreadable current copy falls back to last-known-good and asks for repair")
    func unreadableCurrentFallsBackToLastKnownGood() throws {
        let (durable, current, _) = store()
        let first = try checkpoint("reddit.com", sequence: 1)
        try durable.record(first)
        let second = try checkpoint("reddit.com", "youtube.com", sequence: 2)
        try durable.record(second)
        current.inject(.unreadable)

        let recovery = durable.recover()

        #expect(recovery.source == .lastKnownGood)
        #expect(recovery.checkpoint == second)
    }

    /// The testing decision names *removal* alongside corruption: a deleted
    /// current copy with a good last-known-good copy beside it is not a fresh
    /// install, and must not be mistaken for one.
    @Test("A removed current copy falls back rather than looking like a fresh install")
    func removedCurrentFallsBack() throws {
        let (durable, current, _) = store()
        let first = try checkpoint("reddit.com", sequence: 1)
        try durable.record(first)
        let second = try checkpoint("reddit.com", "youtube.com", sequence: 2)
        try durable.record(second)
        current.inject(.removed)

        let recovery = durable.recover()

        #expect(recovery.source == .lastKnownGood)
        #expect(recovery.checkpoint == second)
    }

    @Test("A damaged mirror schedules repair while keeping current state")
    func unreadableLastKnownGoodRequestsRepair() throws {
        let (durable, _, lastKnownGood) = store()
        let written = try checkpoint("reddit.com")
        try durable.record(written)
        lastKnownGood.inject(.unreadable)

        let recovery = durable.recover()

        #expect(recovery.source == .lastKnownGood)
        #expect(recovery.checkpoint == written)
    }

    // MARK: - Repair

    @Test("Repair rewrites the current copy from the recovered state")
    func repairRewritesCurrentFromLastKnownGood() throws {
        let (durable, current, _) = store()
        let first = try checkpoint("reddit.com", sequence: 1)
        try durable.record(first)
        let second = try checkpoint("reddit.com", "youtube.com", sequence: 2)
        try durable.record(second)
        current.inject(.unreadable)

        let recovery = durable.recover()
        current.heal()
        try durable.repair(with: try #require(recovery.checkpoint))

        #expect(current.storedCheckpoint == second)
        #expect(durable.recover().source == .current)
    }

    @Test("Repair reports failure rather than pretending the state is sound")
    func repairThatCannotWriteReportsFailure() throws {
        let (durable, current, _) = store()
        try durable.record(try checkpoint("reddit.com"))
        current.inject(.unwritable)

        #expect(throws: (any Error).self) {
            try durable.repair(with: try self.checkpoint("reddit.com"))
        }
    }

    // MARK: - Both copies gone

    @Test("Corrupting both copies fails open rather than guessing a Scope")
    func bothCopiesUnreadableFailsOpen() throws {
        let (durable, current, lastKnownGood) = store()
        try durable.record(try checkpoint("reddit.com", sequence: 1))
        try durable.record(try checkpoint("reddit.com", sequence: 2))
        current.inject(.unreadable)
        lastKnownGood.inject(.unreadable)

        let recovery = durable.recover()

        #expect(recovery.source == .failedOpen)
        #expect(recovery.checkpoint == nil)
    }

    @Test("An unreadable current copy with nothing behind it fails open")
    func unreadableCurrentWithNoLastKnownGoodFailsOpen() {
        let (durable, current, _) = store()
        current.inject(.unreadable)

        #expect(durable.recover().source == .failedOpen)
    }

    /// Removing *everything* is indistinguishable from a machine that has never
    /// run Retreat, and the honest answer to that is idle, not Degraded.
    @Test("Removing both copies is a clean idle daemon, not a fail-open")
    func removingBothCopiesIsIdle() throws {
        let (durable, current, lastKnownGood) = store()
        try durable.record(try checkpoint("reddit.com"))
        current.inject(.removed)
        lastKnownGood.inject(.removed)

        let recovery = durable.recover()

        #expect(recovery.source == .current)
        #expect(recovery.checkpoint == nil)
    }

    // MARK: - Writing

    @Test("A write that fails is reported so health can react")
    func failedWriteIsReported() throws {
        let (durable, current, _) = store()
        current.inject(.unwritable)

        #expect(throws: (any Error).self) {
            try durable.record(try self.checkpoint("reddit.com"))
        }
    }

    /// Losing the ability to write the *backup* copy must not stop the current
    /// copy being written: that would turn a harmless degradation into a real
    /// loss of state.
    @Test("A last-known-good copy that cannot be written still lets the current one through")
    func unwritableLastKnownGoodStillRecordsCurrent() throws {
        let (durable, current, lastKnownGood) = store()
        try durable.record(try checkpoint("reddit.com", sequence: 1))
        lastKnownGood.inject(.unwritable)

        let second = try checkpoint("reddit.com", "youtube.com", sequence: 2)
        #expect(try !durable.record(second))

        #expect(current.storedCheckpoint == second)
        #expect(durable.recover().checkpoint == second)
    }
}

@Suite("The durable record on disk")
struct FileCommitmentCheckpointStoreTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func temporaryDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("retreat-durable-\(UUID().uuidString)", isDirectory: true)
    }

    func checkpoint() throws -> CommitmentCheckpoint {
        let commitment = Commitment(
            activatedAt: activation,
            duration: try #require(CommitmentDuration.hours(2)),
            scope: Scope(domains: [try #require(Domain("reddit.com"))]),
            health: .degraded
        )
        return CommitmentCheckpoint(
            state: .active(commitment), writtenAt: activation, sequence: 7)
    }

    @Test("A record round-trips through disk")
    func roundTrips() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCommitmentCheckpointStore(directory: directory)

        #expect(try store.load() == nil)
        let written = try checkpoint()
        try store.save(written)
        #expect(try store.load() == written)
    }

    @Test("The current and last-known-good copies are separate files")
    func slotsDoNotCollide() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let durable = DurableCommitmentStore.file(directory: directory)

        let first = try checkpoint()
        try durable.record(first)
        var second = try checkpoint()
        second = CommitmentCheckpoint(
            state: second.state, writtenAt: activation.addingTimeInterval(60), sequence: 8)
        try durable.record(second)

        #expect(durable.recover().checkpoint == second)
    }

    /// A record whose bytes were altered must not be handed to the authority as
    /// if it were sound: that is the difference between recovering from
    /// last-known-good and enforcing a Scope somebody edited.
    @Test("A tampered record is refused rather than decoded")
    func tamperedRecordIsRefused() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCommitmentCheckpointStore(directory: directory)
        try store.save(try checkpoint())

        var bytes = try Data(contentsOf: store.url)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: store.url)

        #expect(throws: (any Error).self) { try store.load() }
    }

    @Test("Truncated bytes are refused rather than decoded")
    func truncatedRecordIsRefused() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCommitmentCheckpointStore(directory: directory)
        try store.save(try checkpoint())

        try Data("{".utf8).write(to: store.url)

        #expect(throws: (any Error).self) { try store.load() }
    }

    /// The record carries its schema version so a future Retreat can refuse a
    /// record it does not understand instead of misreading one.
    @Test("A record from an unknown schema version is refused")
    func unknownSchemaVersionIsRefused() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let writer = FileCommitmentCheckpointStore(directory: directory, schemaVersion: 1)
        try writer.save(try checkpoint())

        let reader = FileCommitmentCheckpointStore(directory: directory, schemaVersion: 2)
        #expect(throws: (any Error).self) { try reader.load() }
    }

    @Test("The record and its directory are readable only by root")
    func recordIsRootOnly() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCommitmentCheckpointStore(directory: directory)
        try store.save(try checkpoint())

        let file = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect(file[.posixPermissions] as? NSNumber == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(folder[.posixPermissions] as? NSNumber == 0o700)
    }

    /// Not under `~`: the daemon's state must not depend on a login session
    /// (ADR 0013) and must survive deletion of the replaceable app bundle
    /// (story 60).
    @Test("The default location is outside every user's home directory")
    func defaultLocationIsOutsideHome() {
        let path = FileCommitmentCheckpointStore.defaultDirectory.path
        #expect(path.hasPrefix("/Library/"))
        #expect(path.contains("/Users/") == false)
    }
}

extension FileCommitmentCheckpointStoreTests {
    @Test("A legacy active checkpoint gains a stable boot anchor without charging wall time")
    func legacyCheckpointMigration() async throws {
        let legacy = Data(
            """
            {"writtenAt":800000600,"sequence":7,"state":{"active":{"_0":{
              "activatedAt":800000000,"remainingDuration":3000,"health":"healthy",
              "scope":{"generation":2,"domains":["example.com","example.org"]}}}}}
            """.utf8)
        let decoded = try JSONDecoder().decode(CommitmentCheckpoint.self, from: legacy)
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DurableCommitmentStore.file(directory: directory)
        try FileCommitmentCheckpointStore(directory: directory).save(decoded)
        let source = FakeMonotonicTimeSource(secondsSinceOrigin: 100)
        let authority = CommitmentAuthority(
            durableState: store, monotonicTimeSource: source, bootID: "A")
        guard case .active(let active) = await authority.status().commitment else {
            Issue.record("Legacy Scope was lost")
            return
        }
        #expect(active.remainingDuration == 3000)
        #expect(active.scopeGeneration == 2)
        #expect(active.expiryContinuousSeconds == 3100)
        #expect(store.recover().isSound)
        #expect(store.recover().checkpoint?.anchor?.elapsed == 600)
        source.advance(by: 86_400)
        let restarted = CommitmentAuthority(
            durableState: store, monotonicTimeSource: source, bootID: "A")
        #expect(await !restarted.status().isActive)
        #expect(store.recover().isSound)
        #expect(store.recover().checkpoint?.state.activeCommitment == nil)
    }

    @Test("A malformed but checksummed state cannot overflow counters or masquerade as idle")
    func malformedStateIsUntrusted() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCommitmentCheckpointStore(directory: directory)
        try store.save(.init(state: .idle, writtenAt: activation, sequence: .max))
        #expect(throws: DurableStateError.invalidState) { try store.load() }
        #expect(DurableCommitmentStore.file(directory: directory).recover().source == .failedOpen)
    }

    @Test("A newer schema cannot be repaired away by an older readable fallback")
    func newerRecordIsPreserved() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DurableCommitmentStore.file(directory: directory)
        try store.record(.init(state: .idle, writtenAt: activation))
        let newer = FileCommitmentCheckpointStore(directory: directory, schemaVersion: 999)
        try newer.save(try checkpoint())
        let bytes = try Data(contentsOf: newer.url)
        let authority = CommitmentAuthority(durableState: store)
        #expect(await authority.recovery.source == .failedOpen)
        #expect(await !authority.repairDurableState())
        #expect(try Data(contentsOf: newer.url) == bytes)
    }
}
