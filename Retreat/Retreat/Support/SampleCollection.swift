#if DEBUG

import Foundation
import RetreatCore
import RetreatStorage

/// Throwaway collections for SwiftUI previews and unit tests. Debug-only: none
/// of this ships.
///
/// Every store lives in its own temporary directory, so nothing here can touch
/// the user's real collection.
@MainActor
enum SampleCollection {
    static func emptyStore() -> CollectionStore {
        CollectionStore(directory: temporaryDirectory())
    }

    /// The wireframe's collection: three Groups, a Website in two of them, and
    /// an ungrouped Website that All Websites still includes (ADR 0003).
    static func populatedStore() -> CollectionStore {
        let store = emptyStore()
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        let video = store.createGroup(named: "Video")

        add("reddit.com", to: [social], in: store)
        add("instagram.com", to: [social], in: store)
        add("news.ycombinator.com", to: [news], in: store)
        add("theverge.com", to: [news], in: store)
        add("youtube.com", to: [video, social], in: store)
        add("twitch.tv", to: [video], in: store)
        add("twitter.com", to: [], in: store)
        add("old.reddit.com", to: [], in: store)
        return store
    }

    /// A Commitment whose Scope holds the Social Websites of
    /// ``populatedStore()``, for the active-state previews.
    static func commitment(
        health: CommitmentHealth = .healthy,
        remaining: TimeInterval = 90 * 60,
        activatedAt: Date = .now
    ) -> Commitment {
        var commitment = Commitment(
            activatedAt: activatedAt,
            duration: CommitmentDuration.hours(4)!,
            scope: Scope(domains: [
                Domain("reddit.com")!,
                Domain("instagram.com")!,
                Domain("youtube.com")!,
            ]),
            health: health
        )
        commitment.remainingDuration = remaining
        return commitment
    }

    static func viewModel(
        store: CollectionStore,
        status: EnforcementStatus = .idle
    ) -> CollectionViewModel {
        CollectionViewModel(store: store, enforcement: StubEnforcementStatusSource(status: status))
    }

    private static func add(_ name: String, to groups: [Group], in store: CollectionStore) {
        guard let domain = Domain(name) else { return }
        store.addWebsite(domain: domain)
        try? store.setGroups(Set(groups.map(\.id)), forWebsite: domain)
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RetreatSampleCollections", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}

#endif
