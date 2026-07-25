import Foundation
import Testing

@testable import RetreatStorage

/// ui-spec §13: the whole of Settings is the menu-bar extra's visibility,
/// launch at login (off by default, story 65), and the automatic update check.
@MainActor
struct PreferencesTests {
    let directory: StoreDirectory

    init() throws {
        directory = try StoreDirectory()
    }

    @Test func launchAtLoginIsOffByDefault() throws {
        let store = CollectionStore(directory: directory.url)

        #expect(store.preferences.launchesAtLogin == false)
        #expect(store.preferences == Preferences())
    }

    @Test func preferenceChangesSurviveRestart() throws {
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
        let store = CollectionStore(directory: directory.url)
        store.preferences.launchesAtLogin = true
        store.addWebsite(domain: domain("reddit.com"))

        // An unreadable collection file must not cost the user their settings.
        try directory.write("{ this is not json", to: "collection.json")
        let reopened = CollectionStore(directory: directory.url)

        #expect(reopened.websites.isEmpty)
        #expect(reopened.preferences.launchesAtLogin)
    }

    /// A preference added by a later version reads back as its default rather
    /// than making the whole file unusable.
    @Test func unknownAndMissingPreferenceFieldsFallBackToDefaults() throws {
        try directory.write(
            #"{"schemaVersion": 1, "preferences": {"launchesAtLogin": true}}"#,
            to: "preferences.json"
        )

        let store = CollectionStore(directory: directory.url)

        #expect(store.preferences.launchesAtLogin)
        #expect(store.preferences.showsMenuBarExtra)
        #expect(store.preferences.checksForUpdatesAutomatically)
        #expect(store.recoverableErrors.isEmpty)
    }
}
