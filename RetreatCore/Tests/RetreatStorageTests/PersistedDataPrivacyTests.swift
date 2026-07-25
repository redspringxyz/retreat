import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

/// ADR 0011 and story 84: the only persistent product data on the app side is
/// Website, Group, and preference configuration. This suite is the guard — it
/// fails when any other shape of field appears on disk, including anything
/// history-, analytics-, or streak-shaped, and including Commitment or Scope
/// state (which belongs to the daemon, tickets 0003/0006).
@MainActor
struct PersistedDataPrivacyTests {
    /// Every key the store is allowed to write, at any depth.
    static let allowedKeys: Set<String> = [
        // collection.json
        "schemaVersion", "websites", "groups", "domain", "id", "name",
        // preferences.json
        "preferences", "showsMenuBarExtra", "launchesAtLogin",
        "checksForUpdatesAutomatically",
    ]

    /// Field-name shapes that would mean Retreat had started keeping a record
    /// of behavior, or had taken over state the daemon owns.
    static let forbiddenFragments = [
        "history", "analytic", "telemetry", "metric", "event", "streak", "usage",
        "statistic", "saved", "visit", "attempt", "blocked", "dns", "flow",
        "browse", "session", "commitment", "scope", "endtime", "remaining",
        "duration", "activation", "degraded", "lastseen", "lastopened", "count",
    ]

    @Test func persistedFilesContainOnlyCollectionAndPreferenceData() throws {
        let directory = try StoreDirectory()
        let store = CollectionStore(directory: directory.url)

        // Exercise every mutation, so anything a mutation persists shows up.
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("old.reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        store.addWebsite(domain: domain("reddit.com"))
        try store.setGroups([social.id, news.id], forWebsite: domain("reddit.com"))
        try store.addWebsite(domain("youtube.com"), toGroup: social.id)
        try store.removeWebsite(domain("youtube.com"), fromGroup: social.id)
        try store.renameGroup(news.id, to: "Newspapers")
        try store.renameWebsite(domain("old.reddit.com"), to: domain("m.reddit.com"))
        store.deleteWebsite(domain("youtube.com"))
        try store.deleteGroup(news.id)
        store.preferences.launchesAtLogin = true

        for fileName in ["collection.json", "preferences.json"] {
            let text = try #require(
                String(data: try directory.contents(of: fileName), encoding: .utf8))
            let keys = Self.keys(in: try JSONSerialization.jsonObject(with: try directory.contents(of: fileName)))

            #expect(
                keys.subtracting(Self.allowedKeys).isEmpty,
                "\(fileName) has unexpected fields: \(keys.subtracting(Self.allowedKeys).sorted())"
            )
            for fragment in Self.forbiddenFragments {
                #expect(
                    !text.lowercased().contains(fragment),
                    "\(fileName) mentions \"\(fragment)\""
                )
            }
        }
    }

    @Test func storeWritesNoOtherFiles() throws {
        let directory = try StoreDirectory()
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        store.preferences.showsMenuBarExtra = false

        #expect(
            Set(directory.fileNames) == [
                "collection.json", "collection.json.bak", "preferences.json",
            ]
        )
    }

    /// Every object key in a decoded JSON value, at any depth.
    private static func keys(in value: Any) -> Set<String> {
        switch value {
        case let object as [String: Any]:
            object.reduce(into: Set(object.keys)) { $0.formUnion(keys(in: $1.value)) }
        case let array as [Any]:
            array.reduce(into: Set()) { $0.formUnion(keys(in: $1)) }
        default:
            []
        }
    }
}
