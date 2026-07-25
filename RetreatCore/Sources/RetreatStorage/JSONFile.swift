import Foundation

/// A schema-versioned JSON document persisted by ``CollectionStore``.
protocol StoredDocument: Codable, Sendable {
    /// Bumped when the on-disk shape changes incompatibly.
    static var currentSchemaVersion: Int { get }
    var schemaVersion: Int { get }
}

/// One durable JSON file: atomic saves (write-temp-then-rename), one `.bak`
/// generation kept on every successful save, and a load path that prefers the
/// main file, falls back to the backup, and never destroys a file it could not
/// read.
struct JSONFile<Document: StoredDocument> {
    let url: URL

    var backupURL: URL { url.appendingPathExtension("bak") }
    var temporaryURL: URL { url.appendingPathExtension("tmp") }

    struct LoadResult {
        /// `nil` when there was nothing readable to load — a first launch, or
        /// a store whose files were all unreadable.
        var value: Document?
        var error: CollectionStoreError?
    }

    func load() -> LoadResult {
        let fileManager = FileManager.default

        if fileManager.fileExists(atPath: url.path) {
            switch decode(url) {
            case .success(let document):
                return LoadResult(value: document, error: nil)
            case .failure(let reason):
                // The main file exists but is unusable. Move it aside before
                // anything writes over it, then try the backup.
                let quarantined = quarantine(url)
                if fileManager.fileExists(atPath: backupURL.path),
                    case .success(let document) = decode(backupURL)
                {
                    return LoadResult(
                        value: document,
                        error: .recoveredFromBackup(
                            file: url, quarantinedCopy: quarantined, reason: reason)
                    )
                }
                return LoadResult(
                    value: nil,
                    error: .unreadable(file: url, quarantinedCopy: quarantined, reason: reason)
                )
            }
        }

        // No main file. A backup alone means a save was interrupted midway.
        if fileManager.fileExists(atPath: backupURL.path) {
            switch decode(backupURL) {
            case .success(let document):
                return LoadResult(
                    value: document,
                    error: .recoveredFromBackup(
                        file: url, quarantinedCopy: nil, reason: "the file was missing")
                )
            case .failure(let reason):
                return LoadResult(
                    value: nil,
                    error: .unreadable(
                        file: url, quarantinedCopy: quarantine(backupURL), reason: reason)
                )
            }
        }

        return LoadResult(value: nil, error: nil)
    }

    /// Writes `document` atomically. Returns an error to surface, or `nil`.
    func save(_ document: Document) -> CollectionStoreError? {
        let fileManager = FileManager.default
        do {
            let data = try encoder.encode(document)
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

            // A stale temporary file from an interrupted save is never read;
            // replacing it is enough.
            try data.write(to: temporaryURL, options: .atomic)

            if fileManager.fileExists(atPath: url.path) {
                try? fileManager.removeItem(at: backupURL)
                try fileManager.moveItem(at: url, to: backupURL)
            }
            try fileManager.moveItem(at: temporaryURL, to: url)
            return nil
        } catch {
            return .saveFailed(file: url, reason: error.localizedDescription)
        }
    }

    private enum DecodeOutcome {
        case success(Document)
        /// Plain-language reason, suitable for the message the UI shows.
        case failure(String)
    }

    private func decode(_ file: URL) -> DecodeOutcome {
        do {
            let data = try Data(contentsOf: file)
            let document = try decoder.decode(Document.self, from: data)
            guard document.schemaVersion <= Document.currentSchemaVersion else {
                return .failure(
                    """
                    it was written by a newer version of Retreat \
                    (format \(document.schemaVersion))
                    """
                )
            }
            return .success(document)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Moves an unreadable file out of the way so later saves cannot overwrite
    /// it — the data may still be recoverable by hand. Returns where it went.
    private func quarantine(_ file: URL) -> URL? {
        let destination = file.appendingPathExtension("unreadable")
        let fileManager = FileManager.default
        do {
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: file, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private var decoder: JSONDecoder { JSONDecoder() }
}

/// A problem the UI can show. Every case leaves the app usable.
public enum CollectionStoreError: Error, Hashable, Sendable {
    /// Nothing readable was found; that part of the store started empty. The
    /// unreadable file was moved aside rather than overwritten.
    case unreadable(file: URL, quarantinedCopy: URL?, reason: String)

    /// The main file could not be read, so the previous good save was used.
    case recoveredFromBackup(file: URL, quarantinedCopy: URL?, reason: String)

    /// A change could not be written to disk; it is still in memory.
    case saveFailed(file: URL, reason: String)

    /// Plain-language text for the UI (ticket 0008 owns presentation).
    public var userFacingMessage: String {
        switch self {
        case .unreadable(let file, let quarantinedCopy, let reason):
            var message =
                "Retreat couldn't read \(file.lastPathComponent) — \(reason). "
                + "It started with an empty list instead of changing that file."
            if let quarantinedCopy {
                message += " The unreadable file was kept at \(quarantinedCopy.path)."
            }
            return message
        case .recoveredFromBackup(let file, _, let reason):
            return
                "Retreat couldn't read \(file.lastPathComponent) — \(reason). "
                + "It restored your most recent saved copy."
        case .saveFailed(let file, let reason):
            return
                "Retreat couldn't save changes to \(file.lastPathComponent) — \(reason). "
                + "Your changes are still here, but they may be lost when Retreat quits."
        }
    }
}
