import Foundation

/// A storage problem the UI can surface. Every case leaves the app usable:
/// the store always comes up, and no unreadable file is ever overwritten.
public enum CollectionStoreError: Error, Hashable, Sendable {
    /// Nothing readable was found, so that part of the store started empty (or
    /// at its defaults). The unreadable file was moved aside, not overwritten.
    case unreadable(file: URL, quarantinedCopy: URL?, cause: UnreadableFileCause)

    /// The file could not be used, so the previous good save was restored.
    case recoveredFromBackup(file: URL, quarantinedCopy: URL?, cause: UnreadableFileCause)

    /// A change could not be written to disk. It is still in memory.
    case saveFailed(file: URL, reason: String)

    /// A plain-language fallback the UI can show as-is. Final copy belongs to
    /// ticket 0008; the cases above are the contract it should prefer.
    public var userFacingMessage: String {
        switch self {
        case .unreadable(let file, let quarantinedCopy, let cause):
            var message =
                "Retreat couldn't read \(file.lastPathComponent) — \(cause.explanation). "
                + "It started empty rather than changing that file."
            if let quarantinedCopy {
                message += " The file was kept at \(quarantinedCopy.path)."
            }
            return message
        case .recoveredFromBackup(let file, _, let cause):
            return
                "Retreat couldn't read \(file.lastPathComponent) — \(cause.explanation). "
                + "It restored your most recent saved copy."
        case .saveFailed(let file, let reason):
            return
                "Retreat couldn't save changes to \(file.lastPathComponent) — \(reason). "
                + "Your changes are still here, but they may be lost when Retreat quits."
        }
    }
}

/// Why a stored file could not be used.
public enum UnreadableFileCause: Hashable, Sendable {
    /// The file is not valid JSON, or does not hold the expected fields.
    case malformed(reason: String)

    /// The file was gone — a save that was interrupted before its rename.
    case missing

    /// Written by a later version of Retreat. Refused rather than reinterpreted
    /// so that running an older version cannot quietly discard newer data.
    case writtenByANewerVersion(schemaVersion: Int)

    var explanation: String {
        switch self {
        case .malformed(let reason): reason
        case .missing: "the file was missing"
        case .writtenByANewerVersion(let schemaVersion):
            "it was written by a newer version of Retreat (format \(schemaVersion))"
        }
    }
}
