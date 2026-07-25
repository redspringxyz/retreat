import Foundation
import Testing

@testable import RetreatStorage

/// ui-spec §13: the whole of Settings is the menu-bar extra's visibility,
/// launch at login (off by default, story 65), and the automatic update check.
@MainActor
struct PreferencesTests {
    @Test func launchAtLoginIsOffByDefault() throws {
        let store = CollectionStore(directory: try StoreDirectory().url)

        #expect(store.preferences.launchesAtLogin == false)
        #expect(store.preferences == Preferences())
    }

    @Test func preferenceChangesSurviveRestart() throws {
        let directory = try StoreDirectory()
        let store = CollectionStore(directory: directory.url)

        store.preferences.launchesAtLogin = true
        store.preferences.showsMenuBarExtra = false
        store.preferences.checksForUpdatesAutomatically = false

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.preferences.launchesAtLogin)
        #expect(reopened.preferences.showsMenuBarExtra == false)
        #expect(reopened.preferences.checksForUpdatesAutomatically == false)
        #expect(reopened.recoverableErrors.isEmpty)
    }

    @Test func preferencesAreKeptSeparatelyFromTheCollection() throws {
        let directory = try StoreDirectory()
        let store = CollectionStore(directory: directory.url)
        store.preferences.launchesAtLogin = true
        store.addWebsite(domain: domain("reddit.com"))

        // An unreadable collection file must not cost the user their settings.
        try directory.write("{ this is not json", to: "collection.json")
        let reopened = CollectionStore(directory: directory.url)

        #expect(reopened.websites.isEmpty)
        #expect(reopened.preferences.launchesAtLogin)
    }
}
