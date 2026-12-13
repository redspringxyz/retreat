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

    /// Shown in the collection window above the list of websites.
    public var userFacingMessage: String {
        switch self {
        case .unreadable(let file, let quarantinedCopy, let cause):
            let fallback = file.lastPathComponent == "preferences.json"
                ? "Retreat is using the default settings."
                : "Retreat opened an empty collection."
            var message = "\(cause.explanation(for: file)) \(fallback)"
            if let quarantinedCopy {
                message += " The original file is at \(quarantinedCopy.path)."
            }
            return message
        case .recoveredFromBackup(let file, _, let cause):
            return "\(cause.explanation(for: file)) Retreat loaded a backup. Recent changes may be missing."
        case .saveFailed(let file, let reason):
            return
                "Retreat couldn’t save \(file.lastPathComponent). You may lose changes if you quit. \(reason)"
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

    func explanation(for file: URL) -> String {
        switch self {
        case .malformed: "Retreat couldn’t read \(file.lastPathComponent)."
        case .missing: "\(file.lastPathComponent) is missing."
        case .writtenByANewerVersion: "Update Retreat to open \(file.lastPathComponent)."
        }
    }
}
