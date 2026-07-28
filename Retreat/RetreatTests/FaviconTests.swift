import AppKit
import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// The page-declared icon scan: which `<link>` tags count, how hrefs resolve,
/// and the order candidates come back in.
struct FaviconHTMLTests {
    private let page = URL(string: "https://www.example.com/home/")!

    private func urls(_ html: String) -> [String] {
        FaviconHTML.iconURLs(in: html, relativeTo: page).map(\.absoluteString)
    }

    @Test func findsIconLinksAndResolvesRelativeHrefs() {
        let html = """
            <html><head>
            <link rel="stylesheet" href="/styles.css">
            <link rel="icon" href="/favicon-32.png">
            <link rel="shortcut icon" href="fav.ico">
            </head></html>
            """
        #expect(
            urls(html) == [
                "https://www.example.com/favicon-32.png",
                "https://www.example.com/home/fav.ico",
            ]
        )
    }

    @Test func appleTouchIconsComeAfterPlainIcons() {
        let html = """
            <link rel="apple-touch-icon" href="/touch.png">
            <link rel="icon" href="/plain.png">
            """
        #expect(
            urls(html) == [
                "https://www.example.com/plain.png",
                "https://www.example.com/touch.png",
            ]
        )
    }

    @Test func skipsSVGByTypeAndByExtension() {
        let html = """
            <link rel="icon" type="image/svg+xml" href="/vector.png">
            <link rel="mask-icon" href="/pinned.svg" color="#000">
            <link rel="icon" href="/real.ico">
            """
        #expect(urls(html) == ["https://www.example.com/real.ico"])
    }

    @Test func handlesQuotingVariantsCaseAndEntities() {
        let html = """
            <LINK REL='Icon' HREF='/a.png?v=1&amp;s=32'>
            <link rel=icon href=/bare.ico>
            """
        #expect(
            urls(html) == [
                "https://www.example.com/a.png?v=1&s=32",
                "https://www.example.com/bare.ico",
            ]
        )
    }

    @Test func resolvesProtocolRelativeAndSkipsNonHTTP() {
        let html = """
            <link rel="icon" href="//cdn.example.com/i.png">
            <link rel="icon" href="data:image/png;base64,AAAA">
            <link rel="icon" href="">
            """
        #expect(urls(html) == ["https://cdn.example.com/i.png"])
    }

    @Test func dedupesRepeatedHrefs() {
        let html = """
            <link rel="icon" href="/i.png">
            <link rel="shortcut icon" href="/i.png">
            """
        #expect(urls(html) == ["https://www.example.com/i.png"])
    }

    @Test func ignoresPagesWithNoIconLinks() {
        #expect(urls("<link rel=\"stylesheet\" href=\"/i.png\"><p>icon</p>") == [])
    }
}

/// The store's contract: fetch once per run, remember hits in memory and on
/// disk, leave misses on the globe, and prune what the collection no longer
/// names.
@MainActor
struct FaviconStoreTests {
    private func domain(_ name: String) -> Domain { Domain(name)! }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "FaviconStoreTests")
            .appending(path: UUID().uuidString)
    }

    /// A real decodable icon, made here so the tests touch no network.
    private func pngData() -> Data {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return bitmap.representation(using: .png, properties: [:])!
    }

    @Test func fetchedIconAppearsAndPersistsToDiskForTheNextRun() async {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = pngData()

        let store = FaviconStore(fetch: { _ in png }, cacheDirectory: directory)
        await store.prepare(domain("reddit.com"))
        #expect(store.image(for: domain("reddit.com")) != nil)

        // The next run — a fresh store whose fetches all fail, as they would
        // while the filter blocks the domain — still has the icon, from disk.
        let nextRun = FaviconStore(fetch: { _ in nil }, cacheDirectory: directory)
        await nextRun.prepare(domain("reddit.com"))
        #expect(nextRun.image(for: domain("reddit.com")) != nil)
    }

    @Test func missFallsBackAndIsNotRetriedUntilAsked() async {
        var fetchCount = 0
        let store = FaviconStore(
            fetch: { _ in
                fetchCount += 1
                return nil
            },
            cacheDirectory: temporaryDirectory()
        )

        await store.prepare(domain("example.com"))
        await store.prepare(domain("example.com"))

        #expect(store.image(for: domain("example.com")) == nil)
        #expect(fetchCount == 1)
    }

    /// The Commitment-blocked-the-fetch case: a miss recorded while the filter
    /// dropped the flow must fetch again once the list asks, and succeed.
    @Test func retryMissesReopensTheGateAndOnlyForMisses() async {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = pngData()

        var blocked = true
        var fetches: [String] = []
        let store = FaviconStore(
            fetch: { domain in
                fetches.append(domain.name)
                return blocked ? nil : png
            },
            cacheDirectory: directory
        )

        await store.prepare(domain("nytimes.com"))
        blocked = false
        await store.prepare(domain("reddit.com"))
        let generationBefore = store.generation

        store.retryMisses()
        #expect(store.generation == generationBefore + 1)

        // The re-keyed row asks again; the hit's row re-asks too, but only
        // the miss reaches the network.
        await store.prepare(domain("nytimes.com"))
        await store.prepare(domain("reddit.com"))

        #expect(store.image(for: domain("nytimes.com")) != nil)
        #expect(fetches == ["nytimes.com", "reddit.com", "nytimes.com"])
    }

    @Test func retryMissesWithNothingMissedChangesNothing() async {
        let store = FaviconStore(fetch: { _ in self.pngData() }, cacheDirectory: temporaryDirectory())
        await store.prepare(domain("reddit.com"))

        let generationBefore = store.generation
        store.retryMisses()
        #expect(store.generation == generationBefore)
    }

    /// A lookup still waiting on the network is not a miss — retrying it would
    /// cancel and duplicate the very fetch that is about to answer.
    @Test func retryMissesLeavesInFlightLookupsAlone() async {
        var release: CheckedContinuation<Void, Never>?
        let store = FaviconStore(
            fetch: { _ in
                await withCheckedContinuation { release = $0 }
                return nil
            },
            cacheDirectory: temporaryDirectory()
        )

        let lookup = Task { await store.prepare(domain("example.com")) }
        while release == nil { await Task.yield() }

        let generationBefore = store.generation
        store.retryMisses()
        #expect(store.generation == generationBefore)

        release?.resume()
        await lookup.value
    }

    @Test func undecodableResponseIsNotAnIcon() async {
        let store = FaviconStore(
            fetch: { _ in Data("<html>not found</html>".utf8) },
            cacheDirectory: temporaryDirectory()
        )
        await store.prepare(domain("example.com"))
        #expect(store.image(for: domain("example.com")) == nil)
    }

    @Test func pruneRemovesIconsTheCollectionNoLongerNames() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = pngData()

        let store = FaviconStore(fetch: { _ in png }, cacheDirectory: directory)
        await store.prepare(domain("kept.com"))
        await store.prepare(domain("removed.com"))

        store.prune(keeping: [domain("kept.com")])

        let remaining = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).map(\.lastPathComponent)
        #expect(remaining == ["kept.com.favicon"])
    }
}
