import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

/// Saves are atomic (write-temp-then-rename) and keep one `.bak` generation, so
/// an interrupted save or a damaged file never silently costs the user their
/// collection while a good copy exists.
@MainActor
struct DurabilityTests {
    let directory: StoreDirectory

    init() throws {
        directory = try StoreDirectory()
    }

    @Test func staleTemporaryFileFromAnInterruptedSaveIsIgnoredAndCleanedUp() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        // A save that died after writing its temporary file.
        try directory.write("{ half-written", to: "collection.json.tmp")

        let reopened = CollectionStore(directory: directory.url)

        #expect(reopened.websites.map(\.domain.name) == ["reddit.com"])
        #expect(reopened.recoverableErrors.isEmpty)
        #expect(directory.exists("collection.json.tmp") == false)
    }

    @Test func saveInterruptedAfterTheBackupWasTakenRecoversFromThatBackup() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        // Crash in the window where the previous file has become the backup
        // and the new one has not been moved into place yet.
        try FileManager.default.removeItem(at: directory.file("collection.json"))

        let reopened = CollectionStore(directory: directory.url)

        #expect(reopened.websites.map(\.domain.name) == ["reddit.com"])
        #expect(
            reopened.recoverableErrors == [
                .recoveredFromBackup(
                    file: directory.file("collection.json"),
                    quarantinedCopy: nil,
                    cause: .missing
                )
            ]
        )
    }

    @Test func unreadableFileFallsBackToTheLastGoodSave() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        try directory.write("\u{0}garbage", to: "collection.json")

        let reopened = CollectionStore(directory: directory.url)

        // The previous good save had one Website; nothing was lost silently.
        #expect(reopened.websites.map(\.domain.name) == ["reddit.com"])
        let error = try #require(reopened.recoverableErrors.first)
        guard case .recoveredFromBackup(_, let quarantinedCopy, .malformed) = error else {
            Issue.record("expected recovery from the backup, got \(error)")
            return
        }
        // The damaged file was kept, not overwritten.
        #expect(try Data(contentsOf: try #require(quarantinedCopy)) == Data("\u{0}garbage".utf8))
        #expect(error.userFacingMessage.contains("backup"))
        #expect(error.userFacingMessage.contains("Recent changes may be missing"))
    }

    @Test func corruptFileWithNoBackupStartsTheCollectionEmptyAndKeepsTheFile() throws {
        try directory.write("{ not json at all", to: "collection.json")

        let store = CollectionStore(directory: directory.url)

        #expect(store.websites.isEmpty)
        #expect(store.groups.isEmpty)
        let error = try #require(store.recoverableErrors.first)
        guard case .unreadable(_, let quarantinedCopy, .malformed) = error else {
            Issue.record("expected an unreadable-file error, got \(error)")
            return
        }
        #expect(quarantinedCopy == directory.file("collection.json.unreadable"))
        #expect(try directory.contents(of: "collection.json.unreadable")
            == Data("{ not json at all".utf8))
        #expect(error.userFacingMessage.contains("collection.json"))

        // Working normally afterwards must not disturb the kept copy.
        store.addWebsite(domain: domain("reddit.com"))
        #expect(CollectionStore(directory: directory.url).websites.count == 1)
        #expect(directory.exists("collection.json.unreadable"))
    }

    /// A file from a newer Retreat is not something to overwrite: the store
    /// starts empty, says so, and keeps the newer file in place.
    @Test func fileFromANewerVersionIsRefusedRatherThanReinterpreted() throws {
        try directory.write(
            #"{"schemaVersion": 99, "websites": [], "groups": [], "somethingNew": true}"#,
            to: "collection.json"
        )

        let store = CollectionStore(directory: directory.url)

        #expect(store.websites.isEmpty)
        #expect(
            store.recoverableErrors == [
                .unreadable(
                    file: directory.file("collection.json"),
                    quarantinedCopy: nil,
                    cause: .writtenByANewerVersion(schemaVersion: 99)
                )
            ]
        )
        store.addWebsite(domain: domain("example.com"))
        #expect(store.recoverableErrors.count == 2)
        let kept = String(
            decoding: try directory.contents(of: "collection.json"), as: UTF8.self)
        #expect(kept.contains("\"schemaVersion\": 99"))
    }

    @Test func queuedEditsAreOrderedAndBatchesHaveOneBackup() throws {
        let store = CollectionStore(directory: directory.url, backgroundWrites: true)
        store.addWebsite(domain: domain("example.com"))
        store.batch {
            store.addWebsite(domain: domain("first.com"))
            store.addWebsite(domain: domain("second.com"))
        }
        #expect(store.pendingWrites == 2)
        store.flush()
        let backup = try JSONDecoder().decode(StoredCollection.self, from: directory.contents(of: "collection.json.bak"))
        #expect(backup.websites.map(\.domain.name) == ["example.com"])
        #expect(CollectionStore(directory: directory.url).websites.count == 3)
    }

    @Test func acknowledgingErrorsClearsThem() throws {
        try directory.write("{ not json at all", to: "collection.json")
        let store = CollectionStore(directory: directory.url)
        #expect(store.recoverableErrors.count == 1)

        store.acknowledgeRecoverableErrors()

        #expect(store.recoverableErrors.isEmpty)
    }

    @Test func firstLaunchInAnEmptyDirectoryReportsNoProblem() throws {
        let store = CollectionStore(directory: directory.url)

        #expect(store.websites.isEmpty)
        #expect(store.groups.isEmpty)
        #expect(store.recoverableErrors.isEmpty)
        #expect(directory.fileNames.isEmpty)
    }

    @Test func storeCreatesItsDirectoryOnFirstSave() throws {
        let missing = directory.url.appendingPathComponent("Retreat", isDirectory: true)
        let store = CollectionStore(directory: missing)

        store.addWebsite(domain: domain("reddit.com"))

        #expect(store.recoverableErrors.isEmpty)
        #expect(CollectionStore(directory: missing).websites.count == 1)
    }
}
