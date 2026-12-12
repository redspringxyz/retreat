import Foundation

/// A schema-versioned JSON document persisted by ``CollectionStore``.
protocol StoredDocument: Codable, Sendable {
    /// Bumped when the on-disk shape changes incompatibly.
    static var currentSchemaVersion: Int { get }
    var schemaVersion: Int { get }
}

private struct SchemaHeader: Decodable { let schemaVersion: Int }

/// One durable JSON file: atomic saves (write-temp-then-rename), one `.bak`
/// generation kept on every successful save, and a load path that prefers the
/// main file, falls back to the backup, and never destroys a file it could not
/// read.
struct JSONFile<Document: StoredDocument>: Sendable {
    let url: URL

    var backupURL: URL { url.appendingPathExtension("bak") }
    var temporaryURL: URL { url.appendingPathExtension("tmp") }
    var quarantineURL: URL { url.appendingPathExtension("unreadable") }

    struct LoadResult {
        /// `nil` when there was nothing readable to load — a first launch, or
        /// a store whose files were all unreadable.
        var value: Document?
        var error: CollectionStoreError?
    }

    func load() -> LoadResult {
        let fileManager = FileManager.default

        // A temporary file is never a source of truth: a save that did not
        // reach its rename left it behind. Discard it.
        try? fileManager.removeItem(at: temporaryURL)

        if fileManager.fileExists(atPath: url.path) {
            switch decode(url) {
            case .success(let document):
                return LoadResult(value: document, error: nil)
            case .failure(let cause):
                // The main file exists but is unusable. Move it aside before
                // anything writes over it, then try the backup.
                if case .writtenByANewerVersion = cause {
                    return LoadResult(value: nil, error: .unreadable(
                        file: url, quarantinedCopy: nil, cause: cause))
                }
                let quarantined = quarantine(url)
                if fileManager.fileExists(atPath: backupURL.path),
                    case .success(let document) = decode(backupURL)
                {
                    return LoadResult(
                        value: document,
                        error: .recoveredFromBackup(
                            file: url, quarantinedCopy: quarantined, cause: cause)
                    )
                }
                return LoadResult(
                    value: nil,
                    error: .unreadable(file: url, quarantinedCopy: quarantined, cause: cause)
                )
            }
        }

        // No main file. A backup alone means a save was interrupted midway.
        if fileManager.fileExists(atPath: backupURL.path) {
            switch decode(backupURL) {
            case .success(let document):
                return LoadResult(
                    value: document,
                    error: .recoveredFromBackup(file: url, quarantinedCopy: nil, cause: .missing)
                )
            case .failure(let cause):
                if case .writtenByANewerVersion = cause {
                    return LoadResult(value: nil, error: .unreadable(
                        file: url, quarantinedCopy: nil, cause: cause))
                }
                return LoadResult(
                    value: nil,
                    error: .unreadable(
                        file: url, quarantinedCopy: quarantine(backupURL), cause: cause)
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

            // Never rename the only good primary out of the way. Check the
            // header separately because future document fields may not decode.
            if fileManager.fileExists(atPath: backupURL.path),
                let header = try? decoder.decode(SchemaHeader.self, from: Data(contentsOf: backupURL)),
                header.schemaVersion > Document.currentSchemaVersion {
                return .saveFailed(file: url, reason: "A newer version of Retreat wrote the backup")
            }
            if fileManager.fileExists(atPath: url.path) {
                let contents = try Data(contentsOf: url)
                let header = try decoder.decode(SchemaHeader.self, from: contents)
                guard header.schemaVersion <= Document.currentSchemaVersion else {
                    return .saveFailed(file: url, reason: "Open this file in a newer version of Retreat")
                }
                _ = try decoder.decode(Document.self, from: contents)
                try contents.write(to: backupURL, options: .atomic)
            }
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return .saveFailed(file: url, reason: error.localizedDescription)
        }
    }

    private enum DecodeOutcome {
        case success(Document)
        case failure(UnreadableFileCause)
    }

    private func decode(_ file: URL) -> DecodeOutcome {
        do {
            let data = try Data(contentsOf: file)
            let header = try decoder.decode(SchemaHeader.self, from: data)
            guard header.schemaVersion <= Document.currentSchemaVersion else {
                return .failure(.writtenByANewerVersion(schemaVersion: header.schemaVersion))
            }
            return .success(try decoder.decode(Document.self, from: data))
        } catch {
            return .failure(.malformed(reason: error.localizedDescription))
        }
    }

    /// Moves an unreadable file out of the way so later saves cannot overwrite
    /// it — the data may still be recoverable by hand. Returns where it went.
    private func quarantine(_ file: URL) -> URL? {
        let fileManager = FileManager.default
        do {
            try? fileManager.removeItem(at: quarantineURL)
            try fileManager.moveItem(at: file, to: quarantineURL)
            return quarantineURL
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
