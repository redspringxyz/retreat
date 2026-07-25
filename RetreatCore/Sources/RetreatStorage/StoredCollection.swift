import Foundation
import RetreatCore

/// The on-disk shape of the collection: Websites and Groups, nothing else.
///
/// ADR 0011 / story 84: persisted product data is limited to Website, Group,
/// preference, updater, and active Commitment state. Only the first two belong
/// in this file — no visit, blocked-attempt, analytics, streak, or
/// productivity fields may ever be added here.
struct StoredCollection: StoredDocument {
    static let currentSchemaVersion = 1

    /// Required on decode: a JSON file Retreat did not write is refused as
    /// unreadable rather than half-interpreted.
    let schemaVersion: Int
    var websites: [Website]
    var groups: [Group]

    init(
        websites: [Website],
        groups: [Group],
        schemaVersion: Int = Self.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.websites = websites
        self.groups = groups
    }
}
