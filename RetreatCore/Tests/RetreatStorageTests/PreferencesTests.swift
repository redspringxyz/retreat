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

    @Test func settingsWarningDoesNotImplyTheCollectionIsEmpty() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("example.com"))
        try directory.write("{", to: "preferences.json")

        let reopened = CollectionStore(directory: directory.url)
        let warning = try #require(reopened.recoverableErrors.first?.userFacingMessage)
        #expect(reopened.websites.count == 1)
        #expect(warning.contains("default settings"))
        #expect(!warning.contains("empty collection"))
        #expect(warning.contains(directory.file("preferences.json.unreadable").path))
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

    /// Writing a preference back at the value it already holds must announce
    /// nothing to observers.
    ///
    /// Not a micro-optimisation — an invariant a *scene* depends on. SwiftUI's
    /// `MenuBarExtra(isInserted:)` echoes the status item's visibility back
    /// through its binding on every scene update, so this exact no-op write
    /// happens constantly; announcing it invalidates the scene that read the
    /// preference, which rebuilds the menu bar, which echoes again. That was
    /// issue #52: a 100% CPU scene-graph spin on launch. The `@Observable`
    /// macro's generated setter announces unconditionally, which is why
    /// ``CollectionStore/preferences`` is written by hand.
    @Test func writingAnUnchangedPreferenceAnnouncesNothing() throws {
        let store = CollectionStore(directory: directory.url)
        let announced = Announcement()

        withObservationTracking {
            _ = store.preferences
        } onChange: {
            announced.happened = true
        }

        store.preferences.showsMenuBarExtra = store.preferences.showsMenuBarExtra
        store.preferences = store.preferences

        #expect(announced.happened == false)
    }

    /// The other half of the same invariant: a write that *does* change
    /// something is still announced, so silence cannot be bought by never
    /// telling anyone.
    @Test func writingAChangedPreferenceIsAnnounced() throws {
        let store = CollectionStore(directory: directory.url)
        let announced = Announcement()

        withObservationTracking {
            _ = store.preferences
        } onChange: {
            announced.happened = true
        }

        store.preferences.showsMenuBarExtra.toggle()

        #expect(announced.happened)
    }
}

/// Whether an observation fired, reachable from the `@Sendable` callback
/// `withObservationTracking` hands the change to.
private final class Announcement: @unchecked Sendable {
    var happened = false
}
