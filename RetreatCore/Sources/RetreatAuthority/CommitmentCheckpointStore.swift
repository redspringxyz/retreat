import Foundation
import RetreatCore

/// A durable snapshot of the authority's state.
public struct CommitmentCheckpoint: Hashable, Sendable, Codable {
    public let state: AuthorityState
    public let writtenAt: Date

    public init(state: AuthorityState, writtenAt: Date) {
        self.state = state
        self.writtenAt = writtenAt
    }
}

/// Where the authority keeps its state across daemon restarts.
///
/// **This is a checkpoint stub, not the durability protocol.** Ticket 0006 owns
/// the real thing: current *and* last-known-good Scope generations, continuing
/// enforcement from last-known-good when current state cannot be verified, and
/// fail-open-with-Degraded only when neither can be recovered (ADR 0018,
/// stories 67–70). The atomic persistence protocol and anti-rollback measures
/// are an open upstream decision in **issue #8**. Nothing here should be read
/// as settling either.
public protocol CommitmentCheckpointStore: Sendable {
    /// The last checkpoint, or `nil` when there is none.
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

/// A checkpoint store backed by one JSON file.
///
/// Root-owned, outside any user's home directory, because the daemon's state
/// must not depend on a login session (ADR 0013) and must survive deletion of
/// the replaceable app bundle (story 60). It stores only the current
/// Commitment and Scope — no browsing, flow, or attempt history of any kind
/// (ADR 0011, story 84).
///
/// The write is single-file and atomic-by-rename, which is enough for a
/// skeleton and *not* enough for production: see ``CommitmentCheckpointStore``.
public struct FileCommitmentCheckpointStore: CommitmentCheckpointStore {
    /// `/Library/Application Support/Retreat` — the root daemon's state
    /// directory, deliberately not under `~`.
    public static let defaultDirectory = URL(
        fileURLWithPath: "/Library/Application Support/Retreat",
        isDirectory: true
    )

    public let url: URL

    public init(directory: URL = Self.defaultDirectory) {
        self.url = directory.appendingPathComponent("commitment-checkpoint.json")
    }

    public func load() throws -> CommitmentCheckpoint? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(CommitmentCheckpoint.self, from: data)
    }

    public func save(_ checkpoint: CommitmentCheckpoint) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        let data = try JSONEncoder().encode(checkpoint)
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
