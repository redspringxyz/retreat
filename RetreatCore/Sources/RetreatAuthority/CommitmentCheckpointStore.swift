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

    /// Monotonically increasing across the life of a daemon's durable state.
    ///
    /// **An issue #8 seam, deliberately inert.** A sequence number is recorded
    /// with every write so that a rollback — a local administrator restoring an
    /// older record to shrink an active Scope — leaves evidence. Nothing
    /// *acts* on it yet: refusing a lower sequence needs a tamper-resistant
    /// high-water mark to compare against, and where that mark lives is exactly
    /// the anti-rollback question **issue #8** owns. Writing the number now
    /// costs nothing and means the protocol does not have to change shape when
    /// that decision lands.
    public let sequence: Int

    public init(state: AuthorityState, writtenAt: Date, sequence: Int = 0) {
        self.state = state
        self.writtenAt = writtenAt
        self.sequence = sequence
    }

    /// The next record in the sequence, carrying `state` as of `now`.
    public func next(state: AuthorityState, writtenAt: Date) -> CommitmentCheckpoint {
        CommitmentCheckpoint(state: state, writtenAt: writtenAt, sequence: sequence + 1)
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
        self.init(directory: directory, fileName: fileName, schemaVersion: Self.currentSchemaVersion)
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
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
        guard envelope.schemaVersion == schemaVersion else {
            throw DurableStateError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        guard Self.checksum(of: envelope.payload) == envelope.checksum else {
            throw DurableStateError.checksumMismatch
        }
        return try JSONDecoder().decode(CommitmentCheckpoint.self, from: envelope.payload)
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
        // `.atomic` writes a temporary file and renames it into place, so a
        // crash mid-write leaves the previous record intact rather than a
        // half-written one. The checksum covers the other half of the problem:
        // damage that a rename cannot prevent.
        try JSONEncoder().encode(envelope).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

        /// The current record could not be trusted and a last-known-good copy
        /// could. Retreat enforces the copy, enters Degraded, and repairs
        /// (stories 67–68).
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

/// The daemon's durable Commitment state: a current record and the
/// last-known-good copy behind it, and ADR 0018's ladder over the two.
///
/// The ladder, in one place, because it is the whole point of the ticket:
///
/// 1. the current record loads → enforce it;
/// 2. it does not, but the last-known-good copy does → enforce *that*, enter
///    Degraded, and repair;
/// 3. neither → fail open, enter Degraded, and keep trying until the End Time.
///
/// The two slots are injected rather than constructed, so a test can corrupt or
/// remove either one independently without knowing anything about how a record
/// is stored (issue #15's black-box testing decision).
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

    /// Walks the ladder. Never throws: there is no failure here that should
    /// stop a daemon starting, only failures that change what it may claim.
    public func recover() -> CommitmentStateRecovery {
        let currentRecord = Result { try current.load() }
        if case .success(let checkpoint) = currentRecord, checkpoint != nil {
            return CommitmentStateRecovery(checkpoint: checkpoint, source: .current)
        }

        let fallback = try? lastKnownGood.load()
        if let fallback {
            // Reached both when the current record could not be read and when
            // it was removed outright. A removed current record with a good
            // copy behind it is *not* a fresh install, and treating it as one
            // would be a silent fail-open with the Scope sitting right there.
            return CommitmentStateRecovery(checkpoint: fallback, source: .lastKnownGood)
        }

        if case .success = currentRecord {
            // Nothing in either slot, and nothing failed to read: a Mac that
            // has never run a Commitment. Idle is the truth, not a fallback.
            return CommitmentStateRecovery(checkpoint: nil, source: .current)
        }
        return CommitmentStateRecovery(checkpoint: nil, source: .failedOpen)
    }

    /// Records the authority's state, promoting the previous record to
    /// last-known-good first.
    ///
    /// The order matters. The copy is written *before* the current record is
    /// overwritten, so a crash between the two leaves two identical good
    /// records rather than one good and one half-written. And the copy is only
    /// ever taken from a record that just read back cleanly, so a corrupt
    /// current record can never be promoted into the fallback that is supposed
    /// to outlive it.
    ///
    /// A failure to write the *copy* is swallowed: losing the backup is a
    /// degradation, but refusing to write the current record because of it
    /// would turn that degradation into a real loss of state.
    public func record(_ checkpoint: CommitmentCheckpoint) throws {
        if let previous = try? current.load() {
            try? lastKnownGood.save(previous)
        }
        try current.save(checkpoint)
    }

    /// Rewrites the current record from a recovered one — the repair half of
    /// ADR 0018's "continue enforcing and attempt to restore".
    ///
    /// Deliberately does not touch the last-known-good copy: that copy is the
    /// thing being restored *from*, and overwriting it with a repair that might
    /// itself fail would remove the only verified state left.
    public func repair(with checkpoint: CommitmentCheckpoint) throws {
        try current.save(checkpoint)
    }
}
