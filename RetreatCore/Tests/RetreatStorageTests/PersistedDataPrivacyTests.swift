import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

/// ADR 0011 and story 84: the only persistent product data on the app side is
/// Website, Group, and preference configuration. This suite is the guard — it
/// fails when any other shape of field appears on disk, including anything
/// history-, analytics-, or streak-shaped, and including Commitment or Scope
/// state, which belongs to the daemon (tickets 0003/0006).
@MainActor
struct PersistedDataPrivacyTests {
    /// Every field name the store is allowed to write, at any depth. Adding to
    /// this list is a deliberate act that has to be weighed against ADR 0011.
    static let allowedFieldNames: Set<String> = [
        // collection.json
        "schemaVersion", "websites", "groups", "domain", "id", "name",
        // preferences.json
        "preferences", "showsMenuBarExtra", "launchesAtLogin",
        "checksForUpdatesAutomatically",
        "loadsWebsiteIcons",
    ]

    /// Field-name shapes that would mean Retreat had started keeping a record
    /// of behavior, or had taken over state the daemon owns. Matched against
    /// field names only — never against the user's own domains or Group names.
    static let forbiddenFieldNameFragments = [
        "history", "analytic", "telemetry", "metric", "event", "streak", "usage",
        "statistic", "saved", "visit", "attempt", "blocked", "dns", "flow",
        "browse", "session", "commitment", "scope", "endtime", "remaining",
        "duration", "activation", "degraded", "lastseen", "lastopened", "count",
    ]

    @Test func persistedFilesContainOnlyCollectionAndPreferenceFields() throws {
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
            let fields = Self.fieldNames(
                in: try JSONSerialization.jsonObject(with: try directory.contents(of: fileName)))

            let unexpected = fields.subtracting(Self.allowedFieldNames)
            #expect(unexpected.isEmpty, "\(fileName) has unexpected fields: \(unexpected.sorted())")

            for field in fields {
                let lowercased = field.lowercased()
                for fragment in Self.forbiddenFieldNameFragments {
                    #expect(
                        !lowercased.contains(fragment),
                        "\(fileName) has a \"\(fragment)\"-shaped field: \(field)"
                    )
                }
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

    /// A Website or Group whose own name happens to contain one of the
    /// forbidden fragments is ordinary user data, and must persist untouched.
    @Test func userDataThatLooksLikeAForbiddenFieldIsStillStored() throws {
        let directory = try StoreDirectory()
        let store = CollectionStore(directory: directory.url)

        store.addWebsite(domain: domain("account.google.com"))
        store.createGroup(named: "Sessions")

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["account.google.com"])
        #expect(reopened.groups.map(\.name) == ["Sessions"])
    }

    /// Every object key in a decoded JSON value, at any depth.
    private static func fieldNames(in value: Any) -> Set<String> {
        switch value {
        case let object as [String: Any]:
            object.reduce(into: Set(object.keys)) { $0.formUnion(fieldNames(in: $1.value)) }
        case let array as [Any]:
            array.reduce(into: Set()) { $0.formUnion(fieldNames(in: $1)) }
        default:
            []
        }
    }
}
