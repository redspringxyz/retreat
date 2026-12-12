import CryptoKit
import Foundation
import RetreatCore

/// A durable snapshot of the authority's state: the current Scope generation,
/// the remaining-duration checkpoint the timing engine folds in, and the
/// Commitment metadata that goes with them — all of it inside
/// ``AuthorityState``.
public struct CommitmentCheckpoint: Hashable, Sendable, Codable {
    public let state: AuthorityState
    public let writtenAt: Date

    /// The current and redundant copies should always have the same sequence.
    public let sequence: Int
    public let lastCommandID: UUID?
    let anchor: Anchor?
    let reservation: Reservation?

    /// Stored together with the remaining duration in the very same write.
    struct Anchor: Hashable, Sendable, Codable {
        let commitmentID: UUID
        let bootID: String?
        var continuousSeconds: TimeInterval
        var elapsed: TimeInterval
        var deadline: TimeInterval
    }

    struct Reservation: Hashable, Sendable, Codable {
        static let lifetime: TimeInterval = 120
        let id: UUID
        let bootID: String?
        let until: TimeInterval

        func isLive(at reading: TimeInterval, bootID: String?) -> Bool {
            self.bootID == bootID && until > reading && until - reading <= Self.lifetime
        }
    }

    /// A checksum protects bytes. Also reject structurally valid JSON that
    /// could overflow a counter, enforce an empty Scope or block indefinitely.
    fileprivate var isValid: Bool {
        guard sequence >= 0, sequence < Int.max,
            reservation.map({ $0.until >= 0 && $0.until.isFinite }) ?? true
        else { return false }
        guard let active = state.activeCommitment else { return anchor == nil }
        guard reservation == nil, !active.scope.domains.isEmpty,
            active.scope.generation > 0, active.scope.generation < Int.max,
            CommitmentDuration(seconds: active.remainingDuration) != nil
        else { return false }
        guard let anchor else { return true }  // Legacy, before continuous-time anchors.
        return anchor.continuousSeconds >= 0 && anchor.elapsed >= 0
            && anchor.elapsed + active.remainingDuration <= CommitmentDuration.maximumSeconds
                + 0.001
            && abs(anchor.deadline - anchor.continuousSeconds - active.remainingDuration) <= 0.001
    }

    public init(state: AuthorityState, writtenAt: Date, sequence: Int = 0) {
        self.init(
            state: state, writtenAt: writtenAt, sequence: sequence,
            lastCommandID: nil, anchor: nil, reservation: nil)
    }

    init(
        state: AuthorityState, writtenAt: Date, sequence: Int, lastCommandID: UUID?,
        anchor: Anchor?, reservation: Reservation?
    ) {
        self.state = state
        self.writtenAt = writtenAt
        self.sequence = sequence
        self.lastCommandID = lastCommandID
        self.anchor = anchor
        self.reservation = reservation
    }
}

/// One durable slot of authority state.
///
/// Two of these make a ``DurableCommitmentStore``: the current record and the
/// last-known-good copy behind it. The protocol is the fault-injection seam the
/// recovery tests use, so no test needs to know how a record is laid out on
/// disk — which is what lets **issue #8** replace the on-disk protocol without
/// rewriting them.
public protocol CommitmentCheckpointStore: Sendable {
    /// The record in this slot, or `nil` when the slot is empty.
    ///
    /// - Throws: when a record is there but cannot be trusted — truncated,
    ///   altered, or written by a schema this build does not understand. An
    ///   untrustworthy record must never be reported as an absent one:
    ///   "nothing here" and "something here I cannot read" lead to opposite
    ///   halves of ADR 0018's ladder.
    func load() throws -> CommitmentCheckpoint?

    /// Throws only before the atomic replacement. Once a new record is
    /// visible callers must be able to treat the decision as committed.
    func save(_ checkpoint: CommitmentCheckpoint) throws
}

/// A checkpoint store that keeps state in memory only — for tests and for the
/// development loop.
public final class InMemoryCommitmentCheckpointStore: CommitmentCheckpointStore, @unchecked Sendable
{
    private let lock = NSLock()
    private var checkpoint: CommitmentCheckpoint?

    public init(checkpoint: CommitmentCheckpoint? = nil) {
        self.checkpoint = checkpoint
    }

    public func load() throws -> CommitmentCheckpoint? {
        lock.withLock { checkpoint }
    }

    public func save(_ checkpoint: CommitmentCheckpoint) throws {
        lock.withLock { self.checkpoint = checkpoint }
    }
}

/// What went wrong with a durable record.
public enum DurableStateError: Error, Hashable, Sendable {
    /// The record's bytes do not match the checksum written with them.
    case checksumMismatch
    case readbackMismatch
    case invalidState
    /// The record was written by a schema version this build does not know.
    case unsupportedSchemaVersion(Int)
}

/// A durable slot backed by one root-owned file.
///
/// Root-owned, outside any user's home directory, because the daemon's state
/// must not depend on a login session (ADR 0013) and must survive deletion of
/// the replaceable app bundle (story 60). It stores only the current
/// Commitment and Scope — no browsing, flow, or attempt history of any kind
/// (ADR 0011, story 84).
///
/// Each record is versioned and checksummed inside an envelope, and written
/// atomically by rename. The checksum is what makes ADR 0018's ladder possible
/// at all: without it a half-written or altered record decodes into a
/// *plausible* Scope, and Retreat enforces something nobody chose instead of
/// falling back to a copy it can verify.
///
/// **Issue #8 hardening caveat.** A checksum detects damage, not authorship: a
/// local administrator who can write this directory can write a whole valid
/// record, including its checksum. Resisting that needs authentication and an
/// anti-rollback high-water mark, which is the decision **issue #8** owns.
/// ``CommitmentCheckpoint/sequence`` is recorded ready for it.
public struct FileCommitmentCheckpointStore: CommitmentCheckpointStore {
    /// `/Library/Application Support/Retreat` — the root daemon's state
    /// directory, deliberately not under `~`.
    public static let defaultDirectory = URL(
        fileURLWithPath: "/Library/Application Support/Retreat",
        isDirectory: true
    )

    /// The current record's file name.
    public static let currentFileName = "commitment-checkpoint.json"

    /// The last-known-good copy's file name.
    public static let lastKnownGoodFileName = "commitment-checkpoint.last-known-good.json"

    /// The schema this build writes and is willing to read.
    static let currentSchemaVersion = 1

    public let url: URL
    let schemaVersion: Int

    public init(
        directory: URL = Self.defaultDirectory,
        fileName: String = Self.currentFileName
    ) {
        self.init(
            directory: directory, fileName: fileName, schemaVersion: Self.currentSchemaVersion)
    }

    /// - Parameter schemaVersion: the version this store writes and accepts.
    ///   Injectable so the version guard itself can be exercised without a test
    ///   having to hand-build a record.
    init(
        directory: URL = Self.defaultDirectory,
        fileName: String = Self.currentFileName,
        schemaVersion: Int
    ) {
        self.url = directory.appendingPathComponent(fileName)
        self.schemaVersion = schemaVersion
    }

    /// The versioned, checksummed wrapper a record is stored in.
    private struct Envelope: Codable {
        let schemaVersion: Int
        let checksum: String
        let payload: Data
    }

    public func load() throws -> CommitmentCheckpoint? {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
        guard envelope.schemaVersion == schemaVersion else {
            throw DurableStateError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        guard Self.checksum(of: envelope.payload) == envelope.checksum else {
            throw DurableStateError.checksumMismatch
        }
        let record = try JSONDecoder().decode(CommitmentCheckpoint.self, from: envelope.payload)
        guard record.isValid else { throw DurableStateError.invalidState }
        return record
    }

    public func save(_ checkpoint: CommitmentCheckpoint) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let payload = try JSONEncoder().encode(checkpoint)
        let envelope = Envelope(
            schemaVersion: schemaVersion,
            checksum: Self.checksum(of: payload),
            payload: payload
        )
        // Stage privately on the same volume, flush and atomically replace.
        // The primary rename is the commit point. Nothing after it may throw
        // and misreport an accepted command as rejected.
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent("." + url.lastPathComponent + ".tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try handle.write(contentsOf: JSONEncoder().encode(envelope))
        try handle.synchronize()
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY)
        if folder >= 0 {
            _ = fsync(folder)
            close(folder)
        }
    }

    private static func checksum(of payload: Data) -> String {
        SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }
}

/// The result of ADR 0018's load-and-verify ladder.
public struct CommitmentStateRecovery: Hashable, Sendable {
    /// Which rung the ladder stopped on.
    public enum Source: Hashable, Sendable {
        /// The current record was valid — or there was cleanly nothing at all,
        /// which is what a Mac that has never run a Commitment looks like.
        /// Enforcement proceeds and health is not in question.
        case current

        /// At least one readable copy exists, but replication was interrupted
        /// or one slot was lost. Enforce the latest and repair redundancy.
        case lastKnownGood

        /// Neither copy could be recovered. Retreat fails open rather than
        /// guess a Scope, stops claiming protection, and keeps trying
        /// (stories 69–70, 72).
        case failedOpen
    }

    public let checkpoint: CommitmentCheckpoint?
    public let source: Source

    public init(checkpoint: CommitmentCheckpoint?, source: Source) {
        self.checkpoint = checkpoint
        self.source = source
    }

    /// Whether this recovery leaves enforcement in a state Retreat can call
    /// healthy without further evidence.
    public var isSound: Bool { source == .current }

    /// The Degraded reason this recovery implies, or `nil` when it is sound.
    public var degradedReason: DegradedReason? {
        switch source {
        case .current: nil
        case .lastKnownGood: .recoveringFromCorruption
        case .failedOpen: .failedOpen
        }
    }
}

/// Two independently checksummed copies of the latest accepted decision.
/// Both stores are injected for fault testing at each write boundary.
public struct DurableCommitmentStore: Sendable {
    let current: any CommitmentCheckpointStore
    let lastKnownGood: any CommitmentCheckpointStore

    public init(
        current: any CommitmentCheckpointStore,
        lastKnownGood: any CommitmentCheckpointStore
    ) {
        self.current = current
        self.lastKnownGood = lastKnownGood
    }

    /// The daemon's store: two files in the root-owned state directory.
    public static func file(
        directory: URL = FileCommitmentCheckpointStore.defaultDirectory
    ) -> DurableCommitmentStore {
        DurableCommitmentStore(
            current: FileCommitmentCheckpointStore(
                directory: directory,
                fileName: FileCommitmentCheckpointStore.currentFileName
            ),
            lastKnownGood: FileCommitmentCheckpointStore(
                directory: directory,
                fileName: FileCommitmentCheckpointStore.lastKnownGoodFileName
            )
        )
    }

    /// A store that keeps both copies in memory — for tests and the
    /// development loop, where no shared file should be touched.
    public static func inMemory() -> DurableCommitmentStore {
        DurableCommitmentStore(
            current: InMemoryCommitmentCheckpointStore(),
            lastKnownGood: InMemoryCommitmentCheckpointStore()
        )
    }

    /// Empty means two successful reads of absent files. A torn replication
    /// or a single surviving slot is usable, but requires repair. Never replace
    /// a newer, unsupported schema with an older backup during a downgrade.
    public func recover() -> CommitmentStateRecovery {
        let primary = Result { try current.load() }
        let mirror = Result { try lastKnownGood.load() }
        for result in [primary, mirror] {
            if case .failure(DurableStateError.unsupportedSchemaVersion) = result {
                return .init(checkpoint: nil, source: .failedOpen)
            }
        }
        if case .success(let a) = primary, case .success(let b) = mirror, a == b {
            return .init(checkpoint: a, source: .current)
        }
        let readable = [primary, mirror].compactMap { try? $0.get() }
        guard let latest = readable.max(by: { $0.sequence < $1.sequence }) else {
            return .init(checkpoint: nil, source: .failedOpen)
        }
        return .init(checkpoint: latest, source: .lastKnownGood)
    }

    /// A failed primary write refuses the command. Once the primary has
    /// committed we must honor it, even if the second write fails. Report
    /// reduced redundancy so the daemon can publish Degraded and retry.
    @discardableResult
    public func record(_ checkpoint: CommitmentCheckpoint) throws -> Bool {
        try current.save(checkpoint)
        if case .success(let stored) = Result(catching: { try current.load() }),
            stored != checkpoint
        {
            throw DurableStateError.readbackMismatch
        }
        do {
            try lastKnownGood.save(checkpoint)
        } catch {
            return false
        }
        let recovered = recover()
        return recovered.isSound && recovered.checkpoint == checkpoint
    }

    public func repair(with checkpoint: CommitmentCheckpoint) throws {
        guard try record(checkpoint) else { throw DurableStateError.readbackMismatch }
    }
}
