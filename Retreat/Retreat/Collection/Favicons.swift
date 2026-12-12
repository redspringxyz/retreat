import AppKit
import Foundation
import ImageIO
import Observation
import RetreatCore

/// Fetches and remembers each Website's favicon so the list can show the
/// site's own mark, falling back to the placeholder globe when there is none.
///
/// Only opt-in rows request icons. The ephemeral session can contact the
/// website and hosts it names for icons. UI test scenery never uses this cache.
@MainActor
@Observable
final class FaviconStore {
    static let shared = RetreatApp.wantsUITestScenery
        ? FaviconStore(fetch: { _ in nil }, cacheDirectory: nil)
        : FaviconStore()
    private var isRemoved = false
    func removeCache() throws {
        isRemoved = true
        images.removeAll()
        if let cacheDirectory, FileManager.default.fileExists(atPath: cacheDirectory.path) {
            try FileManager.default.removeItem(at: cacheDirectory)
        }
    }

    private var slots = 4
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func acquireSlot() async {
        if slots > 0 {
            slots -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func releaseSlot() {
        if waiting.isEmpty { slots += 1 } else { waiting.removeFirst().resume() }
    }

    private(set) var images: [Domain: NSImage] = [:]

    /// Bumped by ``retryMisses()`` so rows keyed on it ask again. Hits are
    /// never refetched — ``prepare(_:)`` still skips what it already has.
    private(set) var generation = 0

    /// Domains already looked up this run, hit or miss — the retry gate.
    private var attempted: Set<Domain> = []

    /// Domains whose first lookup has not answered yet — not misses, so
    /// ``retryMisses()`` leaves them alone.
    private var inFlight: Set<Domain> = []

    private let fetch: (Domain) async -> Data?
    private let cacheDirectory: URL?

    init(
        fetch: ((Domain) async -> Data?)? = nil,
        cacheDirectory: URL? = FaviconStore.defaultCacheDirectory
    ) {
        self.fetch = fetch ?? FaviconFetcher().iconData(for:)
        self.cacheDirectory = cacheDirectory
    }

    func image(for domain: Domain) -> NSImage? { images[domain] }

    /// Loads a domain's icon from the disk cache or the network. Rows call
    /// this as they appear, so only visible Websites fetch. A domain is tried
    /// once, hit or miss, until ``retryMisses()`` opens the gate again.
    func prepare(_ domain: Domain) async {
        guard !isRemoved, !attempted.contains(domain) else { return }
        attempted.insert(domain)
        inFlight.insert(domain)
        defer { inFlight.remove(domain) }

        if let data = cachedData(for: domain), let image = decoded(data) {
            images[domain] = image
            return
        }
        await acquireSlot()
        defer { releaseSlot() }
        guard !Task.isCancelled, !isRemoved, let data = await fetch(domain), !Task.isCancelled, !isRemoved else {
            if Task.isCancelled { attempted.remove(domain) }
            return
        }
        guard let image = decoded(data) else { return }
        images[domain] = image
        writeCache(data, for: domain)
    }

    /// Forgets this run's misses so their rows fetch again.
    ///
    /// A miss is not always a site without an icon: while a Commitment covers
    /// a domain the filter drops Retreat's own fetch to it, and the end of the
    /// block is invisible from here. So the list calls this at its natural
    /// retry moments — the window opening, a Commitment ending — instead of
    /// baking a blocked fetch in as "no favicon" for a run that can now live
    /// as long as the menu bar does.
    func retryMisses() {
        let misses = attempted.filter { images[$0] == nil && !inFlight.contains($0) }
        guard !misses.isEmpty else { return }
        attempted.subtract(misses)
        generation += 1
    }

    /// Drops cached icon files for domains no longer in the collection, so a
    /// removed Website leaves no trace behind (ADR 0011's spirit again).
    func prune(keeping domains: some Sequence<Domain>) {
        guard let directory = cacheDirectory else { return }
        let kept = Set(domains.compactMap { cacheURL(for: $0)?.lastPathComponent })
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func decoded(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 64,
            ] as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    // MARK: - Disk cache

    nonisolated private static var defaultCacheDirectory: URL? {
        guard
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        return
            base
            .appending(path: Bundle.main.bundleIdentifier ?? "Retreat")
            .appending(path: "Favicons")
    }

    private func cacheURL(for domain: Domain) -> URL? {
        cacheDirectory?.appending(path: domain.name).appendingPathExtension("favicon")
    }

    private func cachedData(for domain: Domain) -> Data? {
        guard let url = cacheURL(for: domain) else { return nil }
        return try? Data(contentsOf: url)
    }

    private func writeCache(_ data: Data, for domain: Domain) {
        guard let directory = cacheDirectory, let url = cacheURL(for: domain) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// The network side: the well-known `/favicon.ico` first (cheap, and its ICO
/// usually carries a retina-ready 32 px rep), then the icons the home page
/// declares. Every response has to decode as an image to count — a 200 that
/// serves an HTML not-found page is a miss, not an icon.
nonisolated struct FaviconFetcher: Sendable {
    private let session: URLSession

    /// Icons larger than this are rejected rather than decoded.
    private static let maximumIconBytes = 2 * 1024 * 1024

    /// Only the home page's head matters; anything past this is not scanned.
    private static let maximumHTMLBytes = 256 * 1024

    init() {
        // Ephemeral on purpose: favicon fetches must leave no cookies or HTTP
        // cache on disk. Short timeouts, because a blocked domain (an active
        // Commitment) or a dead one should cost seconds, not spinners.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 15
        session = URLSession(configuration: configuration)
    }

    func iconData(for domain: Domain) async -> Data? {
        if let data = await imageData(from: URL(string: "https://\(domain.name)/favicon.ico")) {
            return data
        }
        guard let (html, pageURL) = await homepage(for: domain) else { return nil }
        for url in FaviconHTML.iconURLs(in: html, relativeTo: pageURL).prefix(3) {
            if let data = await imageData(from: url) { return data }
        }
        return nil
    }

    private func imageData(from url: URL?) async -> Data? {
        guard let url, let (data, _) = await download(url, limit: Self.maximumIconBytes),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        return data
    }

    private func homepage(for domain: Domain) async -> (html: String, pageURL: URL)? {
        guard let url = URL(string: "https://\(domain.name)/"),
            let (data, finalURL) = await download(url, limit: Self.maximumHTMLBytes)
        else { return nil }
        return (String(decoding: data, as: UTF8.self), finalURL)
    }

    private func download(_ url: URL, limit: Int) async -> (Data, URL)? {
        guard !Task.isCancelled, url.scheme == "https",
            let (bytes, response) = try? await session.bytes(from: url)
        else { return nil }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            http.expectedContentLength <= limit, let finalURL = http.url, finalURL.scheme == "https"
        else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < limit, !Task.isCancelled else { return nil }
                data.append(byte)
            }
            return data.isEmpty ? nil : (data, finalURL)
        } catch { return nil }
    }
}

/// Finds the icons a page declares: `<link rel="…icon…" href="…">`, in
/// document order, apple-touch icons after the rest. SVG icons are dropped —
/// NSImage cannot decode them — as is anything that does not resolve to http(s).
nonisolated enum FaviconHTML {
    static func iconURLs(in html: String, relativeTo pageURL: URL) -> [URL] {
        var primary: [URL] = []
        var appleTouch: [URL] = []

        for tag in linkTags(in: html) {
            let attributes = attributes(in: tag)
            guard let rel = attributes["rel"]?.lowercased(), rel.contains("icon"),
                let href = attributes["href"]?.replacingOccurrences(of: "&amp;", with: "&"),
                !href.isEmpty,
                attributes["type"]?.lowercased().contains("svg") != true,
                let url = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                !url.path.lowercased().hasSuffix(".svg")
            else { continue }
            if rel.contains("apple-touch") {
                appleTouch.append(url)
            } else {
                primary.append(url)
            }
        }

        var seen = Set<URL>()
        return (primary + appleTouch).filter { seen.insert($0).inserted }
    }

    /// Every `<link …>` tag's contents, `<link` through the closing `>`.
    private static func linkTags(in html: String) -> [Substring] {
        var tags: [Substring] = []
        var cursor = html.startIndex
        while let start = html.range(
            of: "<link", options: [.caseInsensitive], range: cursor..<html.endIndex)
        {
            guard let end = html[start.upperBound...].firstIndex(of: ">") else { break }
            tags.append(html[start.upperBound..<end])
            cursor = html.index(after: end)
        }
        return tags
    }

    /// The tag's attributes, names lowercased, values unquoted. Handles
    /// double-quoted, single-quoted, and bare values.
    private static func attributes(in tag: Substring) -> [String: String] {
        var attributes: [String: String] = [:]
        var cursor = tag.startIndex

        func skipSpace() {
            while cursor < tag.endIndex, tag[cursor].isWhitespace {
                cursor = tag.index(after: cursor)
            }
        }

        while true {
            // Between attributes a stray "/" is the self-closing slash, not
            // part of a name — but before a value it belongs to the value
            // (`href=/favicon.ico`), so only skipped here.
            while cursor < tag.endIndex, tag[cursor].isWhitespace || tag[cursor] == "/" {
                cursor = tag.index(after: cursor)
            }
            guard cursor < tag.endIndex else { break }

            let nameStart = cursor
            while cursor < tag.endIndex, !tag[cursor].isWhitespace, tag[cursor] != "=" {
                cursor = tag.index(after: cursor)
            }
            let name = tag[nameStart..<cursor].lowercased()
            guard !name.isEmpty else { break }

            skipSpace()
            guard cursor < tag.endIndex, tag[cursor] == "=" else {
                attributes[name] = ""
                continue
            }
            cursor = tag.index(after: cursor)
            skipSpace()
            guard cursor < tag.endIndex else { break }

            let value: Substring
            if tag[cursor] == "\"" || tag[cursor] == "'" {
                let quote = tag[cursor]
                let valueStart = tag.index(after: cursor)
                let valueEnd = tag[valueStart...].firstIndex(of: quote) ?? tag.endIndex
                value = tag[valueStart..<valueEnd]
                cursor = valueEnd < tag.endIndex ? tag.index(after: valueEnd) : tag.endIndex
            } else {
                let valueStart = cursor
                while cursor < tag.endIndex, !tag[cursor].isWhitespace {
                    cursor = tag.index(after: cursor)
                }
                value = tag[valueStart..<cursor]
            }
            attributes[name] = String(value)
        }

        return attributes
    }
}
